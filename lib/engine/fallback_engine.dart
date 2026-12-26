import 'dart:async';
import 'dart:collection';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:quran_tarteel/quran_tarteel.dart';

import '../core/platform_utils.dart';
import 'recitation_engine.dart';

/// Runs recitation on Primary ([TarteelRecitationEngine]) whenever it works and
/// on the offline Fallback ([LegacyRecitationEngine]) whenever it does not.
///
/// The rules, in both directions:
/// - A take never waits for Primary once Fallback can serve it. While neither
///   is loaded Primary gets [primaryHeadStart], then the first one ready starts.
/// - A Primary that only tripped is started again once, unnoticed. Any other
///   failure, or a second one, moves to Fallback. A Fallback that breaks is
///   replaced once as well. Each time the audio that got no answer is replayed,
///   so the reciter just goes on.
/// - Audio never goes to an engine that is not ready, and an engine that stops
///   answering counts as failed: a take either works or ends with an error.
/// - Nothing remembers a failure as a reason to avoid Primary. While on
///   Fallback it is tried again in the background at app start, on resume, at
///   every record press and after every take, and takes over once it works.
/// - A missing model is only downloaded after the user agreed. They are asked
///   again at each record press until the model is there.
class FallbackRecitationEngine extends RecitationEngine {
  final QuranRepository repository;
  final String apiKey;
  final TajweedClientOptions? clientOptions;
  final List<String> ignoreSearchPrefixes;
  final Future<bool> Function() isOnlineCheck;

  /// Whether Fallback ships its model with the app (`false` on the web, where
  /// it is a download that needs the user's consent too).
  final bool hasBundledFallback;

  /// How long a record press waits for a Primary that is still opening.
  final Duration primaryHeadStart;

  /// How long a press waits, when no engine is on the device, to learn whether
  /// Primary is. On the web an unreachable Quran Lab takes over 20 s to say so.
  final Duration primaryAnswerLimit;

  /// How long an engine on the device may take to load before it counts as
  /// stuck, so that a press always ends.
  final Duration loadTimeout;

  /// Whether a take or a record press is in progress in the app.
  final bool Function() isCaptureActive;
  final void Function(bool usingFallback, Object? reason)? onEngineModeChanged;

  final RecitationEngine Function(TrackerConfig config, bool isTajweed)?
      _primaryFactory;
  final RecitationEngine Function(TrackerConfig config, bool isTajweed)?
      _fallbackFactory;
  final DateTime Function() _clock;

  static const int _sampleRate = 16000;

  /// Audio kept for a replay: more than the 12 s a stuck Primary needs to be
  /// noticed, plus the word it was working on.
  static const int _maxReplaySamples = 16 * _sampleRate;

  /// A placed word is reported a moment after it was spoken.
  static const int _wordOverlapSamples = 3 * _sampleRate ~/ 2;

  /// After Quran Lab refused this app a download cannot succeed, so the user
  /// is not asked for one during this time (or until the app restarts).
  static const Duration _refusalQuietTime = Duration(hours: 1);

  /// An engine that fails again this soon after a new start is really broken.
  static const Duration _restartInterval = Duration(minutes: 1);

  /// New audio a restarted Primary may leave unanswered. It reports a chunk
  /// every few hundred ms, in silence too.
  static const int _maxUnansweredSamples = 5 * _sampleRate;

  TrackerConfig _config;
  bool _isTajweed;
  ({int surah, int ayah, int word}) _position = (surah: 1, ayah: 1, word: 0);
  PageAnchorScope? _anchorScope;

  late RecitationEngine _active;
  RecitationEngine? _primary;
  RecitationEngine? _fallback;
  Future<void> _primaryTeardown = Future<void>.value();

  Future<bool>? _primaryAttempt;
  Future<bool>? _preparing;
  ({RecitationEngine engine, Future<void> done})? _fallbackLoad;
  Future<void> _switchQueue = Future<void>.value();

  /// The last take ending: its final words may still come from the engine.
  Future<void> _finishing = Future<void>.value();
  RecitationEngine? _downloading;
  bool _downloadCancelled = false;

  /// Whether the model is on the device; null until Primary was asked.
  bool? _modelOnDevice;
  bool _purgeModel = false;
  bool _verifyPrimary = false;
  DateTime? _refusedAt;

  /// While above zero, audio is only kept for the engine that is taking over.
  final ValueNotifier<int> handovers = ValueNotifier(0);

  /// When the active engine was started again after a failure.
  DateTime? _restartedAt;
  bool _restarting = false;

  /// Audio a restarted Primary has not answered yet; null once it did.
  int? _unansweredSamples;

