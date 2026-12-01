import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:quran_tarteel/quran_tarteel.dart';
import 'package:recite_quran/recite_quran.dart' as rq_legacy;

import 'recitation_engine.dart';

/// Isolated legacy fallback engine — the ONLY file in Natlu that imports
/// `recite_quran`. Emits the same `WordMatchedEvent`, `AutoReanchorEvent`, and
/// `VoiceSearchResult` streams as [TarteelRecitationEngine].
class LegacyRecitationEngine implements RecitationEngine {
  final QuranRepository uiRepository;

  final rq_legacy.SherpaEngine _sherpa = rq_legacy.SherpaEngine();
  rq_legacy.QuranRepository? _repo;
  rq_legacy.HighlightingController? _ctrl;
  rq_legacy.VoiceSearchController? _search;

  TrackerConfig _config;
  TajweedConfig _tajweedConfig = const TajweedConfig();
  bool _disposed = false;

  final _transcriptCtrl = StreamController<({String text, bool isFinal})>.broadcast();
  final _wordCtrl = StreamController<WordMatchedEvent>.broadcast();
  final _reanchorCtrl = StreamController<AutoReanchorEvent>.broadcast();
  final _searchLoadingCtrl = StreamController<bool>.broadcast();
  final _searchResultCtrl = StreamController<VoiceSearchResult?>.broadcast();
  final _errorCtrl = StreamController<Object>.broadcast();

  StreamSubscription<rq_legacy.TranscriptionResult>? _sherpaSub;
  StreamSubscription<rq_legacy.VoiceSearchResult>? _searchSub;
  VoidCallback? _ctrlListener;
  VoidCallback? _ayahListener;
  VoidCallback? _searchLoadListener;

  int? _lastEmittedAyah;
  final Map<int, int> _lastWordStatus = {};
  VoiceSearchResult? _currentSearchResult;

