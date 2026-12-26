import 'dart:async';
import 'dart:convert';
import 'dart:math' show max;
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show AssetBundle, rootBundle;
import 'package:quran_tarteel/quran_tarteel.dart';
import 'package:recite_quran/recite_quran.dart' as rq_legacy;

import 'recitation_engine.dart';
import 'word_aligner.dart';

/// The text of `recite_quran`, decoded away from the UI: its own class would
/// freeze the app for seconds on a slow phone, just when a recitation begins.
class _QuranText extends rq_legacy.QuranMetadataService {
  Map<String, dynamic>? _json;

  @override
  Map<String, dynamic>? get rawJson => _json;

  @override
  String? get datasetRiwayah => (_json?['moshaf'] as Map?)?['rewaya'] as String?;

  @override
  Future<void> loadData() async => _json ??= await compute(
    _decode,
    await rootBundle.loadString(
      'packages/recite_quran/assets/model/ordered_quran_phonemes.json',
    ),
  );

  static Map<String, dynamic> _decode(String text) =>
      jsonDecode(text) as Map<String, dynamic>;
}

/// The verses as the offline model spells them, for [VoiceSearchController].
/// The search of `recite_quran` itself finds nothing in a browser.
@visibleForTesting
class OfflineSearchText extends QuranRepository {
  static const String _assets = 'packages/recite_quran/assets/model';

  List<List<QuranVerse>>? _surahs;

  @override
  bool get isLoaded => _surahs != null;

  @override
  int get surahCount => _surahs!.length;

  @override
  List<QuranVerse> getSurah(int surah) => _surahs![surah - 1];

  @override
  Future<void> loadAsset({
    AssetBundle? bundle,
    String assetKey = '$_assets/ref_norm_ph.txt',
  }) async {
    final source = bundle ?? rootBundle;
    _surahs = await compute(_parse, (
      (await source.loadString(assetKey)).trim(),
      await source.load('$_assets/ph_index.npy'),
    ));
  }

  /// The index has a row of 7 numbers for each letter: its surah, ayah and word
  /// come first.
  static List<List<QuranVerse>> _parse((String, ByteData) data) {
    final (letters, index) = data;
    const int rowBytes = 7 * 2;
    final int header = index.lengthInBytes - letters.length * rowBytes;
    final surahs = <List<QuranVerse>>[];
    for (int i = 0; i < letters.length; i++) {
      int cell(int column) => index.getUint16(
            header + i * rowBytes + column * 2,
            Endian.little,
          );
      final (surah, ayah, word) = (cell(0), cell(1), cell(2));
      if (surah > surahs.length) surahs.add([]);
      if (ayah > surahs.last.length) {
        surahs.last.add(QuranVerse(surah: surah, ayah: ayah, phonemeWords: []));
      }
      final words = surahs.last.last.phonemeWords;
      while (words.length <= word) {
        words.add('');
      }
      words[word] += letters[i];
    }
    return surahs;
  }
}

/// Isolated legacy fallback engine — with [WordAligner] the only code in Natlu
/// that imports `recite_quran`. Connects directly to `recite_quran`'s [SherpaEngine],
/// [QuranRepository], [AsrTokenProcessor] and [WordAligner] without duplicating
/// [HighlightingController] or polling UI highlight state.
class LegacyRecitationEngine extends RecitationEngine {
  /// Exact tracker configuration copied from the reference `Natlu`
  /// (`recite_quran`) project (`AppState._trackerConfig`).
  static final rq_legacy.TrackerConfig defaultConfig =
      rq_legacy.TrackerConfig.normal(
        enableEarlyMatching: true,
        enableAutoReanchor: true,
        reanchorStallThreshold: 100,
      );

  /// The recognizer answers every chunk, in silence too, but its worker cannot
  /// tell when it died. This much audio and time without an answer means it did.
  static const int _maxUnansweredSamples = 10 * 16000;
  static const Duration _answerTimeout = Duration(seconds: 12);

  /// Silence that pushes the last word out of the model, and the time given to
  /// it and the matcher to answer.
  static const int _tailSamples = 16000;
  static const Duration _tailAnswerTime = Duration(milliseconds: 800);

  final QuranRepository uiRepository;
  final Duration _effectiveAnswerTimeout;
  final Stopwatch _sinceAnswer = Stopwatch();
  int _unansweredSamples = 0;

