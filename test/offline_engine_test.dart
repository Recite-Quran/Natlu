import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quran_tarteel/quran_tarteel.dart';
import 'package:recite_quran/recite_quran.dart' as rq_legacy;
import 'package:the_great_quran/core/highlighting_controller.dart';
import 'package:the_great_quran/engine/recitation_engine.dart';

class _PreloadedUiRepository extends QuranRepository {
  final Map<(int, int), int> wordCounts;

  _PreloadedUiRepository(this.wordCounts);

  @override
  bool get isLoaded => true;

  @override
  Future<void> loadAsset({
    AssetBundle? bundle,
    String assetKey = QuranRepository.bundledAssetPath,
  }) async {}
}

class _FakeSherpaEngine implements rq_legacy.SherpaEngine {
  final _ctrl = StreamController<rq_legacy.TranscriptionResult>.broadcast();
  bool _initialized = false;
  int _epoch = 0;

  @override
  String? get assetOverrideDir => null;

  @override
  int get currentStreamEpoch => _epoch;

  @override
  bool get isInitialized => _initialized;

  @override
  Stream<rq_legacy.TranscriptionResult> get transcriptionStream => _ctrl.stream;

  @override
  Future<bool> isModelCached() async => true;

  @override
  Future<void> preExtractAssets() async {}

  @override
  Future<void> initialize() async {
    _initialized = true;
  }

  @override
  bool transcribe(Float32List audioChunk, {bool isFinal = false}) => true;

  @override
  void resetBuffer() {
    _epoch++;
  }

  @override
  void flushThenReset() {
    // Reproduces recite_quran IO bug where flushThenReset increments
    // currentStreamEpoch without incrementing the worker's streamEpoch.
    _epoch++;
  }

  void emitTokens(
    List<String> tokens, {
    bool isFinal = false,
    int? overrideEpoch,
  }) {
    final epoch = overrideEpoch ?? _epoch;
    final timestamps = List<double>.generate(
      tokens.length,
      (i) => (i + 1) * 0.12,
    );
    _ctrl.add(
      rq_legacy.TranscriptionResult(
        text: tokens.join(''),
        isFinal: isFinal,
        startTime: DateTime.now().millisecondsSinceEpoch,
        tokens: tokens,
        timestamps: timestamps,
        streamEpoch: epoch,
      ),
    );
  }

  @override
  void destroy() {
    _initialized = false;
    _ctrl.close();
  }
}

