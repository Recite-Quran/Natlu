import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:quran_tarteel/quran_tarteel.dart';
import 'package:recite_quran/recite_quran.dart' as rq_legacy;

import 'recitation_engine.dart';

/// Isolated legacy fallback engine — the ONLY file in Natlu that imports
/// `recite_quran`. Connects directly to `recite_quran`'s [SherpaEngine],
/// [QuranRepository], [AsrTokenProcessor], [PhonemeAlignmentIsolate], and
/// [VoiceSearchController] without duplicating [HighlightingController] or
/// polling UI highlight state.
class LegacyRecitationEngine extends RecitationEngine {
  /// Exact tracker configuration copied from the reference `Natlu`
  /// (`recite_quran`) project (`AppState._trackerConfig`).
  static final rq_legacy.TrackerConfig defaultConfig =
      rq_legacy.TrackerConfig.normal(
        enableEarlyMatching: true,
        enableAutoReanchor: true,
        reanchorStallThreshold: 100,
      );

  final QuranRepository uiRepository;

  final rq_legacy.SherpaEngine _sherpa;
  final rq_legacy.PhonemeAlignmentIsolate _isolate;
  late final rq_legacy.AsrTokenProcessor _tokenProcessor;

  rq_legacy.QuranRepository? _repo;
  rq_legacy.VoiceSearchController? _search;
  Future<void>? _prepareFuture;
  Future<void>? _sherpaInitFuture;
  bool _sherpaInitInFlight = false;

  rq_legacy.TrackerConfig _trackerConfig;
  TajweedConfig _tajweedConfig;
  bool _isTajweed;
  bool _disposed = false;
  bool _isolateStarted = false;
  bool _trackingActive = false;

  int _targetSurah = 0;
  int _targetAyah = 1;
  int _currentAyahHint = 1;
  int _targetEpoch = 0;
  List<rq_legacy.ContinuousQuranWord> _surahWords = const [];

  bool _expectingNewSegment = false;
  String _lastProcessedText = '';

  int _eventSeq = 0;
  final _transcriptCtrl =
      StreamController<({String text, bool isFinal})>.broadcast();
  final _eventCtrl = StreamController<RecitationEvent>.broadcast();
  final _searchLoadingCtrl = StreamController<bool>.broadcast();
  final _searchResultCtrl = StreamController<VoiceSearchResult?>.broadcast();
  final _errorCtrl = StreamController<Object>.broadcast();

  StreamSubscription<rq_legacy.TranscriptionResult>? _sherpaSub;
  StreamSubscription<rq_legacy.WordMatchedEvent>? _wordSub;
  StreamSubscription<rq_legacy.VoiceSearchResult>? _searchSub;
  VoidCallback? _searchLoadListener;

  VoiceSearchResult? _currentSearchResult;

  LegacyRecitationEngine({
    required this.uiRepository,
    rq_legacy.TrackerConfig? fallbackConfig,
    TajweedConfig initialTajweedConfig = const TajweedConfig(),
    required bool initialTajweed,
    rq_legacy.SherpaEngine? sherpaEngine,
    rq_legacy.PhonemeAlignmentIsolate? alignmentIsolate,
    rq_legacy.QuranRepository? legacyRepository,
  })  : _trackerConfig = fallbackConfig ?? defaultConfig,
        _tajweedConfig = initialTajweedConfig,
        _isTajweed = initialTajweed,
        _sherpa = sherpaEngine ?? rq_legacy.SherpaEngine(),
        _isolate = alignmentIsolate ?? rq_legacy.PhonemeAlignmentIsolate(),
        _repo = legacyRepository {
    _tokenProcessor = rq_legacy.AsrTokenProcessor(config: _trackerConfig);
    _sherpaSub = _sherpa.transcriptionStream.listen(
      _onSherpaTranscription,
      onError: (Object error, StackTrace stackTrace) {
        if (!_disposed && !_errorCtrl.isClosed) {
          _errorCtrl.add(error);
        }
      },
    );
  }

  @override
  bool get isInitialized => _sherpa.isInitialized;
  @override
  TajweedSharing? get sharing => null;