  LegacyRecitationEngine({
    required this.uiRepository,
    required TrackerConfig initialConfig,
    required bool initialTajweed,
  }) : _config = initialConfig {
    _sherpaSub = _sherpa.transcriptionStream.listen(
      (res) {
        if (!res.isFinal && res.streamEpoch != _sherpa.currentStreamEpoch) return;
        if (!_transcriptCtrl.isClosed) {
          _transcriptCtrl.add((text: res.text, isFinal: res.isFinal));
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
  bool get isInitialized => _sherpa.isInitialized;
  @override
  TajweedSharing? get sharing => null;
  @override
  TajweedConfig get tajweedConfig => _tajweedConfig;
  @override
  int get targetSurah => _ctrl?.targetSurah ?? 1;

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
  Stream<Object> get onEngineError => _errorCtrl.stream;
  @override
  VoiceSearchResult? get currentSearchResult => _currentSearchResult;

  @override
  Future<bool> isModelCached() => _sherpa.isModelCached();

  @override
  Future<void> initialize({
    void Function(int done, int total)? onDownloadProgress,
  }) async {
    await _sherpa.initialize();
  }

  @override
  Future<void> prepareTracker({
    int? surah,
    int? ayah,
    required TrackerConfig config,
    required bool isTajweed,
  }) async {
    _config = config;
    if (!uiRepository.isLoaded) await uiRepository.loadAsset();
    if (_ctrl == null) {
      final meta = rq_legacy.QuranMetadataService();
      await meta.loadData();
      if (_disposed) return;
      final repo = rq_legacy.QuranRepository(meta);
      _repo = repo;

      final ctrl = rq_legacy.HighlightingController(
        repository: repo,
        engine: _sherpa,
        isTajweed: isTajweed,
        config: _toLegacyConfig(config),
      );
      _ctrl = ctrl;
      _ctrlListener = _emitDiffs;
      _ayahListener = _emitAyahChange;
      ctrl.addListener(_ctrlListener!);
      ctrl.activeAyah.addListener(_ayahListener!);

      if (surah != null && surah > 0) {
        await setTargetSurah(surah);
        if (ayah != null && ayah > 0) {
          setTargetAyah(surah, ayah);
        }
      }
    } else {
      _ctrl!.updateConfig(_toLegacyConfig(config));
      _ctrl!.setTajweedMode(isTajweed);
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
  void resetBuffer() => _sherpa.resetBuffer();

  @override
  void flushThenReset() => _sherpa.flushThenReset();

  @override
  Future<void> setTargetSurah(
    int surah, {
    bool preserveOtherSurahStates = false,
    bool clearTargetSurah = true,
  }) async {
    final ctrl = _ctrl;
    if (ctrl == null) return;
    if (!preserveOtherSurahStates) {
      _lastWordStatus.clear();
    } else if (clearTargetSurah) {
      _lastWordStatus.removeWhere(
        (k, _) => QuranCoordinate.unpackWordKey(k).$1 == surah,
      );
    }
    await ctrl.setTargetSurah(
      surah,
      preserveOtherSurahStates: preserveOtherSurahStates,
      clearTargetSurah: clearTargetSurah,
    );
  }

  @override
  void setTargetAyah(int surah, int ayah) {
    _lastEmittedAyah = ayah;
    _ctrl?.setManualAyah(surah, ayah);
  }

  @override
  void jumpToWord(int globalWordIndex) {
    if (!uiRepository.isLoaded) return;
    final words = uiRepository.getSurahWords(targetSurah);
    if (globalWordIndex >= 0 && globalWordIndex < words.length) {
      setTargetAyah(targetSurah, words[globalWordIndex].ayah);
    }
  }

  @override
  void resetTracker() {
    _lastWordStatus.clear();
    _ctrl?.reset();
  }

  @override
  void resumeTracking(int surah, int ayah) {
    _lastEmittedAyah = ayah;
    _lastWordStatus.removeWhere((k, _) {
      final (s, a, _) = QuranCoordinate.unpackWordKey(k);
      return s == surah && a >= ayah;
    });
    _ctrl?.resumeTracking();
  }

  @override
  void finalize() => _ctrl?.finalize();

  @override
  void updateConfig(TrackerConfig config) {
    _config = config;
    _ctrl?.updateConfig(_toLegacyConfig(config));
  }

  @override
  void updateTajweedConfig(TajweedConfig config) {
    _tajweedConfig = config;
  }

  @override
  void setTajweedMode(bool active) {
    _ctrl?.setTajweedMode(active);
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
  Future<void> startSearch() => _ensureSearch().startSearch();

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

  void _emitAyahChange() {
    final ctrl = _ctrl;
    if (ctrl == null || _reanchorCtrl.isClosed) return;
    final s = ctrl.targetSurah;
    final a = ctrl.activeAyah.value;
    if (s == 0 || a == null || a <= 0 || a == _lastEmittedAyah) return;
    _lastEmittedAyah = a;
    _reanchorCtrl.add(AutoReanchorEvent(
      previousWordIndex: 0,
      newWordIndex: 0,
      surah: s,
      ayah: a,
      wordInAyah: 0,
      editDistance: 0,
      probeOffset: 0,
    ));
  }

  void _emitDiffs() {
    final ctrl = _ctrl;
    if (ctrl == null || _wordCtrl.isClosed) return;
    final s = ctrl.targetSurah;
    final curAyah = ctrl.activeAyah.value;
    if (s == 0 || curAyah == null || curAyah <= 0) return;

    final int prev = _lastEmittedAyah ?? curAyah;
    final int startAyah = (prev <= curAyah && (curAyah - prev) <= 20)
        ? math.min(prev, math.max(1, curAyah - 1))
        : math.max(1, curAyah - 1);
    for (int a = startAyah; a <= curAyah; a++) {
      _emitAyahDiffs(ctrl, s, a);
    }
    if (prev > curAyah) {
      _emitAyahDiffs(ctrl, s, prev);
    }
  }

  void _emitAyahDiffs(
    rq_legacy.HighlightingController ctrl,
    int surah,
    int ayah,
  ) {
    final count =
        uiRepository.isLoaded ? uiRepository.getAyahWordCount(surah, ayah) : 0;
    for (int w0 = 0; w0 < count; w0++) {
      final int status;
      final WordEvaluationVerdict verdict;
      if (ctrl.isWordRed(ayah, w0, surah: surah)) {
        status = 3;
        verdict = WordEvaluationVerdict.skipped;
      } else if (ctrl.isWordYellow(ayah, w0, surah: surah)) {
        status = 2;
        verdict = WordEvaluationVerdict.tajweedWarning;
      } else if (ctrl.isWordGreen(ayah, w0, surah: surah)) {
        status = 1;
        verdict = WordEvaluationVerdict.correct;
      } else {
        continue;
      }

      final key = QuranCoordinate.packWordKey(surah, ayah, w0);
      if (_lastWordStatus[key] == status) continue;
      _lastWordStatus[key] = status;

      final errs = status == 2
          ? ctrl.getWordErrors(ayah, w0, surah: surah)?.map(_mapError).toList()
          : null;
      _wordCtrl.add(WordMatchedEvent(
        wordId: w0,
        surah: surah,
        ayah: ayah,
        wordInAyah: w0,
        verdict: verdict,
        score: 1.0,
        cleanAsr: '',
        tajweedErrors: errs,
      ));
    }
  }

  rq_legacy.TrackerConfig _toLegacyConfig(TrackerConfig c) =>
      rq_legacy.TrackerConfig(
        recitationSpeed: switch (c.recitationSpeed) {
          RecitationSpeed.fast => rq_legacy.RecitationSpeed.fast,
          RecitationSpeed.slow => rq_legacy.RecitationSpeed.slow,
          RecitationSpeed.normal => rq_legacy.RecitationSpeed.normal,
        },
        matchingStrictness: switch (c.matchingStrictness) {
          MatchingStrictness.easy => rq_legacy.MatchingStrictness.easy,
          MatchingStrictness.hard => rq_legacy.MatchingStrictness.hard,
          MatchingStrictness.normal => rq_legacy.MatchingStrictness.normal,
        },
        enableAutoReanchor: c.enableAutoReanchor,
        reanchorStallThreshold: c.reanchorStallThreshold,
      );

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
      rq_legacy.TajweedDurationStatus.underheld => TajweedDurationStatus.underheld,
      rq_legacy.TajweedDurationStatus.overheld => TajweedDurationStatus.overheld,
      null => null,
    };
    TajweedRule? mappedRule;
    final legacyRule = e.expectedRule;
    if (legacyRule != null) {
      final en = legacyRule.name.en.toLowerCase();
      final int ruleId;
      if (legacyRule is rq_legacy.ShaddahRule) {
        ruleId = 9;
      } else if (legacyRule is rq_legacy.MushaddadGhunnahRule) {
        ruleId = 10;
      } else if (en.contains('qalqalah')) {
        ruleId = 8;
      } else if (en.contains('lazem')) {
        ruleId = 6;
      } else if (en.contains('monfasel')) {
        ruleId = 2;
      } else if (en.contains('mottasel')) {
        ruleId = 3;
      } else if (en.contains('aared')) {
        ruleId = 5;
      } else if (en.contains('leen')) {
        ruleId = 7;
      } else {
        ruleId = 1;
      }
      mappedRule = TajweedRuleFactory.instantiateFromId(
        ruleId,
        legacyRule.goldenLen,
        _config.recitationSpeed,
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
  void destroy() {
    if (_disposed) return;
    _disposed = true;
    unawaited(_sherpaSub?.cancel());
    _sherpaSub = null;
    unawaited(_searchSub?.cancel());
    _searchSub = null;
    if (_search != null && _searchLoadListener != null) {
      _search!.isIndexLoading.removeListener(_searchLoadListener!);
    }
    _search?.clear();
    _search = null;
    if (_ctrl != null) {
      if (_ctrlListener != null) _ctrl!.removeListener(_ctrlListener!);
      if (_ayahListener != null) _ctrl!.activeAyah.removeListener(_ayahListener!);
      _ctrl!.dispose();
      _ctrl = null;
    }
    _repo = null;
    _sherpa.destroy();
    unawaited(_transcriptCtrl.close());
    unawaited(_wordCtrl.close());
    unawaited(_reanchorCtrl.close());
    unawaited(_searchLoadingCtrl.close());
    unawaited(_searchResultCtrl.close());
    unawaited(_errorCtrl.close());
  }
}