  bool _takeHasWords = false;
  bool _inVoiceSearch = false;
  bool _forceFallback = false;
  bool _disposed = false;

  final ListQueue<Int16List> _replay = ListQueue<Int16List>();
  int _replaySamples = 0;

  final _transcriptCtrl = StreamController<Transcript>.broadcast();
  final _eventCtrl = StreamController<EngineEvent>.broadcast();
  final _pageAnchorCtrl = StreamController<PageAnchorEvent>.broadcast(
    sync: true,
  );
  final _searchLoadingCtrl = StreamController<bool>.broadcast();
  final _searchResultCtrl = StreamController<VoiceSearchResult?>.broadcast();
  final _errorCtrl = StreamController<Object>.broadcast();
  final List<StreamSubscription<dynamic>> _subs = [];

  FallbackRecitationEngine({
    required this.repository,
    required this.apiKey,
    this.clientOptions,
    required TrackerConfig initialConfig,
    required bool initialTajweed,
    this.ignoreSearchPrefixes = const [],
    Future<bool> Function()? isOnlineCheck,
    bool? hasBundledFallback,
    this.primaryHeadStart = const Duration(milliseconds: 1500),
    this.primaryAnswerLimit = const Duration(seconds: 8),
    this.loadTimeout = const Duration(seconds: 30),
    RecitationEngine Function(TrackerConfig config, bool isTajweed)?
        primaryFactory,
    RecitationEngine Function(TrackerConfig config, bool isTajweed)?
        fallbackFactory,
    DateTime Function()? clock,
    this.onEngineModeChanged,
    required this.isCaptureActive,
  })  : _config = initialConfig,
        _isTajweed = initialTajweed,
        isOnlineCheck = isOnlineCheck ?? (() async => true),
        hasBundledFallback = hasBundledFallback ?? !kIsWeb,
        _primaryFactory = primaryFactory,
        _fallbackFactory = fallbackFactory,
        _clock = clock ?? DateTime.now {
    _attach(isPrimaryConfigured ? _ensurePrimary() : _ensureFallback());
  }

  // ── State ──

  bool get isPrimaryConfigured =>
      PlatformCapabilities.hasMainEngine && apiKey.trim().isNotEmpty;
  bool get isUsingFallback => identical(_active, _fallback);

  @override
  bool get canCheckQalqalah => _primary?.canCheckQalqalah ?? true;

  /// Whether a model download the user agreed to is running.
  bool get isDownloading => _downloading != null;

  /// Whether Primary passed a whole attempt and can take audio.
  bool get _primaryReady =>
      !_forceFallback &&
      _primaryAttempt == null &&
      (_primary?.isInitialized ?? false);

  bool get _handingOver => handovers.value > 0;

  bool get _isBusy =>
      _preparing != null ||
      _handingOver ||
      _capturing;

  bool get _capturing => _inVoiceSearch || isCaptureActive();

  bool get _mayRestart {
    final at = _restartedAt;
    return at == null || _clock().difference(at) >= _restartInterval;
  }

  bool get _refusedRecently {
    final at = _refusedAt;
    return at != null && _clock().difference(at) < _refusalQuietTime;
  }

  bool get _shouldOfferDownload =>
      !_forceFallback &&
      isPrimaryConfigured &&
      _modelOnDevice == false &&
      !_refusedRecently;

  /// Testing aid: keeps every take on Fallback until it is set back. A take
  /// that is running goes on with the engine it has.
  set forceFallback(bool force) {
    if (_disposed || _forceFallback == force) return;
    _forceFallback = force;
    if (!force) {
      refreshPrimary();
    } else if (!_isBusy) {
      unawaited(warmUp());
    }
  }

  Future<bool> _isOnline() async {
    try {
      return await isOnlineCheck().timeout(const Duration(seconds: 1));
    } catch (_) {
      return true;
    }
  }

  static void _log(String message) {
    if (kDebugMode) debugPrint('[RecitationEngine] $message');
  }

  // ── Engines ──

  RecitationEngine _ensurePrimary() => _primary ??=
      _primaryFactory?.call(_config, _isTajweed) ??
      TarteelRecitationEngine(
        repository: repository,
        apiKey: apiKey,
        clientOptions: clientOptions,
        initialConfig: _config,
        initialTajweed: _isTajweed,
        ignoreSearchPrefixes: ignoreSearchPrefixes,
      );

  RecitationEngine _ensureFallback() => _fallback ??=
      _fallbackFactory?.call(_config, _isTajweed) ??
      LegacyRecitationEngine(
        uiRepository: repository,
        initialTajweedConfig: _config.tajweed,
        initialTajweed: _isTajweed,
      );

