import 'dart:async';
import 'dart:typed_data';

import 'package:quran_tarteel/quran_tarteel.dart';

/// Direct app-level push bridge connecting [AppAudioProcessor] PCM chunks to
/// `quranlab_tajweedformer`'s `TajweedClient` -> `TajweedModel` -> `TajweedSession`
/// and decoding via [TajweedTakeDecoder].
class AppSdkRunner {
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
    final client = await TajweedClient.create(
      apiKey,
      options: clientOptions ?? const TajweedClientOptions(),
    );
    if (_disposed) {
      try {
        await client.close();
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
      final storage = await client.storage();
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
        return await client.diagnose();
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
        await client.removeModels();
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
      final model = await client.model(onProgress: onDownloadProgress);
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

    final decoder = TajweedTakeDecoder(vocab: model.tokens);
    _decoder = decoder;
    _sawFinalChunk = false;

    final session = await model.session(
      options: const TajweedSessionOptions(
        heads: TajweedTakeDecoder.activeHeads,
        topK: TajweedTakeDecoder.defaultTopK,
      ),
    );
    if (_disposed || epoch != _streamEpoch) {
      await session.cancel();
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
        } else if (event is TajweedEnded &&
            event.reason == TajweedEndReason.error) {
          final err = event.error ??
              const TajweedError(
                TajweedErrorCode.engineFailed,
                'TajweedFormer session ended unexpectedly with an error.',
              );
          _emitError(err, StackTrace.current);
        }
      },
      onError: _emitError,
    );
  }

  Future<void> _closeCurrentSessionLocked({required bool flush}) async {
    final session = _session;
    final decoder = _decoder;
    final epoch = _streamEpoch;
    _session = null;

    await _chunkSub?.cancel();
    _chunkSub = null;
    await _eventSub?.cancel();
    _eventSub = null;

    if (session == null) return;
    if (flush) {
      final heads = await session.finish();
      if (!_sawFinalChunk &&
          decoder != null &&
          !_transcriptController.isClosed) {
        final finalResult =
            decoder.decodeFinishedHeads(heads, streamEpoch: epoch);
        _transcriptController.add(finalResult);
      }
    } else {
      await session.cancel();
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
        await session.pushInt16(copy);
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
    unawaited(_enqueueOp<void>(() async {
      await _closeCurrentSessionLocked(flush: true);
    }).catchError((_) {}));
    _streamEpoch++;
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
        await session.cancel();
      } catch (_) {}
    }

    await _withNativeLock(() async {
      if (model != null) {
        try {
          await model.close();
        } catch (_) {}
      }
      if (closeClient && client != null) {
        try {
          await client.close();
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
