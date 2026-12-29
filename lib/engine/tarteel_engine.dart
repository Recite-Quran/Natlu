import 'dart:async';
import 'dart:collection';
import 'dart:typed_data';

import 'package:flutter/foundation.dart'
    show debugPrint, kDebugMode, visibleForTesting;
import 'package:quran_tarteel/quran_tarteel.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/platform_utils.dart';
import 'recitation_engine.dart';

/// Primary recitation engine backed by `quran_tarteel` (`quranlab_tajweedformer`).
class TarteelRecitationEngine extends RecitationEngine {
  final QuranRepository repository;
  final AppSdkRunner _sdk;
  final QuranScorer _scorer;
  final VoiceSearchController _search;
  late final PageAnchorCoordinator<TranscriptionResult> _pageAnchor =
      PageAnchorCoordinator(
    wordsOf: _pageWords,
    isSound: (_) => true,
    istiadha: _istiadha,
  );
  final String _istiadha;

  /// What the running stream began with before the recitation that was found.
  ({int epoch, String text})? _livePrefix;

  final _transcriptCtrl =
      StreamController<Transcript>.broadcast();
  final _pageAnchorCtrl = StreamController<PageAnchorEvent>.broadcast(
    sync: true,
  );
  final _eventCtrl = StreamController<EngineEvent>.broadcast(sync: true);
  final _errorCtrl = StreamController<Object>.broadcast();
  StreamSubscription<TranscriptionResult>? _transcriptSub;
  StreamSubscription<RecitationEvent>? _scorerEventSub;
  final List<StreamSubscription<QuranTarteelLog>> _logSubs = [];

  int _takeSurah = 0;
  int _takeMinAyah = 0;
  int _takeMaxAyah = 0;
  TajweedConfig _requestedTajweedConfig;
  double? _calibratedQalqalahTau;
  Future<void>? _scorerInitFuture;
  bool _disposed = false;

  TarteelRecitationEngine({
    required this.repository,
    required String apiKey,
    TajweedClientOptions? clientOptions,
    required TrackerConfig initialConfig,
    required bool initialTajweed,
    List<String> ignoreSearchPrefixes = const [],
    @visibleForTesting AppSdkRunner? sdk,
  })  : _sdk = sdk ??
            AppSdkRunner(apiKey: apiKey, clientOptions: clientOptions),
        _requestedTajweedConfig = initialConfig.tajweed,
        _scorer = QuranScorer(
          repository: repository,
          config: initialConfig,
          isTajweed: initialTajweed,
        ),
        _search = VoiceSearchController(
          repository: repository,
          ignorePrefixes: ignoreSearchPrefixes,
          enableDebugLogs: initialConfig.enableDebugLogs,
        ),
        _istiadha = ignoreSearchPrefixes.firstOrNull ?? '' {
    _logSubs.addAll([
      _scorer.onLog.listen(_emitPackageLog),
      _search.onLog.listen(_emitPackageLog),
    ]);
    _scorerEventSub = _scorer.onEvent.listen(
      _onScorerEvent,
      onError: (Object error, StackTrace stackTrace) {
        // Words can no longer be followed, however well the model still runs.
        if (!_disposed && !_errorCtrl.isClosed) _errorCtrl.add(error);
      },
    );
    _transcriptSub = _sdk.transcriptionStream.listen(
      _handleTranscription,
      onError: (Object error, StackTrace stackTrace) {
        if (!_disposed && !_errorCtrl.isClosed) {
          _errorCtrl.add(error);
        }
      },
    );
  }

  void _onScorerEvent(RecitationEvent event) {
    if (_disposed) return;
    final (int trackId, int wordIndex) = switch (event) {
      WordEvent(:final trackId, :final wordIndex) => (trackId, wordIndex),
      AutoReanchorEvent(:final trackId, :final newWordIndex) => (
          trackId,
          newWordIndex,
        ),
      AyahCompletedEvent() || TrackCompletedEvent() => (-1, -1),
    };
    final key = _scorer.keyOf(wordIndex, trackId: trackId);
    if (key == null) return;
    final (:surah, :ayah, :word) = key;
    final int wordInAyah = word - 1;

    switch (event) {
      case WordPlacementEvent():
        _recordTakeAyah(surah, ayah);
        _eventCtrl.add(
          WordPlaced(surah: surah, ayah: ayah, wordInAyah: wordInAyah),
        );
      case WordVerdictEvent():
        _eventCtrl.add(
          WordJudged(
            surah: surah,
            ayah: ayah,
            wordInAyah: wordInAyah,
            verdict: event.verdict,
            tajweedErrors: event.tajweedErrors,
            skipReason: event.skipReason,
            isUpdate: event.revision > 1,
          ),
        );
      case AutoReanchorEvent():
        _recordTakeAyah(surah, ayah);
        _eventCtrl.add(
          CursorReanchored(
            surah: surah,
            ayah: ayah,
            wordInAyah: wordInAyah,
          ),
        );
      case AyahCompletedEvent() || TrackCompletedEvent():
        break;
    }
  }

  void _handleTranscription(TranscriptionResult res) {
    if (_disposed) return;
    if (res.streamEpoch < _sdk.minAcceptedEpoch) return;
    if (!res.isFinal && res.streamEpoch != _sdk.currentStreamEpoch) return;
    if (!_transcriptCtrl.isClosed) {
      _transcriptCtrl.add(
        (text: res.text, isVoice: res.speech, isFinal: res.isFinal),
      );
    }

    if (_pageAnchor.isArmed) {
      if (!repository.isLoaded || !_scorer.isInitialized) return;
      final found = _pageAnchor.evaluate(
        res,
        epoch: res.streamEpoch,
        phonemes: extractPhonemes(res),
        isFinal: res.isFinal,
      );
      if (found != null) _applyAnchorResolution(found);
      return;
    }

    if (_scorer.isInitialized) {
      _scorer.feedTranscript(_withoutLivePrefix(res));
    }
  }

  Iterable<PageWord>? _pageWords(PageAnchorScope scope) => !repository.isLoaded
      ? null
      : [
          for (final (surah, ayah) in scope.ayahs)
            for (final (i, word)
                in repository.getVerse(surah, ayah).phonemeWords.indexed)
              (surah: surah, ayah: ayah, wordInAyah: i, phonemes: word),
        ];

  /// The transcript of a stream always holds all of it, so what was said before
  /// the ayah was found is cut from every later one, as it was from the first.
  TranscriptionResult _withoutLivePrefix(TranscriptionResult res) {
    final prefix = _livePrefix;
    if (prefix == null) return res;
    if (prefix.epoch != res.streamEpoch ||
        !extractPhonemes(res).startsWith(prefix.text)) {
      _livePrefix = null;
      return res;
    }
    return trimLeadingPhonemes(res, prefix.text.length);
  }

