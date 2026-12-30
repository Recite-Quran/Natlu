import 'dart:async';
import 'dart:developer' show log;
import 'dart:math' as math;

import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart';

import '../core/app_state.dart';
import '../core/platform_utils.dart';
import 'quran_audio_handler.dart';
import 'quran_download_service.dart';
import 'quran_timing_service.dart';

/// Plays Al-Husary's recitation, an ayah onwards or a single word, and tells
/// its listeners which word is heard.
///
/// There is one player for everything, and it is never taken down between two
/// surahs: it has a queue of saved ayahs that runs on from surah to surah, and
/// [_feed] keeps adding to its end. Only [stop], or the end of the Quran, ends
/// the recitation. A lost connection makes it wait, and a player that breaks or
/// hangs is loaded again at the same place.
///
/// Each request to play or stop opens a new session, and work left over from an
/// earlier session gives up.
class QuranAudioService extends ChangeNotifier {
  QuranAudioService._();
  static final QuranAudioService instance = QuranAudioService._();

  /// How much sound is kept ready: enough for a short loss of the connection,
  /// and little is downloaded in vain when the reader stops.
  static const int _aheadMs = 60 * 1000;

  /// With its screen off, Android soon cuts the app off from the network, for a
  /// quarter of an hour at a time.
  static const int _aheadScreenOffMs = 15 * 60 * 1000;

  /// For a saved file. The Windows player sometimes misses that it has loaded.
  @visibleForTesting
  static Duration maxLoad = const Duration(seconds: 5);

  /// A reader who has just tapped is told after this long that it cannot play.
  /// Also for a stream to begin.
  static const Duration _maxWait = Duration(seconds: 15);

  static const MethodChannel _androidChannel = MethodChannel(
    'com.recitequran.app/audio_lifecycle',
  );

  /// The first pause before trying again. It doubles up to eight times this.
  @visibleForTesting
  static Duration retryAfter = const Duration(seconds: 1);

  /// How often [_watch] looks whether the sound still moves.
  @visibleForTesting
  static Duration watchEvery = const Duration(seconds: 1);

  /// Whether the microphone is following a recitation.
  bool Function() isMicActive = () => false;

  AudioPlayer? _player;
  int _session = 0;
  int _preparingSession = 0;
  int _feedingSession = 0;

  int? _surah;
  int? _ayah;
  int? _word;
  bool _isPlaying = false;
  bool _isBuffering = false;
  bool _isPaused = false;

  /// The ayahs given to the player, one track each, and how long they take.
  final List<({int surah, int ayah, int ms})> _queue = [];
  bool _isContinuous = false;
  bool _isSingleWordMode = false;
  Duration _position = Duration.zero;

  /// How often in a row the player broke, and where it was last loaded.
  int _troubles = 0;
  Duration _loadedAt = Duration.zero;

  Timer? _wordTimer;
  Timer? _watchTimer;
  (int?, Duration)? _lastSeen;
  int _timesStill = 0;

  int? get activeSurah => _surah;
  int? get activeAyah => _ayah;
  int? get activeWordIndex => _word;
  bool get isPlaying => _isPlaying;
  bool get isBuffering => _isBuffering;
  bool get isPaused => _isPaused;
  bool get isSingleWordMode => _isSingleWordMode;
  bool get _isPreparing => _preparingSession == _session;

  @visibleForTesting
  AudioPlayer? get player => _player;

  /// Stops [ayah] if it is the one being heard, otherwise plays it.
  Future<void> toggleAyah({
    required int surah,
    required int ayah,
    bool continuous = true,
  }) => (_isPlaying || _isBuffering) && _surah == surah && _ayah == ayah
      ? stop()
      : play(surah: surah, ayah: ayah, continuous: continuous);

  /// Plays [ayah], and with [continuous] everything after it. An ayah that was
  /// paused, by the reader or by a phone call, goes on where it was.
  Future<void> play({
    required int surah,
    required int ayah,
    required bool continuous,
  }) async {
    if (_isPaused &&
        !_isPreparing &&
        !_isSingleWordMode &&
        _surah == surah &&
        _ayah == ayah &&
        _isContinuous == continuous) {
      return resume();
    }
    _isSingleWordMode = false;
    _isContinuous = continuous;
    unawaited(QuranAudioHandler.ensureInitialized());
    await _start(surah, ayah);
  }

