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

  final RecitationEngine Function(
    TrackerConfig config,
    bool isTajweed,
  ) _primaryFactory;
  final RecitationEngine Function(
    TrackerConfig config,
    bool isTajweed,
  ) _fallbackFactory;

  final void Function(bool usingFallback, Object? reason)? onEngineModeChanged;
  final ({int surah, int ayah}) Function()? currentCoordinate;

  late TrackerConfig _lastConfig;
  late bool _lastTajweed;
  int _lastSurah = 1;
  int _lastAyah = 1;
  bool _disposed = false;

  RecitationEngine? _active;
  RecitationEngine? _stagedPrimary;
  RecitationEngine? _downloadingPrimary;
  bool _usingFallback = false;
  bool _isSessionBusy = false;
  bool _inVoiceSearch = false;
  bool _pendingPrimaryPromotion = false;
  bool _userDeferredDownloadThisSession = false;
  bool _offeredUncachedUpgradeThisSession = false;
  bool _downloadCancelRequested = false;
  bool _sessionPrimaryUnusable = false;
  bool? _knownPrimaryCached;

  Future<void>? _initFuture;
  Future<void> _switchOp = Future<void>.value();
  Future<bool>? _probeFuture;

  final _transcriptCtrl =
      StreamController<({String text, bool isFinal})>.broadcast();
  final _wordCtrl = StreamController<WordMatchedEvent>.broadcast();
  final _reanchorCtrl = StreamController<AutoReanchorEvent>.broadcast();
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
    RecitationEngine Function(TrackerConfig config, bool isTajweed)?
        primaryFactory,
    RecitationEngine Function(TrackerConfig config, bool isTajweed)?
        fallbackFactory,
    this.onEngineModeChanged,
    this.currentCoordinate,
  })  : _lastConfig = initialConfig,
        _lastTajweed = initialTajweed,
        healthStore = healthStore ?? EngineHealthStore(),
        isOnlineCheck = isOnlineCheck ?? (() async => true),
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
                  initialConfig: cfg,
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
  bool get hasPendingPrimaryPromotion => _pendingPrimaryPromotion;
  bool get isSessionBusy => _isSessionBusy;
  bool get shouldCheckPrimaryInForeground =>
      _usingFallback &&
      isPrimaryConfigured &&
      !_sessionPrimaryUnusable &&
      !_isSessionBusy &&
      !_inVoiceSearch &&
      !_userDeferredDownloadThisSession &&
      !healthStore.isDownloadDeferred &&
      _knownPrimaryCached != false &&
      healthStore.canAttemptPrimary;

  static bool _isSetupFallbackError(Object error) =>
      EngineHealthStore.shouldTriggerFallback(error) ||
      (error is TajweedError &&
          (error.code == TajweedErrorCode.invalidArgument ||
              error.code == TajweedErrorCode.clientExists));

  Future<void> _recordSetupFailure(Object error) async {
    if (error is TajweedError &&
        (error.code == TajweedErrorCode.invalidArgument ||
            error.code == TajweedErrorCode.clientExists)) {
      _sessionPrimaryUnusable = true;
      return;
    }
    if (error is TajweedError &&
        (error.code == TajweedErrorCode.invalidKey ||
            error.code == TajweedErrorCode.serverRejected)) {
      _knownPrimaryCached = null;
    }
    await healthStore.recordFailure(error);
  }

  Future<bool> _refreshNetworkCooldownIfOnline() async {
    if (healthStore.lastFailureCategory !=
            SdkFailureCategory.needsConnectivity ||
        !healthStore.isInCooldown ||
        !healthStore.canProbeOnConnectivityRestored) {
      return false;
    }
    if (!await isOnlineCheck() || _disposed) return false;
    await healthStore.clearCooldownForProbe();
    return true;
  }

  void _syncLastCoordinate() {
    final coord = currentCoordinate?.call();
    if (coord == null) return;
    if (coord.surah > 0) _lastSurah = coord.surah;
    if (coord.ayah > 0) _lastAyah = coord.ayah;
  }

  void setSessionBusy(bool busy) {
    _isSessionBusy = busy;
    if (!busy && _pendingPrimaryPromotion && !_disposed) {
      unawaited(promoteStagedPrimaryIfReady());
    }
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
  Stream<({String text, bool isFinal})> get onTranscript =>
      _transcriptCtrl.stream;
  @override
  Stream<WordMatchedEvent> get onWordEvaluated => _wordCtrl.stream;
  @override
  Stream<AutoReanchorEvent> get onAutoReanchored => _reanchorCtrl.stream;
  @override
  Stream<bool> get onSearchLoadingChanged => _searchLoadingCtrl.stream;
  @override
  Stream<VoiceSearchResult?> get onSearchResult => _searchResultCtrl.stream;
  @override
  Stream<Object> get onEngineError => _errorCtrl.stream;
  @override
  VoiceSearchResult? get currentSearchResult => _active?.currentSearchResult;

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
    try {
      await engine.destroyAsync(closeClient: closeClient);
    } catch (_) {}
  }

  Future<void> _purgeModelsIfNeeded(RecitationEngine primary) async {
    if (!healthStore.needsModelPurge) return;
    await primary.removeCachedModels();
    _knownPrimaryCached = false;
    await healthStore.markModelPurged();
  }

  /// Switches immediately to offline [LegacyRecitationEngine] without blocking on
  /// slow/hung native Primary teardown (`AppSdkRunner._nativeLifecycleLock`
  /// still serializes any future Primary creation safely in the background).
  RecitationEngine _switchToFallbackLocked(Object? reason) {
    if (_disposed) {
      throw const QuranTarteelException(QuranTarteelErrorCode.disposed);
    }
    if (_usingFallback && _active != null) {
      return _active!;
    }
    _pendingPrimaryPromotion = false;
    final staged = _stagedPrimary;
    _stagedPrimary = null;
    if (staged != null) {
      unawaited(_destroyEngineCleanly(staged));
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

    debugPrint(
      '[RecitationEngine] Runtime error from Primary ($error), demoting to fallback.',
    );
    if (error is TajweedError &&
        (error.code == TajweedErrorCode.invalidKey ||
            error.code == TajweedErrorCode.serverRejected)) {
      _knownPrimaryCached = null;
    }
    await healthStore.recordFailure(error);

    try {
      await _enqueueSwitch(() async {
        if (_disposed || _usingFallback || !identical(_active, sourceEngine)) {
          return;
        }
        _syncLastCoordinate();
        final legacy = _switchToFallbackLocked(error);
        await legacy.initialize();
        await legacy.prepareTracker(
          surah: _lastSurah,
          ayah: _lastAyah,
          config: _lastConfig,
          isTajweed: _lastTajweed,
        );
        if (_disposed) return;
        if (_inVoiceSearch) {
          await legacy.startSearch();
        } else if (_isSessionBusy) {
          legacy.resumeTracking(_lastSurah, _lastAyah);
        }
      });
    } catch (e) {
      // Dual failure (Primary errored at runtime and Fallback failed to start):
      // release session flags and notify UI rather than leaking an uncaught
      // Future from the fire-and-forget error stream listener.
      _isSessionBusy = false;
      _inVoiceSearch = false;
      if (!_disposed && !_errorCtrl.isClosed) {
        _errorCtrl.add(e);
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
    await _purgeModelsIfNeeded(primary);

    final cached = await primary.isModelCached();
    _knownPrimaryCached = cached;
    if (_disposed || _downloadCancelRequested) return false;

    if (!cached) {
      if (confirmModelDownload == null || healthStore.isDownloadDeferred) {
        return false;
      }
      if (!await isOnlineCheck()) return false;
      if (_disposed || _downloadCancelRequested) return false;

      final accepted = await confirmModelDownload();
      if (_disposed || _downloadCancelRequested) return false;
      if (!accepted) {
        _userDeferredDownloadThisSession = true;
        await healthStore.recordUserDeferredDownload();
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
    await healthStore.markPrimaryHealthy();
    return true;
  }

  /// Cancels any in-flight Primary model download and switches immediately to
  /// Fallback for this session without recording a health failure.
  Future<void> cancelDownloadAndUseFallback() async {
    if (_disposed) return;
    _downloadCancelRequested = true;
    _userDeferredDownloadThisSession = true;
    final downloading = _downloadingPrimary;
    if (downloading != null) {
      unawaited(downloading.cancelPendingDownload().catchError((_) {}));
    }
    final current = _active;
    if (!_usingFallback && current != null && !identical(current, downloading)) {
      unawaited(current.cancelPendingDownload().catchError((_) {}));
    }
    try {
      await _activateFallbackAndInit(reason: null);
    } catch (e) {
      _isSessionBusy = false;
      _inVoiceSearch = false;
      if (!_disposed && !_errorCtrl.isClosed) {
        _errorCtrl.add(e);
      }
    }
  }

  /// Checks whether the Primary SDK model already exists in local storage.
  Future<bool> isPrimaryModelCached() async {
    if (_disposed || !isPrimaryConfigured || _sessionPrimaryUnusable) {
      return false;
    }
    if (!_usingFallback) {
      return await isModelCached();
    }
    if (_knownPrimaryCached != null) {
      return _knownPrimaryCached!;
    }
    final probe = _primaryFactory(_lastConfig, _lastTajweed);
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
        _isSessionBusy ||
        _inVoiceSearch ||
        _offeredUncachedUpgradeThisSession ||
        _userDeferredDownloadThisSession) {
      return false;
    }
    await healthStore.load(currentAppVersion: currentAppVersion);
    if (_disposed ||
        !_usingFallback ||
        healthStore.isDownloadDeferred ||
        !healthStore.canAttemptPrimary) {
      return false;
    }
    if (!await isOnlineCheck() || _disposed || !_usingFallback) {
      return false;
    }
    // Only prompt synchronously when Primary model is absent on disk; cached
    // models recover in background without delaying Mic start.
    final cached = await isPrimaryModelCached();
    if (_disposed ||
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

  /// Ensures the active engine is initialized and ready for capture, gating
  /// any model-download prompt so it NEVER appears when Primary is in cooldown,
  /// offline, or known rejected. Returns `true` when an engine is ready.
  Future<bool> prepareForCapture({
    required Future<bool> Function() confirmModelDownload,
    void Function(int done, int total)? onDownloadProgress,
    String? currentAppVersion,
  }) async {
    if (_disposed) return false;
    await healthStore.load(currentAppVersion: currentAppVersion);
    if (_disposed) return false;

    if (_pendingPrimaryPromotion && !_isSessionBusy) {
      await promoteStagedPrimaryIfReady();
    }
    _syncLastCoordinate();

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
        if (shouldCheckPrimaryInForeground) {
          unawaited(
            tryRecoverPrimaryInBackground(
              currentAppVersion: currentAppVersion,
            ),
          );
        } else if (healthStore.lastFailureCategory ==
                SdkFailureCategory.needsConnectivity &&
            healthStore.isInCooldown &&
            healthStore.canProbeOnConnectivityRestored) {
          unawaited(
            _refreshNetworkCooldownIfOnline().then((cleared) {
              if (cleared && !_disposed && shouldCheckPrimaryInForeground) {
                return tryRecoverPrimaryInBackground(
                  currentAppVersion: currentAppVersion,
                );
              }
              return false;
            }),
          );
        }
        return true;
      }

      await _refreshNetworkCooldownIfOnline();
      if (_disposed) return false;

      if (shouldCheckPrimaryInForeground && await isOnlineCheck()) {
        if (_disposed) return false;
        final promoted = await _tryUpgradeFallbackToPrimaryInForeground(
          confirmModelDownload: confirmModelDownload,
          onDownloadProgress: onDownloadProgress,
        );
        if (promoted) return true;
        if (_disposed) return false;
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
        _userDeferredDownloadThisSession ||
        healthStore.isDownloadDeferred) {
      await _activateFallbackAndInit(reason: null);
      return isInitialized;
    }

    if (healthStore.lastFailureCategory ==
            SdkFailureCategory.needsConnectivity &&
        !await isOnlineCheck()) {
      await _activateFallbackAndInit(reason: null);
      return isInitialized;
    }

    _downloadCancelRequested = false;
    try {
      final ready = await _preparePrimaryCandidate(
        _engine,
        confirmModelDownload: confirmModelDownload,
        onDownloadProgress: onDownloadProgress,
      );
      if (_disposed) return false;
      if (!ready) {
        if (!_usingFallback || !_engine.isInitialized) {
          await _activateFallbackAndInit(
            reason: _downloadCancelRequested ? null : healthStore.lastErrorCode,
          );
        }
      }
      return isInitialized;
    } catch (e) {
      if (_disposed) rethrow;
      if (_downloadCancelRequested) {
        if (!_usingFallback || !_engine.isInitialized) {
          await _activateFallbackAndInit(reason: null);
        }
        return isInitialized;
      }
      if (!_isSetupFallbackError(e)) {
        rethrow;
      }
      await _recordSetupFailure(e);
      await _activateFallbackAndInit(reason: e);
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
    final completer = Completer<bool>();
    _probeFuture = completer.future;
    final candidate = _primaryFactory(_lastConfig, _lastTajweed);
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
      await _promoteEngine(candidate);
      if (!completer.isCompleted) completer.complete(true);
      return true;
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
      _probeFuture = null;
    }
  }

  /// Background startup/resume pre-warm:
  /// - If Primary is healthy & cached, pre-warm Primary (or demote immediately
  ///   if lease expired offline / key refused).
  /// - If Primary is in cooldown (or offline without cached model), pre-warm
  ///   Legacy so the first Mic tap is instant.
  Future<void> warmUpInBackground({String? currentAppVersion}) async {
    if (_disposed || _isSessionBusy || _inVoiceSearch) return;
    await healthStore.load(currentAppVersion: currentAppVersion);
    if (_disposed || _isSessionBusy || _inVoiceSearch) return;

    await _refreshNetworkCooldownIfOnline();
    if (_disposed || _isSessionBusy || _inVoiceSearch) return;

    if (_usingFallback) {
      if (!_engine.isInitialized) {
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
      await _activateFallbackAndInit(reason: null);
      return;
    }

    if (healthStore.lastFailureCategory ==
            SdkFailureCategory.needsConnectivity &&
        !await isOnlineCheck()) {
      await _activateFallbackAndInit(reason: null);
      return;
    }
    if (_disposed || _isSessionBusy || _inVoiceSearch) return;

    bool cached = false;
    try {
      cached = await _engine.isModelCached();
      _knownPrimaryCached = cached;
    } catch (e) {
      if (_isSetupFallbackError(e)) {
        await _recordSetupFailure(e);
        await _activateFallbackAndInit(reason: e);
      }
      return;
    }
    if (_disposed || _isSessionBusy || _inVoiceSearch) return;

    if (cached) {
      await initialize();
      return;
    }

    if (!await isOnlineCheck()) {
      await _activateFallbackAndInit(reason: null);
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
        !_usingFallback ||
        !isPrimaryConfigured ||
        _sessionPrimaryUnusable) {
      return Future<bool>.value(false);
    }
    final existing = _probeFuture;
    if (existing != null) return existing.then((_) => !_usingFallback);

    final completer = Completer<bool>();
    _probeFuture = completer.future;

    () async {
      try {
        await healthStore.load(currentAppVersion: currentAppVersion);
        if (_disposed || !_usingFallback) {
          completer.complete(false);
          return;
        }

        final online = await isOnlineCheck();
        if (!online || _disposed || !_usingFallback) {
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

        final probe = _primaryFactory(_lastConfig, _lastTajweed);
        try {
          await _purgeModelsIfNeeded(probe);
          final cached = await probe.isModelCached();
          _knownPrimaryCached = cached;
          if (_disposed) {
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
          if (_disposed) {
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
          await healthStore.markPrimaryHealthy();

          if (_isSessionBusy || _inVoiceSearch) {
            final oldStaged = _stagedPrimary;
            _stagedPrimary = probe;
            _pendingPrimaryPromotion = true;
            if (oldStaged != null) {
              unawaited(_destroyEngineCleanly(oldStaged));
            }
            completer.complete(true);
            return;
          }

          await _promoteEngine(probe);
          completer.complete(true);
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

  Future<void> promoteStagedPrimaryIfReady() async {
    if (_disposed || _isSessionBusy || _inVoiceSearch) return;
    final staged = _stagedPrimary;
    if (staged == null) {
      _pendingPrimaryPromotion = false;
      return;
    }
    _stagedPrimary = null;
    _pendingPrimaryPromotion = false;
    try {
      await _promoteEngine(staged);
    } catch (e) {
      if (!_disposed && _isSetupFallbackError(e)) {
        await _recordSetupFailure(e);
      }
      unawaited(_destroyEngineCleanly(staged));
    }
  }

  Future<void> _promoteEngine(RecitationEngine primary) async {
    await _enqueueSwitch(() async {
      if (_disposed) {
        unawaited(_destroyEngineCleanly(primary));
        return;
      }
      if (_isSessionBusy || _inVoiceSearch) {
        final oldStaged = _stagedPrimary;
        _stagedPrimary = primary;
        _pendingPrimaryPromotion = true;
        if (oldStaged != null && !identical(oldStaged, primary)) {
          unawaited(_destroyEngineCleanly(oldStaged));
        }
        return;
      }
      final oldStaged = _stagedPrimary;
      _stagedPrimary = null;
      _pendingPrimaryPromotion = false;
      if (oldStaged != null && !identical(oldStaged, primary)) {
        unawaited(_destroyEngineCleanly(oldStaged));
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
      if (_disposed) {
        unawaited(_destroyEngineCleanly(primary));
        return;
      }
      if (_isSessionBusy || _inVoiceSearch) {
        final currentStaged = _stagedPrimary;
        _stagedPrimary = primary;
        _pendingPrimaryPromotion = true;
        if (currentStaged != null && !identical(currentStaged, primary)) {
          unawaited(_destroyEngineCleanly(currentStaged));
        }
        return;
      }
      final prev = _active;
      _attach(primary, isFallback: false);
      unawaited(_destroyEngineCleanly(prev));
      onEngineModeChanged?.call(false, null);
    });
  }

  Future<void> _activateFallbackAndInit({Object? reason}) {
    return _enqueueSwitch(() async {
      _syncLastCoordinate();
      final legacy = _switchToFallbackLocked(reason);
      if (!legacy.isInitialized) {
        await legacy.initialize();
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
      await _recordSetupFailure(e);
      debugPrint(
        '[RecitationEngine] Primary cache check failed ($e), switching to recite_quran.',
      );
      final legacy = await _enqueueSwitch(() async => _switchToFallbackLocked(e));
      return await legacy.isModelCached();
    }
  }

  @override
  Future<void> initialize({
    void Function(int done, int total)? onDownloadProgress,
  }) {
    if (_disposed) return Future<void>.value();
    if (_engine.isInitialized) return Future<void>.value();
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
      debugPrint(
        '[RecitationEngine] Primary SDK failed ($e), falling back to bundled recite_quran.\n$stack',
      );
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
    try {
      await _engine.prepareTracker(
        surah: surah,
        ayah: ayah,
        config: config,
        isTajweed: isTajweed,
      );
    } catch (e) {
      if (_usingFallback || !EngineHealthStore.shouldTriggerFallback(e)) {
        rethrow;
      }
      await healthStore.recordFailure(e);
      await _activateFallbackAndInit(reason: e);
    }
  }

  @override
  void transcribe(Int16List audioChunk, {bool isFinal = false}) =>
      _engine.transcribe(audioChunk, isFinal: isFinal);

  @override
  void resetBuffer() => _engine.resetBuffer();

  @override
  void flushThenReset() => _engine.flushThenReset();

  @override
  Future<void> setTargetSurah(
    int surah, {
    bool preserveOtherSurahStates = false,
    bool clearTargetSurah = true,
  }) {
    _lastSurah = surah;
    return _engine.setTargetSurah(
      surah,
      preserveOtherSurahStates: preserveOtherSurahStates,
      clearTargetSurah: clearTargetSurah,
    );
  }

  @override
  void setTargetAyah(int surah, int ayah) {
    _lastSurah = surah;
    _lastAyah = ayah;
    _engine.setTargetAyah(surah, ayah);
  }

  @override
  void resumeTracking(int surah, int ayah) {
    _lastSurah = surah;
    _lastAyah = ayah;
    _engine.resumeTracking(surah, ayah);
  }

  @override
  void finalize() => _engine.finalize();

  @override
  void updateConfig(TrackerConfig config) {
    _lastConfig = config;
    _engine.updateConfig(config);
  }

  @override
  void updateTajweedConfig(TajweedConfig config) {
    _lastConfig = _lastConfig.copyWith(tajweed: config);
    _engine.updateTajweedConfig(config);
  }

  @override
  void setTajweedMode(bool active) {
    _lastTajweed = active;
    _engine.setTajweedMode(active);
  }

  @override
  Future<void> startSearch() {
    _inVoiceSearch = true;
    return _engine.startSearch();
  }

  @override
  Future<({int surah, int ayah})?> processRealtimeSearch(String text) =>
      _engine.processRealtimeSearch(text);

  @override
  Future<({int surah, int ayah})?> stopSearch(String finalText) async {
    try {
      return await _engine.stopSearch(finalText);
    } finally {
      _inVoiceSearch = false;
      if (!_isSessionBusy && _pendingPrimaryPromotion && !_disposed) {
        unawaited(promoteStagedPrimaryIfReady());
      }
    }
  }

  @override
  void clearSearch() {
    _inVoiceSearch = false;
    _engine.clearSearch();
    if (!_isSessionBusy && _pendingPrimaryPromotion && !_disposed) {
      unawaited(promoteStagedPrimaryIfReady());
    }
  }

  @override
  void destroy() {
    if (_disposed) return;
    _disposed = true;
    for (final s in _subs) {
      unawaited(s.cancel());
    }
    _subs.clear();
    final active = _active;
    _active = null;
    final staged = _stagedPrimary;
    _stagedPrimary = null;
    unawaited(_destroyEngineCleanly(active, closeClient: true));
    unawaited(_destroyEngineCleanly(staged, closeClient: true));
    unawaited(_transcriptCtrl.close());
    unawaited(_wordCtrl.close());
    unawaited(_reanchorCtrl.close());
    unawaited(_searchLoadingCtrl.close());
    unawaited(_searchResultCtrl.close());
    unawaited(_errorCtrl.close());
  }
}
