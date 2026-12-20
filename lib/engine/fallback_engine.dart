import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:quran_tarteel/quran_tarteel.dart';

import 'recitation_engine.dart';

/// Coordinates [TarteelRecitationEngine] (primary) and [LegacyRecitationEngine]
/// (offline fallback) with:
/// - Persisted failure classification & exponential backoff ([EngineHealthStore])
/// - Pre-download eligibility gating (never prompts model download when offline
///   or when SDK/device is known rejected)
/// - Live runtime/session error interception & immediate fallback without
///   blocking on slow/hung native teardown
/// - Non-blocking background recovery back to Primary when conditions recover
class FallbackRecitationEngine extends RecitationEngine {
  final QuranRepository repository;
  final String apiKey;
  final TajweedClientOptions? clientOptions;
  final List<String> ignoreSearchPrefixes;
  final EngineHealthStore healthStore;
  final Future<bool> Function() isOnlineCheck;

  /// Whether the fallback engine ships with an offline bundled model that does
  /// not require a network download (`true` on mobile/desktop, `false` on Web).
  final bool hasBundledFallback;

  final RecitationEngine Function(
    TrackerConfig config,
    bool isTajweed,
  ) _primaryFactory;
  final RecitationEngine Function(
    TrackerConfig config,
    bool isTajweed,
  ) _fallbackFactory;

  final void Function(bool usingFallback, Object? reason)? onEngineModeChanged;
  final void Function(Object reason)? onCaptureStoppedForFallback;
  final bool Function()? isCaptureActive;
  final bool Function()? isMicStreaming;
  final ({int surah, int ayah}) Function()? currentCoordinate;

  late TrackerConfig _lastConfig;
  late bool _lastTajweed;
  int _lastSurah = 1;
  int _lastAyah = 1;
  bool _disposed = false;

  RecitationEngine? _active;
  RecitationEngine? _downloadingPrimary;
  RecitationEngine? _demotingSource;
  final Set<RecitationEngine> _transientEngines = <RecitationEngine>{};
  bool _usingFallback = false;
  bool _inVoiceSearch = false;
  bool _userDeferredDownloadThisSession = false;
  bool _offeredUncachedUpgradeThisSession = false;
  bool _downloadCancelRequested = false;
  bool _sessionPrimaryUnusable = false;
  bool? _knownPrimaryCached;

  Future<void>? _initFuture;
  Future<void> _switchOp = Future<void>.value();
  Future<bool>? _probeFuture;
  Future<bool>? _activePrepareFuture;
  Future<void>? _tempToggleFuture;
  int _prepareDepth = 0;
  int _foregroundUpgradeDepth = 0;