  /// Plays one word alone, cut out of its ayah.
  Future<void> playWord({
    required int surah,
    required int ayah,
    required int wordIndex,
  }) {
    _isSingleWordMode = true;
    _isContinuous = false;
    return _start(surah, ayah, word: wordIndex);
  }

  /// [count] words from [word] on, to the end of the ayah at most, cut out of
  /// its recording.
  static Future<ClippingAudioSource> cut(
    int surah,
    int ayah,
    int word, {
    int count = 1,
  }) async {
    await QuranTimingService.instance.ensureSurahLoaded(surah);
    final timing = QuranTimingService.instance.timingOf(surah, ayah)!;
    final first = timing.timingOf(word);
    final last = timing.timingOf(word + count - 1);
    return ClippingAudioSource(
      child: await AyahAudioFiles.sourceOf(surah, ayah),
      start: Duration(milliseconds: first.startMs),
      end: Duration(milliseconds: math.max(first.endMs, last.endMs)),
    );
  }

  Future<void> _start(int surah, int ayah, {int word = 0}) {
    _troubles = 0;
    _isPaused = false;
    return _open(surah, ayah, word: word);
  }

  /// Loads [ayah] and plays it, or leaves it ready if the reader has paused.
  /// Everything after it follows from [_feed]. Someone who is listening already
  /// ([isPatient]) waits as long as it takes until the ayah has arrived.
  Future<void> _open(
    int surah,
    int ayah, {
    int word = 0,
    Duration at = Duration.zero,
    bool isPatient = false,
  }) async {
    final int session = _preparingSession = ++_session;
    _emptyQueue(except: (surah, ayah));
    _position = _loadedAt = at;
    _update(
      surah: surah,
      ayah: ayah,
      word: word,
      playing: false,
      buffering: !_isPaused,
    );
    _watchTimer ??= Timer.periodic(watchEvery, (_) => _watch());

    try {
      final player = _player ??= _createPlayer();
      if (_troubles > 0) {
        await player.stop().timeout(maxLoad, onTimeout: () {});
        if (_troubles > 1) {
          await Future<void>.delayed(_pauseAfter(_troubles - 1));
        }
        if (session != _session) return;
      }
      if (_troubles == 3) {
        await AyahAudioFiles.renew(surah, ayah)
            .timeout(_maxWait, onTimeout: () => false);
        if (session != _session) return;
      }
      final (_, _, isReady) = await (
        player.pause().timeout(maxLoad),
        _activateSession(),
        _obtain(surah, ayah, session, isPatient: isPatient, isAwaited: true),
      ).wait;
      if (session != _session) return;
      if (!isReady) return _fail('not downloaded', StackTrace.current);

      final file = await AyahAudioFiles.sourceOf(surah, ayah);
      final source = _isSingleWordMode ? await cut(surah, ayah, word) : file;
      if (session != _session) return;
      _enqueue(surah, ayah);
      await _load(player, source)
          .timeout(file.uri.isScheme('https') ? _maxWait : maxLoad);
      // In a browser it would begin where the sound before it was stopped.
      if (session == _session && (kIsWeb || at > Duration.zero)) {
        await player.seek(at).timeout(maxLoad);
      }
      if (session != _session) return;

      _preparingSession = 0;
      unawaited(_feed());
      // Paused while it was loading: ready, but silent.
      _isPaused ? _update(buffering: false) : _begin(player);
    } catch (e, stack) {
      if (session == _session) _onTrouble(e, stack);
    }
  }

  /// Gives the player [source] in place of all it had.
  static Future<void> _load(AudioPlayer player, AudioSource source) async {
    if (!kIsWeb) {
      // No position: Windows takes it as one in the whole ayah, and would play
      // everything before a word too.
      await player.setAudioSources([source], initialIndex: 0);
      return;
    }
    // The web player keeps the first list it gets, so that list is changed. A
    // new player is no way out: a phone's browser starts one only at a tap.
    await player.clearAudioSources();
    await player.addAudioSource(source);
    await player.load();
  }