  /// Extracts raw phoneme text from [res] without ASR control tokens.
  static String extractPhonemes(TranscriptionResult res) => res.tokens.isEmpty
      ? res.text.replaceAll(_controlOrSpace, '')
      : [
          for (final token in res.tokens)
            if (!PhoneticSymbols.isControlToken(token)) token,
        ].join();

  static final RegExp _controlOrSpace = RegExp(r'<[^>]+>|\||\s+');

  void _applyAnchorResolution(
    PageAnchorResolution<TranscriptionResult> resolution,
  ) {
    final target = resolution.target;
    _livePrefix = resolution.livePrefix.isEmpty
        ? null
        : (
            epoch: resolution.replayTranscripts.last.streamEpoch,
            text: resolution.livePrefix,
          );

    // Notify synchronously first so UI can sync controller state & clear forward
    // highlights before scorer emits RecitationEvents.
    if (!_pageAnchorCtrl.isClosed) {
      _pageAnchorCtrl.add((
        surah: target.surah,
        ayah: target.ayah,
        wordInAyah: target.wordInAyah,
      ));
    }

    _scorer.setTargetWord((
      surah: target.surah,
      ayah: target.ayah,
      word: target.wordInAyah + 1,
    ));
    replayResolvedTranscripts(
      resolution.replayTranscripts,
      stripLeadingChars: resolution.stripLeadingChars,
      feed: _scorer.feedTranscript,
      onFinalFlushed: _scorer.resetBuffer,
    );
  }

  @visibleForTesting
  static void replayResolvedTranscripts(
    List<TranscriptionResult> transcripts, {
    required int stripLeadingChars,
    required void Function(TranscriptionResult result) feed,
    required void Function() onFinalFlushed,
  }) {
    int remainingStrip = stripLeadingChars;
    for (final raw in transcripts) {
      TranscriptionResult toFeed = raw;
      if (remainingStrip > 0) {
        final int len = extractPhonemes(raw).length;
        if (remainingStrip >= len) {
          remainingStrip -= len;
          continue;
        }
        toFeed = trimLeadingPhonemes(raw, remainingStrip);
        remainingStrip = 0;
      }
      if (toFeed.text.isNotEmpty || toFeed.tokens.isNotEmpty) {
        feed(toFeed);
        if (toFeed.isFinal) {
          onFinalFlushed();
        }
      }
    }
  }

  @override
  bool get isInitialized => _sdk.isInitialized;

  @override
  Future<({String decodedText, String diagnosisJson})?>
      runDebugSampleClipAndDiagnose() =>
          _sdk.runDebugSampleClipAndDiagnose();

  @override
  Stream<Transcript> get onTranscript =>
      _transcriptCtrl.stream;
  @override
  Stream<EngineEvent> get onRecitationEvent => _eventCtrl.stream;
  @override
  Stream<PageAnchorEvent> get onPageAnchored => _pageAnchorCtrl.stream;
  @override
  Stream<bool> get onSearchLoadingChanged => _search.onIndexLoadingChanged;
  @override
  Stream<VoiceSearchResult?> get onSearchResult => _search.onSearchResult;
  @override
  Stream<Object> get onEngineError => _errorCtrl.stream;
  @override
  VoiceSearchResult? get currentSearchResult => _search.currentResult;

  @override
  bool get isPageAnchorArmed => _pageAnchor.isArmed;

  @override
  void armPageAnchor(PageAnchorScope scope) {
    if (_disposed) return;
    _livePrefix = null;
    _pageAnchor.arm(scope);
    if (_scorer.isInitialized) {
      _scorer.resetBuffer();
    }
  }

  @override
  void cancelPageAnchor() {
    _pageAnchor.disarm();
  }

  @visibleForTesting
  static TranscriptionResult trimLeadingPhonemes(
    TranscriptionResult res,
    int skipChars,
  ) {
    if (skipChars <= 0) return res;
    if (res.tokens.isEmpty) {
      final text = (res.text.contains('<') || res.text.contains('|'))
          ? extractPhonemes(res)
          : res.text.trim();
      return TranscriptionResult(
        text: text.length > skipChars ? text.substring(skipChars) : '',
        isFinal: res.isFinal,
        startTime: res.startTime,
        streamEpoch: res.streamEpoch,
        speech: res.speech,
      );
    }

    final keptTokens = <String>[];
    final keptTimestamps = <double>[];
    final keptDurations = <double>[];
    final keptAcoustics = <TokenNeuralAcoustics>[];
    var remaining = skipChars;

    void appendKept(String tok, double dur, int idx) {
      keptTokens.add(tok);
      if (idx < res.timestamps.length) keptTimestamps.add(res.timestamps[idx]);
      if (idx < res.durations.length) keptDurations.add(dur);
      if (idx < res.neuralAcoustics.length) {
        keptAcoustics.add(res.neuralAcoustics[idx]);
      }
    }

    for (var i = 0; i < res.tokens.length; i++) {
      final tok = res.tokens[i];
      if (PhoneticSymbols.isControlToken(tok)) {
        if (remaining == 0) {
          appendKept(tok, i < res.durations.length ? res.durations[i] : 0.0, i);
        }
        continue;
      }
      if (remaining >= tok.length) {
        remaining -= tok.length;
        continue;
      }
      final keptTok = remaining > 0 ? tok.substring(remaining) : tok;
      final dur = i < res.durations.length ? res.durations[i] : 0.0;
      final scaledDur = remaining > 0 && tok.isNotEmpty
          ? dur * (keptTok.length / tok.length)
          : dur;
      remaining = 0;
      appendKept(keptTok, scaledDur, i);
    }

    return TranscriptionResult(
      text: keptTokens.join(''),
      isFinal: res.isFinal,
      startTime: res.startTime,
      tokens: keptTokens,
      timestamps: keptTimestamps,
      durations: keptDurations,
      neuralAcoustics: keptAcoustics,
      streamEpoch: res.streamEpoch,
      speech: res.speech,
    );
  }

  void _recordTakeAyah(int surah, int ayah) {
    if (_takeSurah != surah) {
      _takeSurah = surah;
      _takeMinAyah = ayah;
      _takeMaxAyah = ayah;
    } else {
      if (ayah < _takeMinAyah) _takeMinAyah = ayah;
      if (ayah > _takeMaxAyah) _takeMaxAyah = ayah;
    }
    _sdk.setActiveTakeRecitedRange(
      surah: _takeSurah,
      ayahFrom: _takeMinAyah,
      ayahTo: _takeMaxAyah,
    );
  }