  static Future<void> _destroy(
    RecitationEngine engine, {
    bool closeClient = false,
  }) async {
    try {
      await engine.destroyAsync(closeClient: closeClient);
    } catch (_) {}
  }

  void _attach(RecitationEngine engine, {Object? reason}) {
    final bool wasFallback = _subs.isNotEmpty && isUsingFallback;
    final bool isFirst = _subs.isEmpty;
    for (final s in _subs) {
      unawaited(s.cancel());
    }
    _subs.clear();
    _active = engine;
    _unansweredSamples = null;
    _subs.addAll([
      engine.onTranscript.listen((t) {
        _unansweredSamples = null;
        _transcriptCtrl.add(t);
      }),
      engine.onRecitationEvent.listen((e) {
        _trackPosition(e);
        _eventCtrl.add(e);
      }),
      engine.onPageAnchored.listen((e) {
        _anchorScope = null;
        _position = (surah: e.surah, ayah: e.ayah, word: e.wordInAyah);
        _pageAnchorCtrl.add(e);
      }),
      engine.onSearchLoadingChanged.listen(_searchLoadingCtrl.add),
      engine.onSearchResult.listen(_searchResultCtrl.add),
      engine.onEngineError.listen((e) => _onActiveError(engine, e)),
    ]);
    if (!isFirst && wasFallback != isUsingFallback) {
      _restartedAt = null;
      onEngineModeChanged?.call(isUsingFallback, reason);
    }
  }

  void _trackPosition(EngineEvent e) {
    if (e is! WordPlaced) return;
    _position = (surah: e.surah, ayah: e.ayah, word: e.wordInAyah);
    _takeHasWords = true;
    if (!_handingOver) _trimReplay(_wordOverlapSamples);
  }

