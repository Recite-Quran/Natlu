/// A teacher who listens to a recitation and helps by voice.
///
/// It imports nothing from the app, which talks to it through this file only:
///
/// ```
/// app ── begin, heard, judged, jumped, stop ──────────────▶ Teacher
/// app ◀── sound of this word, listen from it, mark it ── TeacherHost
///                                          └ TeacherVoice  his player
/// ```
///
/// The app gives him everything the engine writes, and gives the engine nothing
/// while he [Teacher.isTalking]: it would hear him from the speaker.
library;

import 'dart:async';

import 'package:just_audio/just_audio.dart';

import 'teacher_voice.dart';

export 'teacher_voice.dart';

/// [surah] and [ayah] are 1-based; [word] is 0-based.
typedef TeacherWord = ({int surah, int ayah, int word});

/// What the teacher asks of the app.
abstract interface class TeacherHost {
  /// The word to be recited next. Null while no help is wanted.
  TeacherWord? get nextWord;

  /// The recitation of [count] words from [word] on. Null if it cannot be had.
  Future<AudioSource?> soundOf(TeacherWord word, int count);

  /// Follows the reciter from [word] on, or from the one [after] it.
  void listenFrom(TeacherWord word, {bool after = false});

  /// Shows [word] as a mistake.
  void mark(TeacherWord word);
}

/// Decides when to help and how. He helps with a word [_maxTries] times, then
/// lets it go: the one who heard wrong may be the app.
class Teacher {
  /// The silence that ends an attempt at a word.
  static const Duration _breath = Duration(milliseconds: 800);

  /// How long someone who forgot is left to remember, after that silence.
  static const Duration _patience = Duration(seconds: 8);

  /// How long the room and the microphone still hold his voice.
  static const Duration _echo = Duration(milliseconds: 250);
  static const int _maxTries = 2;

  /// Fewer unknown letters than this are a noise, not a word.
  static const int _minLetters = 5;

  final TeacherHost _host;
  final TeacherVoice _voice;

  Teacher(this._host, [TeacherVoice? voice]) : _voice = voice ?? TeacherVoice();

  bool _isListening = false;
  bool _isTalking = false;

  /// The reciter found their place. Whatever they say before is no mistake.
  bool _hasStarted = false;

  /// The word helped with last, and how often.
  TeacherWord? _helped;
  int _tries = 0;

  /// Letters written since the last word that was recognized.
  int _letters = 0;
  int _length = 0;

  /// Runs while the reciter is silent.
  Timer? _silence;

  /// Everything he begins to say has its own number; what is older gives up.
  int _talk = 0;

  bool get isListening => _isListening;
  bool get isTalking => _isTalking;

  // ── What the app tells him ────────────────────────────────────────────────

  /// A recitation runs, and he listens to it from now on.
  void begin() {
    restart();
    _isListening = true;
  }

  /// The reciter chose another place.
  void restart() {
    hush();
    _hasStarted = false;
    _helped = null;
    _tries = _letters = _length = 0;
  }

  /// The reciter stopped.
  void stop() {
    _isListening = false;
    hush();
  }

  /// Breaks off what he is saying.
  void hush() {
    _talk++;
    _isTalking = false;
    _rest();
    unawaited(_voice.stop());
  }

  /// What the engine answers to every bit of sound, in silence too: the
  /// transcript is now [length] letters long, and whether it hears a voice. A
  /// long vowel writes no letters, but is no silence.
  void heard(int length, {required bool isVoice, required bool isFinal}) {
    if (!_isListening || _isTalking) return;
    if (length > _length) _letters += length - _length;
    final bool isSilent = !isVoice && length <= _length;
    _length = isFinal ? 0 : length;
    if (!isSilent) return _rest();
    if (!_hasStarted) return;
    // After helping he waits longer: the reciter may begin the ayah again and
    // take a breath on the way.
    _silence ??= Timer(_breath * (_tries + 1), () {
      if (_letters >= _minLetters) return _helpNext(isStuck: true);
      _silence = Timer(_patience, () => _helpNext(isStuck: false));
    });
  }

  /// [word] was recited, [isWrong] if with a mistake or not at all. [isLast]:
  /// the surah ends with it.
  void judged(TeacherWord word, {bool isWrong = false, bool isLast = false}) {
    if (!_isListening || _isTalking) return;
    _hasStarted = true;
    _letters = 0;
    if (isWrong) {
      _help(word);
    } else if (_helped case final helped? when _order(word) >= _order(helped)) {
      _helped = null;
      _tries = 0;
    }
    if (isLast && !_isTalking) {
      _hasStarted = false;
      _rest();
    }
  }

  /// The reciter went on at [to] instead of [from].
  void jumped(TeacherWord? from, TeacherWord to) {
    if (!_isListening || _isTalking) return;
    if (_hasStarted && from != null && _order(to) > _order(from)) {
      _help(from, count: 3);
    }
    _hasStarted = true;
    _letters = 0;
  }

  // ── How he helps ──────────────────────────────────────────────────────────

  static int _order(TeacherWord w) => (w.surah * 1000 + w.ayah) * 1000 + w.word;

  void _rest() {
    _silence?.cancel();
    _silence = null;
  }

  /// The engine still waits for a word: it [isStuck] on one that was said
  /// wrong, or the reciter forgot it.
  void _helpNext({required bool isStuck}) {
    _rest();
    final word = _host.nextWord;
    if (word == null) return;
    _help(word, isStuck: isStuck);
  }

  void _help(TeacherWord word, {int count = 1, bool isStuck = false}) {
    _tries = word == _helped ? _tries + 1 : 1;
    _helped = word;
    if (_tries > _maxTries) {
      // Who forgot a word is left in peace, and who said it wrong goes on.
      if (!isStuck) return;
      _letters = 0;
      _host.listenFrom(word, after: true);
      return;
    }
    // At once, so the page shows the word while he says it.
    _host.listenFrom(word);
    if (isStuck) _host.mark(word);
    _say(_host.soundOf(word, count));
  }

  /// Without a [sound] he is silent: the page shows the word.
  Future<void> _say(FutureOr<AudioSource?> sound) async {
    final int talk = ++_talk;
    _isTalking = true;
    _rest();
    AudioSource? ready;
    try {
      ready = await sound;
    } catch (_) {}
    if (talk != _talk) return;
    if (ready != null) await _voice.play(ready);
    if (talk != _talk) return;
    await Future<void>.delayed(_echo);
    if (talk != _talk) return;
    _isTalking = false;
    _letters = _length = 0;
  }
}