  void _resetTakeAyahRange() {
    _takeSurah = 0;
    _takeMinAyah = 0;
    _takeMaxAyah = 0;
    _sdk.clearActiveTakeRecitedRange();
  }

  /// Completes [base] with the model's own Qalqalah threshold. Without one
  /// Qalqalah cannot be judged, and the scorer would fail on every such letter.
  @visibleForTesting
  static TajweedConfig resolveTajweedConfig(
    TajweedConfig base,
    double? calibratedQalqalahTau,
  ) {
    if (base.qalqalahTau != null) return base;
    return calibratedQalqalahTau == null
        ? base.copyWith(checkQalqalah: false)
        : base.copyWith(qalqalahTau: calibratedQalqalahTau);
  }

  TajweedConfig _resolveTajweedConfig(TajweedConfig base) =>
      resolveTajweedConfig(base, _calibratedQalqalahTau);

  void _setDebugLogs(bool enabled) {
    _search.enableDebugLogs = enabled;
  }

  static void _emitPackageLog(QuranTarteelLog entry) {
    if (kDebugMode) {
      debugPrint(entry.toString());
    }
  }

  @override
  bool get canCheckQalqalah =>
      !_sdk.isInitialized || _sdk.calibratedQalqalahTau != null;

  @override
  Future<bool> isModelCached() => _sdk.isModelCached();

  @override
  Future<void> removeCachedModels() {
    _calibratedQalqalahTau = null;
    return _sdk.removeCachedModels();
  }

  @override
  Future<void> cancelPendingDownload() => _sdk.cancelPendingDownload();

  @override
  Future<void> initialize({
    void Function(int done, int total)? onDownloadProgress,
  }) async {
    await _sdk.initialize(onDownloadProgress: onDownloadProgress);
    _calibratedQalqalahTau = _sdk.calibratedQalqalahTau;
    if (!_disposed && _calibratedQalqalahTau != null) {
      _scorer.updateConfig(
        _scorer.config.copyWith(
          tajweed: _resolveTajweedConfig(_requestedTajweedConfig),
        ),
      );
    }
  }

  @override
  Future<void> verify() => _sdk.verify();

  @override
  Future<void> prepareTracker({
    int? surah,
    int? ayah,
    required TrackerConfig config,
    required bool isTajweed,
  }) async {
    if (_disposed) return;
    _requestedTajweedConfig = config.tajweed;
    _setDebugLogs(config.enableDebugLogs);
    await ensureQuranRepositoryLoaded(repository);
    if (_disposed) return;
    if (!_scorer.isInitialized && repository.isLoaded) {
      await (_scorerInitFuture ??= _scorer.initialize().whenComplete(() {
        _scorerInitFuture = null;
      }));
    }
    if (_disposed) return;
    if (repository.isLoaded && _scorer.isInitialized) {
      _scorer.updateConfig(
        config.copyWith(
          tajweed: _resolveTajweedConfig(config.tajweed),
        ),
      );
      _scorer.setTajweedMode(isTajweed);
      if (surah != null && surah >= 1 && surah <= 114) {
        final int? validAyah = _sanitizeTargetAyah(surah, ayah);
        _scorer.setTargetAyah(surah, validAyah ?? 1);
      }
    }
  }

  @override
  void transcribe(Int16List audioChunk) => _sdk.transcribe(audioChunk);

  @override
  void resetBuffer() {
    _resetTakeAyahRange();
    _pageAnchor.resetBuffers();
    _sdk.resetBuffer();
  }

  @override
  Future<void> finishTake() async {
    if (_disposed) return;
    if (_pageAnchor.isArmed) {
      // No ayah was found, so there is nothing to score.
      finalize();
      return;
    }
    _takeSurah = 0;
    _takeMinAyah = 0;
    _takeMaxAyah = 0;
    await _sdk.finishTake();
  }

  @override
  void setTarget({required int surah, int? ayah, int wordInAyah = 0}) {
    if (surah < 1 || surah > 114) return;
    cancelPageAnchor();
    _resetTakeAyahRange();
    final int? validAyah = _sanitizeTargetAyah(surah, ayah);
    if (repository.isLoaded && _scorer.isInitialized) {
      final int targetAyah = validAyah ?? 1;
      final int lastWord = repository.getVerse(surah, targetAyah).wordCount;
      _scorer.setTargetWord((
        surah: surah,
        ayah: targetAyah,
        word: validAyah == null ? 1 : (wordInAyah + 1).clamp(1, lastWord),
      ));
    }
    _sdk.resetBuffer();
    _scorer.resetBuffer();
  }

  int? _sanitizeTargetAyah(int surah, int? ayah) {
    if (ayah == null) return null;
    if (!repository.isLoaded) return ayah >= 1 ? ayah : null;
    final int maxAyah = repository.getSurah(surah).length;
    return (ayah >= 1 && ayah <= maxAyah) ? ayah : null;
  }

  @override
  void finalize() {
    cancelPageAnchor();
    _resetTakeAyahRange();
    _sdk.resetBuffer();
    _scorer.resetBuffer();
  }

  @override
  void updateConfig(TrackerConfig config) {
    _requestedTajweedConfig = config.tajweed;
    _setDebugLogs(config.enableDebugLogs);
    _scorer.updateConfig(
      config.copyWith(
        tajweed: _resolveTajweedConfig(config.tajweed),
      ),
    );
  }

  @override
  void updateTajweedConfig(TajweedConfig config) {
    _requestedTajweedConfig = config;
    _scorer.updateConfig(
      _scorer.config.copyWith(
        tajweed: _resolveTajweedConfig(config),
      ),
    );
  }

  @override
  void setTajweedMode(bool active) => _scorer.setTajweedMode(active);

  @override
  Future<void> startSearch() {
    cancelPageAnchor();
    return _search.startSearch();
  }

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