  /// The model does not tell a pause from a long vowel, so the loudness does.
  bool _isVoice = false;
  double _loudest = 0;

  final rq_legacy.SherpaEngine _sherpa;
  final rq_legacy.PhonemeAlignmentIsolate _isolate;
  late final rq_legacy.AsrTokenProcessor _tokenProcessor;

  rq_legacy.QuranRepository? _repo;
  final _searchText = OfflineSearchText();
  late final VoiceSearchController _search = VoiceSearchController(
    repository: _searchText,
    ignorePrefixes: const [_istiadha, 'بسملاهرحمانرحۦم'],
    useAdaptiveErrorRatio: true,
    allowSuffixFallback: true,
  );
  Future<void>? _prepareFuture;
  Future<void>? _sherpaInitFuture;
  bool _sherpaInitInFlight = false;

  final rq_legacy.TrackerConfig _trackerConfig;
  TajweedConfig _tajweedConfig;
  bool _isTajweed;
  bool _disposed = false;
  bool _isolateStarted = false;
  bool _trackingActive = false;

  int _targetSurah = 0;
  int _targetAyah = 1;
  int _currentAyahHint = 1;

  /// The furthest word reached since the target was set. `recite_quran` may
  /// re-anchor to an earlier word and has no option against it.
  int _furthestWord = -1;
  int _targetEpoch = 0;
  List<rq_legacy.ContinuousQuranWord> _surahWords = const [];

  late final PageAnchorCoordinator<rq_legacy.TranscriptionResult> _pageAnchor =
      PageAnchorCoordinator(
    wordsOf: _pageWords,
    isSound: (code) => _sounds[code] ??= rq_legacy.PhoneticSearch
        .normalizeQuery(String.fromCharCode(code))
        .isNotEmpty,
    istiadha: _istiadha,
  );
  static const String _istiadha = 'ءعۥذبلاهمنشيطانرجۦم';
  final Map<int, bool> _sounds = {};

  /// What the running stream began with before the recitation that was found.
  String _livePrefix = '';

  /// While the surah that was found is loading, the newest transcript waits.
  rq_legacy.TranscriptionResult? _heldTranscript;

  bool _expectingNewSegment = false;
  String _lastProcessedText = '';

  final _transcriptCtrl =
      StreamController<Transcript>.broadcast();
  final _eventCtrl = StreamController<EngineEvent>.broadcast();
  final _pageAnchorCtrl = StreamController<PageAnchorEvent>.broadcast(
    sync: true,
  );
  final _errorCtrl = StreamController<Object>.broadcast();

  StreamSubscription<rq_legacy.TranscriptionResult>? _sherpaSub;
  StreamSubscription<rq_legacy.WordMatchedEvent>? _wordSub;

  LegacyRecitationEngine({
    required this.uiRepository,
    rq_legacy.TrackerConfig? fallbackConfig,
    TajweedConfig initialTajweedConfig = const TajweedConfig(),
    required bool initialTajweed,
    rq_legacy.SherpaEngine? sherpaEngine,
    rq_legacy.PhonemeAlignmentIsolate? alignmentIsolate,
    rq_legacy.QuranRepository? legacyRepository,
    @visibleForTesting Duration? answerTimeout,
  })  : _effectiveAnswerTimeout = answerTimeout ?? _answerTimeout,
        _trackerConfig = fallbackConfig ?? defaultConfig,
        _tajweedConfig = initialTajweedConfig,
        _isTajweed = initialTajweed,
        _sherpa = sherpaEngine ?? rq_legacy.SherpaEngine(),
        _isolate = alignmentIsolate ?? WordAligner(),
        _repo = legacyRepository {
    _tokenProcessor = rq_legacy.AsrTokenProcessor(config: _trackerConfig);
    _sherpaSub = _sherpa.transcriptionStream.listen(
      _onSherpaTranscription,
      onError: (Object error, StackTrace _) => _reportError(error),
    );
  }

  @override
  bool get isInitialized => _sherpa.isInitialized;

  @visibleForTesting
  rq_legacy.TrackerConfig get trackerConfig => _trackerConfig;

  @visibleForTesting
  bool get isTrackingActive => _trackingActive;
  @visibleForTesting
  int get targetSurah => _targetSurah;
  @visibleForTesting
  int get targetAyah => _targetAyah;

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

