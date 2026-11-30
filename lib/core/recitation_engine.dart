import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:quran_tarteel/quran_tarteel.dart';

import 'app_sdk_runner.dart';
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

  final _transcriptCtrl = StreamController<({String text, bool isFinal})>.broadcast();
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
    _transcriptSub = _sdk.transcriptionStream.listen((res) {
      if (!res.isFinal && res.streamEpoch != _sdk.currentStreamEpoch) return;
      if (!_transcriptCtrl.isClosed) {
        _transcriptCtrl.add((text: res.text, isFinal: res.isFinal));
      }
      if (_scorer.isInitialized) {
        _scorer.feedTranscript(res);
      }
    });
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
  Stream<({String text, bool isFinal})> get onTranscript => _transcriptCtrl.stream;
  @override
  Stream<WordMatchedEvent> get onWordEvaluated => _scorer.onWordEvaluated;
  @override
  Stream<AutoReanchorEvent> get onAutoReanchored => _scorer.onAutoReanchored;
  @override
  Stream<bool> get onSearchLoadingChanged => _search.onIndexLoadingChanged;
  @override
  Stream<VoiceSearchResult?> get onSearchResult => _search.onSearchResult;
  @override
  VoiceSearchResult? get currentSearchResult => _search.currentResult;

  @override
  Future<bool> isModelCached() => _sdk.isModelCached();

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
    if (repository.isLoaded && _scorer.isInitialized && surah != null && surah > 0) {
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

  @override
  void destroy() {
    if (_disposed) return;
    _disposed = true;
    unawaited(_transcriptSub?.cancel());
    _transcriptSub = null;
    _search.dispose();
    _scorer.dispose();
    _sdk.destroy();
    unawaited(_transcriptCtrl.close());
  }
}

/// Tries [TarteelRecitationEngine] first; if SDK caching/initialization fails,
/// disposes it cleanly and switches all streams & calls to [LegacyRecitationEngine].
class FallbackRecitationEngine implements RecitationEngine {
  final QuranRepository repository;
  final String apiKey;
  final TajweedClientOptions? clientOptions;
  final List<String> ignoreSearchPrefixes;

  late TrackerConfig _lastConfig;
  late bool _lastTajweed;
  int _lastSurah = 1;
  int _lastAyah = 1;
  bool _disposed = false;

  RecitationEngine? _active;
  bool _usingFallback = false;
  Future<void>? _initFuture;

  final _transcriptCtrl = StreamController<({String text, bool isFinal})>.broadcast();
  final _wordCtrl = StreamController<WordMatchedEvent>.broadcast();
  final _reanchorCtrl = StreamController<AutoReanchorEvent>.broadcast();
  final _searchLoadingCtrl = StreamController<bool>.broadcast();
  final _searchResultCtrl = StreamController<VoiceSearchResult?>.broadcast();
  final List<StreamSubscription<dynamic>> _subs = [];

  FallbackRecitationEngine({
    required this.repository,
    required this.apiKey,
    this.clientOptions,
    required TrackerConfig initialConfig,
    required bool initialTajweed,
    this.ignoreSearchPrefixes = const [],
  })  : _lastConfig = initialConfig,
        _lastTajweed = initialTajweed {
    final primary = TarteelRecitationEngine(
      repository: repository,
      apiKey: apiKey,
      clientOptions: clientOptions,
      initialConfig: initialConfig,
      initialTajweed: initialTajweed,
      ignoreSearchPrefixes: ignoreSearchPrefixes,
    );
    _attach(primary);
  }

  void _attach(RecitationEngine engine) {
    for (final s in _subs) {
      unawaited(s.cancel());
    }
    _subs.clear();
    _active = engine;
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
  Stream<({String text, bool isFinal})> get onTranscript => _transcriptCtrl.stream;
  @override
  Stream<WordMatchedEvent> get onWordEvaluated => _wordCtrl.stream;
  @override
  Stream<AutoReanchorEvent> get onAutoReanchored => _reanchorCtrl.stream;
  @override
  Stream<bool> get onSearchLoadingChanged => _searchLoadingCtrl.stream;
  @override
  Stream<VoiceSearchResult?> get onSearchResult => _searchResultCtrl.stream;
  @override
  VoiceSearchResult? get currentSearchResult => _active?.currentSearchResult;

  LegacyRecitationEngine _switchToFallback() {
    _active?.destroy();
    _usingFallback = true;
    final legacy = LegacyRecitationEngine(
      uiRepository: repository,
      initialConfig: _lastConfig,
      initialTajweed: _lastTajweed,
    );
    _attach(legacy);
    return legacy;
  }

  @override
  Future<bool> isModelCached() async {
    if (_disposed) return false;
    try {
      return await _engine.isModelCached();
    } catch (e) {
      if (_disposed || _usingFallback) return true;
      debugPrint(
        '[RecitationEngine] Primary cache check failed ($e), switching to recite_quran.',
      );
      final legacy = _switchToFallback();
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
      await _engine.initialize(onDownloadProgress: onDownloadProgress);
    } catch (e, stack) {
      if (_disposed) rethrow;
      debugPrint(
        '[RecitationEngine] Primary SDK failed ($e), falling back to bundled recite_quran.\n$stack',
      );
      final legacy = _switchToFallback();
      await legacy.initialize();
      await legacy.prepareTracker(
        surah: _lastSurah,
        ayah: _lastAyah,
        config: _lastConfig,
        isTajweed: _lastTajweed,
      );
    }
  }

  @override
  Future<void> prepareTracker({
    int? surah,
    int? ayah,
    required TrackerConfig config,
    required bool isTajweed,
  }) {
    _lastConfig = config;
    _lastTajweed = isTajweed;
    if (surah != null && surah > 0) _lastSurah = surah;
    if (ayah != null && ayah > 0) _lastAyah = ayah;
    return _engine.prepareTracker(
      surah: surah,
      ayah: ayah,
      config: config,
      isTajweed: isTajweed,
    );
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
  Future<void> startSearch() => _engine.startSearch();

  @override
  Future<({int surah, int ayah})?> processRealtimeSearch(String text) =>
      _engine.processRealtimeSearch(text);

  @override
  Future<({int surah, int ayah})?> stopSearch(String finalText) =>
      _engine.stopSearch(finalText);

  @override
  void clearSearch() => _engine.clearSearch();

  @override
  void destroy() {
    if (_disposed) return;
    _disposed = true;
    for (final s in _subs) {
      unawaited(s.cancel());
    }
    _subs.clear();
    _active?.destroy();
    _active = null;
    unawaited(_transcriptCtrl.close());
    unawaited(_wordCtrl.close());
    unawaited(_reanchorCtrl.close());
    unawaited(_searchLoadingCtrl.close());
    unawaited(_searchResultCtrl.close());
  }
}