  /// Waits until an ayah is saved. Returns false if it was given up.
  /// [isAwaited] means there is silence until it arrives.
  Future<bool> _obtain(
    int surah,
    int ayah,
    int session, {
    required bool isPatient,
    bool isAwaited = false,
  }) async {
    final waiting = Stopwatch()..start();
    for (int attempt = 1; session == _session; attempt++) {
      final (_, isSaved) = await (
        QuranTimingService.instance.ensureSurahLoaded(surah),
        AyahAudioFiles.ensure(surah, ayah),
      ).wait;
      // With no room to save it, the player streams it.
      if (isSaved ||
          AyahAudioFiles.lastFailure == AudioFailureReason.storageFull) {
        return true;
      }
      if (session != _session ||
          !isPatient && (attempt == 3 || waiting.elapsed > _maxWait)) {
        return false;
      }
      if (isPatient && isAwaited && attempt == 1) _tellItWaits();
      // Not long, if somebody sits in silence until the connection is back.
      await Future<void>.delayed(
        _pauseAfter(isAwaited ? math.min(attempt, 3) : attempt),
      );
    }
    return false;
  }

  static Duration _pauseAfter(int attempt) =>
      retryAfter * math.min(1 << (attempt - 1), 8);

  static void _tellItWaits() {
    if (AyahAudioFiles.lastFailure != AudioFailureReason.networkOffline) {
      return AppState.instance.triggerAudioError(AyahAudioFiles.lastFailure);
    }
    AppState.instance.showBanner(
      AppBannerInfo(
        id: 'audio_waiting',
        message: (l) => l.downloadOffline,
        icon: Icons.wifi_off_rounded,
        isWarning: true,
      ),
    );
  }

  void _enqueue(int surah, int ayah) {
    final timing = QuranTimingService.instance.timingOf(surah, ayah);
    final int ms = timing?.words.last.endMs ?? 5000;
    _queue.add((surah: surah, ayah: ayah, ms: ms));
  }

  /// Adds the ayahs to come to the player's queue, also those of the next
  /// surahs, until there is enough. Each ayah that begins calls it again.
  Future<void> _feed() async {
    final int session = _session;
    if (!_isContinuous || _feedingSession == session) return;
    _feedingSession = session;
    try {
      while (_msReady < _msWanted) {
        final next = QuranMetadata.getNextAyah(
          _queue.last.surah,
          _queue.last.ayah,
        );
        if (next == null) break;
        final (surah, ayah) = next;
        if (!await _obtain(surah, ayah, session, isPatient: true)) return;
        final source = await AyahAudioFiles.sourceOf(surah, ayah);
        if (session != _session) return;
        await _player!.addAudioSource(source);
        if (session != _session) return;
        _enqueue(surah, ayah);
      }
    } catch (e) {
      // Nothing more is added after a gap. The queue plays to its end, and
      // [_onCompleted] goes on from there.
      log('Cannot add an ayah: $e', name: 'QuranAudioService');
    } finally {
      if (_feedingSession == session) _feedingSession = 0;
    }
  }

  void _emptyQueue({(int, int)? except}) {
    for (final (:surah, :ayah, ms: _) in _queue) {
      if ((surah, ayah) != except) AyahAudioFiles.release(surah, ayah);
    }
    _queue.clear();
  }

  /// How much sound follows the ayah that is heard.
  int get _msReady => _queue
      .skip((_player?.currentIndex ?? 0) + 1)
      .fold(0, (sum, track) => sum + track.ms);

  static int get _msWanted {
    final state = WidgetsBinding.instance.lifecycleState;
    return PlatformCapabilities.isAndroid &&
            (state == AppLifecycleState.paused ||
                state == AppLifecycleState.hidden)
        ? _aheadScreenOffMs
        : _aheadMs;
  }

