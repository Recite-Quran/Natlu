import 'dart:async';

import 'package:flutter/foundation.dart';

import '../audio/quran_audio_service.dart';
import 'hifz_plan.dart';

/// Memorization playback pattern for [HifzLooper].
enum HifzLoopMode {
  /// Plays the full portion start-to-end, repeating the range [repeats] times.
  range,

  /// Repeats each ayah [repeats] times before moving to the next ayah.
  perAyah,

  /// Cumulative chaining (الترابط التراكمي):
  /// `V1×k -> V2×k -> (V1..V2) -> V3×k -> (V1..V3) -> ...`
  chain,
}

/// Thin adapter over [QuranAudioService] so [HifzLooper] adds range repeat,
/// cumulative chaining, and pause gaps without modifying `QuranAudioService`.
abstract class HifzAudioDriver {
  bool get isPlaying;
  bool get isBuffering;
  bool get isPaused;
  int? get activeSurah;
  int? get activeAyah;

  void addListener(VoidCallback listener);
  void removeListener(VoidCallback listener);

  Future<void> playSingleAyah(int surah, int ayah);
  Future<void> pause();
  Future<void> resume();
  Future<void> stop();
}

class _QuranAudioDriver implements HifzAudioDriver {
  QuranAudioService get _svc => QuranAudioService.instance;

  @override
  bool get isPlaying => _svc.isPlaying;
  @override
  bool get isBuffering => _svc.isBuffering;
  @override
  bool get isPaused => _svc.isPaused;
  @override
  int? get activeSurah => _svc.activeSurah;
  @override
  int? get activeAyah => _svc.activeAyah;

  @override
  void addListener(VoidCallback listener) => _svc.addListener(listener);
  @override
  void removeListener(VoidCallback listener) => _svc.removeListener(listener);

  @override
  Future<void> playSingleAyah(int surah, int ayah) =>
      _svc.play(surah: surah, ayah: ayah, continuous: false);

  @override
  Future<void> pause() => _svc.pause();
  @override
  Future<void> resume() => _svc.resume();
  @override
  Future<void> stop() => _svc.stop();
}

/// Standalone Hifz audio looper sitting on top of [QuranAudioService].
///
/// Supports:
/// - **Range repeat** (`3× / 5× / 10× / ∞`)
/// - **Per-ayah repeat** (`V1×k -> V2×k -> ...`)
/// - **Cumulative chaining** (`V1×k -> V2×k -> V1+V2 -> V3×k -> V1..V3`)
/// - **Pause gap** (`0s / 3s / 5s / 8s`) between ayahs to repeat aloud
class HifzLooper extends ChangeNotifier {
  HifzLooper._();
  static final HifzLooper instance = HifzLooper._();

  static const List<int> repeatPresets = <int>[3, 5, 10, 0];
  static const List<int> gapPresets = <int>[0, 3, 5, 8];

  HifzAudioDriver _driver = _QuranAudioDriver();

  HifzLoopMode _mode = HifzLoopMode.chain;
  int _repeats = 3; // 0 = infinite
  int _gapSeconds = 3;

  List<(int surah, int ayah)> _playlist = const [];
  int _stepIndex = -1;
  bool _isActive = false;
  bool _isPaused = false;
  bool _isInGap = false;
  bool _sawPlayingCurrent = false;
  bool _driverAttached = false;
  int _token = 0;
  Timer? _gapTimer;

  HifzLoopMode get mode => _mode;
  int get repeats => _repeats;
  int get gapSeconds => _gapSeconds;
  bool get isActive => _isActive;
  bool get isPaused => _isPaused;
  bool get isInGap => _isInGap;
  bool get isBuffering => _isActive && !_isPaused && !_isInGap && _driver.isBuffering;
  int get totalSteps => _playlist.length;
  int get currentStep => _stepIndex >= 0 ? _stepIndex + 1 : 0;
  (int surah, int ayah)? get currentAyah =>
      (_stepIndex >= 0 && _stepIndex < _playlist.length)
          ? _playlist[_stepIndex]
          : null;