Future<void> _pumpUntil(
  bool Function() predicate, {
  Duration timeout = const Duration(seconds: 4),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!predicate()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('Timed out waiting for condition.');
    }
    await Future<void>.delayed(const Duration(milliseconds: 15));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final samplePhonemeJson = jsonEncode({
    'verses': {
      '1:1': {
        'aya_text': 'بِسْمِ اللَّهِ الرَّحْمَنِ الرَّحِيمِ',
        'aya_phonemes_list': ['بسم', 'الله', 'رحمان', 'رحيم'],
      },
      '1:2': {
        'aya_text': 'الْحَمْدُ لِلَّهِ رَبِّ الْعَالَمِينَ',
        'aya_phonemes_list': ['حمد', 'لله', 'رب', 'عالمين'],
      },
      '1:3': {
        'aya_text': 'الرَّحْمَنِ الرَّحِيمِ',
        'aya_phonemes_list': ['رحمان', 'رحيم'],
      },
    },
  });

  LegacyRecitationEngine createEngine({
    required _FakeSherpaEngine sherpa,
    required List<WordJudged> emitted,
    Duration? answerTimeout,
  }) {
    final uiRepo = _PreloadedUiRepository({
      (1, 1): 4,
      (1, 2): 4,
      (1, 3): 2,
    });
    final legacyRepo = rq_legacy.QuranRepository(
      rq_legacy.QuranMetadataService(phonemeJsonString: samplePhonemeJson),
    );
    final engine = LegacyRecitationEngine(
      uiRepository: uiRepo,
      initialTajweed: false,
      sherpaEngine: sherpa,
      legacyRepository: legacyRepo,
      answerTimeout: answerTimeout,
    );
    engine.onRecitationEvent.listen((e) {
      if (e is WordJudged) emitted.add(e);
    });
    return engine;
  }

  test('continues matching across ayah 1 -> ayah 2 -> ayah 3 continuously', () async {
    final sherpa = _FakeSherpaEngine();
    final emitted = <WordJudged>[];
    final engine = createEngine(sherpa: sherpa, emitted: emitted);
    final uiCtrl = HighlightingController(initialSurah: 1, initialAyah: 1);

    try {
      await engine.initialize();
      await engine.prepareTracker(
        surah: 1,
        ayah: 1,
        config: const TrackerConfig(),
        isTajweed: false,
      );
      engine.setTarget(surah: 1, ayah: 1);

      final allTokens = <String>[
        'ب', 'س', 'م', 'ا', 'ل', 'ل', 'ه', 'ر', 'ح', 'م', 'ا', 'ن', 'ر', 'ح', 'ي', 'م',
        'ح', 'م', 'د', 'ل', 'ل', 'ه', 'ر', 'ب', 'ع', 'ا', 'ل', 'م', 'ي', 'ن',
        'ر', 'ح', 'م', 'ا', 'ن', 'ر', 'ح', 'ي', 'م',
      ];
      for (int end = 4; end <= allTokens.length; end += 3) {
        sherpa.emitTokens(allTokens.sublist(0, end));
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      sherpa.emitTokens(allTokens, isFinal: true);

      await _pumpUntil(() => emitted.length >= 10);

      for (final e in emitted) {
        final wc = e.ayah == 3 ? 2 : 4;
        final next = e.ayah < 3 ? (1, e.ayah + 1) : null;
        uiCtrl.applyWordPlacement(
          WordPlaced(
            surah: e.surah,
            ayah: e.ayah,
            wordInAyah: e.wordInAyah,
          ),
          ayahWordCount: wc,
          nextAyah: next,
        );
        uiCtrl.applyWordVerdict(e);
      }

      expect(
        emitted.map((e) => (e.ayah, e.wordInAyah)).toList(),
        equals([
          (1, 0), (1, 1), (1, 2), (1, 3),
          (2, 0), (2, 1), (2, 2), (2, 3),
          (3, 0), (3, 1),
        ]),
      );
      expect(uiCtrl.isWordRead(1, 0, surah: 1), isTrue);
      expect(uiCtrl.isWordRead(2, 0, surah: 1), isTrue);
      expect(uiCtrl.isWordRead(3, 0, surah: 1), isTrue);
    } finally {
      uiCtrl.dispose();
      engine.destroy();
    }
  });

  test('a finished take does not mix with the next one', () async {
    final sherpa = _FakeSherpaEngine();
    final emitted = <WordJudged>[];
    final engine = createEngine(sherpa: sherpa, emitted: emitted);

    try {
      await engine.initialize();
      await engine.prepareTracker(
        surah: 1,
        ayah: 1,
        config: const TrackerConfig(),
        isTajweed: false,
      );
      engine.setTarget(surah: 1, ayah: 1);

      final ayah1Tokens = ['ب', 'س', 'م', 'ا', 'ل', 'ل', 'ه', 'ر', 'ح', 'م', 'ا', 'ن', 'ر', 'ح', 'ي', 'م'];
      sherpa.emitTokens(ayah1Tokens, isFinal: true);
      await _pumpUntil(() => emitted.length >= 4);

      final epochBeforeStop = sherpa.currentStreamEpoch;
      unawaited(engine.finishTake());
      expect(sherpa.currentStreamEpoch, epochBeforeStop);

      emitted.clear();
      engine.setTarget(surah: 1, ayah: 2);
      final epochAfterStart = sherpa.currentStreamEpoch;

      final ayah2Tokens = ['ح', 'م', 'د', 'ل', 'ل', 'ه', 'ر', 'ب', 'ع', 'ا', 'ل', 'م', 'ي', 'ن'];
      // Stale chunk from prior epoch must be rejected; current epoch must match.
      sherpa.emitTokens(ayah1Tokens, overrideEpoch: epochAfterStart - 1);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(emitted, isEmpty);

      sherpa.emitTokens(ayah2Tokens, isFinal: true, overrideEpoch: epochAfterStart);
      await _pumpUntil(() => emitted.length >= 4);

      expect(
        emitted.map((e) => (e.ayah, e.wordInAyah)).toList(),
        equals([(2, 0), (2, 1), (2, 2), (2, 3)]),
      );
    } finally {
      engine.destroy();
    }
  });

  test('Voice Search understands what the offline model writes', () async {
    final text = OfflineSearchText();
    await text.loadAsset();
    expect(text.surahCount, 114);
    final search = VoiceSearchController(repository: text);
    await search.preloadIndex();
    final found = await search.stopSearch('وَهَلءَتَااكَحَدِۦۦثُمُۥۥسَاا');
    expect((found?.topMatch?.surah, found?.topMatch?.ayah), (20, 9));
    search.dispose();
  });

  test('finalize (Voice Search) does not lock future setTarget tracking', () async {
    final sherpa = _FakeSherpaEngine();
    final emitted = <WordJudged>[];
    final engine = createEngine(sherpa: sherpa, emitted: emitted);

    try {
      await engine.initialize();
      await engine.prepareTracker(
        surah: 1,
        ayah: 1,
        config: const TrackerConfig(),
        isTajweed: false,
      );

      engine.finalize();
      expect(engine.isTrackingActive, isFalse);

      // Any speech during voice search (while finalized) must not emit word matches.
      sherpa.emitTokens(['ب', 'س', 'م', 'ا', 'ل', 'ل', 'ه']);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(emitted, isEmpty);

      // Next setTarget must re-activate tracking cleanly.
      engine.setTarget(surah: 1, ayah: 1);
      expect(engine.isTrackingActive, isTrue);

      sherpa.emitTokens(
        ['ب', 'س', 'م', 'ا', 'ل', 'ل', 'ه', 'ر', 'ح', 'م', 'ا', 'ن', 'ر', 'ح', 'ي', 'م'],
        isFinal: true,
      );
      await _pumpUntil(() => emitted.length >= 4);
      expect(emitted.map((e) => (e.ayah, e.wordInAyah)), equals([(1, 0), (1, 1), (1, 2), (1, 3)]));
    } finally {
      engine.destroy();
    }
  });

  test('re-targeting an already recited ayah re-emits all word events cleanly', () async {
    final sherpa = _FakeSherpaEngine();
    final emitted = <WordJudged>[];
    final engine = createEngine(sherpa: sherpa, emitted: emitted);

    try {
      await engine.initialize();
      await engine.prepareTracker(
        surah: 1,
        ayah: 1,
        config: const TrackerConfig(),
        isTajweed: false,
      );
      engine.setTarget(surah: 1, ayah: 1);

      final ayah1Tokens = ['ب', 'س', 'م', 'ا', 'ل', 'ل', 'ه', 'ر', 'ح', 'م', 'ا', 'ن', 'ر', 'ح', 'ي', 'م'];
      sherpa.emitTokens(ayah1Tokens, isFinal: true);
      await _pumpUntil(() => emitted.length >= 4);

      emitted.clear();
      engine.setTarget(surah: 1, ayah: 1);
      sherpa.emitTokens(ayah1Tokens, isFinal: true);
      await _pumpUntil(() => emitted.length >= 4);

      expect(emitted.map((e) => (e.ayah, e.wordInAyah)), equals([(1, 0), (1, 1), (1, 2), (1, 3)]));
    } finally {
      engine.destroy();
    }
  });

  test('uses exact reference Natlu config and stays isolated from primary config updates', () async {
    final sherpa = _FakeSherpaEngine();
    final engine = createEngine(sherpa: sherpa, emitted: []);

    try {
      expect(engine.trackerConfig.recitationSpeed, rq_legacy.RecitationSpeed.normal);
      expect(engine.trackerConfig.matchingStrictness, rq_legacy.MatchingStrictness.normal);
      expect(engine.trackerConfig.enableEarlyMatching, isTrue);
      expect(engine.trackerConfig.enableAutoReanchor, isTrue);
      expect(engine.trackerConfig.reanchorStallThreshold, 100);

      // Updating with primary-engine config (e.g., strict/fast/different threshold)
      // must NOT overwrite fallback's reference calibration.
      await engine.initialize();
      await engine.prepareTracker(
        surah: 1,
        ayah: 1,
        config: const TrackerConfig(
          recitationSpeed: RecitationSpeed.fast,
          matchingStrictness: MatchingStrictness.strict,
          enableAutoReanchor: false,
          reanchorStallThreshold: 40,
        ),
        isTajweed: true,
      );
      engine.updateConfig(
        const TrackerConfig(
          recitationSpeed: RecitationSpeed.fast,
          matchingStrictness: MatchingStrictness.strict,
          enableAutoReanchor: false,
          reanchorStallThreshold: 25,
        ),
      );

      expect(engine.trackerConfig.recitationSpeed, rq_legacy.RecitationSpeed.normal);
      expect(engine.trackerConfig.matchingStrictness, rq_legacy.MatchingStrictness.normal);
      expect(engine.trackerConfig.enableEarlyMatching, isTrue);
      expect(engine.trackerConfig.enableAutoReanchor, isTrue);
      expect(engine.trackerConfig.reanchorStallThreshold, 100);
    } finally {
      engine.destroy();
    }
  });

  group('Dead worker', () {
    Future<(_FakeSherpaEngine, LegacyRecitationEngine, List<Object>)> open() async {
      final sherpa = _FakeSherpaEngine();
      final engine = createEngine(
        sherpa: sherpa,
        emitted: [],
        answerTimeout: const Duration(milliseconds: 40),
      );
      final errors = <Object>[];
      engine.onEngineError.listen(errors.add);
      addTearDown(engine.destroyAsync);
      await engine.initialize();
      return (sherpa, engine, errors);
    }

    final second = Int16List(16000);
    Future<void> pause() =>
        Future<void>.delayed(const Duration(milliseconds: 60));

    test('is reported once audio stays unanswered', () async {
      final (_, engine, errors) = await open();
      for (var i = 0; i < 8; i++) {
        engine.transcribe(second);
      }
      engine.finalize(); // a new take does not hide it
      await pause();
      for (var i = 0; i < 4; i++) {
        engine.transcribe(second);
      }
      await pause();
      expect(errors.single, isA<TimeoutException>());
    });

    test('is not suspected while it answers, in silence and late too', () async {
      final (sherpa, engine, errors) = await open();
      for (var i = 0; i < 6; i++) {
        for (var j = 0; j < 5; j++) {
          engine.transcribe(second);
        }
        sherpa.emitTokens([], overrideEpoch: -1);
        await pause();
      }
      expect(errors, isEmpty);
    });

    test('is not suspected for a burst of replayed audio or a pause', () async {
      final (sherpa, engine, errors) = await open();
      for (var i = 0; i < 16; i++) {
        engine.transcribe(second);
      }
      sherpa.emitTokens([]);
      await pause();
      engine.transcribe(second);
      await pause();
      engine.transcribe(second);
      await pause();
      expect(errors, isEmpty);
    });
  });
}