  /// `recite_quran` can only follow a surah from a given word. The words of the
  /// page are compared here, and it is started at the one that was found.
  @override
  void armPageAnchor(PageAnchorScope scope) {
    if (_disposed) return;
    ++_targetEpoch; // a target still loading must not take over
    _pageAnchor.arm(scope);
    unawaited(_ensurePipelineReady().catchError(_reportError));
  }

  @override
  void cancelPageAnchor() => _pageAnchor.disarm();

  Iterable<PageWord>? _pageWords(PageAnchorScope scope) {
    final repo = _repo;
    if (repo == null || !_isolateStarted) return null;
    return [
      for (final surah in {for (final (surah, _) in scope.ayahs) surah})
        for (final w in repo.getSurahWords(surah))
          if (scope.contains(surah, w.ayah))
            (
              surah: surah,
              ayah: w.ayah,
              wordInAyah: w.wordInAyah,
              phonemes: w.phoneme,
            ),
    ];
  }

  void _searchPage(rq_legacy.TranscriptionResult res) {
    final found = _pageAnchor.evaluate(
      res,
      epoch: res.streamEpoch,
      phonemes: res.tokens.join(),
      isFinal: res.isFinal,
    );
    if (found == null) return;
    final target = found.target;
    _pageAnchorCtrl.add(target);
    final int seq = ++_targetEpoch;
    _trackingActive = true;
    // The stream always holds all of it: its last transcript is enough.
    _heldTranscript = found.replayTranscripts.last;
    unawaited(
      _applyTargetCoordinate(
        surah: target.surah,
        ayah: target.ayah,
        wordInAyah: target.wordInAyah,
        seq: seq,
        keepStream: true,
      ).then<void>((_) {
        final held = _heldTranscript;
        if (_disposed || seq != _targetEpoch || held == null) return;
        _heldTranscript = null;
        _livePrefix = found.livePrefix;
        _track(_withoutLivePrefix(held));
      }).catchError(_reportError),
    );
  }

  /// [res] without what was said before the ayah was found.
  rq_legacy.TranscriptionResult _withoutLivePrefix(
    rq_legacy.TranscriptionResult res,
  ) {
    if (_livePrefix.isEmpty) return res;
    if (!res.tokens.join().startsWith(_livePrefix)) {
      _livePrefix = '';
      return res;
    }
    int skip = 0;
    for (int chars = 0; chars < _livePrefix.length; skip++) {
      chars += res.tokens[skip].length;
    }
    return rq_legacy.TranscriptionResult(
      text: res.tokens.skip(skip).join(),
      isFinal: res.isFinal,
      startTime: res.startTime,
      tokens: res.tokens.sublist(skip),
      timestamps: res.timestamps.skip(skip).toList(),
      streamEpoch: res.streamEpoch,
    );
  }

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
    // The model takes seconds to open; its text and tracker get ready meanwhile.
    unawaited(_ensurePipelineReady().catchError((_) {}));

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
      final meta = _QuranText();
      await readQuranData(meta.loadData);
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
  void transcribe(Int16List audioChunk) {
    if (_disposed) return;
    final floatChunk = Float32List(audioChunk.length);
    double sum = 0;
    for (int i = 0; i < audioChunk.length; i++) {
      floatChunk[i] = audioChunk[i] / 32768.0;
      sum += floatChunk[i].abs();
    }
    final double level = audioChunk.isEmpty ? 0 : sum / audioChunk.length;
    _loudest = max(level, _loudest * 0.997);
    _isVoice = level > _loudest * 0.15;
    _sherpa.transcribe(floatChunk);
    if (!kIsWeb && _sherpa.isInitialized) _expectAnswer(audioChunk.length);
  }

  /// Both samples and time count, so that neither a burst of replayed audio nor
  /// a pause of the reciter looks like a dead worker.
  void _expectAnswer(int samples) {
    if (_unansweredSamples == 0) {
      _sinceAnswer
        ..reset()
        ..start();
    }
    _unansweredSamples += samples;
    if (_unansweredSamples > _maxUnansweredSamples &&
        _sinceAnswer.elapsed > _effectiveAnswerTimeout) {
      _unansweredSamples = 0;
      _reportError(TimeoutException('The offline engine stopped answering.'));
    }
  }

  void _reportError(Object error) {
    if (!_disposed && !_errorCtrl.isClosed) _errorCtrl.add(error);
  }

