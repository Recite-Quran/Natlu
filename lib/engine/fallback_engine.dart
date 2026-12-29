import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:quran_tarteel/quran_tarteel.dart';

import '../core/platform_utils.dart';
import 'recitation_engine.dart';

/// Runs recitation on Primary ([TarteelRecitationEngine]) whenever it works and
/// on the offline Fallback ([LegacyRecitationEngine]) whenever it does not.
///
/// The Record button decides, and nothing changes during a take:
/// - Every press tries Primary first and waits for it, up to
///   [primaryOpenLimit]. Only when it fails or is not open by then does the take
///   start on Fallback.
/// - An engine that fails during a take ends it with an error, and the next
///   press starts over.
/// - After a take and when the app is opened again Primary is tried too, so that
///   the next press need not wait.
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

  /// How long a record press waits for a Primary that is still opening. Fallback
  /// itself needs up to 9 s to load on a slow phone.
  final Duration primaryOpenLimit;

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

  /// Fallback is loaded beside a Primary that takes longer than this to open.
  /// Kept above typical slow-phone warm reopens (~4 s on mid-range Android) so
  /// a healthy Primary does not trigger a wasted Fallback CPU/RAM spike.
  static const Duration _fallbackHeadStart = Duration(seconds: 6);

  /// After Quran Lab refused this app a download cannot succeed, so the user
  /// is not asked for one during this time (or until the app restarts).
  static const Duration _refusalQuietTime = Duration(hours: 1);

  TrackerConfig _config;
  bool _isTajweed;
  ({int surah, int ayah}) _position = (surah: 1, ayah: 1);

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
  Completer<void>? _openingWaitCancel;
  bool _waitingForOpeningAfterConsent = false;
  bool _downloadCancelled = false;

  /// Whether the model is on the device; null until Primary was asked.
  bool? _modelOnDevice;
  bool _purgeModel = false;
  bool _verifyPrimary = false;
  DateTime? _refusedAt;

  /// The running take ended with an error; what still comes of it is ignored.
  bool _takeBroke = false;
  bool _inVoiceSearch = false;
  bool _forceFallback = false;
  bool _disposed = false;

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
    this.primaryOpenLimit = const Duration(seconds: 10),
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

  /// Whether takes are followed less well than this device could. Not while the
  /// download is still to be offered: that is the answer then. Nor when Fallback
  /// was asked for.
  bool get isWeakerThanUsual =>
      isUsingFallback &&
      isPrimaryConfigured &&
      !_forceFallback &&
      !_shouldOfferDownload;

  @override
  bool get canCheckQalqalah => _primary?.canCheckQalqalah ?? true;

  /// Whether a model download the user agreed to is running, or waiting for
  /// Primary's slow startup check to answer right after consent.
  bool get isDownloading =>
      _downloading != null || _waitingForOpeningAfterConsent;

  /// Whether Primary passed a whole attempt and can take audio.
  bool get _primaryReady =>
      !_forceFallback &&
      _primaryAttempt == null &&
      (_primary?.isInitialized ?? false);

  /// Whether the next press may have to wait for Primary to open.
  bool get mayWaitForPrimary =>
      isUsingFallback && isPrimaryConfigured && !_forceFallback;

  bool get _isBusy => _preparing != null || _inVoiceSearch || isCaptureActive();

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

  /// Printed in release builds too, where main() silences everything else:
  /// without it a Fallback on a user's phone cannot be explained.
  static void _report(String message) =>
      Zone.root.print('[RecitationEngine] $message');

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
    _subs.addAll([
      engine.onTranscript.listen(_transcriptCtrl.add),
      engine.onRecitationEvent.listen(_eventCtrl.add),
      engine.onPageAnchored.listen(_pageAnchorCtrl.add),
      engine.onSearchLoadingChanged.listen(_searchLoadingCtrl.add),
      engine.onSearchResult.listen(_searchResultCtrl.add),
      engine.onEngineError.listen((e) => _onActiveError(engine, e)),
    ]);
    if (!isFirst && wasFallback != isUsingFallback) {
      onEngineModeChanged?.call(isUsingFallback, reason);
    }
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
    final watch = Stopwatch()..start();
    final headStart = Timer(_fallbackHeadStart, () {
      final bool isLoaded = _fallback?.isInitialized ?? false;
      if (!_disposed &&
          !download &&
          hasBundledFallback &&
          !isLoaded &&
          // Else a download may be what the user wants.
          _modelOnDevice == true) {
        _loadFallback().ignore();
      }
    });
    return _primaryAttempt = _openPrimary(
      download: download,
      onDownloadProgress: onDownloadProgress,
    ).then((ok) {
      if (ok) {
        _report('Primary opened in ${watch.elapsedMilliseconds} ms');
      }
      return ok;
    }).whenComplete(() {
      headStart.cancel();
      _primaryAttempt = null;
    });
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
        if (isRetry) return false;
      } else {
        if (download && _modelOnDevice != true) _modelOnDevice = false;
        _onPrimaryFailed(e, closeClient: _needsNewClient(e));
        if (isRetry || PrimaryFailure.of(e) != PrimaryFailure.glitch) {
          return false;
        }
      }
      return _openPrimary(
        // The user's yes still counts for a model that is not here yet.
        download: download && !_downloadCancelled && _modelOnDevice != true,
        onDownloadProgress: onDownloadProgress,
        isRetry: true,
      );
    }
  }

  /// Whether the SDK's client may be broken itself: a call that is stuck ends
  /// only with it. Quran Lab asks to keep one client and reuse it: one that says
  /// what is wrong still works, and goes on with what it asked for.
  static bool _needsNewClient(Object error) =>
      error is TimeoutException ||
      (error is TajweedError && error.code == TajweedErrorCode.engineFailed);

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
    _report(
      'Primary failed (${kind.name}): $error'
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
        (error.code == TajweedErrorCode.modelMissing ||
            error.cause?.needs == TajweedErrorCause.needsModel)) {
      _modelOnDevice = false;
    }
    final failed = _primary;
    if (failed == null) return;
    if (hasBundledFallback && identical(_active, failed)) {
      _attach(_ensureFallback(), reason: error);
    }
    _primary = null;
    _primaryTeardown = _destroy(failed, closeClient: closeClient);
  }

  /// Makes the open Primary the active engine. `false` when it failed to.
  Future<bool> _promotePrimary() {
    return _enqueueSwitch(() async {
      if (_disposed) return false;
      final primary = _primary;
      if (primary == null || !_primaryReady) return false;
      if (identical(_active, primary)) {
        // Loaded beside a slow Primary, and not needed after all.
        final spare = _fallback;
        _fallback = null;
        if (spare != null) unawaited(_destroy(spare));
        return true;
      }
      try {
        await _ready(primary);
        if (_disposed || !identical(_primary, primary)) return false;
        final fallback = _fallback;
        _attach(primary);
        _fallback = null;
        if (fallback != null) unawaited(_destroy(fallback));
        return true;
      } catch (e) {
        if (!_disposed) _onPrimaryFailed(e, closeClient: _needsNewClient(e));
        return false;
      }
    });
  }

  /// Tries Primary without anyone waiting for it. It takes over when the app is
  /// idle.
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

  // ── An engine that fails ──

  /// Ends a running take with [error], and gets ready for the next press.
  void _onActiveError(RecitationEngine source, Object error) {
    if (_disposed || _takeBroke || !identical(_active, source)) return;
    final kind = PrimaryFailure.of(error);
    if (kind == PrimaryFailure.lifecycle) return;
    if (isUsingFallback) {
      _log('Fallback failed: $error');
      _replaceFallback();
    } else if (kind != PrimaryFailure.microphone) {
      _verifyPrimary = true;
      // An engine that failed can be tried again on the same client.
      _onPrimaryFailed(error, closeClient: error is TimeoutException);
    }
    // A press that is being prepared goes on with what is left.
    if (_preparing != null) return;
    if (_isBusy) {
      _takeBroke = true;
      _errorCtrl.add(error);
    }
    if (kind != PrimaryFailure.microphone) {
      unawaited(warmUp(recitesOffline: true));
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
    ).then((ready) {
      if (ready) _report('A take starts on ${isUsingFallback ? 'Fallback' : 'Primary'}');
      return ready;
    }).whenComplete(() => _preparing = null);
  }

  Future<bool> _prepareForCapture(
    Future<bool> Function() confirmModelDownload,
    void Function(int done, int total)? onDownloadProgress,
  ) async {
    _takeBroke = false;
    _downloadCancelled = false;
    final opening = _tryPrimary();
    await ensureQuranRepositoryLoaded(repository);
    if (_primaryReady && await _promotePrimary()) {
      return true;
    }

    if (isPrimaryConfigured) {
      final bool canStartWithout = await _isFallbackOnDevice();
      final bool opened = canStartWithout
          ? await opening.timeout(primaryOpenLimit, onTimeout: () => false)
          : await opening.timeout(
              primaryAnswerLimit,
              // Its model is here and only takes long to open: worth it.
              onTimeout: () => _modelOnDevice == true ? opening : false,
            );
      if (opened && await _promotePrimary()) return true;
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
      if (consent && !_disposed && !_downloadCancelled) {
        // The answer that took too long before the question may still come, and
        // decides which model to download: Fallback only when Primary was
        // refused or fails now. No answer at all does not say so: the SDK's
        // storage() waits for a running download on the web.
        final cancelWait = Completer<void>();
        _openingWaitCancel = cancelWait;
        _waitingForOpeningAfterConsent = true;
        try {
          await Future.any<void>([
            opening.then<void>((_) {}, onError: (Object _) {}),
            cancelWait.future,
          ]);
        } finally {
          if (identical(_openingWaitCancel, cancelWait)) {
            _openingWaitCancel = null;
          }
          _waitingForOpeningAfterConsent = false;
        }
        if (!_disposed &&
            !_downloadCancelled &&
            _modelOnDevice != true &&
            !_refusedRecently) {
          await _tryPrimary(
            download: true,
            onDownloadProgress: onDownloadProgress,
          );
        }
        if (!_disposed && !_downloadCancelled && await _promotePrimary()) {
          return true;
        }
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
    final cancelWait = _openingWaitCancel;
    if (cancelWait != null && !cancelWait.isCompleted) {
      cancelWait.complete();
    }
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
      _position = (surah: surah, ayah: ayah != null && ayah > 0 ? ayah : 1);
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
      _onPrimaryFailed(e, closeClient: _needsNewClient(e));
      if (!await _isFallbackOnDevice()) rethrow;
      await _activateFallback(reason: e);
    }
  }

  @override
  void transcribe(Int16List audioChunk) {
    if (_disposed || _takeBroke) return;
    if (!_active.isInitialized) {
      _onActiveError(_active, StateError('No recitation engine is ready.'));
      return;
    }
    _active.transcribe(audioChunk);
  }

  @override
  void resetBuffer() {
    if (!_disposed) _active.resetBuffer();
  }

  @override
  Future<void> finishTake() {
    if (_disposed) return Future<void>.value();
    return _finishing = _active.finishTake().catchError((Object _) {});
  }

  @override
  bool get isPageAnchorArmed => _active.isPageAnchorArmed;

  @override
  void armPageAnchor(PageAnchorScope scope) {
    if (_disposed) return;
    _active.armPageAnchor(scope);
    // What was said before belongs to another place.
    resetBuffer();
  }

  @override
  void cancelPageAnchor() {
    if (!_disposed) _active.cancelPageAnchor();
  }

  @override
  void setTarget({required int surah, int? ayah, int wordInAyah = 0}) {
    if (_disposed || surah < 1 || surah > 114) return;
    _position = (surah: surah, ayah: ayah != null && ayah > 0 ? ayah : 1);
    _active.setTarget(surah: surah, ayah: ayah, wordInAyah: wordInAyah);
  }

  @override
  void finalize() {
    if (!_disposed) _active.finalize();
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
        _onPrimaryFailed(e, closeClient: _needsNewClient(e));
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
      TajweedErrorCode.signatureInvalid => damagedModel,
      TajweedErrorCode.engineFailed => glitch,
      _ => unavailable,
    };
  }
}