  Future<T> _enqueueSwitch<T>(Future<T> Function() action) {
    final result = _switchQueue.then((_) => action());
    _switchQueue = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  Future<void> _ready(
    RecitationEngine engine, {
    void Function(int done, int total)? onDownloadProgress,
  }) async {
    if (!engine.isInitialized) {
      await engine.initialize(onDownloadProgress: onDownloadProgress);
    }
    await engine.prepareTracker(
      surah: _position.surah,
      ayah: _position.ayah,
      config: _config,
      isTajweed: _isTajweed,
    );
  }

  /// Puts the prepared [engine] to work where the take stands now, with the
  /// audio the previous engine did not answer for.
  Future<void> _continueTakeOn(RecitationEngine engine) async {
    final scope = _anchorScope;
    if (_inVoiceSearch) {
      await engine.startSearch();
      engine.resetBuffer();
    } else if (scope != null) {
      engine.armPageAnchor(scope);
      engine.resetBuffer();
    } else {
      engine.setTarget(
        surah: _position.surah,
        ayah: _position.ayah,
        wordInAyah: _position.word,
      );
    }
    for (final chunk in _replay) {
      engine.transcribe(chunk);
    }
  }

  // ── Primary: try, promote, fail ──

  /// Opens Primary when it is not open yet. Never throws; concurrent callers
  /// share one attempt. Without [download] a missing model ends the attempt.
  Future<bool> _tryPrimary({
    bool download = false,
    void Function(int done, int total)? onDownloadProgress,
  }) {
    if (_disposed || !isPrimaryConfigured || _forceFallback) {
      return Future<bool>.value(false);
    }
    final running = _primaryAttempt;
    if (running != null) {
      if (!download) return running;
      return running.then(
        (ok) => ok
            ? true
            : _tryPrimary(
                download: true,
                onDownloadProgress: onDownloadProgress,
              ),
      );
    }
    if (_primaryReady) return Future<bool>.value(true);
    return _primaryAttempt = _openPrimary(
      download: download,
      onDownloadProgress: onDownloadProgress,
    ).whenComplete(() => _primaryAttempt = null);
  }

  Future<bool> _openPrimary({
    required bool download,
    void Function(int done, int total)? onDownloadProgress,
    bool isRetry = false,
  }) async {
    // The old native model must be gone, or the new one would share its handle.
    await _primaryTeardown;
    if (_disposed) return false;
    final primary = _ensurePrimary();
    try {
      if (download) {
        // Only now, with the user's yes to a new download: until then a model
        // that was reported damaged is still worth another try.
        if (_purgeModel) await primary.removeCachedModels();
        _purgeModel = false;
        _downloading = primary;
      } else {
        final onDevice = _modelOnDevice = await primary.isModelCached();
        if (!onDevice) return false;
      }
      await primary.initialize(onDownloadProgress: onDownloadProgress);
      _downloading = null;
      _modelOnDevice = true;
      if (_verifyPrimary) await primary.verify();
      if (_disposed) return false;
      await StallGuard.run(
        _ready(primary),
        loadTimeout,
        'The Primary word tracker did not start.',
      );
      if (_disposed) return false;
      if (!identical(_primary, primary)) {
        throw const QuranTarteelException(QuranTarteelErrorCode.disposed);
      }
      _purgeModel = false;
      _verifyPrimary = false;
      _refusedAt = null;
      return true;
    } catch (e) {
      _downloading = null;
      if (_disposed) return false;
      if (!identical(_primary, primary)) {
        // Another caller dropped this engine while it was opening. That says
        // nothing about Primary, so open the one that replaces it.
        return !isRetry && await _openPrimary(download: false, isRetry: true);
      }
      if (download && _modelOnDevice != true) _modelOnDevice = false;
      _onPrimaryFailed(e, closeClient: true);
      if (isRetry || PrimaryFailure.of(e) != PrimaryFailure.glitch) return false;
      return _openPrimary(download: false, isRetry: true);
    }
  }

  /// Learns what the next attempt must do differently and drops the failed
  /// engine, leaving Fallback in charge.
  void _onPrimaryFailed(Object error, {required bool closeClient}) {
    // Fallback needs the same text: neither engine is to blame.
    if (error is QuranDataException) return;
    final kind = PrimaryFailure.of(error);
    // The app stopped the download itself: this engine is fine.
    if (error is TajweedError && error.code == TajweedErrorCode.cancelled) {
      return;
    }
    // The browser's console is all a website shows, and debugPrint is off in
    // release builds.
    debugPrintSynchronously(
      '[RecitationEngine] Primary failed (${kind.name}): $error'
      '${error is TajweedError && error.cause != null ? ' ${error.cause}' : ''}',
    );
    switch (kind) {
      case PrimaryFailure.damagedModel:
        _purgeModel = true;
        _modelOnDevice = false;
      case PrimaryFailure.refused:
        _refusedAt = _clock();
      case PrimaryFailure.lifecycle ||
            PrimaryFailure.microphone ||
            PrimaryFailure.glitch ||
            PrimaryFailure.unavailable:
        break;
    }
    if (error is TajweedError &&
        error.cause?.needs == TajweedErrorCause.needsModel) {
      _modelOnDevice = false;
    }
    final failed = _primary;
    if (failed == null) return;
    if (identical(_active, failed)) _attach(_ensureFallback(), reason: error);
    _primary = null;
    _primaryTeardown = _destroy(failed, closeClient: closeClient);
  }

  /// Makes the open Primary the active engine. `false` when it failed to.
  Future<bool> _promotePrimary({bool midTake = false}) {
    return _enqueueSwitch(() async {
      if (_disposed) return false;
      final primary = _primary;
      if (primary == null || !_primaryReady) return false;
      if (identical(_active, primary)) return true;
      try {
        await _ready(primary);
        if (_disposed || !identical(_primary, primary)) return false;
        final fallback = _fallback;
        _attach(primary);
        _fallback = null;
        if (midTake) await _continueTakeOn(primary);
        if (fallback != null) unawaited(_destroy(fallback));
        return true;
      } catch (e) {
        if (!_disposed) _onPrimaryFailed(e, closeClient: true);
        return false;
      }
    });
  }

  /// Tries Primary without anyone waiting for it. It takes over at once when
  /// the app is idle, else at the first moment that does not disturb a take.
  void refreshPrimary() {
    if (_disposed || !isUsingFallback) return;
    unawaited(
      _tryPrimary().then((ok) async {
        if (!ok) return;
        // Fallback may still be scoring the last words of the take.
        await _finishing;
        if (!_isBusy) await _promotePrimary();
      }),
    );
  }

  /// Primary opened after this take began on Fallback. Before the first word
  /// is placed nothing on screen depends on Fallback, so move over right away.
  Future<void> _upgradeTake() async {
    handovers.value++;
    try {
      final promoted = await _promotePrimary(midTake: true);
      if (!promoted && !_disposed && isUsingFallback) {
        await _continueTakeOn(_active);
      }
    } catch (e) {
      if (!_disposed) _errorCtrl.add(e);
    } finally {
      handovers.value--;
    }
  }

  // ── A take whose engine fails ──

  void _onActiveError(RecitationEngine source, Object error) {
    if (_disposed || _restarting || !identical(_active, source)) return;
    final kind = PrimaryFailure.of(error);
    if (kind == PrimaryFailure.lifecycle) return;
    if (isUsingFallback) {
      _onFallbackFailed(error);
    } else if (kind == PrimaryFailure.microphone) {
      _errorCtrl.add(error);
    } else if (kind == PrimaryFailure.glitch && _mayRestart) {
      unawaited(_restartPrimary(source, error));
    } else {
      _leavePrimary(error);
    }
  }

  /// Starts Primary again where the take stands, on the model that is open.
  Future<void> _restartPrimary(RecitationEngine primary, Object error) async {
    _log('Primary tripped and is started again: $error');
    _restartedAt = _clock();
    _restarting = true;
    handovers.value++;
    Object? failure;
    try {
      // One fault often reports itself more than once: let those reports pass.
      await Future<void>.delayed(Duration.zero);
      await _enqueueSwitch(() async {
        if (_disposed || !identical(_active, primary)) return;
        _unansweredSamples = 0;
        await _continueTakeOn(primary);
      });
    } catch (e) {
      failure = e;
    } finally {
      _restarting = false;
      handovers.value--;
    }
    if (failure != null && !_disposed && identical(_active, primary)) {
      _leavePrimary(failure);
    }
  }

  /// Gives up on the active Primary; the take goes on on Fallback.
  void _leavePrimary(Object error) {
    _verifyPrimary = true;
    _onPrimaryFailed(error, closeClient: false);
    unawaited(_rescueTake(error));
  }

  void _onFallbackFailed(Object error) {
    _log('Fallback failed: $error');
    final bool mayRestart = _mayRestart;
    _restartedAt = _clock();
    _replaceFallback();
    if (!_capturing) {
      unawaited(warmUp());
    } else if (mayRestart || _primaryReady) {
      unawaited(_rescueTake(error));
    } else {
      _errorCtrl.add(error);
    }
  }

  /// Goes on with the running take on Primary if it is open, else on Fallback.
  /// Only when neither can is the app told about [error].
  Future<void> _rescueTake(Object error) async {
    handovers.value++;
    try {
      if (_primaryReady && await _promotePrimary(midTake: true)) return;
      if (!await _isFallbackOnDevice()) throw error;
      if (_disposed) return;
      final fallback = await _loadFallback();
      await _enqueueSwitch(() async {
        if (_disposed || !identical(_active, fallback)) return;
        await _continueTakeOn(fallback);
      });
    } catch (e) {
      // A new press may have put Primary back to work meanwhile.
      if (!_disposed && isUsingFallback && _capturing) _errorCtrl.add(e);
    } finally {
      handovers.value--;
    }
  }

  // ── Fallback ──

  /// Drops a Fallback that failed, so the next press starts a fresh one.
  void _replaceFallback() {
    final broken = _fallback;
    if (broken == null) return;
    final bool wasActive = identical(_active, broken);
    _fallback = null;
    if (wasActive) {
      final fresh = _ensureFallback();
      _active = fresh;
      _attach(fresh);
    }
    unawaited(_destroy(broken));
  }

  /// Loads Fallback without switching to it; concurrent callers share one load.
  /// Not part of the switch queue: a slow load must not hold up Primary.
  Future<RecitationEngine> _loadFallback({
    void Function(int done, int total)? onDownloadProgress,
  }) async {
    final fallback = _ensureFallback();
    var load = _fallbackLoad;
    if (load == null || !identical(load.engine, fallback)) {
      final ready = _ready(fallback, onDownloadProgress: onDownloadProgress);
      load = _fallbackLoad = (
        engine: fallback,
        done: hasBundledFallback
            ? StallGuard.run(ready, loadTimeout, 'Fallback did not load.')
            : ready,
      );
    }
    try {
      await load.done;
    } catch (_) {
      if (!_disposed && identical(_fallback, fallback)) _replaceFallback();
      rethrow;
    } finally {
      if (identical(_fallbackLoad?.engine, fallback)) _fallbackLoad = null;
    }
    return fallback;
  }

  Future<void> _activateFallback({
    Object? reason,
    void Function(int done, int total)? onDownloadProgress,
  }) async {
    if (_disposed) return;
    final fallback = await _loadFallback(
      onDownloadProgress: onDownloadProgress,
    );
    if (_disposed ||
        !identical(_fallback, fallback) ||
        identical(_active, fallback)) {
      return;
    }
    if (_primaryReady) {
      // Primary opened meanwhile and is better.
      _fallback = null;
      unawaited(_destroy(fallback));
      return;
    }
    _attach(fallback, reason: reason);
  }

  Future<bool> _isFallbackOnDevice() async {
    if (hasBundledFallback) return true;
    try {
      return await _ensureFallback().isModelCached();
    } catch (_) {
      return false;
    }
  }

  // ── What the app calls ──

  /// Gets an engine ready at app start, so the first record press is instant.
  /// [recitesOffline]: the user went on without the Primary model before.
  Future<void> warmUp({bool recitesOffline = false}) async {
    try {
      final opening = _tryPrimary();
      await ensureQuranRepositoryLoaded(repository);
      if (await opening) {
        if (!_isBusy) await _promotePrimary();
        return;
      }
      if (_disposed || _preparing != null) return;
      // A first run that can still download Primary does not need Fallback in
      // memory before the user even wants to record.
      if (!recitesOffline && _shouldOfferDownload && await _isOnline()) return;
      if (!_disposed && await _isFallbackOnDevice()) await _activateFallback();
    } catch (e) {
      _log('Warm-up failed, the next press starts over: $e');
    }
  }

  /// Makes an engine ready for a take, as fast as the device allows. Returns
  /// `false` only when there is none (on the web, without a download). Throws
  /// [QuranDataException] when the text both engines need cannot be read.
  Future<bool> prepareForCapture({
    required Future<bool> Function() confirmModelDownload,
    void Function(int done, int total)? onDownloadProgress,
  }) {
    if (_disposed) return Future<bool>.value(false);
    return _preparing ??= _prepareForCapture(
      confirmModelDownload,
      onDownloadProgress,
    ).whenComplete(() => _preparing = null);
  }

  Future<bool> _prepareForCapture(
    Future<bool> Function() confirmModelDownload,
    void Function(int done, int total)? onDownloadProgress,
  ) async {
    _takeHasWords = false;
    _downloadCancelled = false;
    _clearReplay();
    final opening = _tryPrimary();
    await ensureQuranRepositoryLoaded(repository);
    if (_primaryReady && await _promotePrimary()) {
      return true;
    }

    // Every press tries Primary, whatever is known about it. The press waits
    // for the answer only while Fallback has yet to load, or when the answer
    // decides whether to offer a download (then it takes milliseconds).
    if (isPrimaryConfigured) {
      final bool fallbackReady = _fallback?.isInitialized ?? false;
      if (!fallbackReady ||
          (_modelOnDevice != true && !_refusedRecently && await _isOnline())) {
        final bool canStartWithout = await _isFallbackOnDevice();
        final bool opened = canStartWithout
            ? await opening.timeout(primaryHeadStart, onTimeout: () => false)
            : await opening.timeout(
                primaryAnswerLimit,
                // Its model is here and only takes long to open: worth it.
                onTimeout: () => _modelOnDevice == true ? opening : false,
              );
        if (opened && await _promotePrimary()) return true;
      }
    }
    if (_disposed) return false;

    final bool mustDownload = !await _isFallbackOnDevice();
    bool consent = false;
    if ((_shouldOfferDownload || mustDownload) && await _isOnline()) {
      // Load Fallback behind the dialog: "Later" then starts at once.
      if (hasBundledFallback) {
        unawaited(_activateFallback().catchError((Object _) {}));
      }
      consent = await confirmModelDownload();
      if (consent && !_disposed) {
        // The answer that took too long before the question may still come, and
        // decides which model to download: Fallback only without Primary.
        await opening;
        if (_shouldOfferDownload && !_downloadCancelled) {
          await _tryPrimary(
            download: true,
            onDownloadProgress: onDownloadProgress,
          );
        }
        if (await _promotePrimary()) return true;
      }
    }
    if (_disposed || (mustDownload && (!consent || _downloadCancelled))) {
      return false;
    }
    final attempt = _primaryAttempt;
    final load = _activateFallback(onDownloadProgress: onDownloadProgress);
    if (attempt != null) {
      // Whichever engine is ready first starts the take.
      final bool primaryFirst = await Future.any([
        attempt,
        load.then((_) => false, onError: (Object _) => false),
      ]);
      if (primaryFirst && await _promotePrimary()) return true;
    }
    try {
      await load;
    } catch (_) {
      // Fallback is broken: a Primary still opening is the last chance.
      if (attempt != null && await attempt && await _promotePrimary()) {
        return true;
      }
      rethrow;
    }
    if (_primaryReady) await _promotePrimary();
    return !_disposed && isInitialized;
  }

  @override
  Future<void> cancelPendingDownload() async {
    _downloadCancelled = true;
    await _downloading?.cancelPendingDownload();
  }

  // ── RecitationEngine ──

  @override
  bool get isInitialized => _active.isInitialized;

  @override
  Stream<Transcript> get onTranscript => _transcriptCtrl.stream;
  @override
  Stream<EngineEvent> get onRecitationEvent => _eventCtrl.stream;
  @override
  Stream<PageAnchorEvent> get onPageAnchored => _pageAnchorCtrl.stream;
  @override
  Stream<bool> get onSearchLoadingChanged => _searchLoadingCtrl.stream;
  @override
  Stream<VoiceSearchResult?> get onSearchResult => _searchResultCtrl.stream;

  /// Errors no engine could recover from: the app must stop capturing.
  @override
  Stream<Object> get onEngineError => _errorCtrl.stream;
  @override
  VoiceSearchResult? get currentSearchResult => _active.currentSearchResult;

  @override
  Future<bool> isModelCached() => _active.isModelCached();

  @override
  Future<void> initialize({
    void Function(int done, int total)? onDownloadProgress,
  }) => _active.initialize(onDownloadProgress: onDownloadProgress);

  @override
  Future<({String decodedText, String diagnosisJson})?>
      runDebugSampleClipAndDiagnose() =>
          _active.runDebugSampleClipAndDiagnose();

  @override
  Future<void> prepareTracker({
    int? surah,
    int? ayah,
    required TrackerConfig config,
    required bool isTajweed,
  }) async {
    if (_disposed) return;
    _config = config;
    _isTajweed = isTajweed;
    if (surah != null && surah > 0) {
      _position = (
        surah: surah,
        ayah: ayah != null && ayah > 0 ? ayah : 1,
        word: 0,
      );
    }
    final active = _active;
    try {
      await active.prepareTracker(
        surah: surah,
        ayah: ayah,
        config: config,
        isTajweed: isTajweed,
      );
    } catch (e) {
      if (_disposed ||
          e is QuranDataException ||
          !identical(active, _primary)) {
        rethrow;
      }
      _onPrimaryFailed(e, closeClient: true);
      if (!await _isFallbackOnDevice()) rethrow;
      await _activateFallback(reason: e);
    }
  }

  @override
  void transcribe(Int16List audioChunk) {
    if (_disposed) return;
    _replay.add(audioChunk);
    _replaySamples += audioChunk.length;
    _trimReplay(_maxReplaySamples);
    if (_handingOver) return;
    if (!_active.isInitialized) {
      unawaited(_rescueTake(StateError('No recitation engine is ready.')));
      return;
    }
    final unanswered = _unansweredSamples;
    if (unanswered != null) {
      _unansweredSamples = unanswered + audioChunk.length;
      if (_unansweredSamples! > _maxUnansweredSamples) {
        _leavePrimary(TimeoutException('Primary stays silent after a restart.'));
        return;
      }
    }
    if (isUsingFallback &&
        _primaryReady &&
        !_takeHasWords &&
        !_inVoiceSearch &&
        _preparing == null) {
      unawaited(_upgradeTake());
      return;
    }
    _active.transcribe(audioChunk);
  }

  void _trimReplay(int maxSamples) {
    while (_replay.isNotEmpty &&
        _replaySamples - _replay.first.length >= maxSamples) {
      _replaySamples -= _replay.removeFirst().length;
    }
  }

  void _clearReplay() {
    _replay.clear();
    _replaySamples = 0;
    _unansweredSamples = null;
  }

  @override
  void resetBuffer() {
    if (_disposed) return;
    _clearReplay();
    _active.resetBuffer();
  }

  @override
  Future<void> finishTake() {
    if (_disposed) return Future<void>.value();
    _anchorScope = null;
    _takeHasWords = false;
    _clearReplay();
    return _finishing = _active.finishTake().catchError((Object _) {});
  }

  @override
  bool get isPageAnchorArmed => _anchorScope != null;

  @override
  void armPageAnchor(PageAnchorScope scope) {
    if (_disposed) return;
    _anchorScope = scope;
    _takeHasWords = false;
    _active.armPageAnchor(scope);
    // What was said before belongs to another place.
    resetBuffer();
  }

  @override
  void cancelPageAnchor() {
    if (_disposed) return;
    _anchorScope = null;
    _active.cancelPageAnchor();
  }

  @override
  void setTarget({required int surah, int? ayah, int wordInAyah = 0}) {
    if (_disposed || surah < 1 || surah > 114) return;
    _anchorScope = null;
    _position = (
      surah: surah,
      ayah: ayah != null && ayah > 0 ? ayah : 1,
      word: wordInAyah,
    );
    _takeHasWords = false;
    _clearReplay();
    _active.setTarget(surah: surah, ayah: ayah, wordInAyah: wordInAyah);
  }

  @override
  void finalize() {
    if (_disposed) return;
    _anchorScope = null;
    _takeHasWords = false;
    _clearReplay();
    _active.finalize();
  }

  @override
  void updateConfig(TrackerConfig config) {
    if (_disposed) return;
    _config = config;
    _active.updateConfig(config);
  }

  @override
  void updateTajweedConfig(TajweedConfig config) {
    if (_disposed) return;
    _config = _config.copyWith(tajweed: config);
    _active.updateTajweedConfig(config);
  }

  @override
  void setTajweedMode(bool active) {
    if (_disposed) return;
    _isTajweed = active;
    _active.setTajweedMode(active);
  }

  @override
  Future<void> startSearch() async {
    if (_disposed) return;
    _inVoiceSearch = true;
    final active = _active;
    try {
      await active.startSearch();
    } catch (e) {
      try {
        if (_disposed || !identical(active, _primary)) rethrow;
        _onPrimaryFailed(e, closeClient: true);
        if (!await _isFallbackOnDevice()) rethrow;
        await _activateFallback(reason: e);
        await _active.startSearch();
      } catch (_) {
        _inVoiceSearch = false;
        rethrow;
      }
    }
  }

  @override
  Future<({int surah, int ayah})?> processRealtimeSearch(String text) async =>
      _disposed ? null : _active.processRealtimeSearch(text);

  @override
  Future<({int surah, int ayah})?> stopSearch(String finalText) async {
    _inVoiceSearch = false;
    return _disposed ? null : _active.stopSearch(finalText);
  }

  @override
  void clearSearch() {
    _inVoiceSearch = false;
    if (!_disposed) _active.clearSearch();
  }

  @override
  Future<void> destroyAsync({bool closeClient = true}) async {
    if (_disposed) return;
    _disposed = true;
    for (final s in _subs) {
      unawaited(s.cancel());
    }
    _subs.clear();
    final primary = _primary;
    final fallback = _fallback;
    unawaited(_transcriptCtrl.close());
    unawaited(_eventCtrl.close());
    unawaited(_pageAnchorCtrl.close());
    unawaited(_searchLoadingCtrl.close());
    unawaited(_searchResultCtrl.close());
    unawaited(_errorCtrl.close());
    await Future.wait([
      _primaryTeardown,
      if (primary != null) _destroy(primary, closeClient: closeClient),
      if (fallback != null) _destroy(fallback),
    ]);
  }

  @override
  void destroy() => unawaited(destroyAsync());
}

/// What a Primary SDK error means for the engine switch.
///
/// There is deliberately no cooldown attached to any kind: a failure only
/// decides what must happen before Primary is tried again, never for how long
/// it is avoided.
enum PrimaryFailure {
  /// The end of a take or download the app itself stopped. Not a failure.
  lifecycle,