  @visibleForTesting
  rq_legacy.TrackerConfig get trackerConfig => _trackerConfig;

  @visibleForTesting
  bool get isTrackingActive => _trackingActive;
  @visibleForTesting
  int get targetSurah => _targetSurah;
  @visibleForTesting
  int get targetAyah => _targetAyah;

  @override
  Stream<({String text, bool isFinal})> get onTranscript =>
      _transcriptCtrl.stream;
  @override
  Stream<RecitationEvent> get onRecitationEvent => _eventCtrl.stream;
  @override
  Stream<PageAnchorEvent> get onPageAnchored =>
      const Stream<PageAnchorEvent>.empty();
  @override
  Stream<bool> get onSearchLoadingChanged => _searchLoadingCtrl.stream;
  @override
  Stream<VoiceSearchResult?> get onSearchResult => _searchResultCtrl.stream;
  @override
  Stream<Object> get onEngineError => _errorCtrl.stream;
  @override
  VoiceSearchResult? get currentSearchResult => _currentSearchResult;

  @override
  bool get isPageAnchorArmed => false;
  @override
  void armPageAnchor(PageAnchorScope scope) {}
  @override
  void cancelPageAnchor() {}

  @override
  Future<bool> isModelCached() => _sherpa.isModelCached();

  @override
  Future<void> initialize({
    void Function(int done, int total)? onDownloadProgress,
  }) async {
    if (_disposed) {
      throw const QuranTarteelException(QuranTarteelErrorCode.disposed);
    }
    if (_sherpa.isInitialized) return;

    final Future<void> initFuture;
    if (_sherpaInitFuture != null) {
      initFuture = _sherpaInitFuture!;
    } else {
      _sherpaInitInFlight = true;
      initFuture = _sherpa.initialize().whenComplete(() {
        _sherpaInitInFlight = false;
        _sherpaInitFuture = null;
        if (_disposed) {
          try {
            _sherpa.destroy();
          } catch (_) {}
        }
      });
      _sherpaInitFuture = initFuture;
    }

    await initFuture;
    if (_disposed) {
      throw const QuranTarteelException(QuranTarteelErrorCode.disposed);
    }
    if (!_sherpa.isInitialized) {
      throw StateError('Offline recite_quran engine failed to initialize.');
    }
  }

  bool get _effectiveLegacyTajweed =>
      (_repo?.isTajweedSupported ?? true) &&
      _isTajweed &&
      hasAnySupportedFallbackCheck(_tajweedConfig);

  Future<void> _ensurePipelineReady() {
    if (_disposed) return Future<void>.value();
    return _prepareFuture ??= _doEnsurePipelineReady().whenComplete(() {
      _prepareFuture = null;
    });
  }

  Future<void> _doEnsurePipelineReady() async {
    await ensureQuranRepositoryLoaded(uiRepository);
    if (_disposed) return;

    if (_repo == null) {
      final meta = rq_legacy.QuranMetadataService();
      await meta.loadData();
      if (_disposed) return;
      _repo = rq_legacy.QuranRepository(meta);
    }

    if (!_isolateStarted) {
      await _isolate.start();
      if (_disposed) {
        _isolate.stop();
        return;
      }
      _isolateStarted = true;
      _wordSub = _isolate.wordStream.listen(_onIsolateWordMatched);
    }

    _applyConfigToPipeline();
  }

  void _applyConfigToPipeline() {
    _tokenProcessor.config = _trackerConfig;
    if (_isolateStarted) {
      _isolate.updateConfig(_trackerConfig);
      _isolate.setTajweedMode(_effectiveLegacyTajweed);
    }
  }

