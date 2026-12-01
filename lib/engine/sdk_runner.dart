import 'dart:async';
import 'dart:typed_data';

import 'package:quran_tarteel/quran_tarteel.dart';

/// Direct app-level push bridge connecting [AppAudioProcessor] PCM chunks to
/// `quranlab_tajweedformer`'s `TajweedClient` -> `TajweedModel` -> `TajweedSession`
/// and decoding via [TajweedTakeDecoder].
class AppSdkRunner {
  static const Duration _clientCreateTimeout = Duration(seconds: 10);
  static const Duration _storageTimeout = Duration(seconds: 5);
  static const Duration _diagnoseTimeout = Duration(seconds: 4);
  static const Duration _sessionOpenTimeout = Duration(seconds: 8);
  static const Duration _finishTimeout = Duration(seconds: 4);
  static const Duration _closeTimeout = Duration(seconds: 3);

  final String apiKey;
  final TajweedClientOptions? clientOptions;

  /// Process-wide lifecycle chain serializing native `TajweedClient`/`TajweedModel`
  /// creation and teardown so rapid fallback/recovery transitions never race on
  /// the singleton native `Host.client` / `Host.model`.
  static Future<void> _nativeLifecycleLock = Future<void>.value();

  static Future<T> _withNativeLock<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _nativeLifecycleLock = _nativeLifecycleLock.then((_) async {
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

  static Future<T> _withTimeout<T>(
    Future<T> future,
    Duration timeout,
    TajweedError Function() onTimeout,
  ) =>
      future.timeout(timeout, onTimeout: () => throw onTimeout());

  TajweedClient? _client;
  TajweedModel? _model;
  TajweedSession? _session;
  TajweedTakeDecoder? _decoder;
  StreamSubscription<TajweedChunk>? _chunkSub;
  StreamSubscription<TajweedEvent>? _eventSub;

  Future<TajweedModel>? _initFuture;
  Future<void> _sessionOp = Future<void>.value();

  int _streamEpoch = 0;
  bool _sawFinalChunk = false;
  bool _disposed = false;

  final StreamController<TranscriptionResult> _transcriptController =
      StreamController<TranscriptionResult>.broadcast();

  AppSdkRunner({
    required this.apiKey,
    this.clientOptions,
  });

  bool get isInitialized => _model != null && !_disposed;
  int get currentStreamEpoch => _streamEpoch;
  TajweedClient? get client => _client;
  TajweedSharing? get sharing => _client?.sharing;

  Stream<TranscriptionResult> get transcriptionStream =>
      _transcriptController.stream;

  Future<TajweedClient> _ensureClientLocked() async {
    if (_disposed) {
      throw const QuranTarteelException(QuranTarteelErrorCode.disposed);
    }
    final existing = _client;
    if (existing != null) return existing;
    final client = await _withTimeout(
      TajweedClient.create(
        apiKey,
        options: clientOptions ?? const TajweedClientOptions(),
      ),
      _clientCreateTimeout,
      () => const TajweedError(
        TajweedErrorCode.needsConnection,
        'TajweedClient initialization timed out.',
        cause: TajweedErrorCause(stage: 'config', reason: 'timeout'),
      ),
    );
    if (_disposed) {
      try {
        await client.close().timeout(_closeTimeout);
      } catch (_) {}
      throw const QuranTarteelException(QuranTarteelErrorCode.disposed);
    }
    _client = client;
    return client;
  }

  Future<bool> isModelCached() async {
    if (_disposed) return false;
    return _withNativeLock(() async {
      if (_disposed) return false;
      final client = await _ensureClientLocked();
      final storage = await _withTimeout(
        client.storage(),
        _storageTimeout,
        () => const TajweedError(
          TajweedErrorCode.needsConnection,
          'Checking cached TajweedFormer storage timed out.',
          cause: TajweedErrorCause(stage: 'storage', reason: 'timeout'),
        ),
      );
      return storage.models.isNotEmpty;
    });
  }

  /// Returns a safe local snapshot of SDK diagnostics without triggering
  /// model downloads, or `null` if unavailable.
  Future<TajweedDiagnosis?> diagnose() async {
    if (_disposed) return null;
    try {
      return await _withNativeLock(() async {
        if (_disposed) return null;
        final client = await _ensureClientLocked();
        return await client.diagnose().timeout(_diagnoseTimeout);
      });
    } catch (_) {
      return null;
    }
  }

  /// Removes locally cached SDK model files (e.g. after checksum/integrity
  /// corruption) so the next recovery attempt starts cleanly.
  Future<void> removeCachedModels() async {
    if (_disposed) return;
    try {
      await _withNativeLock(() async {
        if (_disposed) return;
        final client = await _ensureClientLocked();
        _model = null;
        _decoder = null;
        await client.removeModels().timeout(_storageTimeout);
      });
    } catch (_) {}
  }

  Future<TajweedModel> initialize({
    void Function(int done, int total)? onDownloadProgress,
  }) {
    if (_disposed) {
      return Future<TajweedModel>.error(
        const QuranTarteelException(QuranTarteelErrorCode.disposed),
      );
    }
    final ready = _model;
    if (ready != null) return Future<TajweedModel>.value(ready);

    return _initFuture ??= _doInitialize(onDownloadProgress).whenComplete(() {
      _initFuture = null;
    });
  }

  Future<TajweedModel> _doInitialize(
    void Function(int done, int total)? onDownloadProgress,
  ) {
    return _withNativeLock(() async {
      if (_disposed) {
        throw const QuranTarteelException(QuranTarteelErrorCode.disposed);
      }
      final ready = _model;
      if (ready != null) return ready;

      final client = await _ensureClientLocked();
      final model = await _awaitModelWithWatchdog(
        client: client,
        onDownloadProgress: onDownloadProgress,
      );
      if (_disposed) {
        try {
          await model.close();
        } catch (_) {}
        throw const QuranTarteelException(QuranTarteelErrorCode.disposed);
      }
      _model = model;
      _decoder = TajweedTakeDecoder(vocab: model.tokens);
      return model;
    });
  }

  /// Waits for [client.model] with a bounded startup timeout (before first
  /// progress byte arrives) and a progress-resetting stall timeout during active
  /// downloads so blackholed CDNs or hung lease checks fail fast without aborting
  /// slow healthy transfers.
  Future<TajweedModel> _awaitModelWithWatchdog({
    required TajweedClient client,
    void Function(int done, int total)? onDownloadProgress,
  }) {
    const Duration preByteTimeout = Duration(seconds: 12);
    const Duration stallTimeout = Duration(seconds: 25);

    final completer = Completer<TajweedModel>();
    bool timedOut = false;
    bool receivedBytes = false;
    int lastDone = -1;
    Timer? watchdog;

    void scheduleWatchdog(Duration duration, String stageReason) {
      watchdog?.cancel();
      watchdog = Timer(duration, () {
        if (completer.isCompleted) return;
        timedOut = true;
        completer.completeError(
          TajweedError(
            TajweedErrorCode.needsConnection,
            stageReason,
            cause: const TajweedErrorCause(
              stage: 'download',
              reason: 'timeout',
              needs: TajweedErrorCause.needsModel,
            ),
          ),
        );
      });
    }

    scheduleWatchdog(
      preByteTimeout,
      'TajweedFormer model check/download timed out before data arrived.',
    );

    final Future<TajweedModel> rawFuture = client.model(
      onProgress: (done, total) {
        if (timedOut || _disposed) return;
        if (done > 0) {
          if (!receivedBytes || done > lastDone) {
            receivedBytes = true;
            lastDone = done;
            scheduleWatchdog(
              stallTimeout,
              'TajweedFormer model download stalled without progress.',
            );
          }
        }
        onDownloadProgress?.call(done, total);
      },
    );

    rawFuture.then(
      (model) {
        watchdog?.cancel();
        if (timedOut || _disposed) {
          // Ensure a late-resolving native model handle does not leak.
          unawaited(
            _withNativeLock(() async {
              try {
                await model.close();
              } catch (_) {}
            }).catchError((_) {}),
          );
          if (!completer.isCompleted) {
            completer.completeError(
              const QuranTarteelException(QuranTarteelErrorCode.disposed),
            );
          }
          return;
        }
        if (!completer.isCompleted) {
          completer.complete(model);
        }
      },
      onError: (Object err, StackTrace st) {
        watchdog?.cancel();
        if (!completer.isCompleted) {
          completer.completeError(err, st);
        }
      },
    );

    return completer.future;
  }

  void _emitError(Object error, StackTrace stackTrace) {
    if (_disposed || _transcriptController.isClosed) return;
    _transcriptController.addError(error, stackTrace);
  }

  Future<T> _enqueueOp<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _sessionOp = _sessionOp.then((_) async {
      try {
        completer.complete(await action());
      } catch (e, st) {
        _emitError(e, st);
        if (!completer.isCompleted) {
          completer.completeError(e, st);
        }
      }
    });
    return completer.future;
  }

  Future<void> _openPushSessionLocked(int epoch) async {
    final model = _model;
    if (model == null || _disposed || epoch != _streamEpoch) return;

    await _chunkSub?.cancel();
    _chunkSub = null;
    await _eventSub?.cancel();
    _eventSub = null;

    final decoder = TajweedTakeDecoder(vocab: model.tokens);
    _decoder = decoder;
    _sawFinalChunk = false;

    final session = await _withTimeout(
      model.session(
        options: const TajweedSessionOptions(
          heads: TajweedTakeDecoder.activeHeads,
          topK: TajweedTakeDecoder.defaultTopK,
        ),
      ),
      _sessionOpenTimeout,
      () => const TajweedError(
        TajweedErrorCode.engineFailed,
        'Opening TajweedFormer session timed out.',
      ),
    );
    if (_disposed || epoch != _streamEpoch) {
      try {
        await session.cancel().timeout(_closeTimeout);
      } catch (_) {}
      return;
    }

    _session = session;
    _chunkSub = session.chunks.listen(
      (chunk) {
        try {
          final result = decoder.decodeChunk(chunk, streamEpoch: epoch);
          if (result.isFinal) _sawFinalChunk = true;
          if (!_transcriptController.isClosed) {
            _transcriptController.add(result);
          }
        } catch (e, st) {
          _emitError(e, st);
        }
      },
      onError: _emitError,
    );
    _eventSub = session.events.listen(
      (event) {
        if (event is TajweedBackendChanged && event.fromChunk == 0) {
          decoder.resetTake();
        } else if (event is TajweedEnded) {
          if (identical(_session, session)) {
            _session = null;
            decoder.resetTake();
          }
          if (event.reason == TajweedEndReason.error) {
            final err = event.error ??
                const TajweedError(
                  TajweedErrorCode.engineFailed,
                  'TajweedFormer session ended unexpectedly with an error.',
                );
            _emitError(err, StackTrace.current);
          }
        }
      },
      onError: _emitError,
    );
  }

  Future<void> _closeCurrentSessionLocked({
    required bool flush,
    int? flushEpoch,
  }) async {
    final session = _session;
    final decoder = _decoder;
    final epoch = flushEpoch ?? _streamEpoch;
    _session = null;

    await _chunkSub?.cancel();
    _chunkSub = null;
    await _eventSub?.cancel();
    _eventSub = null;

    if (session == null) return;
    if (flush) {
      try {
        final heads = await session.finish().timeout(_finishTimeout);
        if (!_sawFinalChunk &&
            decoder != null &&
            !_transcriptController.isClosed) {
          final finalResult =
              decoder.decodeFinishedHeads(heads, streamEpoch: epoch);
          _transcriptController.add(finalResult);
        }
      } on TajweedError catch (e) {
        if (e.code != TajweedErrorCode.cancelled &&
            e.code != TajweedErrorCode.sessionClosed) {
          rethrow;
        }
      } on TimeoutException {
        try {
          await session.cancel().timeout(_closeTimeout);
        } catch (_) {}
      }
    } else {
      try {
        await session.cancel().timeout(_closeTimeout);
      } catch (_) {}
    }
  }

  void transcribe(Int16List audioChunk, {bool isFinal = false}) {
    if (_disposed || _model == null) return;
    final copy = Int16List.fromList(audioChunk);
    final int pushEpoch = _streamEpoch;

    if (copy.isNotEmpty) {
      unawaited(_enqueueOp<void>(() async {
        if (_disposed || _model == null || pushEpoch != _streamEpoch) return;
        if (_session == null) {
          await _openPushSessionLocked(pushEpoch);
        }
        final session = _session;
        if (session == null || pushEpoch != _streamEpoch) return;
        try {
          await session.pushInt16(copy);
        } on TajweedError catch (e) {
          if (e.code == TajweedErrorCode.sessionClosed &&
              identical(_session, session) &&
              pushEpoch == _streamEpoch &&
              !_disposed) {
            _session = null;
            await _openPushSessionLocked(pushEpoch);
            final reopened = _session;
            if (reopened != null && pushEpoch == _streamEpoch && !_disposed) {
              await reopened.pushInt16(copy);
            }
          } else {
            rethrow;
          }
        }
      }).catchError((_) {}));
    }

    if (isFinal) {
      flushThenReset();
    }
  }

  void resetBuffer() {
    if (_disposed) return;
    _streamEpoch++;
    _decoder?.resetTake();
    if (_model == null) return;
    unawaited(_enqueueOp<void>(() async {
      await _closeCurrentSessionLocked(flush: false);
    }).catchError((_) {}));
  }

  void flushThenReset() {
    if (_disposed || _model == null) return;
    final flushEpoch = _streamEpoch;
    _streamEpoch++;
    unawaited(_enqueueOp<void>(() async {
      await _closeCurrentSessionLocked(flush: true, flushEpoch: flushEpoch);
    }).catchError((_) {}));
    _decoder?.resetTake();
  }

  /// Releases the active session, native model, and native client cleanly.
  Future<void> destroyAsync({bool closeClient = true}) async {
    if (_disposed) return;
    _disposed = true;
    _streamEpoch++;

    final chunkSub = _chunkSub;
    _chunkSub = null;
    final eventSub = _eventSub;
    _eventSub = null;
    final session = _session;
    _session = null;
    final model = _model;
    _model = null;
    _decoder = null;
    final client = _client;
    if (closeClient) {
      _client = null;
    }

    await chunkSub?.cancel();
    await eventSub?.cancel();
    if (session != null) {
      try {
        await session.cancel().timeout(_closeTimeout);
      } catch (_) {}
    }

    await _withNativeLock(() async {
      if (model != null) {
        try {
          await model.close().timeout(_closeTimeout);
        } catch (_) {}
      }
      if (closeClient && client != null) {
        try {
          await client.close().timeout(_closeTimeout);
        } catch (_) {}
      }
    });

    if (!_transcriptController.isClosed) {
      await _transcriptController.close();
    }
  }

  void destroy() {
    unawaited(destroyAsync());
  }
}