  final _transcriptCtrl =
      StreamController<({String text, bool isFinal})>.broadcast();
  final _wordCtrl = StreamController<WordMatchedEvent>.broadcast();
  final _reanchorCtrl = StreamController<AutoReanchorEvent>.broadcast();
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
    EngineHealthStore? healthStore,
    Future<bool> Function()? isOnlineCheck,
    bool? hasBundledFallback,
    RecitationEngine Function(TrackerConfig config, bool isTajweed)?
        primaryFactory,
    RecitationEngine Function(TrackerConfig config, bool isTajweed)?
        fallbackFactory,
    this.onEngineModeChanged,
    this.onCaptureStoppedForFallback,
    this.isCaptureActive,
    this.isMicStreaming,
    this.currentCoordinate,
  })  : _lastConfig = initialConfig,
        _lastTajweed = initialTajweed,
        healthStore = healthStore ?? EngineHealthStore(),
        isOnlineCheck = isOnlineCheck ?? (() async => true),
        hasBundledFallback = hasBundledFallback ?? !kIsWeb,
        _primaryFactory = primaryFactory ??
            ((cfg, tajweed) => TarteelRecitationEngine(
                  repository: repository,
                  apiKey: apiKey,
                  clientOptions: clientOptions,
                  initialConfig: cfg,
                  initialTajweed: tajweed,
                  ignoreSearchPrefixes: ignoreSearchPrefixes,
                )),
        _fallbackFactory = fallbackFactory ??
            ((cfg, tajweed) => LegacyRecitationEngine(
                  uiRepository: repository,
                  initialTajweedConfig: cfg.tajweed,
                  initialTajweed: tajweed,
                )) {
    if (isPrimaryConfigured) {
      _attach(_primaryFactory(_lastConfig, _lastTajweed), isFallback: false);
    } else {
      _attach(_fallbackFactory(_lastConfig, _lastTajweed), isFallback: true);
    }
  }

  bool get isPrimaryConfigured => apiKey.trim().isNotEmpty;
  bool get isUsingFallback => _usingFallback;
  bool get _isCaptureCurrentlyActive =>
      _inVoiceSearch || (isCaptureActive?.call() ?? false);
  bool get _isAudioCaptureActive =>
      _inVoiceSearch || (isMicStreaming?.call() ?? _isCaptureCurrentlyActive);
  bool get shouldCheckPrimaryInForeground =>
      _usingFallback &&
      isPrimaryConfigured &&
      !_sessionPrimaryUnusable &&
      !_isCaptureCurrentlyActive &&
      !_userDeferredDownloadThisSession &&
      !healthStore.isDownloadDeferred &&
      !healthStore.needsModelPurge &&
      _knownPrimaryCached != false &&
      healthStore.canAttemptPrimary;

  bool get _canAttemptForegroundPrimaryUpgrade =>
      _usingFallback &&
      isPrimaryConfigured &&
      !_sessionPrimaryUnusable &&
      !_isAudioCaptureActive &&
      !_userDeferredDownloadThisSession &&
      !healthStore.isDownloadDeferred &&
      !healthStore.needsModelPurge &&
      healthStore.canAttemptPrimary;

  static bool _isSetupFallbackError(Object error) {
    if (error is QuranTarteelException &&
        error.code == QuranTarteelErrorCode.disposed) {
      return false;
    }
    return EngineHealthStore.classify(error) !=
        SdkFailureCategory.nonSdkHardwareOrPermission;
  }

  Future<void> _recordSetupFailure(Object error) async {
    if (error is TajweedError &&
        (error.code == TajweedErrorCode.invalidArgument ||
            error.code == TajweedErrorCode.clientExists)) {
      _sessionPrimaryUnusable = true;
      return;
    }
    final category = EngineHealthStore.classify(error);
    if (category == SdkFailureCategory.corruptLocalModel) {
      _knownPrimaryCached = false;
    } else if (error is TajweedError &&
        (error.code == TajweedErrorCode.invalidKey ||
            error.code == TajweedErrorCode.serverRejected)) {
      _knownPrimaryCached = null;
    }
    await healthStore.recordFailure(error);
  }

  Future<bool> _refreshNetworkCooldownIfOnline({bool? knownOnline}) async {
    if (healthStore.lastFailureCategory !=
            SdkFailureCategory.needsConnectivity ||
        !healthStore.isInCooldown ||
        !healthStore.canProbeOnConnectivityRestored) {
      return false;
    }
    if (!(knownOnline ?? await isOnlineCheck()) || _disposed) return false;
    await healthStore.clearCooldownForProbe();
    return true;
  }

  bool get _isPreparingOrCapturing =>
      _prepareDepth > 0 ||
      _foregroundUpgradeDepth > 0 ||
      _isCaptureCurrentlyActive;

  void _syncLastCoordinate() {
    final coord = currentCoordinate?.call();
    if (coord == null) return;
    if (coord.surah > 0) _lastSurah = coord.surah;
    if (coord.ayah > 0) _lastAyah = coord.ayah;
  }

  void _attach(RecitationEngine engine, {required bool isFallback}) {
    for (final s in _subs) {
      unawaited(s.cancel());
    }
    _subs.clear();
    _active = engine;
    _usingFallback = isFallback;
    _subs.addAll([
      engine.onTranscript.listen((e) {
        if (!_transcriptCtrl.isClosed) _transcriptCtrl.add(e);
      }),
      engine.onWordEvaluated.listen((e) {
        if (!_wordCtrl.isClosed) _wordCtrl.add(e);
      }),
      engine.onAutoReanchored.listen((e) {
        if (!_reanchorCtrl.isClosed) _reanchorCtrl.add(e);
      }),
      engine.onPageAnchored.listen((e) {
        if (!_pageAnchorCtrl.isClosed) _pageAnchorCtrl.add(e);
      }),
      engine.onSearchLoadingChanged.listen((e) {
        if (!_searchLoadingCtrl.isClosed) _searchLoadingCtrl.add(e);
      }),
      engine.onSearchResult.listen((e) {
        if (!_searchResultCtrl.isClosed) _searchResultCtrl.add(e);
      }),
      engine.onEngineError.listen((err) {
        unawaited(_handleActiveEngineError(engine, err));
      }),
    ]);
  }

  RecitationEngine get _engine => _active!;

  @override
  bool get isInitialized => _active?.isInitialized ?? false;
  @override
  TajweedSharing? get sharing => _active?.sharing;
  @override
  int? get modelChunkMs => _active?.modelChunkMs;

  @override
  Stream<({String text, bool isFinal})> get onTranscript =>
      _transcriptCtrl.stream;
  @override
  Stream<WordMatchedEvent> get onWordEvaluated => _wordCtrl.stream;
  @override
  Stream<AutoReanchorEvent> get onAutoReanchored => _reanchorCtrl.stream;
  @override
  Stream<PageAnchorEvent> get onPageAnchored => _pageAnchorCtrl.stream;
  @override
  Stream<bool> get onSearchLoadingChanged => _searchLoadingCtrl.stream;
  @override
  Stream<VoiceSearchResult?> get onSearchResult => _searchResultCtrl.stream;
  @override
  Stream<Object> get onEngineError => _errorCtrl.stream;
  @override
  VoiceSearchResult? get currentSearchResult => _active?.currentSearchResult;

  @override
  bool get isPageAnchorArmed => _active?.isPageAnchorArmed ?? false;
  @override
  void armPageAnchor(PageAnchorScope scope) => _active?.armPageAnchor(scope);
  @override
  void cancelPageAnchor() => _active?.cancelPageAnchor();
  @override
  Future<({String decodedText, String diagnosisJson})?>
      runDebugSampleClipAndDiagnose() =>
          _active?.runDebugSampleClipAndDiagnose() ?? Future.value(null);

  Future<T> _enqueueSwitch<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _switchOp = _switchOp.then((_) async {
      try {
        completer.complete(await action());
      } catch (e, st) {
        if (!completer.isCompleted) {
          completer.completeError(e, st);
        }
      }
    });
    return completer.future;
  }

  Future<void> _destroyEngineCleanly(
    RecitationEngine? engine, {
    bool closeClient = false,
  }) async {
    if (engine == null) return;
    _transientEngines.remove(engine);
    try {
      await engine.destroyAsync(closeClient: closeClient);
    } catch (_) {}
  }

  T _trackTransient<T extends RecitationEngine>(T engine) {
    _transientEngines.add(engine);
    return engine;
  }

  Future<void> _purgeModelsIfNeeded(RecitationEngine primary) async {
    if (!healthStore.needsModelPurge) return;
    await primary.removeCachedModels();
    _knownPrimaryCached = false;
    await healthStore.markModelPurged();
  }

  /// Switches immediately to [LegacyRecitationEngine] without blocking on
  /// slow/hung native Primary teardown (`AppSdkRunner._nativeLifecycleLock`
  /// still serializes any future Primary creation safely in the background).
  RecitationEngine _switchToFallbackLocked(Object? reason) {
    if (_disposed) {
      throw const QuranTarteelException(QuranTarteelErrorCode.disposed);
    }
    if (_usingFallback && _active != null) {
      return _active!;
    }

    final previous = _active;
    final legacy = _fallbackFactory(_lastConfig, _lastTajweed);
    _attach(legacy, isFallback: true);
    unawaited(_destroyEngineCleanly(previous));
    onEngineModeChanged?.call(true, reason);
    return legacy;
  }

  Future<void> _handleActiveEngineError(
    RecitationEngine sourceEngine,
    Object error,
  ) async {
    if (_disposed || !identical(_active, sourceEngine)) return;

    // Benign session stop/cancellation races must never fall back or flash UI errors.
    if (EngineHealthStore.isBenignLifecycle(error)) return;

    if (!EngineHealthStore.shouldTriggerFallback(error)) {
      if (!_errorCtrl.isClosed) _errorCtrl.add(error);
      return;
    }

    if (_usingFallback) {
      if (!_errorCtrl.isClosed) _errorCtrl.add(error);
      return;
    }
    if (identical(_demotingSource, sourceEngine)) return;
    _demotingSource = sourceEngine;

    if (kDebugMode) {
      debugPrint(
        '[RecitationEngine] Runtime error from Primary ($error), stopping capture and demoting to fallback.',
      );
    }
    _inVoiceSearch = false;
    try {
      final category = EngineHealthStore.classify(error);
      if (category == SdkFailureCategory.corruptLocalModel) {
        _knownPrimaryCached = false;
      } else if (error is TajweedError &&
          (error.code == TajweedErrorCode.invalidKey ||
              error.code == TajweedErrorCode.serverRejected)) {
        _knownPrimaryCached = null;
      }
      await healthStore.recordFailure(error);

      await _enqueueSwitch(() async {
        if (_disposed || _usingFallback || !identical(_active, sourceEngine)) {
          return;
        }
        _syncLastCoordinate();
        final legacy = _switchToFallbackLocked(error);
        if (hasBundledFallback || await _isFallbackModelCached()) {
          await legacy.initialize();
          await legacy.prepareTracker(
            surah: _lastSurah,
            ayah: _lastAyah,
            config: _lastConfig,
            isTajweed: _lastTajweed,
          );
        }
      });
      if (_disposed) return;
      if (onCaptureStoppedForFallback != null) {
        onCaptureStoppedForFallback!(error);
      } else if (!_errorCtrl.isClosed) {
        _errorCtrl.add(error);
      }
    } catch (e) {
      // Dual failure (Primary errored at runtime and Fallback failed to start):
      // notify UI so capture stops cleanly and shows the setup/SDK error banner.
      _inVoiceSearch = false;
      if (!_disposed && !_errorCtrl.isClosed) {
        _errorCtrl.add(e);
      }
    } finally {
      if (identical(_demotingSource, sourceEngine)) {
        _demotingSource = null;
      }
    }
  }

  /// Purges corrupt local SDK files if flagged, verifies whether [primary] can
  /// open immediately or download with user consent, and initializes + prepares it.
  ///
  /// Returns `false` cleanly (without penalizing [healthStore]) when uncached &
  /// offline or user-deferred; background probes pass `confirmModelDownload: null`
  /// so uncached models never prompt or download.
  Future<bool> _preparePrimaryCandidate(
    RecitationEngine primary, {
    required Future<bool> Function()? confirmModelDownload,
    void Function(int done, int total)? onDownloadProgress,
  }) async {
    if (_disposed || _downloadCancelRequested) return false;
    bool? online;
    Future<bool> checkOnline() async => online ??= await isOnlineCheck();

    await _purgeModelsIfNeeded(primary);

    // Offline users who already have Primary uncached skip TajweedClient.create
    // and client.storage() completely so fallback starts immediately.
    if (confirmModelDownload != null &&
        healthStore.primaryCachedHint == false &&
        !await checkOnline()) {
      _knownPrimaryCached = false;
      return false;
    }

    final cached = await primary.isModelCached();
    _knownPrimaryCached = cached;
    await healthStore.setPrimaryCachedHint(cached);
    if (_disposed || _downloadCancelRequested) return false;

    if (!cached) {
      if (confirmModelDownload == null ||
          (hasBundledFallback && healthStore.isDownloadDeferred)) {
        return false;
      }
      if (!await checkOnline()) return false;
      if (_disposed || _downloadCancelRequested) return false;

      final accepted = await confirmModelDownload();
      if (_disposed || _downloadCancelRequested) return false;
      if (!accepted) {
        if (hasBundledFallback) {
          _userDeferredDownloadThisSession = true;
          await healthStore.recordUserDeferredDownload();
        }
        return false;
      }
    }

    _downloadingPrimary = primary;
    try {
      await primary.initialize(onDownloadProgress: onDownloadProgress);
    } finally {
      if (identical(_downloadingPrimary, primary)) {
        _downloadingPrimary = null;
      }
    }
    if (_disposed || _downloadCancelRequested) return false;
    _syncLastCoordinate();
    await primary.prepareTracker(
      surah: _lastSurah,
      ayah: _lastAyah,
      config: _lastConfig,
      isTajweed: _lastTajweed,
    );
    _knownPrimaryCached = true;
    await healthStore.setPrimaryCachedHint(true);
    await healthStore.markPrimaryHealthy();
    return true;
  }

  /// Cancels any in-flight Primary model download and switches immediately to
  /// Fallback for this session when bundled or already cached.
  Future<void> cancelDownloadAndUseFallback() async {
    if (_disposed) return;
    _downloadCancelRequested = true;
    if (hasBundledFallback) {
      _userDeferredDownloadThisSession = true;
    }
    final downloading = _downloadingPrimary;
    if (downloading != null) {
      unawaited(downloading.cancelPendingDownload().catchError((_) {}));
    }
    final current = _active;
    if (!_usingFallback && current != null && !identical(current, downloading)) {
      unawaited(current.cancelPendingDownload().catchError((_) {}));
    }
    if (!hasBundledFallback && !await _isFallbackModelCached()) {
      return;
    }
    try {
      await _activateFallbackAndInit(reason: null);
    } catch (e) {
      _inVoiceSearch = false;
      if (!_disposed && !_errorCtrl.isClosed) {
        _errorCtrl.add(e);
      }
    }
  }

  /// Checks whether the Primary SDK model already exists cleanly on local disk.
  /// Returns `false` if [healthStore.needsModelPurge] is set so corrupt files
  /// awaiting purge are treated as absent and trigger a clean redownload.
  Future<bool> isPrimaryModelCached() async {
    if (_disposed || !isPrimaryConfigured || _sessionPrimaryUnusable) {
      return false;
    }
    if (healthStore.needsModelPurge) {
      _knownPrimaryCached = false;
      return false;
    }
    if (!_usingFallback) {
      return isModelCached();
    }
    if (_knownPrimaryCached != null) {
      return _knownPrimaryCached!;
    }
    final probe = _trackTransient(_primaryFactory(_lastConfig, _lastTajweed));
    try {
      final cached = await probe.isModelCached();
      _knownPrimaryCached = cached;
      return cached;
    } catch (e) {
      if (_isSetupFallbackError(e)) {
        await _recordSetupFailure(e);
      }
      return false;
    } finally {
      unawaited(_destroyEngineCleanly(probe));
    }
  }

  /// Offers the Primary model download once per session before capture when
  /// Fallback is currently warm only because initial launch happened offline
  /// without a cached model, and the device is now online and healthy.
  Future<bool> offerUncachedPrimaryUpgradeIfEligible({
    required Future<bool> Function() confirmModelDownload,
    void Function(int done, int total)? onDownloadProgress,
    String? currentAppVersion,
  }) async {
    if (_disposed ||
        !isPrimaryConfigured ||
        _sessionPrimaryUnusable ||
        !_usingFallback ||
        _isAudioCaptureActive ||
        _prepareDepth > 0 ||
        _foregroundUpgradeDepth > 0 ||
        _probeFuture != null ||
        _knownPrimaryCached == true ||
        _offeredUncachedUpgradeThisSession ||
        _userDeferredDownloadThisSession) {
      return false;
    }
    await healthStore.load(currentAppVersion: currentAppVersion);
    if (_disposed || !_usingFallback || healthStore.isDownloadDeferred) {
      return false;
    }
    final online = await isOnlineCheck();
    if (!online || _disposed || !_usingFallback) {
      return false;
    }
    await _refreshNetworkCooldownIfOnline(knownOnline: true);
    if (_disposed || !_usingFallback || !healthStore.canAttemptPrimary) {
      return false;
    }
    // Only prompt synchronously when Primary model is absent on disk; cached
    // models recover in background without delaying Mic start.
    final cached = await isPrimaryModelCached();
    if (_disposed ||
        _tempManualFallback ||
        !_usingFallback ||
        cached ||
        _sessionPrimaryUnusable ||
        !healthStore.canAttemptPrimary) {
      return false;
    }

    _offeredUncachedUpgradeThisSession = true;
    return _tryUpgradeFallbackToPrimaryInForeground(
      confirmModelDownload: confirmModelDownload,
      onDownloadProgress: onDownloadProgress,
    );
  }

  Future<bool> _isFallbackModelCached() async {
    if (hasBundledFallback) return true;
    final active = _active;
    if (_usingFallback && active != null) {
      try {
        return await active.isModelCached();
      } catch (_) {
        return false;
      }
    }
    final probe = _trackTransient(_fallbackFactory(_lastConfig, _lastTajweed));
    try {
      return await probe.isModelCached();
    } catch (_) {
      return false;
    } finally {
      unawaited(_destroyEngineCleanly(probe));
    }
  }

  Future<bool> _ensureFallbackDownloadConsent({
    required Future<bool> Function() confirmModelDownload,
    required bool alreadyConfirmed,
    required bool alreadyDeclined,
  }) async {
    if (hasBundledFallback || alreadyConfirmed) return true;
    if (await _isFallbackModelCached()) return true;
    if (alreadyDeclined ||
        _disposed ||
        _downloadCancelRequested ||
        !await isOnlineCheck()) {
      return false;
    }
    return confirmModelDownload();
  }

  /// Ensures the active engine is initialized and ready for capture, gating
  /// any model-download prompt so it NEVER appears when Primary is in cooldown,
  /// offline, or known rejected. Returns `true` when an engine is ready.
  Future<bool> prepareForCapture({
    required Future<bool> Function() confirmModelDownload,
    void Function(int done, int total)? onDownloadProgress,
    String? currentAppVersion,
  }) {
    if (_disposed) return Future<bool>.value(false);
    final inFlight = _activePrepareFuture;
    if (inFlight != null) {
      return inFlight;
    }
    _prepareDepth++;
    late final Future<bool> tracked;
    tracked = _doPrepareForCapture(
      confirmModelDownload: confirmModelDownload,
      onDownloadProgress: onDownloadProgress,
      currentAppVersion: currentAppVersion,
    ).whenComplete(() {
      _prepareDepth--;
      if (identical(_activePrepareFuture, tracked)) {
        _activePrepareFuture = null;
      }
    });
    _activePrepareFuture = tracked;
    return tracked;
  }

  Future<bool> _doPrepareForCapture({
    required Future<bool> Function() confirmModelDownload,
    void Function(int done, int total)? onDownloadProgress,
    String? currentAppVersion,
  }) async {
    if (_disposed) return false;
    await healthStore.load(currentAppVersion: currentAppVersion);
    if (_disposed) return false;

    _syncLastCoordinate();

    var downloadConfirmed = false;
    var downloadDeclined = false;
    Future<bool> trackedConfirm() async {
      final accepted = await confirmModelDownload();
      if (accepted) {
        downloadConfirmed = true;
      } else {
        downloadDeclined = true;
      }
      return accepted;
    }

    final current = _active;
    if (!_usingFallback && current != null && current.isInitialized) {
      await prepareTracker(
        surah: _lastSurah,
        ayah: _lastAyah,
        config: _lastConfig,
        isTajweed: _lastTajweed,
      );
      return true;
    }

    if (_usingFallback) {
      if (current != null && current.isInitialized) {
        await prepareTracker(
          surah: _lastSurah,
          ayah: _lastAyah,
          config: _lastConfig,
          isTajweed: _lastTajweed,
        );
        return true;
      }

      await _refreshNetworkCooldownIfOnline();
      if (_disposed) return false;

      if (_canAttemptForegroundPrimaryUpgrade && await isOnlineCheck()) {
        if (_disposed) return false;
        final promoted = await _tryUpgradeFallbackToPrimaryInForeground(
          confirmModelDownload: trackedConfirm,
          onDownloadProgress: onDownloadProgress,
        );
        if (promoted) return true;
        if (_disposed) return false;
      }

      if (!await _ensureFallbackDownloadConsent(
        confirmModelDownload: trackedConfirm,
        alreadyConfirmed: downloadConfirmed,
        alreadyDeclined: downloadDeclined,
      )) {
        return false;
      }
      await initialize(onDownloadProgress: onDownloadProgress);
      if (isInitialized) {
        _syncLastCoordinate();
        await prepareTracker(
          surah: _lastSurah,
          ayah: _lastAyah,
          config: _lastConfig,
          isTajweed: _lastTajweed,
        );
      }
      return isInitialized;
    }

    await _refreshNetworkCooldownIfOnline();
    if (_disposed) return false;

    if (!isPrimaryConfigured ||
        _sessionPrimaryUnusable ||
        healthStore.isInCooldown ||
        (hasBundledFallback &&
            (_userDeferredDownloadThisSession ||
                healthStore.isDownloadDeferred))) {
      if (!await _ensureFallbackDownloadConsent(
        confirmModelDownload: trackedConfirm,
        alreadyConfirmed: downloadConfirmed,
        alreadyDeclined: downloadDeclined,
      )) {
        return false;
      }
      await _activateFallbackAndInit(
        reason: null,
        onDownloadProgress: onDownloadProgress,
      );
      return isInitialized;
    }

    if (healthStore.lastFailureCategory ==
            SdkFailureCategory.needsConnectivity &&
        !await isOnlineCheck()) {
      if (!hasBundledFallback && !await _isFallbackModelCached()) {
        return false;
      }
      await _activateFallbackAndInit(
        reason: null,
        onDownloadProgress: onDownloadProgress,
      );
      return isInitialized;
    }

    _downloadCancelRequested = false;
    try {
      final ready = await _preparePrimaryCandidate(
        _engine,
        confirmModelDownload: trackedConfirm,
        onDownloadProgress: onDownloadProgress,
      );
      if (_disposed) return false;
      if (!ready) {
        if (!hasBundledFallback && !await _isFallbackModelCached()) {
          // On Web, if user dismissed the dialog or is offline without any
          // cached model, abort cleanly rather than triggering a 72 MB
          // fallback download unprompted.
          return false;
        }
        if (!_usingFallback || !_engine.isInitialized) {
          await _activateFallbackAndInit(
            reason: _downloadCancelRequested ? null : healthStore.lastErrorCode,
            onDownloadProgress: onDownloadProgress,
          );
        }
      }
      return isInitialized;
    } catch (e) {
      if (_disposed) rethrow;
      if (_downloadCancelRequested) {
        if (!hasBundledFallback && !await _isFallbackModelCached()) {
          return false;
        }
        if (!_usingFallback || !_engine.isInitialized) {
          await _activateFallbackAndInit(
            reason: null,
            onDownloadProgress: onDownloadProgress,
          );
        }
        return isInitialized;
      }
      if (!_isSetupFallbackError(e)) {
        rethrow;
      }
      await _recordSetupFailure(e);
      if (!await _ensureFallbackDownloadConsent(
        confirmModelDownload: trackedConfirm,
        alreadyConfirmed: downloadConfirmed,
        alreadyDeclined: downloadDeclined,
      )) {
        return false;
      }
      await _activateFallbackAndInit(
        reason: e,
        onDownloadProgress: onDownloadProgress,
      );
      return isInitialized;
    }
  }

  Future<bool> _tryUpgradeFallbackToPrimaryInForeground({
    required Future<bool> Function() confirmModelDownload,
    void Function(int done, int total)? onDownloadProgress,
  }) async {
    if (!isPrimaryConfigured || _sessionPrimaryUnusable) return false;
    final existingProbe = _probeFuture;
    if (existingProbe != null) {
      await existingProbe;
      if (_disposed || !_usingFallback) return !_disposed && !_usingFallback;
    }

    _downloadCancelRequested = false;
    _foregroundUpgradeDepth++;
    final completer = Completer<bool>();
    _probeFuture = completer.future;
    final candidate = _trackTransient(_primaryFactory(_lastConfig, _lastTajweed));
    try {
      final ready = await _preparePrimaryCandidate(
        candidate,
        confirmModelDownload: confirmModelDownload,
        onDownloadProgress: onDownloadProgress,
      );
      if (!ready || _downloadCancelRequested) {
        unawaited(_destroyEngineCleanly(candidate));
        if (!completer.isCompleted) completer.complete(false);
        return false;
      }
      await _promoteEngine(candidate, fromBackgroundProbe: false);
      final upgraded = !_disposed && !_usingFallback;
      if (!completer.isCompleted) completer.complete(upgraded);
      return upgraded;
    } catch (e) {
      if (!_disposed &&
          !_downloadCancelRequested &&
          _isSetupFallbackError(e)) {
        await _recordSetupFailure(e);
      }
      unawaited(_destroyEngineCleanly(candidate));
      if (!completer.isCompleted) completer.complete(false);
      return false;
    } finally {
      _foregroundUpgradeDepth--;
      _probeFuture = null;
    }
  }

  /// Background startup/resume pre-warm:
  /// - If Primary is healthy & cached, pre-warm Primary (or demote immediately
  ///   if lease expired offline / key refused).
  /// - If Primary is in cooldown (or offline without cached model), pre-warm
  ///   Legacy so the first Mic tap is instant.
  Future<void> warmUpInBackground({String? currentAppVersion}) async {
    if (_disposed || _isCaptureCurrentlyActive) return;
    await healthStore.load(currentAppVersion: currentAppVersion);
    if (_disposed || _isCaptureCurrentlyActive) return;

    await _refreshNetworkCooldownIfOnline();
    if (_disposed || _isCaptureCurrentlyActive) return;

    if (_usingFallback) {
      if (!_engine.isInitialized &&
          (hasBundledFallback || await _isFallbackModelCached())) {
        try {
          await initialize();
        } catch (_) {}
      }
      return;
    }

    if (!isPrimaryConfigured ||
        _sessionPrimaryUnusable ||
        healthStore.isInCooldown ||
        _userDeferredDownloadThisSession ||
        healthStore.isDownloadDeferred) {
      if (hasBundledFallback || await _isFallbackModelCached()) {
        await _activateFallbackAndInit(reason: null);
      }
      return;
    }

    if (healthStore.lastFailureCategory ==
            SdkFailureCategory.needsConnectivity &&
        !await isOnlineCheck()) {
      if (hasBundledFallback || await _isFallbackModelCached()) {
        await _activateFallbackAndInit(reason: null);
      }
      return;
    }
    if (_disposed || _isCaptureCurrentlyActive) return;

    final active = _active;
    if (active == null) return;
    bool cached = false;
    try {
      cached = await active.isModelCached();
      _knownPrimaryCached = cached;
      await healthStore.setPrimaryCachedHint(cached);
    } catch (e) {
      if (_isSetupFallbackError(e)) {
        await _recordSetupFailure(e);
        if (hasBundledFallback || await _isFallbackModelCached()) {
          await _activateFallbackAndInit(reason: e);
        }
      }
      return;
    }
    if (_disposed || _isCaptureCurrentlyActive) return;

    if (cached) {
      await initialize();
      return;
    }

    if (!await isOnlineCheck() &&
        (hasBundledFallback || await _isFallbackModelCached())) {
      await _activateFallbackAndInit(reason: null);
    }
  }

  /// Silently probes cached Primary recovery right after capture stops when
  /// the active engine is Fallback and recovery checks are eligible (online,
  /// not in critical/permanent cooldown, model not known uncached).
  Future<bool> tryRecoverPrimaryAfterCapture({String? currentAppVersion}) {
    if (_disposed ||
        _tempManualFallback ||
        !_usingFallback ||
        !isPrimaryConfigured ||
        _sessionPrimaryUnusable ||
        _isPreparingOrCapturing ||
        _userDeferredDownloadThisSession ||
        healthStore.isDownloadDeferred) {
      return Future<bool>.value(false);
    }
    final bool probeConnectivity =
        healthStore.lastFailureCategory ==
            SdkFailureCategory.needsConnectivity &&
        healthStore.isInCooldown &&
        healthStore.canProbeOnConnectivityRestored;
    if (!shouldCheckPrimaryInForeground && !probeConnectivity) {
      return Future<bool>.value(false);
    }
    return tryRecoverPrimaryInBackground(
      fromConnectivityRestored: probeConnectivity,
      currentAppVersion: currentAppVersion,
    );
  }

  bool _tempManualFallback = false;

  @visibleForTesting
  Future<void> tempToggleEngine() {
    if (_disposed) return Future<void>.value();
    final existing = _tempToggleFuture;
    if (existing != null) return existing;

    final future = _doTempToggleEngine().whenComplete(() {
      _tempToggleFuture = null;
    });
    _tempToggleFuture = future;
    return future;
  }

  Future<void> _doTempToggleEngine() async {
    if (_disposed) return;
    if (_usingFallback) {
      _tempManualFallback = false;
      _sessionPrimaryUnusable = false;
      _userDeferredDownloadThisSession = false;
      _downloadCancelRequested = false;
      final primary = _trackTransient(_primaryFactory(_lastConfig, _lastTajweed));
      try {
        await primary.initialize();
        if (_disposed) {
          await _destroyEngineCleanly(primary);
          return;
        }
        await _promoteEngine(primary, fromBackgroundProbe: false);
      } catch (_) {
        unawaited(_destroyEngineCleanly(primary));
        rethrow;
      }
    } else {
      _tempManualFallback = true;
      _userDeferredDownloadThisSession = true;
      await _activateFallbackAndInit(reason: 'manual_test_toggle');
    }
  }

  /// Probes whether Primary can be restored while currently on Fallback.
  /// Never blocks recording and never downloads 56 MB unprompted in background:
  /// - If the SDK model is cached on disk, opens it to verify/renew the lease.
  /// - If not cached, avoids clearing server/rejection cooldowns since no server
  ///   check runs in the background, and only clears `needs_connection` (model)
  ///   once online.
  Future<bool> tryRecoverPrimaryInBackground({
    bool fromConnectivityRestored = false,
    String? currentAppVersion,
  }) {
    if (_disposed ||
        _tempManualFallback ||
        !_usingFallback ||
        !isPrimaryConfigured ||
        _sessionPrimaryUnusable ||
        _isPreparingOrCapturing) {
      return Future<bool>.value(false);
    }
    final existing = _probeFuture;
    if (existing != null) return existing.then((_) => !_usingFallback);

    final completer = Completer<bool>();
    _probeFuture = completer.future;

    () async {
      try {
        await healthStore.load(currentAppVersion: currentAppVersion);
        if (_disposed || !_usingFallback || _isPreparingOrCapturing) {
          completer.complete(false);
          return;
        }

        final online = await isOnlineCheck();
        if (!online || _disposed || !_usingFallback || _isPreparingOrCapturing) {
          completer.complete(false);
          return;
        }

        if (fromConnectivityRestored) {
          if (!healthStore.canProbeOnConnectivityRestored) {
            completer.complete(false);
            return;
          }
        } else if (!healthStore.canAttemptPrimary) {
          completer.complete(false);
          return;
        }

        if (_knownPrimaryCached == false) {
          if (fromConnectivityRestored &&
              healthStore.isWaitingForModelDownload) {
            await healthStore.clearCooldownForProbe();
          }
          completer.complete(false);
          return;
        }

        final probe = _trackTransient(_primaryFactory(_lastConfig, _lastTajweed));
        try {
          await _purgeModelsIfNeeded(probe);
          final cached = await probe.isModelCached();
          _knownPrimaryCached = cached;
          await healthStore.setPrimaryCachedHint(cached);
          if (_disposed || _isPreparingOrCapturing) {
            unawaited(_destroyEngineCleanly(probe));
            completer.complete(false);
            return;
          }
          if (!cached) {
            if (fromConnectivityRestored &&
                healthStore.isWaitingForModelDownload) {
              await healthStore.clearCooldownForProbe();
            }
            unawaited(_destroyEngineCleanly(probe));
            completer.complete(false);
            return;
          }

          if (fromConnectivityRestored) {
            await healthStore.clearCooldownForProbe();
          }

          await probe.initialize();
          if (_disposed || _isPreparingOrCapturing) {
            unawaited(_destroyEngineCleanly(probe));
            completer.complete(false);
            return;
          }
          _syncLastCoordinate();
          await probe.prepareTracker(
            surah: _lastSurah,
            ayah: _lastAyah,
            config: _lastConfig,
            isTajweed: _lastTajweed,
          );
          _knownPrimaryCached = true;
          await healthStore.setPrimaryCachedHint(true);
          await healthStore.markPrimaryHealthy();

          if (_isPreparingOrCapturing) {
            unawaited(_destroyEngineCleanly(probe));
            completer.complete(false);
            return;
          }

          await _promoteEngine(probe, fromBackgroundProbe: true);
          completer.complete(!_usingFallback);
        } catch (e) {
          if (_isSetupFallbackError(e)) {
            await _recordSetupFailure(e);
          }
          unawaited(_destroyEngineCleanly(probe));
          completer.complete(false);
        }
      } catch (_) {
        completer.complete(false);
      } finally {
        _probeFuture = null;
      }
    }();

    return completer.future;
  }

  Future<void> _promoteEngine(
    RecitationEngine primary, {
    required bool fromBackgroundProbe,
  }) async {
    bool isBlocked() => fromBackgroundProbe
        ? _isPreparingOrCapturing
        : (_downloadCancelRequested || _isAudioCaptureActive);
    await _enqueueSwitch(() async {
      if (_disposed || isBlocked()) {
        unawaited(_destroyEngineCleanly(primary));
        return;
      }
      _syncLastCoordinate();
      // Prepare Primary BEFORE detaching the active Fallback engine so a failure
      // here keeps the warm Fallback intact and never throws half-switched.
      await primary.prepareTracker(
        surah: _lastSurah,
        ayah: _lastAyah,
        config: _lastConfig,
        isTajweed: _lastTajweed,
      );
      if (_disposed || isBlocked()) {
        unawaited(_destroyEngineCleanly(primary));
        return;
      }
      final prev = _active;
      _transientEngines.remove(primary);
      _attach(primary, isFallback: false);
      unawaited(_destroyEngineCleanly(prev));
      onEngineModeChanged?.call(false, null);
    });
  }

  Future<void> _activateFallbackAndInit({
    Object? reason,
    void Function(int done, int total)? onDownloadProgress,
  }) {
    return _enqueueSwitch(() async {
      _syncLastCoordinate();
      final legacy = _switchToFallbackLocked(reason);
      if (!legacy.isInitialized) {
        await legacy.initialize(onDownloadProgress: onDownloadProgress);
      }
      await legacy.prepareTracker(
        surah: _lastSurah,
        ayah: _lastAyah,
        config: _lastConfig,
        isTajweed: _lastTajweed,
      );
    });
  }

  @override
  Future<bool> isModelCached() async {
    if (_disposed) return false;
    await healthStore.load();
    if (!_usingFallback &&
        (!isPrimaryConfigured ||
            _sessionPrimaryUnusable ||
            healthStore.isInCooldown)) {
      await _enqueueSwitch(() async => _switchToFallbackLocked(null));
    }
    try {
      final cached = await _engine.isModelCached();
      if (!_usingFallback) {
        _knownPrimaryCached = cached;
      }
      return cached;
    } catch (e) {
      if (_disposed || _usingFallback) return true;
      if (!_isSetupFallbackError(e)) rethrow;
      await _recordSetupFailure(e);
      if (kDebugMode) {
        debugPrint(
          '[RecitationEngine] Primary cache check failed ($e), switching to recite_quran.',
        );
      }
      final legacy = await _enqueueSwitch(() async => _switchToFallbackLocked(e));
      return legacy.isModelCached();
    }
  }

  @override
  Future<void> initialize({
    void Function(int done, int total)? onDownloadProgress,
  }) {
    final active = _active;
    if (_disposed || active == null) return Future<void>.value();
    if (active.isInitialized) return Future<void>.value();
    return _initFuture ??= _doInitialize(onDownloadProgress).whenComplete(() {
      _initFuture = null;
    });
  }

  Future<void> _doInitialize(
    void Function(int done, int total)? onDownloadProgress,
  ) async {
    await healthStore.load();
    if (_disposed) return;

    if (!_usingFallback &&
        (!isPrimaryConfigured ||
            _sessionPrimaryUnusable ||
            healthStore.isInCooldown)) {
      await _activateFallbackAndInit(reason: null);
      return;
    }

    if (_usingFallback) {
      await _engine.initialize(onDownloadProgress: onDownloadProgress);
      await _engine.prepareTracker(
        surah: _lastSurah,
        ayah: _lastAyah,
        config: _lastConfig,
        isTajweed: _lastTajweed,
      );
      return;
    }

    try {
      await _purgeModelsIfNeeded(_engine);
      await _engine.initialize(onDownloadProgress: onDownloadProgress);
      _syncLastCoordinate();
      await _engine.prepareTracker(
        surah: _lastSurah,
        ayah: _lastAyah,
        config: _lastConfig,
        isTajweed: _lastTajweed,
      );
      _knownPrimaryCached = true;
      await healthStore.setPrimaryCachedHint(true);
      await healthStore.markPrimaryHealthy();
    } catch (e, stack) {
      if (_disposed) rethrow;
      if (_downloadCancelRequested) {
        await _activateFallbackAndInit(reason: null);
        return;
      }
      if (!_isSetupFallbackError(e)) {
        rethrow;
      }
      await _recordSetupFailure(e);
      if (kDebugMode) {
        debugPrint(
          '[RecitationEngine] Primary SDK failed ($e), falling back to bundled recite_quran.\n$stack',
        );
      }
      await _activateFallbackAndInit(reason: e);
    }
  }

  @override
  Future<void> prepareTracker({
    int? surah,
    int? ayah,
    required TrackerConfig config,
    required bool isTajweed,
  }) async {
    _lastConfig = config;
    _lastTajweed = isTajweed;
    if (surah != null && surah > 0) _lastSurah = surah;
    if (ayah != null && ayah > 0) _lastAyah = ayah;
    final active = _active;
    if (_disposed || active == null) return;
    try {
      await active.prepareTracker(
        surah: surah,
        ayah: ayah,
        config: config,
        isTajweed: isTajweed,
      );
    } catch (e) {
      if (_disposed || _usingFallback || !_isSetupFallbackError(e)) {
        rethrow;
      }
      await _recordSetupFailure(e);
      await _activateFallbackAndInit(reason: e);
    }
  }

  @override
  void transcribe(Int16List audioChunk, {bool isFinal = false}) {
    final active = _active;
    if (_disposed || active == null) return;
    if (isMicStreaming != null && !isMicStreaming!()) return;
    active.transcribe(audioChunk, isFinal: isFinal);
  }

  @override
  void resetBuffer() {
    final active = _active;
    if (_disposed || active == null) return;
    active.resetBuffer();
  }

  @override
  void flushThenReset() {
    final active = _active;
    if (_disposed || active == null) return;
    active.flushThenReset();
  }

  @override
  void setTarget({required int surah, int? ayah}) {
    if (surah < 1 || surah > 114) return;
    _lastSurah = surah;
    if (ayah != null && ayah > 0) _lastAyah = ayah;
    final active = _active;
    if (_disposed || active == null) return;
    active.setTarget(surah: surah, ayah: ayah);
  }

  @override
  Future<void> setTargetSurah(
    int surah, {
    bool preserveOtherSurahStates = false,
    bool clearTargetSurah = true,
  }) async {
    _lastSurah = surah;
    final active = _active;
    if (_disposed || active == null) return;
    try {
      await active.setTargetSurah(
        surah,
        preserveOtherSurahStates: preserveOtherSurahStates,
        clearTargetSurah: clearTargetSurah,
      );
    } catch (e) {
      if (_disposed || _usingFallback || !_isSetupFallbackError(e)) {
        rethrow;
      }
      await _recordSetupFailure(e);
      await _activateFallbackAndInit(reason: e);
    }
  }

  @override
  void setTargetAyah(int surah, int ayah) {
    _lastSurah = surah;
    _lastAyah = ayah;
    final active = _active;
    if (_disposed || active == null) return;
    active.setTargetAyah(surah, ayah);
  }

  @override
  void resumeTracking(int surah, int ayah) {
    _lastSurah = surah;
    _lastAyah = ayah;
    final active = _active;
    if (_disposed || active == null) return;
    active.resumeTracking(surah, ayah);
  }

  @override
  void finalize() {
    final active = _active;
    if (_disposed || active == null) return;
    active.finalize();
  }

  @override
  void updateConfig(TrackerConfig config) {
    _lastConfig = config;
    final active = _active;
    if (_disposed || active == null) return;
    active.updateConfig(config);
  }

  @override
  void updateTajweedConfig(TajweedConfig config) {
    _lastConfig = _lastConfig.copyWith(tajweed: config);
    final active = _active;
    if (_disposed || active == null) return;
    active.updateTajweedConfig(config);
  }

  @override
  void setTajweedMode(bool active) {
    _lastTajweed = active;
    final eng = _active;
    if (_disposed || eng == null) return;
    eng.setTajweedMode(active);
  }

  @override
  Future<void> startSearch() async {
    final active = _active;
    if (_disposed || active == null) return;
    _inVoiceSearch = true;
    try {
      await active.startSearch();
    } catch (e) {
      if (_disposed || _usingFallback || !_isSetupFallbackError(e)) {
        _inVoiceSearch = false;
        rethrow;
      }
      try {
        await _recordSetupFailure(e);
        await _activateFallbackAndInit(reason: e);
        final next = _active;
        if (_disposed || next == null) return;
        await next.startSearch();
      } catch (_) {
        _inVoiceSearch = false;
        rethrow;
      }
    }
  }

  @override
  Future<({int surah, int ayah})?> processRealtimeSearch(String text) {
    final active = _active;
    if (_disposed || active == null) return Future.value(null);
    return active.processRealtimeSearch(text);
  }

  @override
  Future<({int surah, int ayah})?> stopSearch(String finalText) async {
    final active = _active;
    if (_disposed || active == null) {
      _inVoiceSearch = false;
      return null;
    }
    try {
      return await active.stopSearch(finalText);
    } finally {
      _inVoiceSearch = false;
    }
  }

  @override
  void clearSearch() {
    _inVoiceSearch = false;
    final active = _active;
    if (_disposed || active == null) return;
    active.clearSearch();
  }

  ({
    RecitationEngine? active,
    RecitationEngine? downloading,
    List<RecitationEngine> transients,
  }) _beginDestroy() {
    _disposed = true;
    for (final s in _subs) {
      unawaited(s.cancel());
    }
    _subs.clear();
    final active = _active;
    _active = null;
    final downloading = _downloadingPrimary;
    _downloadingPrimary = null;
    final transients = _transientEngines.toList(growable: false);
    _transientEngines.clear();
    if (downloading != null) {
      unawaited(downloading.cancelPendingDownload().catchError((_) {}));
    }
    unawaited(_transcriptCtrl.close());
    unawaited(_wordCtrl.close());
    unawaited(_reanchorCtrl.close());
    unawaited(_pageAnchorCtrl.close());
    unawaited(_searchLoadingCtrl.close());
    unawaited(_searchResultCtrl.close());
    unawaited(_errorCtrl.close());
    return (active: active, downloading: downloading, transients: transients);
  }

  @override
  Future<void> destroyAsync({bool closeClient = true}) async {
    if (_disposed) return;
    final snapshot = _beginDestroy();
    final pending = <Future<void>>[
      for (final engine in snapshot.transients)
        if (!identical(engine, snapshot.active) &&
            !identical(engine, snapshot.downloading))
          _destroyEngineCleanly(engine, closeClient: false),
      if (snapshot.downloading != null &&
          !identical(snapshot.downloading, snapshot.active))
        _destroyEngineCleanly(snapshot.downloading, closeClient: closeClient),
      if (snapshot.active != null)
        _destroyEngineCleanly(snapshot.active, closeClient: closeClient),
    ];
    await Future.wait(pending);
  }

  @override
  void destroy() {
    if (_disposed) return;
    unawaited(destroyAsync(closeClient: true));
  }
}