  @override
  Future<void> prepareTracker({
    int? surah,
    int? ayah,
    required TrackerConfig config,
    required bool isTajweed,
  }) async {
    if (_disposed) return;
    // Keep fallback's own reference TrackerConfig isolated; only sync
    // Tajweed rule toggles and mode state from the shared engine contract.
    _tajweedConfig = config.tajweed;
    _isTajweed = isTajweed;

    final bool wasStarted = _isolateStarted;
    final int enterEpoch = _targetEpoch;
    await _ensurePipelineReady();
    if (_disposed || _targetEpoch != enterEpoch) return;
    if (wasStarted) {
      _applyConfigToPipeline();
    }

    final int effectiveSurah =
        (surah != null && surah >= 1 && surah <= 114)
            ? surah
            : (_targetSurah >= 1 && _targetSurah <= 114 ? _targetSurah : 1);
    final int effectiveAyah = (ayah != null && ayah > 0) ? ayah : _targetAyah;

    final bool needTargetApply = _targetSurah != effectiveSurah ||
        _surahWords.isEmpty ||
        (ayah != null && ayah > 0 && _targetAyah != ayah);

    _trackingActive = true;
    if (needTargetApply) {
      await _applyTargetCoordinate(
        surah: effectiveSurah,
        ayah: effectiveAyah,
        seq: ++_targetEpoch,
      );
    }
  }

  @override
  void transcribe(Int16List audioChunk, {bool isFinal = false}) {
    if (_disposed) return;
    final floatChunk = Float32List(audioChunk.length);
    for (int i = 0; i < audioChunk.length; i++) {
      floatChunk[i] = audioChunk[i] / 32768.0;
    }
    _sherpa.transcribe(floatChunk, isFinal: isFinal);
  }

  @override
  void resetBuffer() {
    if (_disposed) return;
    _sherpa.resetBuffer();
    _tokenProcessor.reset();
    _lastProcessedText = '';
    _expectingNewSegment = true;
  }

  /// Note: [rq_legacy.SherpaEngine.flushThenReset] on IO increments
  /// `currentStreamEpoch` without incrementing `isolateStreamEpoch` because
  /// `SherpaFlushCommand` is a no-op in the Sherpa isolate. Delegating to
  /// [resetBuffer] keeps both epochs synchronized.
  @override
  void flushThenReset() => resetBuffer();

  @override
  void setTarget({required int surah, int? ayah}) {
    if (_disposed || surah < 1 || surah > 114) return;
    final int nextAyah = (ayah != null && ayah > 0) ? ayah : 1;
    final int seq = ++_targetEpoch;
    _trackingActive = true;

    if (_isolateStarted && _repo != null && _targetSurah == surah && _surahWords.isNotEmpty) {
      _jumpWithinLoadedSurah(surah, nextAyah);
      return;
    }

    _surahWords = const [];
    unawaited(_applyTargetCoordinate(surah: surah, ayah: nextAyah, seq: seq));
  }

  @override
  Future<void> setTargetSurah(
    int surah, {
    bool preserveOtherSurahStates = false,
    bool clearTargetSurah = true,
  }) async {
    if (_disposed || surah < 1 || surah > 114) return;
    if (_targetSurah == surah &&
        _surahWords.isNotEmpty &&
        _isolateStarted &&
        preserveOtherSurahStates &&
        !clearTargetSurah) {
      _trackingActive = true;
      return;
    }
    _trackingActive = true;
    await _applyTargetCoordinate(
      surah: surah,
      ayah: 1,
      seq: ++_targetEpoch,
    );
  }

  @override
  void setTargetAyah(int surah, int ayah) {
    if (_disposed || surah < 1 || surah > 114 || ayah <= 0) return;
    setTarget(surah: surah, ayah: ayah);
  }

  @override
  void resumeTracking(int surah, int ayah) {
    if (_disposed || surah < 1 || surah > 114) return;
    setTarget(surah: surah, ayah: ayah > 0 ? ayah : 1);
  }

