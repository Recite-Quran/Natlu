import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:quran_tarteel/quran_tarteel.dart';
import 'package:recite_quran/recite_quran.dart' as rq;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:the_great_quran/engine/recitation_engine.dart';
import 'package:the_great_quran/maglis/maglis_packet.dart';

/// Both engines with their real reference data and their real scorers. Only the
/// speech models are faked: they "hear" the reference phonemes of real ayahs.
void main() {
  late QuranRepository primaryRepo;
  late String fallbackJson;

  setUpAll(() {
    primaryRepo = QuranRepository()
      ..loadJsonString(
        _asset('quran_tarteel', 'assets/words_phonemes.json'),
      );
    fallbackJson =
        _asset('recite_quran', 'assets/model/ordered_quran_phonemes.json');
  });
  setUp(() => SharedPreferences.setMockInitialValues({}));

  rq.QuranRepository newFallbackRepo() => rq.QuranRepository(
        rq.QuranMetadataService(phonemeJsonString: fallbackJson),
      );

  test('screen, Primary and Fallback number the words of every ayah alike',
      () async {
    final screen = jsonDecode(
      File('assets/quran_words.json').readAsStringSync(),
    ) as Map<String, dynamic>;
    final fallback = newFallbackRepo();

    var ayahs = 0;
    for (var surah = 1; surah <= 114; surah++) {
      await fallback.loadSurahAsync(surah);
      final fallbackVerses = fallback.getSurah(surah);
      final verses = primaryRepo.getSurah(surah);
      expect(fallbackVerses.length, verses.length, reason: 'surah $surah');
      for (var i = 0; i < verses.length; i++) {
        final key = '$surah:${i + 1}';
        final count = verses[i].wordCount;
        expect(fallbackVerses[i].phonemeWords.length, count, reason: key);
        expect((screen[key] as List).length, count, reason: key);
        ayahs++;
      }
    }
    expect(ayahs, 6236);
  });

  group('Primary', () {
    Future<_PrimaryTake> begin(
      int surah,
      int ayah, {
      TajweedConfig tajweed = _tashkeelOnly,
    }) async {
      final session = _Session();
      final engine = TarteelRecitationEngine(
        repository: primaryRepo,
        apiKey: 'qlk_v1_test',
        initialConfig: TrackerConfig(tajweed: tajweed),
        initialTajweed: true,
        ignoreSearchPrefixes: const ['ءaعuuذuبiلaaهiمiنaشaيطaaنiرaجiiم'],
        sdk: AppSdkRunner(
          apiKey: 'qlk_v1_test',
          clientFactory: (_, _) async => _Client(_Model(session)),
        ),
      );
      addTearDown(engine.destroyAsync);
      final take = _PrimaryTake(engine, session);
      await engine.initialize();
      await engine.prepareTracker(
        surah: surah,
        ayah: ayah,
        config: TrackerConfig(
          matchingStrictness: MatchingStrictness.strict,
          enableAutoReanchor: true,
          reanchor: const ReanchorPolicy(allowBackward: false),
          tajweed: tajweed,
        ),
        isTajweed: true,
      );
      engine.setTarget(surah: surah, ayah: ayah);
      engine.transcribe(Int16List(1600));
      await _until(() => session.isHeard);
      return take;
    }

    test('scores the last word when the user stops right after it', () async {
      for (final (surah, ayah) in [(1, 7), (2, 2), (55, 1), (112, 1), (114, 1)]) {
        final words = primaryRepo.getVerse(surah, ayah).phonemeWords;
        final tokens = _tokens(words);
        final take = await begin(surah, ayah);
        for (var n = 2; n < tokens.length; n += 2) {
          take.session.hear(tokens.take(n).toList());
        }
        await _settle();
        expect(take.words.length, lessThan(words.length));

        take.session.whole = tokens;
        await take.engine.finishTake();
        await _until(() => take.words.length == words.length);
        expect(take.words, [
          for (var w = 0; w < words.length; w++) (surah, ayah, w),
        ]);
        expect(take.verdicts.toSet(), {WordEvaluationVerdict.correct});
        expect(take.errors, isEmpty);
        if (words.length > 1) {
          expect(take.session.log, ['report $surah:$ayah-$ayah', 'finish']);
        }
      }
    });

    test('hands-free finds the ayah and scores it from its first word', () async {
      final talk = _tokens(primaryRepo.getVerse(36, 40).phonemeWords);
      final opening = [
        ..._tokens(['ءaعuuذuبiلaaهiمiنaشaيطaaنiرaجiiم']),
        ..._tokens(primaryRepo.getVerse(1, 1).phonemeWords),
      ];
      for (final before in [<String>[], opening, talk]) {
        final take = await begin(2, 1);
        final anchors = <PageAnchorEvent>[];
        take.engine.onPageAnchored.listen(anchors.add);
        take.engine.armPageAnchor(
          const PageAnchorScope(
            pageNumber: 604,
            ayahs: {
              (112, 1), (112, 2), (112, 3), (112, 4), //
              (113, 1), (113, 2), (113, 3), (113, 4), (113, 5),
            },
          ),
        );
        final said = [
          ...before,
          ..._tokens(primaryRepo.getVerse(113, 1).phonemeWords),
          ..._tokens(primaryRepo.getVerse(113, 2).phonemeWords),
          ..._tokens(primaryRepo.getVerse(113, 3).phonemeWords),
        ];
        for (var n = 2; n < said.length; n += 2) {
          take.session.hear(said.take(n).toList());
        }
        take.session.hear(said);
        await _until(() => take.words.contains((113, 2, 0)));
        await _settle();
        expect(
          anchors.single,
          (surah: 113, ayah: 1, wordInAyah: 0),
          reason: 'after $before',
        );
        expect(take.words.first, (113, 1, 0));
        expect(
          take.verdicts.toSet(),
          {WordEvaluationVerdict.correct},
          reason: 'after $before: ${take.verdicts}',
        );
        expect(take.engine.isPageAnchorArmed, isFalse);
      }
    });

    test('a new take hears nothing of the finished one', () async {
      final tokens = _tokens(primaryRepo.getVerse(2, 2).phonemeWords);
      final take = await begin(2, 2);
      take.session.hear(tokens.take(tokens.length - 2).toList());
      await _settle();
      final before = take.words.length;

      take.session
        ..whole = tokens
        ..finishGate = Completer<void>();
      final finished = take.engine.finishTake();
      await _until(() => take.session.log.contains('finish'));
      take.engine.setTarget(surah: 3, ayah: 1);
      take.session.finishGate!.complete();
      await finished;
      await _settle();
      expect(take.words.length, before);
    });

    test('Qalqalah without a threshold is left out, not a failure', () async {
      final words = primaryRepo.getVerse(112, 1).phonemeWords;
      final take = await begin(112, 1, tajweed: const TajweedConfig());
      take.session.whole = _tokens(words);
      take.session.hear(_tokens(words));
      await take.engine.finishTake();
      await _until(() => take.words.length == words.length);
      await _settle();
      expect(take.errors, isEmpty);
      expect(take.rules, isNot(contains(TajweedRuleType.qalqalah)));
    });

    test('Qalqalah uses the threshold of the model once it is known', () {
      const wanted = TajweedConfig(checkQalqalah: true);
      final known = TarteelRecitationEngine.resolveTajweedConfig(wanted, 0.4);
      expect((known.checkQalqalah, known.qalqalahTau), (true, 0.4));
      expect(
        TarteelRecitationEngine.resolveTajweedConfig(wanted, null).checkQalqalah,
        isFalse,
      );
    });
  });

  group('Fallback', () {
    Future<_FallbackTake> begin(
      int surah,
      int ayah, {
      TajweedConfig tajweed = _tashkeelOnly,
    }) async {
      final model = _Sherpa();
      final engine = LegacyRecitationEngine(
        uiRepository: primaryRepo,
        initialTajweed: true,
        initialTajweedConfig: tajweed,
        sherpaEngine: model,
        legacyRepository: newFallbackRepo(),
      );
      addTearDown(engine.destroyAsync);
      final take = _FallbackTake(engine, model);
      await engine.initialize();
      await engine.prepareTracker(
        surah: surah,
        ayah: ayah,
        config: TrackerConfig(tajweed: tajweed),
        isTajweed: true,
      );
      engine.setTarget(surah: surah, ayah: ayah);
      return take;
    }

    Future<List<String>> wordsOf(int surah, int ayah) async {
      final repo = newFallbackRepo();
      await repo.loadSurahAsync(surah);
      return repo.getVerse(surah, ayah)!.phonemeWords;
    }

    test('scores the last word when the user stops right after it', () async {
      for (final (surah, ayah) in [(1, 7), (2, 2), (112, 1), (114, 1)]) {
        final words = await wordsOf(surah, ayah);
        final heard = words.join().split('');
        final take = await begin(
          surah,
          ayah,
          // Without a rule to judge, it does not wait for the whole last word.
          tajweed: _tashkeelOnly.copyWith(checkLetterSwap: true),
        );
        // The model holds back the last letters until more audio comes.
        take.model.hear(heard.take(heard.length - 3).toList());
        await _settle();
        expect(take.words.length, lessThan(words.length));

        take.model.held = heard;
        await take.engine.finishTake();
        await _until(() => take.words.length == words.length);
        expect(take.words, [
          for (var w = 0; w < words.length; w++) (surah, ayah, w),
        ]);
        expect(take.errors, isEmpty);
      }
    });

    test('hands-free finds the ayah and scores it from its first word', () async {
      final talk = await wordsOf(36, 40);
      final basmalah = await wordsOf(1, 1);
      for (final before in [<String>[], basmalah, talk]) {
        final take = await begin(2, 1);
        final anchors = <PageAnchorEvent>[];
        take.engine.onPageAnchored.listen(anchors.add);
        take.engine.armPageAnchor(
          const PageAnchorScope(
            pageNumber: 604,
            ayahs: {
              (112, 1), (112, 2), (112, 3), (112, 4), //
              (113, 1), (113, 2), (113, 3), (113, 4), (113, 5),
            },
          ),
        );
        take.model.hear([
          ...before,
          for (final ayah in [1, 2, 3]) ...await wordsOf(113, ayah),
        ].join().split(''));
        await _until(() => take.words.contains((113, 2, 0)));
        await _settle();
        expect(
          anchors.single,
          (surah: 113, ayah: 1, wordInAyah: 0),
          reason: 'after $before',
        );
        expect(take.words.first, (113, 1, 0));
        expect(
          take.verdicts.toSet(),
          {WordEvaluationVerdict.correct},
          reason: 'after $before: ${take.verdicts}',
        );
        expect(take.errors, isEmpty);
      }
    });

    test('its errors reach Maglis peers unchanged, in a few bytes', () async {
      QuranWordId.load(primaryRepo);
      final kinds = <ErrorCategory>{};
      var count = 0, bytes = 0;
      for (final (surah, ayah) in [(1, 7), (112, 1), (113, 1), (114, 4)]) {
        final words = await wordsOf(surah, ayah);
        for (final heard in [
          words.join(),
          words.join().replaceAll('\u064E', '\u0650'), // Fathah read as Kasrah
        ]) {
          final take = await begin(surah, ayah, tajweed: const TajweedConfig());
          final judged = <WordJudged>[];
          take.engine.onRecitationEvent.listen((e) {
            if (e is WordJudged && e.tajweedErrors != null) judged.add(e);
          });
          take.model.hear(heard.split(''), secondsPerToken: 0.005);
          await _settle();
          for (final word in judged) {
            MaglisPacket packet(WordJudged w) => MaglisPacket(
                type: MaglisPacketType.recitationUpdate,
                senderId: 'a',
                words: [w]);
            final wire = packet(word).pack();
            final got = MaglisPacket.unpack(wire, from: 'a')!.words.single;
            Object show(ReciterError e) => (
                  (e.errorType, e.speechErrorType, e.durationStatus),
                  e.expectedPh,
                  e.errorType == ErrorCategory.tajweed ? '' : e.predictedPh,
                  (e.expectedRule?.ruleId, e.expectedRule?.goldenLen),
                  e.expectedDuration?.toStringAsFixed(2),
                  e.actualDuration?.toStringAsFixed(2),
                );
            expect(got.tajweedErrors!.map(show), word.tajweedErrors!.map(show));
            kinds.addAll(word.tajweedErrors!.map((e) => e.errorType));
            count += word.tajweedErrors!.length;
            bytes += wire.length - 5;
          }
        }
      }
      // ignore: avoid_print
      print('WIRE fallback: $count errors, ${(bytes / count).toStringAsFixed(1)}'
          ' bytes each, kinds $kinds');
      expect(kinds, contains(ErrorCategory.tajweed));
      // It does not judge vowel marks reliably, so it reports none.
      expect(kinds, isNot(contains(ErrorCategory.tashkeel)));
    });

    test('judges Madd, Shaddah and Ghunnah but never Qalqalah', () async {
      final rules = <TajweedRuleType>{};
      for (final (surah, ayah) in [(1, 7), (112, 1), (113, 1), (114, 1), (114, 4)]) {
        final words = await wordsOf(surah, ayah);
        final take = await begin(surah, ayah, tajweed: const TajweedConfig());
        // Every sound far too short: each rule the engine knows must complain.
        take.model.hear(words.join().split(''), secondsPerToken: 0.005);
        await _until(() => take.words.length == words.length);
        rules.addAll(take.rules);
        expect(take.errors, isEmpty);
      }
      expect(rules.where((r) => r.isMadd), isNotEmpty);
      expect(
        rules,
        containsAll([TajweedRuleType.shaddah, TajweedRuleType.ghunnah]),
      );
      expect(rules, isNot(contains(TajweedRuleType.qalqalah)));
      expect(rules, isNot(contains(TajweedRuleType.plainLetter)));
    });

    test('reading earlier ayahs again never moves the cursor back', () async {
      final take = await begin(2, 2);
      take.engine.setTajweedMode(false); // only then does it re-anchor
      final placed = <(int, int)>[];
      take.engine.onRecitationEvent.listen((e) {
        if (e is WordPlaced) placed.add((e.ayah, e.wordInAyah));
      });
      final heard = [
        for (final ayah in [2, 3, 4, 5, 2, 3, 4, 5, 6]) ...await wordsOf(2, ayah),
      ];
      take.model.hear(heard.join().split(''));
      await _until(() => placed.isNotEmpty && placed.last == (6, 10));

      final wordCounts = [
        for (var ayah = 2; ayah <= 6; ayah++) (await wordsOf(2, ayah)).length,
      ];
      expect(placed, [
        for (var ayah = 2; ayah <= 6; ayah++)
          for (var w = 0; w < wordCounts[ayah - 2]; w++) (ayah, w),
      ]);
      // It did follow the second reading, so the test proves something.
      expect(take.words.length, greaterThan(placed.length));
    });

    test('only Qalqalah selected marks no word wrong', () async {
      final words = await wordsOf(112, 1);
      final take = await begin(
        112,
        1,
        tajweed: _tashkeelOnly.copyWith(
          checkTashkeel: false,
          checkQalqalah: true,
        ),
      );
      take.model.hear(words.join().split(''), secondsPerToken: 0.005);
      await _until(() => take.words.length == words.length);
      expect(take.verdicts.toSet(), {WordEvaluationVerdict.correct});
    });
  });
}

