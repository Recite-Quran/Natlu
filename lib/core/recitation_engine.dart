import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:quran_tarteel/quran_tarteel.dart';

import 'app_sdk_runner.dart';
import 'engine_health_store.dart';
import 'legacy_engine.dart';

/// Unified ASR + word-scoring + voice-search contract consumed by
/// [HighlightingController] and `main.dart`.
abstract class RecitationEngine {
  bool get isInitialized;
  TajweedSharing? get sharing;
  TajweedConfig get tajweedConfig;
  int get targetSurah;

  Stream<({String text, bool isFinal})> get onTranscript;
  Stream<WordMatchedEvent> get onWordEvaluated;
  Stream<AutoReanchorEvent> get onAutoReanchored;
  Stream<bool> get onSearchLoadingChanged;
  Stream<VoiceSearchResult?> get onSearchResult;
  Stream<Object> get onEngineError;
  VoiceSearchResult? get currentSearchResult;

  Future<bool> isModelCached();
  Future<void> initialize({void Function(int done, int total)? onDownloadProgress});
  Future<void> prepareTracker({
    int? surah,
    int? ayah,
    required TrackerConfig config,
    required bool isTajweed,
  });

  void transcribe(Int16List audioChunk, {bool isFinal = false});
  void resetBuffer();
  void flushThenReset();

  Future<void> setTargetSurah(
    int surah, {
    bool preserveOtherSurahStates = false,
    bool clearTargetSurah = true,
  });
  void setTargetAyah(int surah, int ayah);
  void jumpToWord(int globalWordIndex);
  void resetTracker();
  void resumeTracking(int surah, int ayah);
  void finalize();
  void updateConfig(TrackerConfig config);
  void updateTajweedConfig(TajweedConfig config);
  void setTajweedMode(bool active);

  Future<void> startSearch();
  Future<({int surah, int ayah})?> processRealtimeSearch(String text);
  Future<({int surah, int ayah})?> stopSearch(String finalText);
  void clearSearch();

  void destroy();
}

/// Primary engine backed by `quran_tarteel` (`quranlab_tajweedformer`).
class TarteelRecitationEngine implements RecitationEngine {
  final QuranRepository repository;
  final AppSdkRunner _sdk;
  final QuranScorer _scorer;
  final VoiceSearchController _search;

  final _transcriptCtrl =
      StreamController<({String text, bool isFinal})>.broadcast();
  final _errorCtrl = StreamController<Object>.broadcast();
  StreamSubscription<TranscriptionResult>? _transcriptSub;
  bool _disposed = false;

  TarteelRecitationEngine({
    required this.repository,
    required String apiKey,
    TajweedClientOptions? clientOptions,
    required TrackerConfig initialConfig,
    required bool initialTajweed,
    List<String> ignoreSearchPrefixes = const [],
  })  : _sdk = AppSdkRunner(apiKey: apiKey, clientOptions: clientOptions),
        _scorer = QuranScorer(
          repository: repository,
          config: initialConfig,
          isTajweed: initialTajweed,
        ),
        _search = VoiceSearchController(
          repository: repository,
          ignorePrefixes: ignoreSearchPrefixes,
        ) {
    _transcriptSub = _sdk.transcriptionStream.listen(
      (res) {
        if (!res.isFinal && res.streamEpoch != _sdk.currentStreamEpoch) return;
        if (!_transcriptCtrl.isClosed) {
          _transcriptCtrl.add((text: res.text, isFinal: res.isFinal));
        }
        if (_scorer.isInitialized) {
          _scorer.feedTranscript(res);
        }
      },
      onError: (Object error, StackTrace stackTrace) {
        if (!_disposed && !_errorCtrl.isClosed) {
          _errorCtrl.add(error);
        }
      },
    );
  }

  @override
  bool get isInitialized => _sdk.isInitialized;
  @override
  TajweedSharing? get sharing => _sdk.sharing;
  @override
  TajweedConfig get tajweedConfig => _scorer.tajweedConfig;
  @override
  int get targetSurah => _scorer.targetSurah;