  Future<void> _applyTargetCoordinate({
    required int surah,
    required int ayah,
    required int seq,
  }) async {
    await _ensurePipelineReady();
    if (_disposed || seq != _targetEpoch) return;

    final repo = _repo;
    if (repo == null || !_isolateStarted) return;

    if (_targetSurah == surah && _surahWords.isNotEmpty) {
      _jumpWithinLoadedSurah(surah, ayah);
      return;
    }

    _surahWords = const [];
    await repo.loadSurahAsync(surah);
    if (_disposed || seq != _targetEpoch) return;

    final words = repo.getSurahWords(surah);
    if (words.isEmpty) return;

    final List<String> phonemeWords =
        words.map((w) => w.phoneme.replaceAll(' ', '')).toList(growable: false);
    final List<List<rq_legacy.WordTajweedRule>> wordRules =
        words.map((w) => w.rules).toList(growable: false);
    final List<int> boundaries =
        calculateBoundaries(phonemeWords, alreadyNormalized: true);
    final String fullPhonemes = phonemeWords.join('');
    final int clampedAyah = ayah > 0 ? ayah : 1;
    final int startGlobalWord =
        clampedAyah > 1 ? repo.getAyahStartGlobalIndex(surah, clampedAyah) : 0;

    _targetSurah = surah;
    _targetAyah = clampedAyah;
    _currentAyahHint = clampedAyah;
    _surahWords = words;

    resetBuffer();
    _isolate.setSurahReference(
      fullPhonemes,
      boundaries,
      isTajweed: _effectiveLegacyTajweed,
      forceClear: true,
      startGlobalWord: startGlobalWord,
      surahNumber: surah,
      wordRules: wordRules,
    );
  }

  void _jumpWithinLoadedSurah(int surah, int ayah) {
    final repo = _repo;
    if (repo == null || !_isolateStarted) return;
    final int clampedAyah = ayah > 0 ? ayah : 1;
    final int startGlobalWord =
        clampedAyah > 1 ? repo.getAyahStartGlobalIndex(surah, clampedAyah) : 0;
    _targetAyah = clampedAyah;
    _currentAyahHint = clampedAyah;
    resetBuffer();
    _isolate.jumpToWord(startGlobalWord);
  }

  @override
  void finalize() {
    if (_disposed) return;
    _trackingActive = false;
    resetBuffer();
  }

  @override
  void updateConfig(TrackerConfig config) {
    // Primary TrackerConfig updates (strictness/speed) must not override the
    // fallback engine's own recite_quran calibration.
    _tajweedConfig = config.tajweed;
    _applyConfigToPipeline();
  }

  /// Updates the fallback engine's own `recite_quran` [TrackerConfig] directly.
  void updateFallbackConfig(rq_legacy.TrackerConfig config) {
    _trackerConfig = config;
    _applyConfigToPipeline();
  }

  @override
  void updateTajweedConfig(TajweedConfig config) {
    _tajweedConfig = config;
    _applyConfigToPipeline();
  }

  @override
  void setTajweedMode(bool active) {
    _isTajweed = active;
    _applyConfigToPipeline();
  }

  rq_legacy.VoiceSearchController _ensureSearch() {
    final existing = _search;
    if (existing != null) return existing;
    final s = rq_legacy.VoiceSearchController(
      engine: _sherpa,
      repository: _repo,
    );
    _search = s;
    _searchLoadListener = () {
      if (!_searchLoadingCtrl.isClosed) {
        _searchLoadingCtrl.add(s.isIndexLoading.value);
      }
    };
    s.isIndexLoading.addListener(_searchLoadListener!);
    _searchSub = s.onSearchResult.listen((res) {
      final mapped = _mapSearchResult(res);
      _currentSearchResult = mapped;
      if (!_searchResultCtrl.isClosed) _searchResultCtrl.add(mapped);
    });
    return s;
  }

  @override
  Future<void> startSearch() async {
    if (_repo == null) {
      await _ensurePipelineReady();
      if (_disposed) return;
    }
    await _ensureSearch().startSearch();
  }

  @override
  Future<({int surah, int ayah})?> processRealtimeSearch(String text) async {
    final anchor = await _ensureSearch().processRealtime(text);
    return anchor != null ? (surah: anchor.surah, ayah: anchor.ayah) : null;
  }

  @override
  Future<({int surah, int ayah})?> stopSearch(String finalText) async {
    final anchor = await _ensureSearch().stopSearch(finalText);
    return anchor != null ? (surah: anchor.surah, ayah: anchor.ayah) : null;
  }

  @override
  void clearSearch() {
    _currentSearchResult = null;
    _search?.clear();
  }