  @override
  void resetBuffer() {
    if (_disposed) return;
    _sherpa.resetBuffer();
    _pageAnchor.resetBuffers();
    _heldTranscript = null;
    _forgetTranscript();
  }

  void _forgetTranscript() {
    _livePrefix = '';
    _tokenProcessor.reset();
    _lastProcessedText = '';
    _expectingNewSegment = true;
  }

  /// The model decodes in strides of 480 ms, so the last word stays inside it
  /// until more audio comes: silence pushes it out. The package's own ways do
  /// not serve here. `flushThenReset` does nothing in its worker, and `isFinal`
  /// closes the stream, which takes no audio afterwards.
  @override
  Future<void> finishTake() async {
    if (_disposed || !_trackingActive || !isInitialized) return;
    if (_pageAnchor.isArmed) {
      // No ayah was found, so there is nothing to score.
      finalize();
      return;
    }
    transcribe(Int16List(_tailSamples));
    await Future<void>.delayed(_tailAnswerTime);
  }

  @override
  void setTarget({required int surah, int? ayah, int wordInAyah = 0}) {
    if (_disposed || surah < 1 || surah > 114) return;
    cancelPageAnchor();
    final int nextAyah = (ayah != null && ayah > 0) ? ayah : 1;
    final int seq = ++_targetEpoch;
    _trackingActive = true;

    if (_isolateStarted && _repo != null && _targetSurah == surah && _surahWords.isNotEmpty) {
      _jumpWithinLoadedSurah(surah, nextAyah, wordInAyah);
      return;
    }

    _surahWords = const [];
    unawaited(
      _applyTargetCoordinate(
        surah: surah,
        ayah: nextAyah,
        wordInAyah: wordInAyah,
        seq: seq,
      ).catchError(_reportError),
    );
  }