  /// Nothing may wait for `player.play()`: it only returns when the sound ends.
  void _begin(AudioPlayer player) {
    final int session = _session;
    _update(playing: true, buffering: false, paused: false);
    unawaited(
      player.play().catchError((Object e, StackTrace stack) {
        if (session != _session) return;
        // A phone's browser wants another tap before it makes a sound.
        '$e'.contains('NotAllowedError')
            ? unawaited(pause())
            : _onTrouble(e, stack);
      }),
    );
  }

  Future<void> pause() async {
    if (_surah == null) return;
    _update(playing: false, buffering: false, paused: true);
    await _player?.pause();
  }

  Future<void> resume() async {
    if (!_isPaused) return;
    if (_isPreparing) return _update(buffering: true, paused: false);
    final int session = _session;
    _showWordsOf(_surah!);
    await _activateSession();
    if (session == _session && _isPaused) _begin(_player!);
  }

  Future<void> stop() async {
    // Preparing, so that what the player reports meanwhile is no trouble.
    final int session = _preparingSession = ++_session;
    try {
      await _player?.stop().timeout(maxLoad);
    } catch (e) {
      log('Error stopping: $e', name: 'QuranAudioService');
    }
    if (session == _session) _reset();
  }

  Future<void> seek(Duration position) async => _player?.seek(position);

  Future<void> skipToNextAyah() => _skip(1);
  Future<void> skipToPreviousAyah() => _skip(-1);

  Future<void> _skip(int step) async {
    final int? surah = _surah, ayah = _ayah;
    if (surah == null || ayah == null) return;
    final int track = (_player?.currentIndex ?? 0) + step;
    // A browser has let go of the ayahs before this one.
    if (!_isPreparing &&
        track >= 0 &&
        track < _queue.length &&
        (step > 0 || !kIsWeb)) {
      return _player?.seek(Duration.zero, index: track);
    }
    final target = step > 0
        ? QuranMetadata.getNextAyah(surah, ayah)
        : QuranMetadata.getPreviousAyah(surah, ayah);
    if (target == null) return;
    await play(surah: target.$1, ayah: target.$2, continuous: true);
  }

  // ── What the player reports ───────────────────────────────────────────────

  AudioPlayer _createPlayer() {
    final player = AudioPlayer(handleAudioSessionActivation: false);
    player.playerStateStream.listen((_) => _onStateChanged(player));
    player.playbackEventStream.listen((_) => _onProgress(player));
    player.errorStream.listen((error) {
      if (!_isPreparing) _onTrouble(error, StackTrace.current);
    });
    return player;
  }

  /// Events arrive late, so this reads the player as it is now.
  void _onStateChanged(AudioPlayer player) {
    if (_isPreparing) return;
    final state = player.processingState;
    final bool isBuffering =
        state == ProcessingState.loading || state == ProcessingState.buffering;
    switch (state) {
      case ProcessingState.completed:
        return unawaited(_onCompleted());
      case ProcessingState.idle:
        // After an error, [errorStream] takes care of it.
        if (player.playbackEvent.errorCode == null) {
          _onTrouble('the player went idle', StackTrace.current);
        }
        return;
      default:
        // Phone calls and headphones being unplugged pause the player too, and
        // the end of a call may start it again.
        _update(
          playing: player.playing,
          buffering: isBuffering && player.playing,
          paused: !player.playing,
        );
        _onProgress(player);
    }
    if (!_isSingleWordMode) {
      QuranAudioHandler.instance.syncPlaybackState(
        player: player,
        isPlaying: player.playing,
        isBuffering: isBuffering,
      );
    }
  }

  /// Moves on to the ayah the player has moved on to.
  void _followTrack() {
    final int? track = _player?.currentIndex;
    if (_isPreparing || track == null || track >= _queue.length) return;
    final (:surah, :ayah, ms: _) = _queue[track];
    if (surah == _surah && ayah == _ayah) return;
    AyahAudioFiles.release(_surah!, _ayah!);
    _showWordsOf(surah);
    _troubles = 0;
    _position = _loadedAt = Duration.zero;
    _update(surah: surah, ayah: ayah, word: 0);
    if (!_isSingleWordMode && _player != null) {
      final p = _player!;
      final isBuffering =
          p.processingState == ProcessingState.loading ||
          p.processingState == ProcessingState.buffering;
      QuranAudioHandler.instance.syncPlaybackState(
        player: p,
        isPlaying: p.playing,
        isBuffering: isBuffering,
      );
    }
    unawaited(_feed());
  }