  @override
  Stream<({String text, bool isFinal})> get onTranscript =>
      _transcriptCtrl.stream;
  @override
  Stream<WordMatchedEvent> get onWordEvaluated => _scorer.onWordEvaluated;
  @override
  Stream<AutoReanchorEvent> get onAutoReanchored => _scorer.onAutoReanchored;
  @override
  Stream<bool> get onSearchLoadingChanged => _search.onIndexLoadingChanged;
  @override
  Stream<VoiceSearchResult?> get onSearchResult => _search.onSearchResult;
  @override
  Stream<Object> get onEngineError => _errorCtrl.stream;
  @override
  VoiceSearchResult? get currentSearchResult => _search.currentResult;

  @override
  Future<bool> isModelCached() => _sdk.isModelCached();

  Future<TajweedDiagnosis?> diagnose() => _sdk.diagnose();

  Future<void> removeCachedModels() => _sdk.removeCachedModels();

  @override
  Future<void> initialize({
    void Function(int done, int total)? onDownloadProgress,
  }) =>
      _sdk.initialize(onDownloadProgress: onDownloadProgress);

  @override
  Future<void> prepareTracker({
    int? surah,
    int? ayah,
    required TrackerConfig config,
    required bool isTajweed,
  }) async {
    if (!repository.isLoaded) await repository.loadAsset();
    if (!_scorer.isInitialized && repository.isLoaded) {
      await _scorer.initialize();
    }
    if (repository.isLoaded &&
        _scorer.isInitialized &&
        surah != null &&
        surah > 0) {
      _scorer.setTajweedMode(isTajweed);
      if (ayah != null && ayah > 0) {
        _scorer.setTargetAyah(surah, ayah);
      } else {
        _scorer.setTargetSurah(surah);
      }
    }
  }

  @override
  void transcribe(Int16List audioChunk, {bool isFinal = false}) =>
      _sdk.transcribe(audioChunk, isFinal: isFinal);

  @override
  void resetBuffer() => _sdk.resetBuffer();

  @override
  void flushThenReset() => _sdk.flushThenReset();

  @override
  Future<void> setTargetSurah(
    int surah, {
    bool preserveOtherSurahStates = false,
    bool clearTargetSurah = true,
  }) async {
    if (_scorer.isInitialized) _scorer.setTargetSurah(surah);
  }

  @override
  void setTargetAyah(int surah, int ayah) {
    if (repository.isLoaded && _scorer.isInitialized) {
      _scorer.setTargetAyah(surah, ayah);
    }
    _sdk.resetBuffer();
    _scorer.resetBuffer();
  }

  @override
  void jumpToWord(int globalWordIndex) {
    if (repository.isLoaded && _scorer.isInitialized) {
      _scorer.jumpToWord(globalWordIndex);
    }
  }

  @override
  void resetTracker() {
    _sdk.resetBuffer();
    _scorer.resetBuffer();
  }

  @override
  void resumeTracking(int surah, int ayah) {
    if (repository.isLoaded && _scorer.isInitialized) {
      _scorer.jumpToWord(repository.getAyahStartGlobalIndex(surah, ayah));
    }
    _sdk.resetBuffer();
    _scorer.resetBuffer();
  }

  @override
  void finalize() {
    _sdk.resetBuffer();
    _scorer.resetBuffer();
  }

  @override
  void updateConfig(TrackerConfig config) => _scorer.updateConfig(config);

  @override
  void updateTajweedConfig(TajweedConfig config) =>
      _scorer.updateTajweedConfig(config);

  @override
  void setTajweedMode(bool active) => _scorer.setTajweedMode(active);

  @override
  Future<void> startSearch() => _search.startSearch();

  @override
  Future<({int surah, int ayah})?> processRealtimeSearch(String text) async {
    final res = await _search.processRealtime(text);
    final top = res?.topMatch;
    return top != null ? (surah: top.surah, ayah: top.ayah) : null;
  }

  @override
  Future<({int surah, int ayah})?> stopSearch(String finalText) async {
    final res = await _search.stopSearch(finalText);
    final top = res?.topMatch;
    return top != null ? (surah: top.surah, ayah: top.ayah) : null;
  }