  /// Pure playlist builder for a given [ayahs] list, [mode], and [repeats].
  ///
  /// When [repeats] is `0` (infinite), each individual step uses `3` reps in
  /// [HifzLoopMode.perAyah] / [HifzLoopMode.chain] and the looper wraps back to
  /// step `0` upon reaching the end of the playlist.
  static List<(int surah, int ayah)> buildPlaylist(
    List<(int surah, int ayah)> ayahs, {
    required HifzLoopMode mode,
    required int repeats,
  }) {
    if (ayahs.isEmpty) return const [];
    final int reps = repeats <= 0 ? (mode == HifzLoopMode.range ? 1 : 3) : repeats;
    final out = <(int, int)>[];

    switch (mode) {
      case HifzLoopMode.range:
        for (int r = 0; r < reps; r++) {
          out.addAll(ayahs);
        }
      case HifzLoopMode.perAyah:
        for (final ayah in ayahs) {
          for (int r = 0; r < reps; r++) {
            out.add(ayah);
          }
        }
      case HifzLoopMode.chain:
        for (int i = 0; i < ayahs.length; i++) {
          for (int r = 0; r < reps; r++) {
            out.add(ayahs[i]);
          }
          if (i > 0) {
            for (int j = 0; j <= i; j++) {
              out.add(ayahs[j]);
            }
          }
        }
    }
    return out;
  }

  void cycleMode({HifzPortion? activePortion}) {
    final next = HifzLoopMode.values[(_mode.index + 1) % HifzLoopMode.values.length];
    _mode = next;
    if (_isActive && activePortion != null) {
      unawaited(start(activePortion));
      return;
    }
    notifyListeners();
  }

  void cycleRepeats({HifzPortion? activePortion}) {
    final idx = repeatPresets.indexOf(_repeats);
    _repeats = repeatPresets[(idx + 1) % repeatPresets.length];
    if (_isActive && activePortion != null) {
      unawaited(start(activePortion));
      return;
    }
    notifyListeners();
  }

  void cycleGap() {
    final idx = gapPresets.indexOf(_gapSeconds);
    _gapSeconds = gapPresets[(idx + 1) % gapPresets.length];
    notifyListeners();
  }

  /// Starts looping [portion] using the current [mode], [repeats], and [gapSeconds].
  Future<void> start(HifzPortion portion) async {
    final ayahs = portion.ayahs;
    if (ayahs.isEmpty) return;

    _gapTimer?.cancel();
    _gapTimer = null;
    _playlist = buildPlaylist(ayahs, mode: _mode, repeats: _repeats);
    if (_playlist.isEmpty) return;

    _isActive = true;
    _isPaused = false;
    _isInGap = false;
    _stepIndex = 0;
    _attachDriver();
    notifyListeners();
    await _playCurrentStep();
  }

  Future<void> togglePlayPause(HifzPortion portion) async {
    if (!_isActive) {
      await start(portion);
      return;
    }
    if (_isPaused) {
      await resume();
    } else {
      await pause();
    }
  }

  Future<void> pause() async {
    if (!_isActive || _isPaused) return;
    _token++;
    _gapTimer?.cancel();
    _gapTimer = null;
    _isPaused = true;
    final wasInGap = _isInGap;
    _isInGap = false;
    notifyListeners();
    if (!wasInGap) {
      await _driver.pause();
    }
  }

  Future<void> resume() async {
    if (!_isActive || !_isPaused) return;
    _isPaused = false;
    notifyListeners();
    final target = currentAyah;
    if (target != null &&
        _driver.isPaused &&
        _driver.activeSurah == target.$1 &&
        _driver.activeAyah == target.$2) {
      await _driver.resume();
    } else {
      await _playCurrentStep();
    }
  }