  /// The timings of a surah may have made room for those of the ones after it.
  void _showWordsOf(int surah) {
    final player = _player;
    if (player == null) return;
    unawaited(
      QuranTimingService.instance.ensureSurahLoaded(surah).then((_) {
        if (identical(_player, player)) _onProgress(player);
      }),
    );
  }

  /// Shows the word that is heard, and comes back when the next one begins.
  void _onProgress(AudioPlayer player) {
    _wordTimer?.cancel();
    _followTrack();
    if (!_isPlaying ||
        _isPreparing ||
        _isSingleWordMode ||
        !player.playing ||
        player.processingState != ProcessingState.ready) {
      return;
    }
    _position = player.position;
    if (_position - _loadedAt > const Duration(seconds: 3)) _troubles = 0;
    final timing = QuranTimingService.instance.timingOf(_surah!, _ayah!);
    if (timing == null) return;

    final int ms = _position.inMilliseconds;
    // A single ayah does not keep the reader waiting for the silence after it.
    final int? end = _isContinuous ? null : timing.words.last.endMs + 80;
    if (end != null && ms >= end) return unawaited(_onCompleted());
    _update(word: timing.wordAt(ms));
    if (timing.nextWordMs(ms) ?? end case final next?) {
      _wordTimer = Timer(
        Duration(milliseconds: next - ms) * (1 / player.speed),
        () => _onProgress(player),
      );
    }
  }

  /// The player has played all it had: goes on with the next ayah as soon as it
  /// is there, or stops.
  Future<void> _onCompleted() async {
    _followTrack();
    if (PlatformCapabilities.usesMediaKitAudio) {
      // It says so a quarter of a second too early. An ayah that is added
      // meanwhile it plays by itself.
      final (int, int?, int?) ended = (_session, _surah, _ayah);
      await Future<void>.delayed(const Duration(milliseconds: 250));
      _followTrack();
      if (ended != (_session, _surah, _ayah)) return;
    }
    final next = _isContinuous
        ? QuranMetadata.getNextAyah(_surah!, _ayah!)
        : null;
    if (next == null) return stop();
    _troubles = 0;
    await _open(next.$1, next.$2, isPatient: true);
  }

  // ── When something goes wrong ─────────────────────────────────────────────

  /// Loads the player again where it was. What stays broken ends it, but not
  /// before a fresh copy of the ayah was tried, and for someone who listens on
  /// not before a minute or so: headphones may take that long to come back.
  void _onTrouble(Object error, StackTrace stack) {
    if (++_troubles > (_isContinuous ? 8 : 3)) return _fail(error, stack);
    log('Trouble $_troubles at $_surah:$_ayah: $error', name: 'QuranAudioService');
    unawaited(
      _open(
        _surah!,
        _ayah!,
        word: _word ?? 0,
        at: _isSingleWordMode ? Duration.zero : _position,
        isPatient: _isContinuous,
      ),
    );
  }

  /// Players can hang without a word, mostly at the very end of a track. The
  /// position tells: it stands still although the sound should be heard.
  void _watch() {
    if (_isPreparing || _isPaused) {
      _lastSeen = null;
      return;
    }
    // Between two reports the position is a guess, which moves on whatever
    // happens. MediaKit reports all the time, so there the reports are watched.
    final player = _player!;
    final position = PlatformCapabilities.usesMediaKitAudio
        ? player.playbackEvent.updatePosition
        : player.position;
    final now = (player.currentIndex, position);
    if (now != _lastSeen) {
      _lastSeen = now;
      _timesStill = 0;
      return;
    }
    // A stream may still be waiting for the network.
    final bool isLoading = player.processingState != ProcessingState.ready;
    if (++_timesStill < (isLoading ? 15 : 4)) return;
    _timesStill = 0;
    final Duration? end = player.duration;
    if (end != null && position >= end - const Duration(milliseconds: 500)) {
      unawaited(_onCompleted());
    } else {
      _position = position;
      _onTrouble('the sound stands still', StackTrace.current);
    }
  }