  @override
  void clearSearch() => _search.clear();

  Future<void> destroyAsync({bool closeClient = true}) async {
    if (_disposed) return;
    _disposed = true;
    await _transcriptSub?.cancel();
    _transcriptSub = null;
    _search.dispose();
    _scorer.dispose();
    await _sdk.destroyAsync(closeClient: closeClient);
    if (!_transcriptCtrl.isClosed) {
      await _transcriptCtrl.close();
    }
    if (!_errorCtrl.isClosed) {
      await _errorCtrl.close();
    }
  }

  @override
  void destroy() {
    unawaited(destroyAsync());
  }
}

/// Coordinates [TarteelRecitationEngine] (primary) and [LegacyRecitationEngine]
/// (offline fallback) with:
/// - Persisted failure classification & exponential backoff ([EngineHealthStore])
/// - Pre-download eligibility gating (never prompts model download when offline
///   or when SDK/device is known rejected)
/// - Live runtime/session error interception & mid-take fallback
/// - Non-blocking background recovery back to Primary when conditions recover
class FallbackRecitationEngine implements RecitationEngine {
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

  late TrackerConfig _lastConfig;
  late bool _lastTajweed;
  int _lastSurah = 1;
  int _lastAyah = 1;
  bool _disposed = false;

  RecitationEngine? _active;
  RecitationEngine? _stagedPrimary;
  bool _usingFallback = false;
  bool _isSessionBusy = false;
  bool _inVoiceSearch = false;
  bool _pendingPrimaryPromotion = false;
  bool _userDeferredDownloadThisSession = false;

