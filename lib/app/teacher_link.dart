import 'dart:async';

import 'package:just_audio/just_audio.dart' show AudioSource;
import 'package:quran_tarteel/quran_tarteel.dart'
    show QuranRepository, SkipReason, WordEvaluationVerdict;

import '../audio/quran_audio_service.dart';
import '../audio/quran_download_service.dart';
import '../audio/quran_timing_service.dart';
import '../core/app_state.dart';
import '../core/highlighting_controller.dart';
import '../engine/recitation_engine.dart';
import '../maglis/maglis.dart';
import '../teacher/teacher.dart';
import 'hands_free_mode.dart';

/// Connects the [Teacher] with the recitation: what the engine reports goes to
/// him, and what he asks for is done with the page and Al-Husary's voice.
class TeacherLink implements TeacherHost {
  /// How long a verse that is not saved yet may take to arrive.
  static const Duration _maxWait = Duration(milliseconds: 1500);

  /// Ayahs saved ahead of the reciter, for when the connection is lost.
  static const int _ahead = 2;

  final HighlightingController _ctrl;
  final QuranRepository _repo;
  final HandsFreeMode _handsFree;

  /// Whether a recitation is followed and nothing lies over the page.
  final bool Function() _isFollowing;
  final void Function(int surah, int ayah, int word) _onListenFrom;
  final void Function(WordJudged mistake) _onMistake;

  late final Teacher teacher = Teacher(this);
  (int, int)? _savedFrom;

  TeacherLink(
    this._ctrl,
    this._repo,
    this._handsFree, {
    required bool Function() isFollowing,
    required void Function(int surah, int ayah, int word) onListenFrom,
    required void Function(WordJudged mistake) onMistake,
  }) : _isFollowing = isFollowing,
       _onListenFrom = onListenFrom,
       _onMistake = onMistake;

  // ── To the teacher ────────────────────────────────────────────────────────

  void begin() {
    if (!AppState.instance.isTeacherOn) return;
    final (surah, ayah) = _ctrl.recitationCoordinate;
    if (ayah != null) _saveAhead(surah, ayah);
    teacher.begin();
  }

  static final RegExp _noLetters = RegExp(r'<[^>]*>|\||\s');

  void onTranscript(Transcript heard) {
    if (!teacher.isListening) return;
    // He helps who is stuck or silent. Among others that means nothing: they may
    // be talking. There he waits for a word that was judged.
    if (MaglisController.instance.participantCount > 1) return;
    teacher.heard(
      heard.text.replaceAll(_noLetters, '').length,
      isVoice: heard.isVoice,
      isFinal: heard.isFinal,
    );
  }

  void onJudged(WordJudged e) {
    if (!teacher.isListening) return;
    _saveAhead(e.surah, e.ayah);
    teacher.judged(
      (surah: e.surah, ayah: e.ayah, word: e.wordInAyah),
      isWrong: e.verdict != WordEvaluationVerdict.correct,
      isLast:
          QuranMetadata.isLastAyahInSurah(e.surah, e.ayah) &&
          e.wordInAyah >= _repo.getVerse(e.surah, e.ayah).wordCount - 1,
    );
  }

  /// Before the cursor follows the reciter to their new place.
  void onJumped(CursorReanchored e) => teacher.jumped(nextWord, (
    surah: e.surah,
    ayah: e.ayah,
    word: e.wordInAyah,
  ));

  void _saveAhead(int surah, int ayah) {
    if (_savedFrom == (surah, ayah)) return;
    if (_savedFrom case (final s, final a)) AyahAudioFiles.release(s, a);
    _savedFrom = (surah, ayah);
    unawaited(QuranTimingService.instance.ensureSurahLoaded(surah));
    final int last = QuranMetadata.getAyahCount(surah);
    for (int a = ayah; a <= ayah + _ahead && a <= last; a++) {
      unawaited(AyahAudioFiles.ensure(surah, a));
    }
  }

  // ── From the teacher ──────────────────────────────────────────────────────

  @override
  TeacherWord? get nextWord {
    if (!_isFollowing() || _handsFree.isWaiting) return null;
    final (surah, ayah) = _ctrl.recitationCoordinate;
    if (ayah == null || !_repo.isLoaded) return null;
    final int? word = _ctrl.getLeadWordIndex(
      surah: surah,
      ayah: ayah,
      totalWords: _repo.getVerse(surah, ayah).wordCount,
      isRecording: true,
    );
    // What is said before a surah is not part of it, and no mistake.
    if (word == null || (ayah == 1 && word == 0)) return null;
    return (surah: surah, ayah: ayah, word: word);
  }

  @override
  Future<AudioSource?> soundOf(TeacherWord word, int count) async {
    final bool isReady = await AyahAudioFiles.ensure(
      word.surah,
      word.ayah,
    ).timeout(_maxWait, onTimeout: () => false);
    return isReady
        ? QuranAudioService.cut(word.surah, word.ayah, word.word, count: count)
        : null;
  }

  @override
  void listenFrom(TeacherWord word, {bool after = false}) {
    var (:surah, :ayah, word: wordInAyah) = word;
    if (after && ++wordInAyah >= _repo.getVerse(surah, ayah).wordCount) {
      final next = QuranMetadata.getNextAyah(surah, ayah);
      if (next == null) return;
      (surah, ayah) = next;
      wordInAyah = 0;
    }
    _onListenFrom(surah, ayah, wordInAyah);
  }

  @override
  void mark(TeacherWord word) {
    final (:surah, :ayah, word: wordInAyah) = word;
    const wrong = WordEvaluationVerdict.skipped;
    if (_ctrl.wordVerdict(surah, ayah, wordInAyah) == wrong) return;
    _onMistake(
      WordJudged(
        surah: surah,
        ayah: ayah,
        wordInAyah: wordInAyah,
        verdict: wrong,
        skipReason: SkipReason.mismatch,
      ),
    );
  }
}
