import 'dart:async';
import 'dart:developer' show log;

import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';

import '../core/app_state.dart';
import '../core/platform_utils.dart';
import 'quran_audio_handler.dart';
import 'quran_download_service.dart';
import 'quran_timing_service.dart';

/// Plays Al-Husary's recitation, an ayah onwards or a single word, and tells
/// its listeners which word is heard.
///
/// There is one player for everything. Each request to play or stop opens a new
/// session, and work left over from an earlier session gives up.
class QuranAudioService extends ChangeNotifier {
  QuranAudioService._();
  static final QuranAudioService instance = QuranAudioService._();

  /// A verse that is not saved yet is streamed if it takes longer than this.
  static const Duration _maxWait = Duration(seconds: 15);

  /// Whether the microphone is following a recitation.
  bool Function() isMicActive = () => false;

  AudioPlayer? _player;
  int _session = 0;
  int _preparingSession = 0;
  int _completedSession = 0;

  int? _surah;
  int? _ayah;
  int? _word;
  bool _isPlaying = false;
  bool _isBuffering = false;
  bool _isPaused = false;

  /// The ayahs of [_surah] given to the player, one track each.
  List<int> _playlist = const [];
  bool _isContinuous = false;
  bool _isSingleWordMode = false;
  int? _wordEndMs;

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
    unawaited(QuranTimingService.instance.ensureSurahLoaded(surah));
    final int last = continuous ? QuranMetadata.getAyahCount(surah) : ayah;
    await _start(surah, ayah, 0, [for (int a = ayah; a <= last; a++) a]);
  }

  /// Plays one word alone, cut out of its ayah.
  Future<void> playWord({
    required int surah,
    required int ayah,
    required int wordIndex,
  }) {
    _isSingleWordMode = true;
    _isContinuous = false;
    return _start(surah, ayah, wordIndex, [ayah]);
  }

  Future<void> _start(
    int surah,
    int ayah,
    int word,
    List<int> playlist,
  ) async {
    final int session = _preparingSession = ++_session;
    _playlist = playlist;
    _wordEndMs = null;
    _update(
      surah: surah,
      ayah: ayah,
      word: word,
      playing: false,
      buffering: true,
      paused: false,
    );

    try {
      final player = _player ??= _createPlayer();
      await Future.wait([
        player.stop(),
        _activateSession(),
        AyahAudioFiles.ensure(
          surah,
          ayah,
        ).timeout(_maxWait, onTimeout: () => false),
        if (_isSingleWordMode)
          QuranTimingService.instance.ensureSurahLoaded(surah),
      ]);
      if (session != _session) return;

      List<AudioSource> sources = await AyahAudioFiles.sourcesOf(
        surah,
        playlist,
      );
      if (session != _session) return;
      if (_isSingleWordMode) {
        final timing = QuranTimingService.instance
            .timingOf(surah, ayah)!
            .timingOf(word);
        _wordEndMs = timing.endMs;
        sources = [
          ClippingAudioSource(
            child: sources.single as UriAudioSource,
            start: Duration(milliseconds: timing.startMs),
            end: Duration(milliseconds: timing.endMs),
          ),
        ];
      }
      await player.setAudioSources(
        sources,
        initialIndex: 0,
        initialPosition: Duration.zero,
      );
      if (session != _session) return;

      _preparingSession = 0;
      _prefetchAfter(surah, ayah);
      // Paused while it was loading: ready, but silent.
      _isPaused ? _update(buffering: false) : _begin(player);
    } catch (e, stack) {
      if (session == _session) _fail(e, stack);
    }
  }

  /// Nothing may wait for `player.play()`: it only returns when the sound ends.
  void _begin(AudioPlayer player) {
    final int session = _session;
    _update(playing: true, buffering: false, paused: false);
    unawaited(
      player.play().catchError((Object e, StackTrace stack) {
        if (session == _session) _fail(e, stack);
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
    await _activateSession();
    if (session == _session && _isPaused) _begin(_player!);
  }

  Future<void> stop() async {
    final int session = ++_session;
    try {
      await _player?.stop();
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
    final int track = _playlist.indexOf(ayah) + step;
    if (!_isPreparing && track >= 0 && track < _playlist.length) {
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
    player.currentIndexStream.listen((_) => _followTrack());
    player.errorStream.listen((error) {
      if (!_isPreparing && _surah != null) _fail(error, StackTrace.current);
    });
    player
        .createPositionStream(
          minPeriod: const Duration(milliseconds: 20),
          maxPeriod: const Duration(milliseconds: 40),
        )
        .listen((position) => _onPosition(player, position));
    return player;
  }

  /// Events arrive late, so this reads the player as it is now.
  void _onStateChanged(AudioPlayer player) {
    if (_isPreparing || _surah == null) return;
    final state = player.processingState;
    final bool isBuffering =
        state == ProcessingState.loading || state == ProcessingState.buffering;
    switch (state) {
      case ProcessingState.completed:
        return _onCompleted();
      case ProcessingState.idle:
        // After an error, [errorStream] takes care of it.
        if (player.playbackEvent.errorCode == null) _reset();
        return;
      default:
        // Phone calls and headphones being unplugged pause the player too, and
        // the end of a call may start it again.
        _update(
          playing: player.playing,
          buffering: isBuffering && player.playing,
          paused: !player.playing,
        );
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
    if (_isPreparing || track == null || track >= _playlist.length) return;
    final int ayah = _playlist[track];
    if (ayah == _ayah) return;
    _update(ayah: ayah, word: 0);
    _prefetchAfter(_surah!, ayah);
  }

  /// Gets the next ayah ready, so there is no gap even between two surahs.
  void _prefetchAfter(int surah, int ayah) {
    final next = QuranMetadata.getNextAyah(surah, ayah);
    if (next == null) return;
    unawaited(AyahAudioFiles.ensure(next.$1, next.$2));
    if (next.$1 != surah) {
      unawaited(QuranTimingService.instance.ensureSurahLoaded(next.$1));
    }
  }

  void _onPosition(AudioPlayer player, Duration position) {
    if (!_isPlaying ||
        _isPreparing ||
        !player.playing ||
        player.processingState != ProcessingState.ready) {
      return;
    }
    final int ms = position.inMilliseconds;
    if (_isSingleWordMode) {
      // On Windows the position counts from the start of the ayah, and the end
      // of the cut is not always respected.
      if (ms >= _wordEndMs!) unawaited(stop());
      return;
    }

    _followTrack();
    final surah = _surah!, ayah = _ayah!;
    final timing = QuranTimingService.instance.timingOf(surah, ayah);
    // A stream sometimes hangs at its very end without completing, and a single
    // ayah should not keep the reader waiting for the silence after it.
    if (!_isContinuous || ayah == QuranMetadata.getAyahCount(surah)) {
      final int? durationMs = player.duration?.inMilliseconds;
      final bool isEnding =
          _isContinuous &&
          durationMs != null &&
          durationMs > 0 &&
          ms >= durationMs - 120;
      if (isEnding || (timing != null && ms >= timing.words.last.endMs + 80)) {
        return _onCompleted();
      }
    }
    if (timing != null) _update(word: timing.wordAt(ms));
  }

  /// Goes on with the next surah, or stops. Several events can announce the
  /// same end; only the first one counts.
  void _onCompleted() {
    if (_completedSession == _session) return;
    _completedSession = _session;
    _followTrack();
    final next = _isContinuous && _ayah == _playlist.last
        ? QuranMetadata.getNextAyah(_surah!, _ayah!)
        : null;
    unawaited(
      next == null
          ? stop()
          : play(surah: next.$1, ayah: next.$2, continuous: true),
    );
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
    if (before ==
        (_surah, _ayah, _word, _isPlaying, _isBuffering, _isPaused)) {
      return;
    }
    if ((before.$1, before.$2) != (_surah, _ayah)) {
      AppState.instance.saveLastPosition(_surah!, _ayah!);
      if (!_isSingleWordMode) {
        QuranAudioHandler.instance.updateVerse(surah: _surah!, ayah: _ayah!);
      }
    }
    notifyListeners();
  }

  void _reset() {
    if (_surah == null) return;
    _surah = _ayah = _word = _wordEndMs = null;
    _isPlaying = _isBuffering = _isPaused = _isSingleWordMode = false;
    _playlist = const [];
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