  /// Releases subscriptions, scorer, voice search, and native SDK handles cleanly.
  @override
  Future<void> destroyAsync({bool closeClient = true}) async {
    if (_disposed) return;
    _disposed = true;
    await _transcriptSub?.cancel();
    _transcriptSub = null;
    await _scorerEventSub?.cancel();
    _scorerEventSub = null;
    for (final sub in _logSubs) {
      await sub.cancel();
    }
    _logSubs.clear();
    _pageAnchor.disarm();
    _search.dispose();
    _scorer.dispose();
    await _sdk.destroyAsync(closeClient: closeClient);
    if (!_transcriptCtrl.isClosed) {
      await _transcriptCtrl.close();
    }
    if (!_pageAnchorCtrl.isClosed) {
      await _pageAnchorCtrl.close();
    }
    if (!_eventCtrl.isClosed) {
      await _eventCtrl.close();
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

/// Direct app-level push bridge connecting [AppAudioProcessor] PCM chunks to
/// `quranlab_tajweedformer`'s `TajweedClient` -> `TajweedModel` -> `TajweedSession`
/// and decoding via [TajweedTakeDecoder].
class AppSdkRunner {
  static const Duration _clientCreateTimeout = Duration(seconds: 35);
  static const Duration _storageTimeout = Duration(seconds: 12);
  // Only for calls that are stuck. The SDK gives each request 30 s, asks for more
  // than one before a download or an open, and resumes a broken download itself:
  // cut short, the next attempt would start over.
  static const Duration _modelConnectTimeout = Duration(seconds: 120);
  static const Duration _modelStallTimeout = Duration(seconds: 120);
  static const Duration _modelOpenTimeout = Duration(seconds: 120);
  // A push needs milliseconds. One that takes this long, with no chunk coming
  // out meanwhile either, means the engine is stuck and not just busy.
  static const Duration _pushTimeout = Duration(seconds: 12);
  // Audio waiting for an engine that answers but cannot keep pace: far more than
  // a pause just short of [_pushTimeout].
  static const int _maxBacklogSamples = 32 * _sampleRate;
  // The SDK reports a chunk every few hundred ms, in silence too.
  static const int _maxSamplesWithoutChunk = 10 * _sampleRate;
  static const int _sampleRate = 16000;
  static const Duration _finishTimeout = Duration(seconds: 4);
  static const Duration _closeTimeout = Duration(seconds: 5);

  final String apiKey;
  final TajweedClientOptions? clientOptions;

  /// Set while a download has started and not finished. The SDK lists such a
  /// partial build in `storage()` like a whole one, and `model()` would then
  /// fetch the rest with no progress and without the user's consent.
  static const String _kDownloadIncomplete = 'primary_model_download_incomplete';

  /// Process-wide lifecycle chain serializing native `TajweedClient`/`TajweedModel`
  /// creation and teardown so rapid fallback/recovery transitions never race on
  /// the singleton native `Host.client` / `Host.model`.
  static Future<void> _nativeLifecycleLock = Future<void>.value();
  static Future<void>? _pendingClientClose;
  static bool _clientCloseStuck = false;

  static Future<void> _closeClientSafely(
    TajweedClient client, {
    Duration closeTimeout = _closeTimeout,
  }) {
    final prev = _pendingClientClose;
    final completer = Completer<void>();
    _pendingClientClose = completer.future;

    () async {
      try {
        if (prev != null) {
          await prev.catchError((_) {});
        }
        // The SDK forgets a client only when its close ends without an error, and
        // until then hands it out again, closed. A second close ends that.
        await client.close().catchError((Object _) => client.close());
      } catch (_) {
      } finally {
        if (identical(_pendingClientClose, completer.future)) {
          _pendingClientClose = null;
          _clientCloseStuck = false;
        }
        if (!completer.isCompleted) {
          completer.complete();
        }
      }
    }();

    // Unblock teardown callers promptly while keeping _pendingClientClose live
    // until client.close() clears TajweedClient.current.
    return completer.future.timeout(closeTimeout, onTimeout: () {});
  }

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
  double? _calibratedQalqalahTau;
  ({int surah, int ayahFrom, int ayahTo})? _activeTakeRecitedRange;
  StreamSubscription<TajweedChunk>? _chunkSub;
  StreamSubscription<TajweedEvent>? _eventSub;

  int _backlogSamples = 0;
  int _samplesSinceChunk = 0;
  final Stopwatch _sinceChunk = Stopwatch();
  StallGuard? _pushGuard;

  /// After a pause the model may hear the voice and yet write nothing until
  /// the next pause (1:3 after 1:2). Normally a third of a second is enough.
  /// A new session that is given the same audio again does write it.
  static const int _maxUnwrittenMs = 1200;

  /// What a new session needs from before that voice.
  static const int _leadInMs = 600;

  /// Where the last pause ended; null once something was written after it.
  int? _pauseEndMs;
  bool _isDeaf = false;

  /// How much of this session is audio an earlier one wrote nothing of. The
  /// pause in it does not count again: a noise would start over without end.
  int _repeatedMs = 0;
  int _writtenTokens = 0;
  int _sessionSamples = 0;
  final ListQueue<({int endMs, Int16List audio})> _heard = ListQueue();

  /// The newest result, and what the sessions before this one wrote in the
  /// same take, with the time in the take at which this one began.
  TranscriptionResult? _written;
  ({TranscriptionResult result, int startMs})? _earlier;

  Future<TajweedModel>? _initFuture;
  Completer<Object?>? _activeModelCompleter;
  Future<void> _sessionOp = Future<void>.value();

  int _cancelEpoch = 0;

  /// Audio pushed in an earlier control epoch is dropped. A finished take moves
  /// [_cancelEpoch] on but not this: what it still has queued must be heard.
  int _oldestLiveEpoch = 0;
  int _streamEpoch = 0;
  int _finishedStreamEpoch = 0;
  int _minAcceptedEpoch = 0;
  bool _openedSessionInCancelEpoch = false;
  bool _sawFinalChunk = false;
  bool _endedWithError = false;
  bool _downloadCancelled = false;
  bool _isDownloading = false;
  bool _disposed = false;

  final StreamController<TranscriptionResult> _transcriptController =
      StreamController<TranscriptionResult>.broadcast();

  final Future<TajweedClient> Function(
    String apiKey,
    TajweedClientOptions options,
  )? _clientFactory;
  final Duration _effectiveClientCreateTimeout;
  final Duration _effectiveCloseTimeout;
  final Duration _effectiveModelConnectTimeout;
  final Duration _effectiveModelStallTimeout;
  final Duration _effectiveModelOpenTimeout;
  final Duration _effectivePushTimeout;

  AppSdkRunner({
    required this.apiKey,
    this.clientOptions,
    @visibleForTesting
    Future<TajweedClient> Function(
      String apiKey,
      TajweedClientOptions options,
    )? clientFactory,
    @visibleForTesting Duration? clientCreateTimeout,
    @visibleForTesting Duration? closeTimeout,
    @visibleForTesting Duration? modelConnectTimeout,
    @visibleForTesting Duration? modelStallTimeout,
    @visibleForTesting Duration? modelOpenTimeout,
    @visibleForTesting Duration? pushTimeout,
  })  : _clientFactory = clientFactory,
        _effectiveClientCreateTimeout =
            clientCreateTimeout ?? _clientCreateTimeout,
        _effectiveCloseTimeout = closeTimeout ?? _closeTimeout,
        _effectiveModelConnectTimeout =
            modelConnectTimeout ?? _modelConnectTimeout,
        _effectiveModelStallTimeout = modelStallTimeout ?? _modelStallTimeout,
        _effectiveModelOpenTimeout = modelOpenTimeout ?? _modelOpenTimeout,
        _effectivePushTimeout = pushTimeout ?? _pushTimeout;

  bool get isInitialized => _model != null && !_disposed;
  int get currentStreamEpoch => _streamEpoch;
  int get minAcceptedEpoch => _minAcceptedEpoch;
  double? get calibratedQalqalahTau => _calibratedQalqalahTau;

  /// Records the recited `(surah, ayahFrom..ayahTo)` range for the active take
  /// so SDK 4.1+ skips redundant post-take ayah searching.
  void setActiveTakeRecitedRange({
    required int surah,
    required int ayahFrom,
    required int ayahTo,
  }) {
    if (surah < 1 || surah > 114 || ayahFrom < 1 || ayahTo < ayahFrom) {
      return;
    }
    _activeTakeRecitedRange = (
      surah: surah,
      ayahFrom: ayahFrom,
      ayahTo: ayahTo,
    );
  }

  void clearActiveTakeRecitedRange() {
    _activeTakeRecitedRange = null;
  }

  Stream<TranscriptionResult> get transcriptionStream =>
      _transcriptController.stream;

  Future<TajweedClient> _ensureClientLocked() async {
    final pendingClose = _pendingClientClose;
    if (pendingClose != null) {
      // Once a close has already exceeded _effectiveClientCreateTimeout, fail
      // fast on subsequent retries instead of stalling every attempt for 35 s.
      // The flag clears automatically if client.close() eventually returns.
      if (_clientCloseStuck) {
        throw TimeoutException(
          'Previous TajweedClient close did not finish in time.',
        );
      }
      await pendingClose.timeout(
        _effectiveClientCreateTimeout,
        onTimeout: () {
          if (_pendingClientClose != null) {
            _clientCloseStuck = true;
          }
          throw TimeoutException(
            'Previous TajweedClient close did not finish in time.',
          );
        },
      );
    }
    if (_disposed) {
      throw const QuranTarteelException(QuranTarteelErrorCode.disposed);
    }
    final existing =
        _client ?? (_clientFactory == null ? TajweedClient.current : null);
    if (existing != null) {
      _client = existing;
      return existing;
    }
    final options = clientOptions ?? const TajweedClientOptions();
    final client = await (_clientFactory != null
            ? _clientFactory(apiKey, options)
            : TajweedClient.create(apiKey, options: options))
        .timeout(_effectiveClientCreateTimeout);
    if (_disposed) {
      await _closeClientSafely(client, closeTimeout: _effectiveCloseTimeout);
      throw const QuranTarteelException(QuranTarteelErrorCode.disposed);
    }
    _client = client;
    return client;
  }

  Future<bool> isModelCached() async {
    if (_disposed) return false;
    return _withNativeLock(() async {
      if (_disposed) return false;
      return _isWholeModelStored(await _ensureClientLocked());
    });
  }

  static Future<bool> _isWholeModelStored(TajweedClient client) async {
    final storage = await client.storage().timeout(_storageTimeout);
    if (storage.models.isEmpty) return false;
    if (PlatformCapabilities.isIOS) return true; // It lists only whole builds.
    final prefs = await SharedPreferences.getInstance();
    return !(prefs.getBool(_kDownloadIncomplete) ?? false);
  }

  static Future<void> _setDownloadIncomplete(bool incomplete) async {
    final prefs = await SharedPreferences.getInstance();
    await (incomplete
        ? prefs.setBool(_kDownloadIncomplete, true)
        : prefs.remove(_kDownloadIncomplete));
  }

  /// Removes damaged model files, so that the next download starts cleanly.
  /// Throws when they could not be removed: opening them again would only fail.
  Future<void> removeCachedModels() async {
    if (_disposed) return;
    await _withNativeLock(() async {
      if (_disposed) return;
      final client = await _ensureClientLocked();
      try {
        await client.removeModels().timeout(_storageTimeout);
      } on TajweedError catch (e) {
        if (e.code != TajweedErrorCode.storageFailed) rethrow;
        // The SDK was still busy with them and asks to be called again.
        await client.removeModels().timeout(_storageTimeout);
      }
      _model = null;
      _decoder = null;
      _calibratedQalqalahTau = null;
      _activeTakeRecitedRange = null;
    });
  }

  /// Ends a running download at once. The SDK keeps what was downloaded and
  /// resumes from there the next time.
  Future<void> cancelPendingDownload() async {
    if (_disposed || _model != null) return;
    _downloadCancelled = true;
    final bool wasDownloading = _isDownloading;
    final pending = _activeModelCompleter;
    if (pending != null && !pending.isCompleted) {
      pending.completeError(_downloadCancelledError);
    }
    final client = _client;
    if (client == null) return;
    try {
      await client.cancelDownload().timeout(_effectiveCloseTimeout);
      // Only Android can stop the transfer. Elsewhere it goes on to its end, and
      // this joins it to learn when the model is whole.
      if (wasDownloading && !PlatformCapabilities.isAndroid) {
        unawaited(
          client
              .prefetch()
              .then((_) => _setDownloadIncomplete(false))
              .catchError((Object _) {}),
        );
      }
    } catch (_) {}
  }

  static const TajweedError _downloadCancelledError = TajweedError(
    TajweedErrorCode.cancelled,
    'TajweedFormer model download cancelled by user.',
  );

  /// Gives a throwaway session two seconds of silence and waits for its first
  /// answer, which the SDK has for every half second at most.
  Future<void> verify() async {
    final model = _model;
    if (model == null || _disposed) {
      throw const QuranTarteelException(QuranTarteelErrorCode.uninitialized);
    }
    final session = await _openSession(model);
    try {
      final answer = session.chunks.first..ignore();
      await StallGuard.run(
        session.pushInt16(Int16List(2 * _sampleRate)).then((_) => answer),
        _effectivePushTimeout,
        'TajweedFormer took no audio or answered nothing.',
      );
    } finally {
      try {
        await session.cancel().timeout(_effectiveCloseTimeout);
      } catch (_) {}
    }
  }

  Future<TajweedModel> initialize({
    void Function(int done, int total)? onDownloadProgress,
  }) => _initializeInternal(onDownloadProgress: onDownloadProgress);

  /// Runs the model's first bundled self-test clip in debug builds without a
  /// microphone and returns the final decoded text alongside `client.diagnose()`.
  Future<({String decodedText, String diagnosisJson})?>
      runDebugSampleClipAndDiagnose() async {
    if (!kDebugMode || _disposed) return null;
    final model = await initialize();
    final client = _client;
    if (client == null || _disposed) return null;
    var decodedText = '';
    if (model.sampleClips.isNotEmpty) {
      final session = await model.listenFrom(model.sampleClips.first);
      try {
        await for (final chunk in session.chunks) {
          decodedText = chunk.decoded.text;
          if (chunk.decoded.isFinal) break;
        }
      } finally {
        await session.cancel().catchError((_) {});
      }
    }
    final diagnosis = await client.diagnose();
    return (decodedText: decodedText, diagnosisJson: diagnosis.json);
  }

  Future<TajweedModel> _initializeInternal({
    void Function(int done, int total)? onDownloadProgress,
  }) {
    if (_disposed) {
      return Future<TajweedModel>.error(
        const QuranTarteelException(QuranTarteelErrorCode.disposed),
      );
    }
    final ready = _model;
    if (ready != null) return Future<TajweedModel>.value(ready);

    _downloadCancelled = false;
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
      if (_downloadCancelled) {
        throw _downloadCancelledError;
      }
      final ready = _model;
      if (ready != null) return ready;

      final client = await _ensureClientLocked();
      if (!await _isWholeModelStored(client)) {
        await _setDownloadIncomplete(true);
        _isDownloading = true;
        try {
          await _guardNativeModelCall<void>(
            client,
            (onProgress) => client.prefetch(onProgress: onProgress),
            timeout: _effectiveModelConnectTimeout,
            onDownloadProgress: onDownloadProgress,
          );
        } finally {
          _isDownloading = false;
        }
        await _setDownloadIncomplete(false);
      }
      final TajweedModel model;
      try {
        model = await _guardNativeModelCall<TajweedModel>(
          client,
          (onProgress) => client.model(onProgress: onProgress),
          timeout: _effectiveModelOpenTimeout,
          onDownloadProgress: onDownloadProgress,
          onLateResult: (late) => late.close(),
        );
      } on TajweedError catch (e) {
        // A file is gone: the next download only fetches what is missing.
        if (e.code == TajweedErrorCode.modelMissing) {
          await _setDownloadIncomplete(true);
        }
        rethrow;
      }
      if (_disposed || _downloadCancelled) {
        try {
          await model.close().timeout(_closeTimeout);
        } catch (_) {}
        if (_disposed) {
          throw const QuranTarteelException(QuranTarteelErrorCode.disposed);
        }
        throw _downloadCancelledError;
      }
      _model = model;
      _decoder = TajweedTakeDecoder(
        vocab: model.tokens,
        requireQalqalahHead: false,
      );
      _calibratedQalqalahTau = TajweedTakeDecoder.resolveCalibrationProfile(model)
          ?.resolvedQalqalahTau(model.calibration?.defaultPreset);
      return model;
    });
  }

  /// Runs one native download/open call, ending it when it stalls or is
  /// cancelled. A stalled call closes its client, so the next attempt starts
  /// from a clean one instead of queueing behind it.
  Future<T> _guardNativeModelCall<T>(
    TajweedClient client,
    Future<T> Function(void Function(int done, int total) onProgress) call, {
    required Duration timeout,
    void Function(int done, int total)? onDownloadProgress,
    Future<void> Function(T late)? onLateResult,
  }) async {
    if (_downloadCancelled) throw _downloadCancelledError;
    final result = Completer<T>();
    _activeModelCompleter = result;
    var lastProgressBytes = 0;
    final guard = StallGuard(timeout, () {
      if (result.isCompleted) return;
      result.completeError(
        TimeoutException('TajweedFormer model open/download stalled.', timeout),
        StackTrace.current,
      );
      if (identical(_client, client)) _client = null;
      unawaited(
        _closeClientSafely(client, closeTimeout: _effectiveCloseTimeout),
      );
    });

    unawaited(
      call((done, total) {
        if (_disposed || result.isCompleted) return;
        if (done > lastProgressBytes) {
          lastProgressBytes = done;
          guard.restart(_effectiveModelStallTimeout);
        }
        onDownloadProgress?.call(done, total);
      }).then(
        (value) {
          if (!result.isCompleted) {
            result.complete(value);
          } else if (onLateResult != null) {
            unawaited(
              onLateResult(value)
                  .timeout(_effectiveCloseTimeout)
                  .catchError((_) {}),
            );
          }
        },
        onError: (Object e, StackTrace st) {
          if (!result.isCompleted) result.completeError(e, st);
        },
      ),
    );

    try {
      return await result.future;
    } finally {
      guard.cancel();
      if (identical(_activeModelCompleter, result)) _activeModelCompleter = null;
    }
  }

  void _emitError(Object error, StackTrace stackTrace) {
    if (_disposed || _transcriptController.isClosed) return;
    _transcriptController.addError(error, stackTrace);
  }

  Future<T> _enqueueOp<T>(
    Future<T> Function() action, {
    int? activeEpoch,
  }) {
    final completer = Completer<T>();
    _sessionOp = _sessionOp.then((_) async {
      try {
        completer.complete(await action());
      } catch (e, st) {
        if (activeEpoch == null || activeEpoch == _cancelEpoch) {
          _emitError(e, st);
        }
        if (!completer.isCompleted) {
          completer.completeError(e, st);
        }
      }
    });
    return completer.future;
  }

  /// A model without a Qalqalah output, or without its threshold, is used
  /// without that one check. The web SDK refuses to open a session for an
  /// output the model does not have.
  Future<TajweedSession> _openSession(TajweedModel model) async {
    final hasQalqalah = _calibratedQalqalahTau != null;
    try {
      return await StallGuard.run(
        model.session(
          options: TajweedSessionOptions(
            heads: hasQalqalah
                ? TajweedTakeDecoder.activeHeads
                : TajweedTakeDecoder.wordOnlyHeads,
            topK: TajweedTakeDecoder.defaultTopK,
          ),
        ),
        _effectivePushTimeout,
        'TajweedFormer session did not open.',
      );
    } on TajweedError catch (e) {
      if (!hasQalqalah || e.code != TajweedErrorCode.invalidArgument) rethrow;
      _calibratedQalqalahTau = null;
      return _openSession(model);
    }
  }

  static bool _isSessionLifecycleCode(String code) =>
      code == TajweedErrorCode.sessionClosed ||
      code == TajweedErrorCode.sessionOpen ||
      code == TajweedErrorCode.cancelled;

  bool _isDropped(int cancelEpoch) => cancelEpoch < _oldestLiveEpoch;

  Future<void> _openPushSessionLocked(
    int cancelEpoch, {
    int repeatedMs = 0,
  }) async {
    final bool continues = repeatedMs > 0;
    final model = _model;
    if (model == null || _disposed || _isDropped(cancelEpoch)) return;

    await _chunkSub?.cancel();
    _chunkSub = null;
    await _eventSub?.cancel();
    _eventSub = null;

    final decoder = TajweedTakeDecoder(
      vocab: model.tokens,
      requireQalqalahHead: false,
    );
    _decoder = decoder;
    _sawFinalChunk = false;
    _endedWithError = false;

    _samplesSinceChunk = 0;
    _sinceChunk
      ..reset()
      ..start();
    _pauseEndMs = null;
    _isDeaf = false;
    _repeatedMs = repeatedMs;
    _writtenTokens = 0;
    _sessionSamples = 0;
    _heard.clear();
    if (!continues) _written = _earlier = null;

    final session = await _openSession(model);
    if (_disposed || _isDropped(cancelEpoch)) {
      try {
        await session.cancel().timeout(_closeTimeout);
      } catch (_) {}
      return;
    }

    // Reopening after an unexpected session termination on the same control
    // epoch creates a fresh model stream starting at char 0, so advance
    // _streamEpoch for QuranScorer without cancelling queued chunks.
    final bool isFinishing = cancelEpoch != _cancelEpoch;
    if (!isFinishing) {
      if (_openedSessionInCancelEpoch && !continues) _streamEpoch++;
      _openedSessionInCancelEpoch = true;
    }
    final int sessionEpoch = isFinishing ? _finishedStreamEpoch : _streamEpoch;

    _session = session;
    _chunkSub = session.chunks.listen(
      (chunk) {
        if (_disposed) return;
        _samplesSinceChunk = 0;
        _sinceChunk.reset();
        _pushGuard?.restart();
        if (sessionEpoch != _streamEpoch) return;
        _followWriting(chunk);
        if (chunk.heads['attr_qalqalah'] == null) _calibratedQalqalahTau = null;
        try {
          final result = _continued(
            decoder.decodeChunk(chunk, streamEpoch: sessionEpoch),
          );
          if (result.isFinal) _sawFinalChunk = true;
          if (!_transcriptController.isClosed) {
            _transcriptController.add(result);
          }
        } catch (e, st) {
          _emitError(e, st);
        }
      },
      onError: (Object e, StackTrace st) {
        if (sessionEpoch == _streamEpoch) _emitError(e, st);
      },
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
          if (event.reason == TajweedEndReason.error &&
              sessionEpoch == _streamEpoch) {
            final rawErr = event.error;
            // If the SDK ended the active session with a transient lifecycle code
            // (cancelled/session_closed/session_open), leave _endedWithError false
            // so the next chunk can reopen a fresh session cleanly rather than
            // silently dropping audio while recording appears active.
            if (rawErr is TajweedError && _isSessionLifecycleCode(rawErr.code)) {
              return;
            }
            _endedWithError = true;
            final TajweedError err = rawErr ??
                const TajweedError(
                  TajweedErrorCode.engineFailed,
                  'TajweedFormer session ended with an error.',
                );
            _emitError(err, StackTrace.current);
          }
        }
      },
      onError: (Object e, StackTrace st) {
        if (sessionEpoch == _streamEpoch) _emitError(e, st);
      },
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
    if (flush && epoch >= _minAcceptedEpoch) {
      final range = _activeTakeRecitedRange;
      _activeTakeRecitedRange = null;
      if (range != null) {
        try {
          await session
              .reportRecited(
                surah: range.surah,
                ayahFrom: range.ayahFrom,
                ayahTo: range.ayahTo,
              )
              .timeout(_finishTimeout);
        } catch (_) {}
      }
      try {
        final heads = await session.finish().timeout(_finishTimeout);
        if (!_sawFinalChunk &&
            epoch >= _minAcceptedEpoch &&
            decoder != null &&
            !_transcriptController.isClosed) {
          final finalResult =
              _continued(decoder.decodeFinishedHeads(heads, streamEpoch: epoch));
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
      _activeTakeRecitedRange = null;
      try {
        await session.cancel().timeout(_closeTimeout);
      } catch (_) {}
    }
  }

  void _followWriting(TajweedChunk chunk) {
    final int tokens = chunk.decoded.tokens.length;
    if (!chunk.speech) {
      if (chunk.endMs > _repeatedMs) _pauseEndMs = chunk.endMs;
    } else if (tokens > _writtenTokens) {
      _pauseEndMs = null;
    }
    _writtenTokens = tokens;
    final int from = _pauseEndMs ?? chunk.endMs;
    _isDeaf = chunk.endMs - from > _maxUnwrittenMs;
    while (_heard.isNotEmpty && _heard.first.endMs <= from - _leadInMs) {
      _heard.removeFirst();
    }
  }

  /// [result] after what earlier sessions wrote, as if it was all one.
  TranscriptionResult _continued(TranscriptionResult result) {
    final earlier = _earlier;
    if (earlier == null) return _written = result;
    final before = earlier.result;
    final times = [
      for (final time in result.timestamps) time + earlier.startMs / 1000,
    ];
    // This session heard the end of the last word too.
    final double end =
        before.timestamps.isEmpty ? 0 : before.timestamps.last + 0.2;
    final int from = times.takeWhile((time) => time < end).length;
    final tokens = [...before.tokens, ...result.tokens.skip(from)];
    return _written = TranscriptionResult(
      text: tokens.join(),
      isFinal: result.isFinal,
      startTime: earlier.startMs + result.startTime,
      tokens: tokens,
      timestamps: [...before.timestamps, ...times.skip(from)],
      durations: [...before.durations, ...result.durations.skip(from)],
      neuralAcoustics: [
        ...before.neuralAcoustics,
        ...result.neuralAcoustics.skip(from),
      ],
      streamEpoch: result.streamEpoch,
      speech: result.speech,
    );
  }

  Future<void> _push(TajweedSession session, Int16List audioChunk) async {
    _sessionSamples += audioChunk.length;
    _heard.add((endMs: _sessionSamples * 1000 ~/ _sampleRate, audio: audioChunk));
    await StallGuard.run(
      session.pushInt16(audioChunk),
      _effectivePushTimeout,
      'TajweedFormer took no audio.',
      onGuard: (guard) => _pushGuard = guard,
    ).whenComplete(() => _pushGuard = null);
    _samplesSinceChunk += audioChunk.length;
    // Both, so neither a burst of replayed audio nor a pause looks like a stall.
    if (_samplesSinceChunk > _maxSamplesWithoutChunk &&
        _sinceChunk.elapsed > _effectivePushTimeout) {
      throw TimeoutException('TajweedFormer takes audio but answers nothing.');
    }
  }

  void transcribe(Int16List audioChunk) {
    if (_disposed || _model == null) return;
    final int pushEpoch = _cancelEpoch;

    if (audioChunk.isNotEmpty) {
      _backlogSamples += audioChunk.length;
      unawaited(_enqueueOp<void>(() async {
        try {
          if (_disposed ||
              _model == null ||
              _isDropped(pushEpoch) ||
              _endedWithError) {
            return;
          }
          try {
            if (_backlogSamples > _maxBacklogSamples) {
              throw TimeoutException('TajweedFormer cannot keep pace.');
            }
            var again = const <Int16List>[];
            var repeatedMs = 0;
            final written = _written;
            if (_isDeaf &&
                _session != null &&
                written != null &&
                pushEpoch == _cancelEpoch) {
              again = [for (final heard in _heard) heard.audio];
              final samples = again.fold(0, (sum, audio) => sum + audio.length);
              repeatedMs = samples * 1000 ~/ _sampleRate;
              _earlier = (
                result: written,
                startMs: (_earlier?.startMs ?? 0) +
                    (_sessionSamples - samples) * 1000 ~/ _sampleRate,
              );
              await _closeCurrentSessionLocked(flush: false);
            }
            if (_session == null) {
              for (var attempt = 0; ; attempt++) {
                try {
                  await _openPushSessionLocked(
                    pushEpoch,
                    repeatedMs: repeatedMs,
                  );
                  break;
                } on TajweedError catch (e) {
                  if (e.code == TajweedErrorCode.sessionOpen &&
                      attempt < 2 &&
                      !_isDropped(pushEpoch) &&
                      !_endedWithError &&
                      !_disposed) {
                    await Future<void>.delayed(
                      Duration(milliseconds: 120 * (attempt + 1)),
                    );
                    if (_isDropped(pushEpoch) ||
                        _endedWithError ||
                        _disposed ||
                        _session != null) {
                      break;
                    }
                    continue;
                  }
                  rethrow;
                }
              }
            }
            final session = _session;
            if (session == null ||
                _isDropped(pushEpoch) ||
                _endedWithError) {
              return;
            }
            try {
              for (final audio in again) {
                await _push(session, audio);
              }
              await _push(session, audioChunk);
            } on TajweedError catch (e) {
              if (e.code == TajweedErrorCode.sessionClosed &&
                  identical(_session, session) &&
                  !_isDropped(pushEpoch) &&
                  !_endedWithError &&
                  !_disposed) {
                _session = null;
                await _openPushSessionLocked(
                  pushEpoch,
                  repeatedMs: repeatedMs,
                );
                final reopened = _session;
                if (reopened != null &&
                    !_isDropped(pushEpoch) &&
                    !_endedWithError &&
                    !_disposed) {
                  for (final audio in [...again, audioChunk]) {
                    await _push(reopened, audio);
                  }
                }
              } else {
                rethrow;
              }
            }
          } on TimeoutException {
            if (!_isDropped(pushEpoch) && !_endedWithError && !_disposed) {
              _endedWithError = true;
            }
            final stalled = _session;
            _session = null;
            if (stalled != null) {
              unawaited(
                stalled
                    .cancel()
                    .timeout(_effectiveCloseTimeout)
                    .catchError((_) {}),
              );
            }
            rethrow;
          } on TajweedError catch (e) {
            if (e.code == TajweedErrorCode.cancelled) {
              return;
            }
            // If an active-epoch session could not open or failed even after
            // reopening/retrying, promote to engineFailed so FallbackRecitationEngine
            // demotes cleanly instead of silently dropping chunks.
            if (!_isDropped(pushEpoch) &&
                !_endedWithError &&
                !_disposed &&
                (e.code == TajweedErrorCode.sessionClosed ||
                    e.code == TajweedErrorCode.sessionOpen)) {
              _endedWithError = true;
              throw TajweedError(
                TajweedErrorCode.engineFailed,
                'TajweedFormer session remained unavailable (${e.code}): ${e.message}',
                fix: e.fix,
                docs: e.docs,
                cause: e.cause,
              );
            }
            rethrow;
          }
        } finally {
          _backlogSamples -= audioChunk.length;
        }
      }, activeEpoch: pushEpoch).catchError((_) {}));
    }
  }

  void resetBuffer() {
    if (_disposed) return;
    _oldestLiveEpoch = ++_cancelEpoch;
    _streamEpoch++;
    _minAcceptedEpoch = _streamEpoch;
    _openedSessionInCancelEpoch = false;
    _endedWithError = false;
    _decoder?.resetTake();
    if (_model == null) return;
    unawaited(_enqueueOp<void>(() async {
      await _closeCurrentSessionLocked(flush: false);
    }).catchError((_) {}));
  }

  /// Ends the take with everything it was given: [transcriptionStream] gets its
  /// final result, unless [resetBuffer] comes first. A failure here is not
  /// reported, since the user has already stopped.
  Future<void> finishTake() async {
    if (_disposed || _model == null) return;
    final finishedControlEpoch = _cancelEpoch;
    final finishedStreamEpoch = _finishedStreamEpoch = _streamEpoch;
    _cancelEpoch++;
    _streamEpoch++;
    _openedSessionInCancelEpoch = false;
    try {
      await _enqueueOp<void>(
        () => _closeCurrentSessionLocked(
          flush: true,
          flushEpoch: finishedStreamEpoch,
        ),
        activeEpoch: finishedControlEpoch,
      );
    } catch (_) {}
  }

  /// Releases the active session, native model, and native client cleanly.
  Future<void> destroyAsync({bool closeClient = true}) async {
    if (_disposed) return;
    _disposed = true;
    _oldestLiveEpoch = ++_cancelEpoch;
    _streamEpoch++;
    _minAcceptedEpoch = _streamEpoch;

    final pendingModel = _activeModelCompleter;
    if (pendingModel != null && !pendingModel.isCompleted) {
      pendingModel.completeError(
        const QuranTarteelException(QuranTarteelErrorCode.disposed),
      );
    }

    final chunkSub = _chunkSub;
    _chunkSub = null;
    final eventSub = _eventSub;
    _eventSub = null;
    final session = _session;
    _session = null;
    final model = _model;
    _model = null;
    _decoder = null;
    _calibratedQalqalahTau = null;
    _activeTakeRecitedRange = null;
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
    // Wait for any in-flight _sessionOp (pushInt16 / model.session) to unwind
    // before closing the native model handle.
    try {
      await _sessionOp.timeout(_effectiveCloseTimeout, onTimeout: () {});
    } catch (_) {}

    await _withNativeLock(() async {
      if (model != null) {
        try {
          await model.close().timeout(_closeTimeout);
        } catch (_) {}
      }
      if (closeClient && client != null) {
        await _closeClientSafely(client, closeTimeout: _effectiveCloseTimeout);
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