  void _onSherpaTranscription(rq_legacy.TranscriptionResult res) {
    if (_disposed) return;
    if (res.streamEpoch != _sherpa.currentStreamEpoch) return;

    if (!_transcriptCtrl.isClosed) {
      _transcriptCtrl.add((text: res.text, isFinal: res.isFinal));
    }

    if (!_trackingActive ||
        !_isolateStarted ||
        _targetSurah == 0 ||
        _surahWords.isEmpty) {
      return;
    }

    final stream = _tokenProcessor.process(res);
    if (stream.tokens.length > 8000) {
      resetBuffer();
      return;
    }

    final String asrText = stream.text;
    if (stream.isEmpty) {
      _lastProcessedText = '';
      return;
    }

    final bool isNewSegment = _expectingNewSegment;
    _expectingNewSegment = false;
    if (!isNewSegment && asrText == _lastProcessedText) return;
    _lastProcessedText = asrText;

    _isolate.syncStream(
      asrText,
      stream.charDurations,
      isNewSegment,
      _currentAyahHint,
    );
  }

  void _onIsolateWordMatched(rq_legacy.WordMatchedEvent e) {
    if (_disposed || !_trackingActive || _eventCtrl.isClosed) return;
    if (e.isNeutral) return;
    if (e.wordId < 0 || e.wordId >= _surahWords.length) return;

    final word = _surahWords[e.wordId];
    if (word.surah != _targetSurah) return;
    _currentAyahHint = word.ayah;

    final WordEvaluationVerdict verdict;
    List<ReciterError>? errs;
    if (e.isRed) {
      verdict = WordEvaluationVerdict.skipped;
    } else if (_effectiveLegacyTajweed &&
        e.cleanAsr.isNotEmpty &&
        e.tajweedErrors != null &&
        e.tajweedErrors!.isNotEmpty) {
      final mapped = e.tajweedErrors!
          .map(
            (m) => _mapError(
              rq_legacy.ReciterError.fromMap(Map<String, dynamic>.from(m)),
            ),
          )
          .toList(growable: false);
      final classified = classifyYellowWordErrors(
        mapped,
        isTajweed: _isTajweed,
        tajweedConfig: _tajweedConfig,
      );
      verdict = classified.verdict;
      errs = classified.errors;
    } else {
      verdict = WordEvaluationVerdict.correct;
    }

    _eventCtrl.add(WordPlacementEvent(
      wordId: word.wordInAyah,
      surah: word.surah,
      ayah: word.ayah,
      wordInAyah: word.wordInAyah,
      generation: 0,
      isStructuralSkip: e.isRed,
      score: e.score,
      cleanAsr: e.cleanAsr,
      expectedPhonemes: word.phoneme,
      startTimestamp: 0.0,
      endTimestamp: 0.0,
      eventSeq: ++_eventSeq,
      targetEpoch: _targetEpoch,
    ));
    _eventCtrl.add(WordVerdictEvent(
      wordId: word.wordInAyah,
      surah: word.surah,
      ayah: word.ayah,
      wordInAyah: word.wordInAyah,
      generation: 0,
      revision: 0,
      isStructuralSkip: e.isRed,
      verdict: verdict,
      cleanAsr: e.cleanAsr,
      expectedPhonemes: word.phoneme,
      tajweedErrors: errs,
      eventSeq: ++_eventSeq,
      targetEpoch: _targetEpoch,
    ));
  }

  /// Calculates cumulative character offsets for each phoneme word.
  @visibleForTesting
  static List<int> calculateBoundaries(
    List<String> words, {
    bool alreadyNormalized = false,
  }) {
    final List<int> bounds = [];
    int cursor = 0;
    for (final w in words) {
      bounds.add(cursor);
      cursor += alreadyNormalized ? w.length : w.replaceAll(' ', '').length;
    }
    bounds.add(cursor);
    return bounds;
  }

  /// Whether [config] enables any rule that the offline `recite_quran`
  /// fallback evaluates (`tashkeel`, `letterSwap`, `madd`, `ghunnah`, `shaddah`).
  ///
  /// Notably excludes Qalqalah and plain-letter prolongation (`plainLetters`),
  /// which `recite_quran` does not evaluate.
  @visibleForTesting
  static bool hasAnySupportedFallbackCheck(TajweedConfig config) =>
      config.checkTashkeel ||
      config.checkLetterSwap ||
      config.checkMadd ||
      config.checkGhunnah ||
      config.checkShaddah;