  Future<void> _applyTargetCoordinate({
    required int surah,
    required int ayah,
    required int seq,
    int wordInAyah = 0,
    bool keepStream = false,
  }) async {
    await _ensurePipelineReady();
    if (_disposed || seq != _targetEpoch) return;

    final repo = _repo;
    if (repo == null || !_isolateStarted) return;

    if (_targetSurah == surah && _surahWords.isNotEmpty) {
      _jumpWithinLoadedSurah(surah, ayah, wordInAyah, keepStream: keepStream);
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
        _globalWordIndex(repo, surah, clampedAyah, wordInAyah);

    _targetSurah = surah;
    _targetAyah = clampedAyah;
    _currentAyahHint = clampedAyah;
    _furthestWord = startGlobalWord - 1;
    _surahWords = words;

    keepStream ? _forgetTranscript() : resetBuffer();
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

  static int _globalWordIndex(
    rq_legacy.QuranRepository repo,
    int surah,
    int ayah,
    int wordInAyah,
  ) =>
      (ayah > 1 ? repo.getAyahStartGlobalIndex(surah, ayah) : 0) + wordInAyah;

  void _jumpWithinLoadedSurah(
    int surah,
    int ayah,
    int wordInAyah, {
    bool keepStream = false,
  }) {
    final repo = _repo;
    if (repo == null || !_isolateStarted) return;
    final int clampedAyah = ayah > 0 ? ayah : 1;
    final int startGlobalWord =
        _globalWordIndex(repo, surah, clampedAyah, wordInAyah);
    _targetAyah = clampedAyah;
    _currentAyahHint = clampedAyah;
    _furthestWord = startGlobalWord - 1;
    keepStream ? _forgetTranscript() : resetBuffer();
    _isolate.jumpToWord(startGlobalWord);
  }

  @override
  void finalize() {
    if (_disposed) return;
    cancelPageAnchor();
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

  @override
  Future<void> startSearch() async {
    cancelPageAnchor();
    await ensureQuranRepositoryLoaded(_searchText);
    if (_disposed) return;
    await _search.startSearch();
    _sherpa.resetBuffer();
  }

  @override
  Future<({int surah, int ayah})?> processRealtimeSearch(String text) async {
    if (!_search.isLoaded) return null;
    return _placeOf(await _search.processRealtime(text));
  }

  @override
  Future<({int surah, int ayah})?> stopSearch(String finalText) async {
    if (!_search.isLoaded) return null;
    return _placeOf(await _search.stopSearch(finalText));
  }

  static ({int surah, int ayah})? _placeOf(VoiceSearchResult? result) {
    final top = result?.topMatch;
    return top != null ? (surah: top.surah, ayah: top.ayah) : null;
  }

  @override
  void clearSearch() => _search.clear();

  void _onSherpaTranscription(rq_legacy.TranscriptionResult res) {
    if (_disposed) return;
    _unansweredSamples = 0;
    if (res.streamEpoch != _sherpa.currentStreamEpoch) return;

    if (!_transcriptCtrl.isClosed) {
      _transcriptCtrl.add(
        (text: res.text, isVoice: _isVoice, isFinal: res.isFinal),
      );
    }

    if (_pageAnchor.isArmed) {
      _searchPage(res);
    } else if (_heldTranscript != null) {
      _heldTranscript = res;
    } else {
      _track(_withoutLivePrefix(res));
    }
  }

  void _track(rq_legacy.TranscriptionResult res) {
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

    // Forward only, as Primary is set up: reading earlier words again may still
    // correct a skipped one, but never moves the cursor back or adds a mistake.
    final bool isReread = e.wordId <= _furthestWord;
    if (isReread && e.isRed) return;
    if (!isReread) _furthestWord = e.wordId;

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

    if (!isReread) {
      _eventCtrl.add(
        WordPlaced(
          surah: word.surah,
          ayah: word.ayah,
          wordInAyah: word.wordInAyah,
        ),
      );
    }
    _eventCtrl.add(
      WordJudged(
        surah: word.surah,
        ayah: word.ayah,
        wordInAyah: word.wordInAyah,
        verdict: verdict,
        tajweedErrors: errs,
      ),
    );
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
  /// fallback evaluates (`letterSwap`, `madd`, `ghunnah`, `shaddah`).
  ///
  /// Notably excludes Qalqalah and plain-letter prolongation (`plainLetters`),
  /// which `recite_quran` does not evaluate, and tashkeel, which it does not
  /// judge reliably.
  @visibleForTesting
  static bool hasAnySupportedFallbackCheck(TajweedConfig config) =>
      config.checkLetterSwap ||
      config.checkMadd ||
      config.checkGhunnah ||
      config.checkShaddah;

  /// Returns `true` if [error] belongs to a Tajweed/pronunciation rule
  /// currently enabled in [config]. Tashkeel never does, see
  /// [hasAnySupportedFallbackCheck].
  @visibleForTesting
  static bool isErrorEnabledForConfig(
    ReciterError error,
    TajweedConfig config,
  ) {
    if (!config.isAnyCheckEnabled) return false;
    switch (error.errorType) {
      case ErrorCategory.tashkeel:
        return false;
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
        // `recite_quran` sends the class name of a rule from its worker, and a
        // web release shortens class names: only the rule's own name is left.
        rq_legacy.MaddRule(:final name) when _ruleIds.containsKey(name.en) =>
          (_ruleIds[name.en]!, 0),
        rq_legacy.MaddRule(:final name) when name.en.startsWith('Mushaddad') =>
          (10, 2),
        rq_legacy.MaddRule(:final goldenLen) => (
            goldenLen >= 6 ? 6 : (goldenLen >= 4 ? 3 : 1),
            0,
          ),
        _ => (1, 0),
      };

  static final Map<String, int> _ruleIds = {
    for (final rule in const <rq_legacy.TajweedRule>[
      rq_legacy.NormalMaddRule(),
      rq_legacy.MonfaselMaddRule(),
      rq_legacy.MottaselMaddRule(),
      rq_legacy.MottaselMaddPauseRule(),
      rq_legacy.AaredMaddRule(),
      rq_legacy.LazemMaddRule(),
      rq_legacy.LeenMaddRule(),
      rq_legacy.ShaddahRule(),
    ])
      rule.name.en: mapLegacyRuleId(rule).$1,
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

  @override
  Future<void> destroyAsync({bool closeClient = true}) async {
    if (_disposed) return;
    _disposed = true;
    await _sherpaSub?.cancel();
    _sherpaSub = null;
    await _wordSub?.cancel();
    _wordSub = null;
    _search.dispose();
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
      if (!_errorCtrl.isClosed) _errorCtrl.close(),
    ]);
  }

  @override
  void destroy() {
    unawaited(destroyAsync());
  }
}