  // ── State ─────────────────────────────────────────────────────────────────

  void _update({
    int? surah,
    int? ayah,
    int? word,
    bool? playing,
    bool? buffering,
    bool? paused,
  }) {
    final before = (_surah, _ayah, _word, _isPlaying, _isBuffering, _isPaused);
    _surah = surah ?? _surah;
    _ayah = ayah ?? _ayah;
    _word = word ?? _word;
    _isPlaying = playing ?? _isPlaying;
    _isBuffering = buffering ?? _isBuffering;
    _isPaused = paused ?? _isPaused;
    if (before == (_surah, _ayah, _word, _isPlaying, _isBuffering, _isPaused)) {
      return;
    }
    if ((before.$1, before.$2) != (_surah, _ayah)) {
      AppState.instance.saveLastPosition(_surah!, _ayah!);
      if (!_isSingleWordMode) {
        QuranAudioHandler.instance.updateVerse(surah: _surah!, ayah: _ayah!);
      }
    }
    final bool isBusy = _isPlaying || _isBuffering;
    if (isBusy != (before.$4 || before.$5) || (isBusy && before.$2 != _ayah)) {
      _keepAndroidAwake(isBusy);
    }
    if (!_isSingleWordMode &&
        _player != null &&
        (before.$4 != _isPlaying ||
            before.$5 != _isBuffering ||
            before.$6 != _isPaused)) {
      QuranAudioHandler.instance.syncPlaybackState(
        player: _player!,
        isPlaying: _isPlaying,
        isBuffering: _isBuffering,
      );
    }
    notifyListeners();
  }

  /// With the screen off, Android must not fall asleep between two ayahs.
  void _keepAndroidAwake(bool isBusy) {
    if (!PlatformCapabilities.isAndroid) return;
    unawaited(
      _androidChannel
          .invokeMethod<void>('reciting', isBusy)
          .catchError((Object _) {}),
    );
  }

  void _reset() {
    if (_surah == null) return;
    AyahAudioFiles.release(_surah!, _ayah!);
    _emptyQueue();
    _surah = _ayah = _word = null;
    _isPlaying = _isBuffering = _isPaused = _isSingleWordMode = false;
    _wordTimer?.cancel();
    _watchTimer?.cancel();
    _watchTimer = null;
    _keepAndroidAwake(false);
    notifyListeners();
    QuranAudioHandler.instance.resetState();
    unawaited(_releaseSession());
  }

  void _fail(Object error, StackTrace stack) {
    log(
      'Cannot play $_surah:$_ayah: $error',
      name: 'QuranAudioService',
      error: error,
      stackTrace: stack,
    );
    AppState.instance.triggerAudioError(AyahAudioFiles.lastFailure);
    unawaited(stop());
    _reset(); // Now, so that the same error reported twice counts once.
  }

  // ── The phone's audio session ─────────────────────────────────────────────

  /// A meeting sets up the phone's audio by itself. So does the microphone on
  /// iOS, where recording and playing share one session: changing or closing it
  /// here would end the recitation that is being followed.
  bool get _ownsSession =>
      PlatformCapabilities.isMobile &&
      !(AppState.isMaglisSessionActive?.call() ?? false) &&
      !(PlatformCapabilities.isIOS && isMicActive());

  Future<void> _activateSession() async {
    if (!_ownsSession) return;
    try {
      final session = await AudioSession.instance;
      await session.configure(const AudioSessionConfiguration.music());
      await session.setActive(true);
    } catch (e) {
      log('Audio session: $e', name: 'QuranAudioService');
    }
  }

  /// Lets other apps play again, unless something new began meanwhile.
  Future<void> _releaseSession() async {
    if (!_ownsSession) return;
    try {
      final session = await AudioSession.instance;
      if (_surah != null || !_ownsSession) return;
      await session.setActive(
        false,
        avAudioSessionSetActiveOptions:
            AVAudioSessionSetActiveOptions.notifyOthersOnDeactivation,
      );
    } catch (e) {
      log('Audio session: $e', name: 'QuranAudioService');
    }
  }
}