  /// Stops looping and releases the audio listener.
  ///
  /// When [stopAudio] is true and our target ayah is currently active, stops
  /// [QuranAudioService] as well.
  Future<void> stop({bool stopAudio = true}) async {
    if (!_isActive && _gapTimer == null && !_driverAttached) return;
    final target = currentAyah;
    _token++;
    _gapTimer?.cancel();
    _gapTimer = null;
    _detachDriver();

    _isActive = false;
    _isPaused = false;
    _isInGap = false;
    _sawPlayingCurrent = false;
    _stepIndex = -1;
    _playlist = const [];
    notifyListeners();

    if (stopAudio &&
        target != null &&
        _driver.activeSurah == target.$1 &&
        _driver.activeAyah == target.$2) {
      await _driver.stop();
    }
  }

  void _attachDriver() {
    if (_driverAttached) return;
    _driver.addListener(_onDriverChanged);
    _driverAttached = true;
  }

  void _detachDriver() {
    if (!_driverAttached) return;
    _driver.removeListener(_onDriverChanged);
    _driverAttached = false;
  }

  Future<void> _playCurrentStep() async {
    if (!_isActive || _isPaused) return;
    final target = currentAyah;
    if (target == null) {
      await stop(stopAudio: false);
      return;
    }
    final int myToken = ++_token;
    _isInGap = false;
    _sawPlayingCurrent = false;
    notifyListeners();

    try {
      await _driver.playSingleAyah(target.$1, target.$2);
    } catch (_) {
      if (myToken == _token && _isActive) {
        await stop(stopAudio: false);
      }
    }
  }

  void _onDriverChanged() {
    if (!_isActive || _isPaused || _isInGap) return;
    final target = currentAyah;
    if (target == null) return;

    final int? s = _driver.activeSurah;
    final int? a = _driver.activeAyah;

    // External user tap on a different ayah: yield control gracefully.
    if (s != null && (s != target.$1 || a != target.$2)) {
      unawaited(stop(stopAudio: false));
      return;
    }

    // Track once audio has actually started playing for this step.
    if (s == target.$1 && a == target.$2 && _driver.isPlaying) {
      _sawPlayingCurrent = true;
      return;
    }

    // External pause (e.g., headphone unplug / phone call): mirror pause state.
    if (s == target.$1 && a == target.$2 && _driver.isPaused) {
      _isPaused = true;
      notifyListeners();
      return;
    }

    // Audio player returned to idle (activeSurah == null).
    if (s == null && !_driver.isPlaying && !_driver.isBuffering && !_driver.isPaused) {
      if (!_sawPlayingCurrent) {
        // Failed before playback ever began: stop rather than retrying in a loop.
        unawaited(stop(stopAudio: false));
        return;
      }
      _onCurrentStepFinished();
    }
  }

  void _onCurrentStepFinished() {
    final int nextIndex = _stepIndex + 1;
    final bool hasMore = nextIndex < _playlist.length;
    if (!hasMore && _repeats != 0) {
      unawaited(stop(stopAudio: false));
      return;
    }
    _stepIndex = hasMore ? nextIndex : 0;

    if (_gapSeconds <= 0) {
      unawaited(_playCurrentStep());
      return;
    }

    final int myToken = ++_token;
    _isInGap = true;
    notifyListeners();
    _gapTimer?.cancel();
    _gapTimer = Timer(Duration(seconds: _gapSeconds), () {
      if (myToken != _token || !_isActive || _isPaused) return;
      unawaited(_playCurrentStep());
    });
  }

  @visibleForTesting
  void setDriverForTest(HifzAudioDriver driver) {
    _detachDriver();
    _driver = driver;
  }

  @visibleForTesting
  void resetForTest() {
    _token++;
    _gapTimer?.cancel();
    _gapTimer = null;
    _detachDriver();
    _driver = _QuranAudioDriver();
    _mode = HifzLoopMode.chain;
    _repeats = 3;
    _gapSeconds = 3;
    _playlist = const [];
    _stepIndex = -1;
    _isActive = false;
    _isPaused = false;
    _isInGap = false;
    _sawPlayingCurrent = false;
    notifyListeners();
  }
}