  Future<void>? _initFuture;
  Future<void> _switchOp = Future<void>.value();
  Future<void>? _probeFuture;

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
    _attach(_primaryFactory(_lastConfig, _lastTajweed), isFallback: false);
  }

  bool get isUsingFallback => _usingFallback;
  bool get hasPendingPrimaryPromotion => _pendingPrimaryPromotion;
  bool get isSessionBusy => _isSessionBusy;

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
  TajweedConfig get tajweedConfig => _engine.tajweedConfig;
  @override
  int get targetSurah => _engine.targetSurah;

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

  Future<void> _destroyEngineCleanly(RecitationEngine? engine) async {
    if (engine == null) return;
    if (engine is TarteelRecitationEngine) {
      await engine.destroyAsync(closeClient: true);
    } else {
      engine.destroy();
    }
  }

  Future<RecitationEngine> _switchToFallbackLocked(Object? reason) async {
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
    await _destroyEngineCleanly(previous);
    onEngineModeChanged?.call(true, reason);
    return legacy;
  }

  Future<void> _handleActiveEngineError(
    RecitationEngine sourceEngine,
    Object error,
  ) async {
    if (_disposed || !identical(_active, sourceEngine)) return;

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
    await healthStore.recordFailure(error);

    await _enqueueSwitch(() async {
      if (_disposed || _usingFallback || !identical(_active, sourceEngine)) {
        return;
      }
      final legacy = await _switchToFallbackLocked(error);
      await legacy.initialize();
      await legacy.prepareTracker(
        surah: _lastSurah,
        ayah: _lastAyah,
        config: _lastConfig,
        isTajweed: _lastTajweed,
      );
      if (_inVoiceSearch) {
        await legacy.startSearch();
      } else if (_isSessionBusy) {
        legacy.resumeTracking(_lastSurah, _lastAyah);
      }
    });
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

    if (_pendingPrimaryPromotion && !_isSessionBusy) {
      await promoteStagedPrimaryIfReady();
    }

    final current = _active;
    if (current != null && current.isInitialized) {
      await prepareTracker(
        surah: _lastSurah,
        ayah: _lastAyah,
        config: _lastConfig,
        isTajweed: _lastTajweed,
      );
      return true;
    }

    if (_usingFallback) {
      await initialize(onDownloadProgress: onDownloadProgress);
      return isInitialized;
    }

    // If Primary is in cooldown or user already deferred download this session,
    // route directly to Legacy without prompting or touching network.
    if (healthStore.isInCooldown || _userDeferredDownloadThisSession) {
      await _activateFallbackAndInit(reason: null);
      return isInitialized;
    }

    // Check local cache state on Primary.
    bool cached = false;
    try {
      cached = await _engine.isModelCached();
    } catch (e) {
      await healthStore.recordFailure(e);
      await _activateFallbackAndInit(reason: e);
      return isInitialized;
    }

    if (!cached) {
      // Never prompt a 56 MB download when offline.
      final online = await isOnlineCheck();
      if (!online) {
        const offlineErr = TajweedError(
          TajweedErrorCode.needsConnection,
          'Device is offline before initial model download.',
          cause: TajweedErrorCause(
            stage: 'download',
            reason: 'network',
            needs: TajweedErrorCause.needsModel,
          ),
        );
        await healthStore.recordFailure(offlineErr);
        await _activateFallbackAndInit(reason: offlineErr);
        return isInitialized;
      }

      // Check passive diagnostics for prior key/lease refusal.
      if (_active is TarteelRecitationEngine) {
        final diag = await (_active as TarteelRecitationEngine).diagnose();
        if (diag != null &&
            (diag.keyAccepted == false ||
                diag.protectedModel?.lease == 'stopped')) {
          await healthStore.recordDiagnosedRefusal(diag);
          await _activateFallbackAndInit(reason: diag.keyReason);
          return isInitialized;
        }
      }

      // Ask user consent before starting download. If they tap Later, do NOT
      // block them — run this session cleanly on the bundled offline engine.
      final accepted = await confirmModelDownload();
      if (_disposed) return false;
      if (!accepted) {
        _userDeferredDownloadThisSession = true;
        await _activateFallbackAndInit(reason: null);
        return isInitialized;
      }
    }

    await initialize(onDownloadProgress: onDownloadProgress);
    return isInitialized;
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

    if (_usingFallback) {
      if (!_engine.isInitialized) {
        try {
          await initialize();
        } catch (_) {}
      }
      return;
    }

    if (healthStore.isInCooldown) {
      await _activateFallbackAndInit(reason: null);
      return;
    }

    bool cached = false;
    try {
      cached = await _engine.isModelCached();
    } catch (e) {
      await healthStore.recordFailure(e);
      await _activateFallbackAndInit(reason: e);
      return;
    }
    if (_disposed || _isSessionBusy || _inVoiceSearch) return;

    if (cached) {
      await initialize();
      return;
    }

    // Not cached yet: if offline, pre-warm Legacy silently so Mic tap is instant.
    if (!await isOnlineCheck()) {
      await _activateFallbackAndInit(reason: null);
    }
  }

  /// Probes whether Primary can be restored while currently on Fallback.
  /// Never blocks recording and never downloads 56 MB unprompted in background:
  /// - If the SDK model is cached on disk, opens it to verify/renew the lease.
  /// - If not cached, clears cooldown when eligible so the next user session
  ///   can use Primary cleanly.
  Future<bool> tryRecoverPrimaryInBackground({
    bool fromConnectivityRestored = false,
    String? currentAppVersion,
  }) {
    if (_disposed || !_usingFallback) return Future<bool>.value(false);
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

        if (fromConnectivityRestored) {
          if (!healthStore.canProbeOnConnectivityRestored) {
            completer.complete(false);
            return;
          }
          await healthStore.clearCooldownForProbe();
        } else if (!healthStore.canAttemptPrimary) {
          completer.complete(false);
          return;
        }

        if (!await isOnlineCheck()) {
          completer.complete(false);
          return;
        }

        final probe = _primaryFactory(_lastConfig, _lastTajweed);
        try {
          if (healthStore.needsModelPurge && probe is TarteelRecitationEngine) {
            await probe.removeCachedModels();
            await healthStore.markModelPurged();
          }
          final cached = await probe.isModelCached();
          if (!cached) {
            // Model isn't cached yet (or was wiped by revocation). Do NOT
            // download 56 MB silently in background; instead leave Primary
            // eligible for the next idle session/tap.
            await _destroyEngineCleanly(probe);
            if (!_isSessionBusy && !_inVoiceSearch) {
              await _enqueueSwitch(() async {
                if (_disposed || !_usingFallback || _isSessionBusy) return;
                final prev = _active;
                final freshPrimary = _primaryFactory(_lastConfig, _lastTajweed);
                _attach(freshPrimary, isFallback: false);
                _userDeferredDownloadThisSession = false;
                await _destroyEngineCleanly(prev);
                onEngineModeChanged?.call(false, null);
              });
              completer.complete(true);
            } else {
              completer.complete(false);
            }
            return;
          }

          await probe.initialize();
          await probe.prepareTracker(
            surah: _lastSurah,
            ayah: _lastAyah,
            config: _lastConfig,
            isTajweed: _lastTajweed,
          );
          await healthStore.markPrimaryHealthy();

          if (_disposed) {
            await _destroyEngineCleanly(probe);
            completer.complete(false);
            return;
          }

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
          await healthStore.recordFailure(e);
          await _destroyEngineCleanly(probe);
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
    await _promoteEngine(staged);
  }

  Future<void> _promoteEngine(RecitationEngine primary) async {
    await _enqueueSwitch(() async {
      if (_disposed) {
        await _destroyEngineCleanly(primary);
        return;
      }
      if (_isSessionBusy || _inVoiceSearch) {
        _stagedPrimary = primary;
        _pendingPrimaryPromotion = true;
        return;
      }
      final prev = _active;
      _attach(primary, isFallback: false);
      await primary.prepareTracker(
        surah: _lastSurah,
        ayah: _lastAyah,
        config: _lastConfig,
        isTajweed: _lastTajweed,
      );
      await _destroyEngineCleanly(prev);
      onEngineModeChanged?.call(false, null);
    });
  }

  Future<void> _activateFallbackAndInit({Object? reason}) {
    return _enqueueSwitch(() async {
      final legacy = await _switchToFallbackLocked(reason);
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
    if (!_usingFallback && healthStore.isInCooldown) {
      await _enqueueSwitch(() => _switchToFallbackLocked(null));
    }
    try {
      return await _engine.isModelCached();
    } catch (e) {
      if (_disposed || _usingFallback) return true;
      await healthStore.recordFailure(e);
      debugPrint(
        '[RecitationEngine] Primary cache check failed ($e), switching to recite_quran.',
      );
      final legacy = await _enqueueSwitch(() => _switchToFallbackLocked(e));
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

    if (!_usingFallback && healthStore.isInCooldown) {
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
      if (healthStore.needsModelPurge && _active is TarteelRecitationEngine) {
        await (_active as TarteelRecitationEngine).removeCachedModels();
        await healthStore.markModelPurged();
      }
      await _engine.initialize(onDownloadProgress: onDownloadProgress);
      await _engine.prepareTracker(
        surah: _lastSurah,
        ayah: _lastAyah,
        config: _lastConfig,
        isTajweed: _lastTajweed,
      );
      await healthStore.markPrimaryHealthy();
    } catch (e, stack) {
      if (_disposed) rethrow;
      if (!EngineHealthStore.shouldTriggerFallback(e)) {
        rethrow;
      }
      await healthStore.recordFailure(e);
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
  void jumpToWord(int globalWordIndex) => _engine.jumpToWord(globalWordIndex);

  @override
  void resetTracker() => _engine.resetTracker();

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
  void updateTajweedConfig(TajweedConfig config) =>
      _engine.updateTajweedConfig(config);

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
    unawaited(_destroyEngineCleanly(active));
    unawaited(_destroyEngineCleanly(staged));
    unawaited(_transcriptCtrl.close());
    unawaited(_wordCtrl.close());
    unawaited(_reanchorCtrl.close());
    unawaited(_searchLoadingCtrl.close());
    unawaited(_searchResultCtrl.close());
    unawaited(_errorCtrl.close());
  }
}