  /// Returns `true` if [error] belongs to a Tajweed/pronunciation rule
  /// currently enabled in [config].
  @visibleForTesting
  static bool isErrorEnabledForConfig(
    ReciterError error,
    TajweedConfig config,
  ) {
    if (!config.isAnyCheckEnabled) return false;
    switch (error.errorType) {
      case ErrorCategory.tashkeel:
        return config.checkTashkeel;
      case ErrorCategory.normal:
        return config.checkLetterSwap;
      case ErrorCategory.tajweed:
        final ruleType = error.expectedRule?.ruleType;
        if (ruleType == null) {
          return config.checkMadd ||
              config.checkGhunnah ||
              config.checkShaddah ||
              config.checkQalqalah ||
              config.checkPlainLetters;
        }
        if (ruleType.isMadd) return config.checkMadd;
        return switch (ruleType) {
          TajweedRuleType.ghunnah => config.checkGhunnah,
          TajweedRuleType.shaddah => config.checkShaddah,
          TajweedRuleType.qalqalah => config.checkQalqalah,
          TajweedRuleType.plainLetter => config.checkPlainLetters,
          _ => config.checkMadd,
        };
    }
  }

  /// Filters [errors] produced by the legacy fallback engine down to only the
  /// rules enabled in [config].
  @visibleForTesting
  static List<ReciterError> filterTajweedErrors(
    List<ReciterError> errors,
    TajweedConfig config,
  ) {
    if (errors.isEmpty || !config.isAnyCheckEnabled) return const [];
    return errors
        .where((e) => isErrorEnabledForConfig(e, config))
        .toList(growable: false);
  }

  /// Resolves final word verdict and error list after applying [isTajweed] and
  /// [tajweedConfig] filtering to a word flagged yellow by `recite_quran`.
  ///
  /// When all detected errors belong to disabled rules, downgrades the verdict
  /// cleanly to [WordEvaluationVerdict.correct] with `errors: null` to match
  /// `quran_tarteel` primary behavior.
  @visibleForTesting
  static ({WordEvaluationVerdict verdict, List<ReciterError>? errors})
      classifyYellowWordErrors(
    List<ReciterError> mappedErrors, {
    required bool isTajweed,
    required TajweedConfig tajweedConfig,
  }) {
    if (!isTajweed || !tajweedConfig.isAnyCheckEnabled) {
      return (verdict: WordEvaluationVerdict.correct, errors: null);
    }
    final filtered = filterTajweedErrors(mappedErrors, tajweedConfig);
    if (filtered.isEmpty) {
      return (verdict: WordEvaluationVerdict.correct, errors: null);
    }
    return (verdict: WordEvaluationVerdict.tajweedWarning, errors: filtered);
  }

  static RecitationSpeed _toPrimarySpeed(rq_legacy.RecitationSpeed speed) =>
      switch (speed) {
        rq_legacy.RecitationSpeed.fast => RecitationSpeed.fast,
        rq_legacy.RecitationSpeed.slow => RecitationSpeed.slow,
        rq_legacy.RecitationSpeed.normal => RecitationSpeed.normal,
      };

  /// Maps a concrete `recite_quran` rule subclass to its canonical
  /// `quran_tarteel` rule ID and `ghunnaExpected` count via runtime type checks
  /// (never via fragile display-name substring matching).
  @visibleForTesting
  static (int ruleId, int ghunnaExpected) mapLegacyRuleId(
    rq_legacy.TajweedRule rule,
  ) =>
      switch (rule) {
        rq_legacy.NormalMaddRule() => (1, 0),
        rq_legacy.MonfaselMaddRule() => (2, 0),
        rq_legacy.MottaselMaddRule() => (3, 0),
        rq_legacy.MottaselMaddPauseRule() => (4, 0),
        rq_legacy.AaredMaddRule() => (5, 0),
        rq_legacy.LazemMaddRule() => (6, 0),
        rq_legacy.LeenMaddRule() => (7, 0),
        rq_legacy.ShaddahRule() => (9, 0),
        rq_legacy.MushaddadGhunnahRule() => (10, 2),
        rq_legacy.MaddRule(:final goldenLen) => (
            goldenLen >= 6 ? 6 : (goldenLen >= 4 ? 3 : 1),
            0,
          ),
        _ => (1, 0),
      };