const _tashkeelOnly = TajweedConfig(
  checkMadd: false,
  checkGhunnah: false,
  checkShaddah: false,
  checkQalqalah: false,
  checkLetterSwap: false,
  checkPlainLetters: false,
);

String _asset(String package, String path) {
  final config = jsonDecode(
    File('.dart_tool/package_config.json').readAsStringSync(),
  ) as Map<String, dynamic>;
  final entry = (config['packages'] as List)
      .cast<Map<String, dynamic>>()
      .firstWhere((p) => p['name'] == package);
  final root = File('.dart_tool/package_config.json')
      .absolute
      .uri
      .resolve('${entry['rootUri']}/');
  return File.fromUri(root.resolve(path)).readAsStringSync();
}

/// The Primary model writes a long vowel as one token.
List<String> _tokens(List<String> words) => [
      for (final m in RegExp('aa|ii|uu|.').allMatches(words.join())) m[0]!,
    ];

Future<void> _settle() => Future<void>.delayed(const Duration(milliseconds: 800));

Future<void> _until(bool Function() done) async {
  final watch = Stopwatch()..start();
  while (!done()) {
    if (watch.elapsedMilliseconds > 5000) fail('Condition not reached.');
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

abstract class _Take {
  final RecitationEngine engine;
  final words = <(int, int, int)>[];
  final verdicts = <WordEvaluationVerdict>[];
  final rules = <TajweedRuleType>{};
  final errors = <Object>[];

  _Take(this.engine) {
    engine.onEngineError.listen(errors.add);
    engine.onRecitationEvent.listen((e) {
      if (e is! WordJudged) return;
      words.add((e.surah, e.ayah, e.wordInAyah));
      verdicts.add(e.verdict);
      for (final error in e.tajweedErrors ?? const <ReciterError>[]) {
        final rule = error.expectedRule?.ruleType;
        if (rule != null) rules.add(rule);
      }
    });
  }
}

class _PrimaryTake extends _Take {
  final _Session session;
  _PrimaryTake(super.engine, this.session);
}

class _FallbackTake extends _Take {
  final _Sherpa model;
  _FallbackTake(super.engine, this.model);
}

class _Sherpa implements rq.SherpaEngine {
  final _results = StreamController<rq.TranscriptionResult>.broadcast();
  int _epoch = 0;
  List<String>? held;

  /// Streams [tokens] a few at a time, as the recognizer does.
  void hear(List<String> tokens, {double secondsPerToken = 0.15}) {
    for (var n = 3; n < tokens.length; n += 3) {
      _emit(tokens.take(n).toList(), secondsPerToken);
    }
    _emit(tokens, secondsPerToken);
  }

  void _emit(List<String> tokens, double secondsPerToken) => _results.add(
        rq.TranscriptionResult(
          text: tokens.join(),
          isFinal: false,
          startTime: 0,
          tokens: tokens,
          timestamps: [
            for (var i = 0; i < tokens.length; i++) i * secondsPerToken,
          ],
          streamEpoch: _epoch,
        ),
      );

  @override
  bool transcribe(Float32List audioChunk, {bool isFinal = false}) {
    // A closed stream would refuse the audio of the next take.
    expect(isFinal, isFalse);
    final tokens = held;
    if (tokens != null) _emit(tokens, 0.15);
    return true;
  }

  @override
  Stream<rq.TranscriptionResult> get transcriptionStream => _results.stream;
  @override
  int get currentStreamEpoch => _epoch;
  @override
  bool get isInitialized => true;
  @override
  Future<void> initialize() async {}
  @override
  Future<void> preExtractAssets() async {}
  @override
  void resetBuffer() => _epoch++;
  @override
  void destroy() => _results.close();
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _names = [
  '<blk>', '|', 'a', 'i', 'u', 'aa', 'ii', 'uu', //
  'ء', 'ب', 'ت', 'ث', 'ج', 'ح', 'خ', 'د', 'ذ', 'ر', 'ز', 'س', 'ش', 'ص', 'ض',
  'ط', 'ظ', 'ع', 'غ', 'ف', 'ق', 'ك', 'ل', 'م', 'ن', 'ه', 'و', 'ي', 'ں',
];

class _Vocab implements TajweedTokens {
  @override
  final List<String> names = _names;
  @override
  int get blank => 0;
  @override
  int? get wordBar => 1;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Session implements TajweedSession {
  final _chunks = StreamController<TajweedChunk>.broadcast();
  final _events = StreamController<TajweedEvent>.broadcast();
  final log = <String>[];
  bool isHeard = false;
  List<String> whole = const [];
  Completer<void>? finishGate;
  int _index = 0;

  static TajweedDecoded _decoded(List<String> tokens, {required bool isFinal}) =>
      TajweedDecoded(
        tokens: [
          for (var i = 0; i < tokens.length; i++)
            TajweedToken(
              id: _names.indexOf(tokens[i]),
              name: tokens[i],
              firstMs: i * 120,
              peakMs: i * 120 + 40,
              lastMs: i * 120 + 80,
              confidence: 1,
            ),
        ],
        frames: const [],
        settled: tokens.length,
        isFinal: isFinal,
        wordBar: 1,
      );

  static TajweedHeads _heads(TajweedDecoded? decoded, int firstFrame) =>
      TajweedHeads(
        [
          for (final name in ['log_probs', 'attr_qalqalah'])
            TajweedHead(
              name: name,
              kind: TajweedHeadKind.values.first,
              frameMs: 40,
              frames: 8,
              classes: 3,
              values: Float32List(24),
            ),
        ],
        decoded,
        _names,
        0,
        firstFrame,
      );

  void hear(List<String> tokens) {
    final index = _index++;
    _chunks.add(
      TajweedChunk(
        index: index,
        startMs: index * 320,
        endMs: (index + 1) * 320,
        firstFrame: index * 8,
        backend: TajweedBackend(
          kind: TajweedBackendKind.values.first,
          name: 'cpu',
          stage: TajweedBackendStage.values.first,
        ),
        speech: true,
        heads: _heads(null, index * 8),
        decoded: _decoded(tokens, isFinal: false),
      ),
    );
  }

  @override
  Stream<TajweedChunk> get chunks => _chunks.stream;
  @override
  Stream<TajweedEvent> get events => _events.stream;
  @override
  Future<void> pushInt16(Int16List samples) async => isHeard = true;
  @override
  Future<void> reportRecited({
    required int surah,
    required int ayahFrom,
    required int ayahTo,
    TajweedRecitedOutcome? outcome,
    Map<int, TajweedRecitedOutcome> perAyah = const {},
  }) async =>
      log.add('report $surah:$ayahFrom-$ayahTo');
  @override
  Future<TajweedHeads> finish() async {
    log.add('finish');
    await finishGate?.future;
    return _heads(_decoded(whole, isFinal: true), 0);
  }

  @override
  Future<void> cancel() async {
    await _chunks.close();
    await _events.close();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Model implements TajweedModel {
  final TajweedSession _session;
  _Model(this._session);
  @override
  final TajweedTokens tokens = _Vocab();
  @override
  TajweedCalibration? get calibration => null;
  @override
  Future<TajweedSession> session({
    TajweedSessionOptions options = const TajweedSessionOptions(),
  }) async =>
      _session;
  @override
  Future<void> close() async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Client implements TajweedClient {
  final TajweedModel _model;
  _Client(this._model);
  @override
  Future<TajweedStorage> storage() async => _Storage();
  @override
  Future<TajweedModel> model({
    String? version,
    void Function(int done, int total)? onProgress,
  }) async =>
      _model;
  @override
  Future<void> prefetch({
    void Function(int done, int total)? onProgress,
  }) async {}
  @override
  Future<void> close() async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Storage implements TajweedStorage {
  @override
  List<TajweedStoredModel> get models => [_Stored()];
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Stored implements TajweedStoredModel {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