  /// Microphone or audio-session trouble: the offline engine would fail too.
  microphone,

  /// Quran Lab refused the key, the app, the device or this SDK version.
  /// Downloading the model again cannot help until that answer changes.
  refused,

  /// The model files on the device are damaged and must be removed first.
  damagedModel,

  /// The engine tripped over something and is not known to be broken: starting
  /// it again usually cures that, so Fallback is not needed yet.
  glitch,

  /// Anything else: offline lease, server trouble, an engine that is stuck,
  /// storage, API misuse and codes added by later SDKs.
  unavailable;

  static PrimaryFailure of(Object error) {
    if (error is QuranTarteelException) {
      return error.code == QuranTarteelErrorCode.disposed
          ? lifecycle
          : unavailable;
    }
    if (error is TimeoutException) return unavailable;
    if (error is QuranDataException) return unavailable;
    if (error is! TajweedError) return glitch;
    return switch (error.code) {
      TajweedErrorCode.cancelled ||
      TajweedErrorCode.sessionOpen ||
      TajweedErrorCode.sessionClosed => lifecycle,
      TajweedErrorCode.microphoneDenied ||
      TajweedErrorCode.microphoneUnavailable ||
      TajweedErrorCode.interrupted => microphone,
      TajweedErrorCode.invalidKey ||
      TajweedErrorCode.serverRejected ||
      TajweedErrorCode.sdkTooOld ||
      TajweedErrorCode.runtimeUnsupported ||
      TajweedErrorCode.modelIncompatible ||
      TajweedErrorCode.modelUnavailable => refused,
      TajweedErrorCode.checksumMismatch ||
      TajweedErrorCode.modelInvalid ||
      TajweedErrorCode.signatureInvalid ||
      TajweedErrorCode.modelMissing => damagedModel,
      TajweedErrorCode.engineFailed => glitch,
      _ => unavailable,
    };
  }
}