  ReciterError _mapError(rq_legacy.ReciterError e) {
    final cat = switch (e.errorType) {
      rq_legacy.ErrorCategory.tajweed => ErrorCategory.tajweed,
      rq_legacy.ErrorCategory.tashkeel => ErrorCategory.tashkeel,
      rq_legacy.ErrorCategory.normal => ErrorCategory.normal,
    };
    final speech = switch (e.speechErrorType) {
      rq_legacy.SpeechErrorType.insert => SpeechErrorType.insert,
      rq_legacy.SpeechErrorType.delete => SpeechErrorType.delete,
      rq_legacy.SpeechErrorType.replace => SpeechErrorType.replace,
    };
    final dur = switch (e.durationStatus) {
      rq_legacy.TajweedDurationStatus.valid => TajweedDurationStatus.valid,
      rq_legacy.TajweedDurationStatus.underheld =>
        TajweedDurationStatus.underheld,
      rq_legacy.TajweedDurationStatus.overheld =>
        TajweedDurationStatus.overheld,
      null => null,
    };
    TajweedRule? mappedRule;
    final legacyRule = e.expectedRule;
    if (legacyRule != null) {
      final (ruleId, ghunnaExpected) = mapLegacyRuleId(legacyRule);
      mappedRule = TajweedRuleFactory.instantiateFromId(
        ruleId,
        _toPrimarySpeed(_trackerConfig.recitationSpeed),
        ghunnaExpected,
      );
    }
    return ReciterError(
      errorType: cat,
      speechErrorType: speech,
      durationStatus: dur,
      expectedPh: e.expectedPh,
      predictedPh: e.predictedPh,
      expectedRule: mappedRule,
      expectedDuration: e.expectedDuration,
      actualDuration: e.actualDuration,
    );
  }

  VoiceSearchResult _mapSearchResult(rq_legacy.VoiceSearchResult res) {
    AyahSearchMatch mapMatch(rq_legacy.AyahSearchMatch m) => AyahSearchMatch(
          surah: m.surah,
          ayah: m.ayah,
          score: m.score,
          distance: m.distance,
          wordIdx: m.uthmaniWordIdx,
          startWordIdx: m.startWordIdx,
          endWordIdx: m.endWordIdx,
          startAyah: m.startAyah,
          endAyah: m.endAyah,
        );
    return VoiceSearchResult(
      queryText: res.queryText,
      candidates: res.candidates.map(mapMatch).toList(),
      isUnique: res.isUnique,
      topMatch: res.topMatch != null ? mapMatch(res.topMatch!) : null,
    );
  }

  @override
  Future<void> destroyAsync({bool closeClient = true}) async {
    if (_disposed) return;
    _disposed = true;
    await _sherpaSub?.cancel();
    _sherpaSub = null;
    await _wordSub?.cancel();
    _wordSub = null;
    await _searchSub?.cancel();
    _searchSub = null;
    final search = _search;
    _search = null;
    if (search != null) {
      if (_searchLoadListener != null) {
        search.isIndexLoading.removeListener(_searchLoadListener!);
      }
      search.clear();
      search.dispose();
    }
    _searchLoadListener = null;
    if (_isolateStarted) {
      _isolateStarted = false;
      _isolate.stop();
    }
    _surahWords = const [];
    _repo = null;
    if (!_sherpaInitInFlight) {
      _sherpa.destroy();
    }
    await Future.wait([
      if (!_transcriptCtrl.isClosed) _transcriptCtrl.close(),
      if (!_eventCtrl.isClosed) _eventCtrl.close(),
      if (!_searchLoadingCtrl.isClosed) _searchLoadingCtrl.close(),
      if (!_searchResultCtrl.isClosed) _searchResultCtrl.close(),
      if (!_errorCtrl.isClosed) _errorCtrl.close(),
    ]);
  }

  @override
  void destroy() {
    unawaited(destroyAsync());
  }
}
