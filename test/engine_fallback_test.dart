import 'dart:async';
import 'dart:io';
import 'dart:math' show Random;
import 'dart:typed_data';

import 'package:flutter/services.dart' show AssetBundle, rootBundle;
import 'package:flutter_test/flutter_test.dart';
import 'package:quran_tarteel/quran_tarteel.dart';
import 'package:recite_quran/recite_quran.dart' as rq_legacy;
import 'package:the_great_quran/engine/recitation_engine.dart';

class _FakeEngine extends RecitationEngine {
  bool cached;
  Object? initError;
  Object? verifyError;
  Object? prepareError;
  Object? searchError;
  Future<void> Function()? onFinish;
  Completer<void>? initGate;
  Completer<void>? cacheGate;
  Completer<void>? destroyGate;

  bool initialized = false;
  bool destroyed = false;
  int searches = 0;
  int initCalls = 0;
  int cacheChecks = 0;
  int purges = 0;
  int verifies = 0;
  TrackerConfig? config;
  ({int surah, int ayah, int word})? target;

  /// Set by [_App]: the real engines both need the Quran text to track.
  late QuranRepository repository;

  final List<PageAnchorScope> armed = [];

  /// First sample of every chunk received, to follow audio across engines.
  final List<int> heard = [];

  final _transcripts =
      StreamController<({String text, bool isFinal})>.broadcast(sync: true);
  final _events = StreamController<EngineEvent>.broadcast(sync: true);
  // ignore: close_sinks
  final _searchLoading = StreamController<bool>.broadcast();
  // ignore: close_sinks
  final _searchResults = StreamController<VoiceSearchResult?>.broadcast();
  final _errors = StreamController<Object>.broadcast(sync: true);

  _FakeEngine({
    this.cached = true,
    this.initError,
    this.verifyError,
    this.prepareError,
    this.searchError,
    this.initGate,
    this.cacheGate,
    this.destroyGate,
  });

  void fail(Object error) => _errors.add(error);
  void say(String text) => _transcripts.add((text: text, isFinal: false));
  void place(int surah, int ayah, int word) =>
      _events.add(WordPlaced(surah: surah, ayah: ayah, wordInAyah: word));

  @override
  bool get isInitialized => initialized && !destroyed;
  @override
  Stream<({String text, bool isFinal})> get onTranscript => _transcripts.stream;
  @override
  Stream<EngineEvent> get onRecitationEvent => _events.stream;
  @override
  Stream<PageAnchorEvent> get onPageAnchored => const Stream.empty();
  @override
  Stream<bool> get onSearchLoadingChanged => _searchLoading.stream;
  @override
  Stream<VoiceSearchResult?> get onSearchResult => _searchResults.stream;
  @override
  Stream<Object> get onEngineError => _errors.stream;
  @override
  VoiceSearchResult? get currentSearchResult => null;
  @override
  bool get isPageAnchorArmed => false;
  @override
  void armPageAnchor(PageAnchorScope scope) => armed.add(scope);
  @override
  void cancelPageAnchor() {}

  @override
  Future<bool> isModelCached() async {
    cacheChecks++;
    await cacheGate?.future;
    return cached;
  }

  @override
  Future<void> removeCachedModels() async {
    purges++;
    cached = false;
  }

  @override
  Future<void> initialize({
    void Function(int done, int total)? onDownloadProgress,
  }) async {
    initCalls++;
    onDownloadProgress?.call(1, 2);
    await initGate?.future;
    if (initError != null) throw initError!;
    cached = true;
    initialized = true;
  }

  @override
  Future<void> cancelPendingDownload() async => initGate?.completeError(
    const TajweedError(TajweedErrorCode.cancelled, 'cancelled'),
  );

  @override
  Future<void> verify() async {
    verifies++;
    if (verifyError != null) throw verifyError!;
  }

  @override
  Future<void> prepareTracker({
    int? surah,
    int? ayah,
    required TrackerConfig config,
    required bool isTajweed,
  }) async {
    await ensureQuranRepositoryLoaded(repository);
    if (prepareError != null) throw prepareError!;
    this.config = config;
  }

  @override
  void transcribe(Int16List audioChunk) =>
      heard.add(audioChunk.first);
  @override
  void resetBuffer() {}
  @override
  Future<void> finishTake() async => onFinish?.call();
  @override
  void setTarget({required int surah, int? ayah, int wordInAyah = 0}) =>
      target = (surah: surah, ayah: ayah ?? 1, word: wordInAyah);
  @override
  void finalize() {}
  @override
  void updateConfig(TrackerConfig config) => this.config = config;
  @override
  void updateTajweedConfig(TajweedConfig config) =>
      this.config = this.config?.copyWith(tajweed: config);
  @override
  void setTajweedMode(bool active) {}
  @override
  Future<void> startSearch() async {
    if (searchError != null) throw searchError!;
    searches++;
  }

  @override
  Future<({int surah, int ayah})?> processRealtimeSearch(String text) async =>
      null;
  @override
  Future<({int surah, int ayah})?> stopSearch(String finalText) async => null;
  @override
  void clearSearch() {}

  @override
  Future<void> destroyAsync({bool closeClient = true}) async {
    destroyed = true;
    await destroyGate?.future;
  }

  @override
  void destroy() => unawaited(destroyAsync());
}

/// The Quran text of the app, which can be unreadable for a while.
class _FakeRepository extends QuranRepository {
  bool readable = true;
  bool _loaded = false;

  @override
  bool get isLoaded => _loaded;

  @override
  Future<void> loadAsset({
    AssetBundle? bundle,
    String assetKey = QuranRepository.bundledAssetPath,
  }) async {
    if (!readable) throw StateError('Unable to load asset');
    _loaded = true;
  }
}

/// The app around the engine: counts what is built, asked and reported.
class _App {
  final repository = _FakeRepository();
  final List<_FakeEngine> primaries = [];
  final List<_FakeEngine> fallbacks = [];
  final List<Object> errors = [];
  final List<PageAnchorEvent> anchors = [];
  final List<String> transcripts = [];
  bool online = true;
  bool capturing = false;
  bool consent = true;
  int prompts = 0;
  DateTime now = DateTime(2026, 12, 1);
  late final FallbackRecitationEngine engine;

  _App({
    required _FakeEngine Function(int build) primary,
    _FakeEngine Function(int build)? fallback,
    bool hasBundledFallback = true,
    String apiKey = 'key',
    Duration headStart = const Duration(milliseconds: 40),
    Duration answerLimit = const Duration(milliseconds: 80),
    Duration loadTimeout = const Duration(seconds: 5),
  }) {
    engine = FallbackRecitationEngine(
      repository: repository,
      apiKey: apiKey,
      initialConfig: const TrackerConfig(),
      initialTajweed: true,
      hasBundledFallback: hasBundledFallback,
      primaryHeadStart: headStart,
      primaryAnswerLimit: answerLimit,
      loadTimeout: loadTimeout,
      isOnlineCheck: () async => online,
      isCaptureActive: () => capturing,
      clock: () => now,
      primaryFactory: (_, _) {
        primaries.add(
          primary(primaries.length)..repository = repository,
        );
        return primaries.last;
      },
      fallbackFactory: (_, _) {
        fallbacks.add(
          (fallback ?? (_) => _FakeEngine())(fallbacks.length)
            ..repository = repository,
        );
        return fallbacks.last;
      },
    );
    engine.onEngineError.listen(errors.add);
    engine.onPageAnchored.listen(anchors.add);
    engine.onTranscript.listen((t) => transcripts.add(t.text));
    addTearDown(engine.destroyAsync);
  }

  /// A record press, up to where the microphone opens.
  Future<bool> press() async {
    capturing = true;
    final ok = await engine.prepareForCapture(
      confirmModelDownload: () async {
        prompts++;
        return consent;
      },
    );
    if (ok) engine.setTarget(surah: 2, ayah: 5);
    capturing = ok;
    return ok;
  }

  void stop() {
    unawaited(engine.finishTake());
    capturing = false;
  }

  /// The first audio of a take, when a Primary that opened may take over.
  Future<void> begin() async {
    await _settle();
    hear(0);
    await _settle();
  }

  void hear(int id, {int seconds = 1}) =>
      engine.transcribe(Int16List(16000 * seconds)..[0] = id);
}

Future<void> _settle() => Future<void>.delayed(const Duration(milliseconds: 20));

const _offline = TajweedError(
  TajweedErrorCode.needsConnection,
  'offline',
  cause: TajweedErrorCause(
    stage: 'lease',
    reason: 'network',
    needs: TajweedErrorCause.needsLease,
  ),
);
const _refused = TajweedError(TajweedErrorCode.invalidKey, 'revoked');
const _damaged = TajweedError(TajweedErrorCode.checksumMismatch, 'damaged');
const _crashed = TajweedError(TajweedErrorCode.engineFailed, 'crashed');
final _stuck = TimeoutException('takes no audio');

void main() {
  test('PrimaryFailure sorts SDK errors by what must happen next', () {
    PrimaryFailure of(String code) => PrimaryFailure.of(TajweedError(code, ''));
    expect(PrimaryFailure.of(TimeoutException('t')), PrimaryFailure.unavailable);
    expect(PrimaryFailure.of(_offline), PrimaryFailure.unavailable);
    expect(PrimaryFailure.of(_crashed), PrimaryFailure.glitch);
    expect(PrimaryFailure.of(StateError('decoder')), PrimaryFailure.glitch);
    expect(of('a_code_from_a_later_sdk'), PrimaryFailure.unavailable);
    expect(of(TajweedErrorCode.invalidArgument), PrimaryFailure.unavailable);
    expect(of(TajweedErrorCode.serverRejected), PrimaryFailure.refused);
    expect(PrimaryFailure.of(_damaged), PrimaryFailure.damagedModel);
    expect(of(TajweedErrorCode.microphoneDenied), PrimaryFailure.microphone);
    expect(of(TajweedErrorCode.sessionClosed), PrimaryFailure.lifecycle);
  });

  group('Primary works', () {
    test('a model on the device is used, with no prompt and no Fallback', () async {
      final app = _App(primary: (_) => _FakeEngine())..online = false;
      await app.engine.warmUp();
      expect(await app.press(), isTrue);
      expect(app.engine.isUsingFallback, isFalse);
      expect(app.prompts, 0);
      expect(app.fallbacks, isEmpty);
      expect(app.primaries, hasLength(1));
    });

    test('a press right at app start shares the warm-up attempt', () async {
      final app = _App(primary: (_) => _FakeEngine());
      final warmUp = app.engine.warmUp();
      expect(await app.press(), isTrue);
      await warmUp;
      expect(app.engine.isUsingFallback, isFalse);
      expect(app.primaries.single.initCalls, 1);
    });

    test('a microphone error is reported and does not blame Primary', () async {
      final app = _App(primary: (_) => _FakeEngine());
      await app.press();
      app.primaries.single.fail(
        const TajweedError(TajweedErrorCode.microphoneUnavailable, ''),
      );
      await _settle();
      expect(app.engine.isUsingFallback, isFalse);
      expect(app.errors, hasLength(1));
    });
  });

  group('The Quran text cannot be read', () {
    test('it blames no engine, and the next press works on Primary', () async {
      final app = _App(primary: (_) => _FakeEngine());
      app.repository.readable = false;
      await app.engine.warmUp();
      await expectLater(app.press(), throwsA(isA<QuranDataException>()));
      app.capturing = false;
      await expectLater(
        app.engine.prepareTracker(
          surah: 2,
          config: const TrackerConfig(),
          isTajweed: true,
        ),
        throwsA(isA<QuranDataException>()),
      );
      expect(app.engine.isUsingFallback, isFalse);
      expect(app.fallbacks, isEmpty);
      expect(app.primaries.single.destroyed, isFalse);

      app.repository.readable = true;
      expect(await app.press(), isTrue);
      expect(app.engine.isUsingFallback, isFalse);
      expect(app.primaries.single.initCalls, 1);
    });

    test('a failed read is not remembered', () async {
      final messenger =
          TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
      const key = QuranRepository.bundledAssetPath;
      final file = File('build/unit_test_assets/$key').readAsBytesSync();
      var failures = 1;
      messenger.setMockMessageHandler('flutter/assets', (_) async {
        return failures-- > 0 ? null : ByteData.sublistView(file);
      });
      addTearDown(
        () => messenger.setMockMessageHandler('flutter/assets', null),
      );
      rootBundle.clear();

      final once = QuranRepository();
      await ensureQuranRepositoryLoaded(once);
      expect(once.isLoaded, isTrue, reason: 'a short failure goes unnoticed');

      failures = 1000;
      final longer = QuranRepository();
      await expectLater(
        ensureQuranRepositoryLoaded(longer),
        throwsA(isA<QuranDataException>()),
      );
      failures = 0;
      await ensureQuranRepositoryLoaded(longer);
      expect(longer.isLoaded, isTrue);
    }, testOn: '!browser');
  });

  group('An opening Primary is dropped by another caller', () {
    for (final disposedError in [true, false]) {
      test('a fresh one is opened, ${disposedError ? 'error' : 'silent'}', () async {
        final gate = Completer<void>();
        final app = _App(
          primary: (build) => build == 0
              ? _FakeEngine(initGate: gate, prepareError: StateError('tripped'))
              : _FakeEngine(),
        );
        final warmUp = app.engine.warmUp();
        await _settle();
        await app.engine.prepareTracker(
          surah: 2,
          config: const TrackerConfig(),
          isTajweed: true,
        );
        app.primaries.first
          ..prepareError = null
          ..initError = disposedError
              ? const QuranTarteelException(QuranTarteelErrorCode.disposed)
              : null;
        gate.complete();
        await warmUp;
        await _settle();
        expect(app.engine.isUsingFallback, isFalse);
        expect(app.primaries, hasLength(2));
      });
    }
  });

  group('Primary fails in the middle of a take', () {
    test('after Stop, Primary waits until Fallback scored the last word', () async {
      final app = _App(primary: (_) => _FakeEngine());
      final words = <int>[];
      app.engine.onRecitationEvent.listen((e) => words.add(e.wordInAyah));
      await app.press();
      app.hear(1);
      app.primaries.single.fail(_stuck);
      await _settle();
      final fallback = app.fallbacks.single;
      fallback.place(2, 5, 0);
      final scored = Completer<void>();
      fallback.onFinish = () => scored.future;

      app.stop();
      app.engine.refreshPrimary();
      await _settle();
      fallback.place(2, 5, 1);
      await _settle();
      expect(app.engine.isUsingFallback, isTrue);
      expect(words, [0, 1]);

      scored.complete();
      await _settle();
      expect(app.engine.isUsingFallback, isFalse);
    });

    test('Fallback goes on from the last word with the unanswered audio', () async {
      final app = _App(primary: (_) => _FakeEngine());
      await app.press();
      app.hear(1);
      app.hear(2);
      app.hear(3);
      app.primaries.single.place(2, 5, 3);
      app.hear(4);
      app.hear(5);
      app.primaries.single.fail(TimeoutException('8 s'));
      app.hear(6); // spoken while Fallback loads
      await _settle();
      app.hear(7);

      final fallback = app.fallbacks.single;
      expect(app.engine.isUsingFallback, isTrue);
      expect(app.errors, isEmpty, reason: 'the take must not be stopped');
      expect(fallback.target, (surah: 2, ayah: 5, word: 3));
      expect(fallback.heard, [2, 3, 4, 5, 6, 7]);
      expect(app.primaries.single.destroyed, isTrue);
    });

    test('the reported bug: the next press is back on Primary', () async {
      final app = _App(primary: (_) => _FakeEngine());
      await app.press();
      app.primaries.first.fail(TimeoutException('8 s'));
      await _settle();
      app.stop();

      expect(await app.press(), isTrue);
      await app.begin();
      expect(app.engine.isUsingFallback, isFalse);
      expect(app.primaries, hasLength(2));
      expect(app.primaries.last.verifies, 1);
      expect(app.primaries.last.heard, [0], reason: 'no audio is lost');
      expect(app.prompts, 0);
    });

    test('Primary is back already when the take ended, before any press', () async {
      final app = _App(primary: (_) => _FakeEngine());
      await app.press();
      app.primaries.first.fail(TimeoutException('8 s'));
      await _settle();
      app.stop();
      app.engine.refreshPrimary();
      await _settle();
      expect(app.engine.isUsingFallback, isFalse);
    });

    test('a Primary that opens but takes no audio does not come back', () async {
      final app = _App(
        primary: (n) => _FakeEngine(verifyError: TimeoutException('stuck')),
      );
      await app.press();
      app.primaries.first.fail(TimeoutException('8 s'));
      await _settle();
      app.stop();
      expect(await app.press(), isTrue);
      await _settle();
      expect(app.engine.isUsingFallback, isTrue);
    });

    test('while searching a page, Fallback goes on searching it', () async {
      final app = _App(primary: (_) => _FakeEngine());
      await app.press();
      app.engine.armPageAnchor(
        const PageAnchorScope(pageNumber: 3, ayahs: {(2, 6), (2, 7)}),
      );
      app.hear(1);
      app.primaries.single.fail(_stuck);
      await _settle();
      expect(app.anchors, isEmpty);
      expect(app.engine.isPageAnchorArmed, isTrue);
      expect(app.fallbacks.single.armed.single.ayahs, {(2, 6), (2, 7)});
      expect(app.fallbacks.single.target, isNull);
      expect(app.fallbacks.single.heard, [1]);
    });

    test('Fallback can be forced on a working Primary and set back', () async {
      final app = _App(primary: (_) => _FakeEngine());
      await app.press();
      expect(app.engine.isUsingFallback, isFalse);
      app.engine.forceFallback = true;
      await _settle();
      expect(app.engine.isUsingFallback, isFalse, reason: 'the take goes on');
      app.stop();
      await app.press();
      app.hear(1);
      await _settle();
      expect(app.engine.isUsingFallback, isTrue);
      expect(app.prompts, 0);
      app.stop();
      app.engine.forceFallback = false;
      await _settle();
      expect(app.engine.isUsingFallback, isFalse);
      app.engine.forceFallback = true;
      await _settle();
      expect(app.engine.isUsingFallback, isTrue, reason: 'at once when idle');
    });

    test('when Fallback fails too the app is told, and a press recovers', () async {
      final app = _App(
        primary: (n) => _FakeEngine(initError: n == 0 ? null : _crashed),
        fallback: (n) => _FakeEngine(initError: n == 0 ? StateError('x') : null),
      );
      await app.press();
      app.primaries.first.fail(_stuck);
      await _settle();
      expect(app.errors.single, isStateError);
      app.stop();
      expect(await app.press(), isTrue);
      expect(app.engine.isUsingFallback, isTrue);
    });

    test('only the active engine is listened to', () async {
      final app = _App(primary: (_) => _FakeEngine());
      await app.press();
      app.primaries.single.say('p');
      app.primaries.single.fail(_stuck);
      await _settle();
      app.primaries.single.say('late');
      app.fallbacks.single.say('f');
      await _settle();
      expect(app.transcripts, ['p', 'f']);
    });
  });

  group('Primary cannot open', () {
    test('every press tries it again, however often it failed', () async {
      var works = false;
      final app = _App(
        primary: (_) => _FakeEngine(initError: works ? null : _offline),
      );
      await app.engine.warmUp();
      expect(app.engine.isUsingFallback, isTrue);
      for (var i = 1; i <= 5; i++) {
        expect(await app.press(), isTrue);
        await _settle();
        expect(app.engine.isUsingFallback, isTrue);
        expect(app.primaries.where((p) => p.initCalls > 0), hasLength(i + 1));
        app.stop();
      }
      works = true;
      // The spare engine made after the last failure still fails once.
      await app.press();
      app.stop();
      expect(await app.press(), isTrue);
      expect(app.engine.isUsingFallback, isFalse);
      expect(app.prompts, 0);
    });

    test('a press never waits for a hung Primary', () async {
      final app = _App(primary: (_) => _FakeEngine(initGate: Completer()));
      final watch = Stopwatch()..start();
      expect(await app.press(), isTrue);
      expect(watch.elapsedMilliseconds, lessThan(500));
      expect(app.engine.isUsingFallback, isTrue);
      app.stop();

      watch.reset();
      expect(await app.press(), isTrue);
      expect(watch.elapsedMilliseconds, lessThan(30), reason: 'Fallback is warm');
    });

    test('a press does not wait for the teardown of the old Primary', () async {
      final teardown = Completer<void>();
      final app = _App(
        primary: (n) => _FakeEngine(destroyGate: n == 0 ? teardown : null),
      );
      await app.press();
      app.primaries.first.fail(_stuck);
      await _settle();
      app.stop();
      expect(await app.press(), isTrue);
      expect(app.engine.isUsingFallback, isTrue);
      expect(app.primaries, hasLength(1), reason: 'never two native models');
      app.stop();
      teardown.complete();
      await _settle();
      expect(await app.press(), isTrue);
      expect(app.engine.isUsingFallback, isFalse);
    });

    test('a Primary that fails while taking over leaves Fallback in charge', () async {
      final app = _App(primary: (_) => _FakeEngine(prepareError: _crashed));
      expect(await app.press(), isTrue);
      expect(app.engine.isUsingFallback, isTrue);
      expect(app.errors, isEmpty);
    });

    test('without an API key Fallback serves alone', () async {
      final app = _App(primary: (_) => _FakeEngine(), apiKey: ' ');
      await app.engine.warmUp();
      expect(await app.press(), isTrue);
      expect(app.engine.isUsingFallback, isTrue);
      expect(app.primaries, isEmpty);
      expect(app.prompts, 0);
    });
  });

  group('Fallback is slow or broken', () {
    test('a Primary that opens first starts the take', () async {
      final opening = Completer<void>();
      final app = _App(
        primary: (_) => _FakeEngine(initGate: opening),
        fallback: (_) => _FakeEngine(initGate: Completer()),
      );
      final press = app.press();
      await Future<void>.delayed(const Duration(milliseconds: 80));
      opening.complete();
      expect(await press.timeout(const Duration(seconds: 1)), isTrue);
      expect(app.engine.isUsingFallback, isFalse);
    });

    test('one that never loads ends the press, and the next starts over', () async {
      final app = _App(
        primary: (_) => _FakeEngine(initError: _offline),
        fallback: (n) => _FakeEngine(initGate: n == 0 ? Completer() : null),
        loadTimeout: const Duration(milliseconds: 100),
      );
      await expectLater(app.press(), throwsA(isA<TimeoutException>()));
      expect(await app.press(), isTrue);
      expect(app.engine.isUsingFallback, isTrue);
    });

    test('an old handover does not disturb a new take on Primary', () async {
      final loading = Completer<void>();
      final app = _App(
        primary: (_) => _FakeEngine(),
        fallback: (_) => _FakeEngine(initGate: loading),
      );
      await app.press();
      app.primaries.first.fail(_stuck);
      app.stop();
      expect(await app.press(), isTrue);
      expect(app.engine.isUsingFallback, isFalse);
      loading.completeError(StateError('late'));
      await _settle();
      app.hear(1);
      expect(app.errors, isEmpty);
      expect(app.engine.isUsingFallback, isFalse);
      expect(app.primaries.last.heard, [1]);
    });
  });

  group('Primary trips but is not broken', () {
    const page = PageAnchorScope(pageNumber: 3, ayahs: {(2, 6), (2, 7)});

    test('it is started again where the take stands, without Fallback', () async {
      final app = _App(primary: (_) => _FakeEngine());
      await app.press();
      app.hear(1);
      app.hear(2);
      app.hear(3);
      final primary = app.primaries.single..place(2, 5, 3);
      app.hear(4);
      primary.heard.clear();
      primary.fail(_crashed);
      app.hear(5); // spoken while it starts again
      await _settle();
      app.hear(6);
      expect(app.engine.isUsingFallback, isFalse);
      expect(primary.target, (surah: 2, ayah: 5, word: 3));
      expect(primary.heard, [2, 3, 4, 5, 6]);
      expect(primary.destroyed, isFalse);
      expect(app.fallbacks, isEmpty);
      expect(app.errors, isEmpty);
    });

    test('one fault that reports itself often counts once', () async {
      final app = _App(primary: (_) => _FakeEngine());
      await app.press();
      app.hear(1);
      for (var i = 0; i < 5; i++) {
        app.primaries.single.fail(i.isEven ? _crashed : StateError('decoder'));
      }
      await _settle();
      expect(app.engine.isUsingFallback, isFalse);
      expect(app.primaries.single.heard, [1, 1]);
    });

    test('failing again soon means broken, much later means tripped', () async {
      final app = _App(primary: (_) => _FakeEngine());
      await app.press();
      for (var i = 0; i < 3; i++) {
        app.primaries.single.fail(_crashed);
        await _settle();
        expect(app.engine.isUsingFallback, isFalse);
        app.now = app.now.add(const Duration(minutes: 2));
      }
      app.primaries.single.fail(_crashed);
      await _settle();
      app.now = app.now.add(const Duration(seconds: 5));
      app.primaries.single.fail(_crashed);
      await _settle();
      expect(app.engine.isUsingFallback, isTrue);
      expect(app.errors, isEmpty);
    });

    test('silence after the new start goes to Fallback, no audio lost', () async {
      final app = _App(primary: (_) => _FakeEngine());
      await app.press();
      app.hear(1);
      app.primaries.single.fail(_crashed);
      await _settle();
      for (var i = 2; i <= 6; i++) {
        app.hear(i);
      }
      expect(app.engine.isUsingFallback, isFalse);
      app.hear(7);
      await _settle();
      expect(app.engine.isUsingFallback, isTrue);
      expect(app.fallbacks.single.heard, [1, 2, 3, 4, 5, 6, 7]);
    });

    test('one answer after the new start is enough to stay', () async {
      final app = _App(primary: (_) => _FakeEngine());
      await app.press();
      app.primaries.single.fail(_crashed);
      await _settle();
      app.hear(1);
      app.primaries.single.say('');
      for (var i = 0; i < 20; i++) {
        app.hear(i);
      }
      await _settle();
      expect(app.engine.isUsingFallback, isFalse);
    });

    test('a page search goes on on the whole page', () async {
      final app = _App(primary: (_) => _FakeEngine());
      await app.press();
      app.engine.armPageAnchor(page);
      app.hear(1);
      app.primaries.single.fail(_crashed);
      await _settle();
      expect(app.primaries.single.armed, [page, page]);
      expect(app.primaries.single.heard, [1, 1]);
      expect(app.anchors, isEmpty);
      expect(app.engine.isUsingFallback, isFalse);
    });

    test('a voice search goes on', () async {
      final app = _App(primary: (_) => _FakeEngine());
      await app.press();
      await app.engine.startSearch();
      app.hear(1);
      app.primaries.single.fail(_crashed);
      await _settle();
      expect(app.primaries.single.searches, 2);
      expect(app.primaries.single.heard, [1, 1]);
      expect(app.engine.isUsingFallback, isFalse);
    });

    test('a voice search that cannot start again goes to Fallback', () async {
      final app = _App(primary: (_) => _FakeEngine());
      await app.press();
      await app.engine.startSearch();
      app.primaries.single
        ..searchError = _crashed
        ..fail(_crashed);
      await _settle();
      expect(app.engine.isUsingFallback, isTrue);
      expect(app.fallbacks.single.searches, 1);
      expect(app.errors, isEmpty);
    });

    test('a crash while opening is tried once more at once', () async {
      final app = _App(
        primary: (n) => _FakeEngine(initError: n == 0 ? _crashed : null),
      );
      expect(await app.press(), isTrue);
      expect(app.engine.isUsingFallback, isFalse);
      expect(app.primaries, hasLength(2));
      expect(app.prompts, 0);
    });

    test('a lost lease or connection does not wait for a new start', () async {
      final app = _App(primary: (_) => _FakeEngine());
      await app.press();
      app.hear(1);
      app.primaries.single.fail(_offline);
      await _settle();
      expect(app.engine.isUsingFallback, isTrue);
      expect(app.primaries.single.heard, [1]);
      expect(app.fallbacks.single.heard, [1]);
    });
  });

  group('Fallback breaks in the middle of a take', () {
    Future<_App> onFallback({
      _FakeEngine Function(int build)? fallback,
      _FakeEngine Function(int build)? primary,
    }) async {
      final app = _App(
        primary: primary ?? (_) => _FakeEngine(initError: _offline),
        fallback: fallback,
      );
      expect(await app.press(), isTrue);
      await _settle();
      expect(app.engine.isUsingFallback, isTrue);
      return app;
    }

    test('a new one goes on with the unanswered audio', () async {
      final app = await onFallback();
      app.hear(1);
      app.fallbacks.single
        ..place(2, 5, 2)
        ..fail(TimeoutException('worker died'));
      app.hear(2);
      await _settle();
      app.hear(3);
      expect(app.fallbacks, hasLength(2));
      expect(app.fallbacks.first.destroyed, isTrue);
      expect(app.fallbacks.last.target, (surah: 2, ayah: 5, word: 2));
      expect(app.fallbacks.last.heard, [1, 2, 3]);
      expect(app.errors, isEmpty);
    });

    test('failing again at once tells the app, and a press recovers', () async {
      final app = await onFallback();
      app.fallbacks.last.fail(_stuck);
      await _settle();
      app.fallbacks.last.fail(_stuck);
      await _settle();
      expect(app.errors, hasLength(1));
      app.stop();
      expect(await app.press(), isTrue);
      app.hear(9);
      expect(app.fallbacks.last.heard, [9]);
    });

    test('a Primary that opened meanwhile takes over', () async {
      final gate = Completer<void>();
      final app = await onFallback(primary: (_) => _FakeEngine(initGate: gate));
      app.hear(1);
      app.fallbacks.single.place(2, 5, 0);
      gate.complete();
      await _settle();
      app.hear(2);
      expect(app.engine.isUsingFallback, isTrue);
      app.fallbacks.last.fail(_stuck);
      await _settle();
      expect(app.engine.isUsingFallback, isFalse);
      expect(app.primaries.single.heard, [1, 2]);
      expect(app.errors, isEmpty);
    });

    test('between takes it is replaced without a word', () async {
      final app = await onFallback();
      app.stop();
      app.fallbacks.single.fail(_stuck);
      await _settle();
      expect(app.errors, isEmpty);
      expect(app.engine.isInitialized, isTrue);
      expect(app.fallbacks.first.destroyed, isTrue);
    });

    test('audio never goes to an engine that is not ready', () async {
      final app = await onFallback();
      app.fallbacks.single.initialized = false;
      app.hear(1);
      app.hear(2);
      await _settle();
      app.hear(3);
      expect(app.fallbacks.single.heard, [1, 2, 3]);
      expect(app.errors, isEmpty);
    });
  });

  // Every seed is an app of its own that mostly waits, so they run side by side.
  test('random failures, presses and stops never leave the app stuck', () {
    Future<void> run(int seed) async {
      final random = Random(seed);
      var healthy = false;
      Completer<void>? delay() {
        if (healthy || random.nextInt(3) > 0) return null;
        final gate = Completer<void>();
        Timer(Duration(milliseconds: random.nextInt(12)), () {
          if (!gate.isCompleted) gate.complete();
        });
        return gate;
      }

      const failures = [_offline, _damaged, _crashed];
      Object? failure() => healthy || random.nextBool()
          ? null
          : failures[random.nextInt(failures.length)];
      final app = _App(
        primary: (_) => _FakeEngine(
          cached: healthy || random.nextInt(4) > 0,
          initError: failure(),
          verifyError: failure(),
          prepareError: failure(),
          initGate: delay(),
          destroyGate: delay(),
        ),
        fallback: (_) => _FakeEngine(initGate: delay()),
        headStart: const Duration(milliseconds: 4),
      );
      var fallbackFault = DateTime(2026);
      unawaited(app.engine.warmUp());
      for (var step = 0; step < 25; step++) {
        app
          ..online = random.nextBool()
          ..consent = random.nextBool();
        final ok = await app.press().timeout(const Duration(seconds: 3));
        expect(ok, isTrue, reason: 'seed $seed step $step');
        app.hear(step);
        if (random.nextBool()) {
          app.primaries.last.fail(random.nextBool() ? _crashed : _stuck);
        }
        // Twice within a minute would rightly end the take with an error.
        if (app.fallbacks.isNotEmpty &&
            app.now.difference(fallbackFault) > const Duration(minutes: 1) &&
            random.nextInt(3) == 0) {
          fallbackFault = app.now;
          app.fallbacks.last.fail(_stuck);
        }
        app.now = app.now.add(Duration(seconds: random.nextInt(90)));
        if (random.nextBool()) {
          await Future<void>.delayed(Duration(milliseconds: random.nextInt(8)));
        }
        app.hear(step);
        app.stop();
        if (random.nextBool()) app.engine.refreshPrimary();
      }
      expect(app.errors, isEmpty, reason: 'seed $seed');

      // All trouble is over: at most the engine built before then still fails.
      healthy = true;
      app
        ..online = true
        ..consent = true;
      for (var i = 0; i < 2; i++) {
        await app.press();
        await app.begin();
        app.stop();
      }
      await app.press();
      await app.begin();
      expect(app.engine.isUsingFallback, isFalse, reason: 'seed $seed');
      app.hear(7);
      expect(app.primaries.last.heard.last, 7, reason: 'seed $seed');
    }

    return Future.wait([for (var seed = 0; seed < 150; seed++) run(seed)]);
  });

  group('Primary comes back', () {
    test('before the first word the running take moves to it', () async {
      final gate = Completer<void>();
      final app = _App(primary: (_) => _FakeEngine(initGate: gate));
      await app.press();
      app.hear(1);
      gate.complete();
      await _settle();
      app.hear(2);
      await _settle();
      app.hear(3);
      expect(app.engine.isUsingFallback, isFalse);
      expect(app.primaries.single.heard, [1, 2, 3]);
      expect(app.primaries.single.target, (surah: 2, ayah: 5, word: 0));
      expect(app.fallbacks.single.destroyed, isTrue);
    });

    test('after a word the take stays, and Primary takes over when it ends', () async {
      final gate = Completer<void>();
      final app = _App(primary: (_) => _FakeEngine(initGate: gate));
      await app.press();
      app.hear(1);
      app.fallbacks.single.place(2, 5, 0);
      await _settle();
      gate.complete();
      await _settle();
      app.hear(2);
      app.engine.refreshPrimary();
      await _settle();
      expect(app.engine.isUsingFallback, isTrue);
      app.stop();
      app.engine.refreshPrimary();
      await _settle();
      expect(app.engine.isUsingFallback, isFalse);
    });

    test('changed Tajweed rules survive both switches', () async {
      const rules = TajweedConfig(checkMadd: false, checkShaddah: false);
      final app = _App(primary: (_) => _FakeEngine());
      await app.press();
      app.engine.updateTajweedConfig(rules);
      app.primaries.first.fail(_stuck);
      await _settle();
      expect(app.fallbacks.single.config?.tajweed, rules);
      app.stop();
      await app.press();
      await app.begin();
      expect(app.engine.isUsingFallback, isFalse);
      expect(app.primaries.last.config?.tajweed, rules);
    });
  });

  group('Model download', () {
    test('"Later" records on Fallback, and the next press asks again', () async {
      final app = _App(primary: (_) => _FakeEngine(cached: false))
        ..consent = false;
      for (var i = 1; i <= 3; i++) {
        expect(await app.press(), isTrue);
        expect(app.engine.isUsingFallback, isTrue);
        expect(app.prompts, i);
        app.stop();
      }
      app.consent = true;
      expect(await app.press(), isTrue);
      expect(app.engine.isUsingFallback, isFalse);
      await app.press();
      expect(app.prompts, 4, reason: 'the model is on the device now');
    });

    test('a failed download records on Fallback, and the next press asks again', () async {
      final app = _App(
        primary: (n) => _FakeEngine(
          cached: false,
          initError: n == 0 ? TimeoutException('link down') : null,
        ),
      );
      expect(await app.press(), isTrue);
      expect(app.engine.isUsingFallback, isTrue);
      app.stop();
      expect(await app.press(), isTrue);
      expect(app.prompts, 2);
      expect(app.engine.isUsingFallback, isFalse);
    });

    test('offline there is no prompt; back online there is', () async {
      final app = _App(primary: (_) => _FakeEngine(cached: false))
        ..online = false;
      expect(await app.press(), isTrue);
      expect(app.prompts, 0);
      expect(app.engine.isUsingFallback, isTrue);
      app
        ..stop()
        ..online = true;
      await app.press();
      expect(app.prompts, 1);
      expect(app.engine.isUsingFallback, isFalse);
    });

    test('cancelling goes to Fallback and keeps the Primary engine', () async {
      final app = _App(
        primary: (_) => _FakeEngine(cached: false, initGate: Completer()),
      );
      final press = app.press();
      await _settle();
      expect(app.engine.isDownloading, isTrue);
      await app.engine.cancelPendingDownload();
      expect(await press, isTrue);
      expect(app.engine.isDownloading, isFalse);
      expect(app.engine.isUsingFallback, isTrue);
      expect(app.primaries.single.destroyed, isFalse);
    });

    test('a Fallback that loads late does not push out Primary', () async {
      final slow = Completer<void>();
      final app = _App(
        primary: (_) => _FakeEngine(cached: false),
        fallback: (_) => _FakeEngine(initGate: slow),
      );
      final press = app.press();
      await _settle();
      slow.complete();
      expect(await press, isTrue);
      await _settle();
      expect(app.engine.isUsingFallback, isFalse);
    });

    test('a damaged model is deleted only with the yes to a new download', () async {
      final app = _App(
        primary: (n) => _FakeEngine(initError: n < 2 ? _damaged : null),
      )..online = false;
      int purges() => app.primaries.fold(0, (sum, p) => sum + p.purges);
      expect(await app.press(), isTrue);
      app.stop();
      expect(app.prompts, 0);
      expect(purges(), 0, reason: 'offline nothing could replace it');

      app.online = true;
      expect(await app.press(), isTrue);
      expect(app.prompts, 1);
      expect(purges(), 1);
      expect(app.engine.isUsingFallback, isFalse);
    });

    test('a model that opens after all needs no new download', () async {
      final app = _App(
        primary: (n) => _FakeEngine(initError: n == 0 ? _damaged : null),
      )..online = false;
      await app.press();
      app
        ..stop()
        ..online = true;
      await app.press();
      expect(app.engine.isUsingFallback, isFalse);
      expect(app.prompts, 0);
      expect(app.primaries.last.purges, 0);
    });

    test('a finished download whose open failed is found again, offline too', () async {
      final app = _App(
        primary: (n) => n == 0
            ? _FakeEngine(cached: false, initError: TimeoutException('open'))
            : _FakeEngine(),
      );
      await app.press();
      expect(app.engine.isUsingFallback, isTrue);
      app
        ..stop()
        ..online = false;
      await app.press();
      await app.begin();
      expect(app.engine.isUsingFallback, isFalse);
      expect(app.prompts, 1);
    });

    test('a refused key asks for no download, for an hour', () async {
      final app = _App(
        primary: (_) => _FakeEngine(cached: false, initError: _refused),
      );
      await app.press();
      app.stop();
      expect(app.prompts, 1);
      expect(await app.press(), isTrue);
      app.stop();
      expect(app.prompts, 1);
      app.now = app.now.add(const Duration(minutes: 61));
      await app.press();
      expect(app.prompts, 2);
    });

    test('a refused key with the model here is retried at every press', () async {
      final app = _App(
        primary: (n) => _FakeEngine(initError: n < 2 ? _refused : null),
      );
      for (var i = 0; i < 2; i++) {
        expect(await app.press(), isTrue);
        await _settle();
        expect(app.engine.isUsingFallback, isTrue);
        app.stop();
      }
      await app.press();
      await app.begin();
      expect(app.engine.isUsingFallback, isFalse);
    });

    test('presses while one is being prepared share its prompt', () async {
      final app = _App(primary: (_) => _FakeEngine(cached: false));
      expect(await Future.wait([app.press(), app.press()]), [true, true]);
      expect(app.prompts, 1);
      expect(app.primaries.single.initCalls, 1);
    });
  });

  group('Voice search', () {
    test('moves to Fallback when Primary cannot start it', () async {
      final app = _App(primary: (_) => _FakeEngine(searchError: _crashed));
      await app.press();
      await app.engine.startSearch();
      expect(app.engine.isUsingFallback, isTrue);
      expect(app.fallbacks.single.searches, 1);
    });

    test('goes on when Primary fails during it', () async {
      final app = _App(primary: (_) => _FakeEngine());
      await app.press();
      await app.engine.startSearch();
      app.hear(1);
      app.primaries.single.fail(_stuck);
      await _settle();
      expect(app.fallbacks.single.searches, 1);
      expect(app.fallbacks.single.heard, [1]);
    });
  });

  group('Web, where Fallback is a download too', () {
    test('an unreachable Primary does not hold up the press', () async {
      final app = _App(
        primary: (_) => _FakeEngine(cacheGate: Completer()),
        fallback: (_) => _FakeEngine(cached: false),
        hasBundledFallback: false,
      );
      expect(
        await app.press().timeout(const Duration(seconds: 2)),
        isTrue,
      );
      expect(app.prompts, 1);
      expect(app.engine.isUsingFallback, isTrue);
    });

    test('a Primary on the device that opens slowly is waited for', () async {
      final gate = Completer<void>();
      final app = _App(
        primary: (_) => _FakeEngine(initGate: gate),
        fallback: (_) => _FakeEngine(cached: false),
        hasBundledFallback: false,
      );
      final press = app.press();
      await Future<void>.delayed(const Duration(milliseconds: 250));
      gate.complete();
      expect(await press, isTrue);
      expect(app.prompts, 0);
      expect(app.engine.isUsingFallback, isFalse);
    });

    test('declining downloads nothing, and the next press asks again', () async {
      final app = _App(
        primary: (_) => _FakeEngine(cached: false),
        fallback: (_) => _FakeEngine(cached: false),
        hasBundledFallback: false,
      )..consent = false;
      expect(await app.press(), isFalse);
      expect(await app.press(), isFalse);
      expect(app.prompts, 2);
      expect(app.fallbacks.every((f) => f.initCalls == 0), isTrue);
    });

    test('one consent covers Fallback when Primary fails to download', () async {
      final app = _App(
        primary: (_) => _FakeEngine(cached: false, initError: _offline),
        fallback: (_) => _FakeEngine(cached: false),
        hasBundledFallback: false,
      );
      expect(await app.press(), isTrue);
      expect(app.engine.isUsingFallback, isTrue);
      expect(app.prompts, 1);
    });
  });

  test('ensureQuranRepositoryLoaded coalesces concurrent loads without throwing StateError', () async {
    final repo = _CountingQuranRepository();
    final f1 = ensureQuranRepositoryLoaded(repo);
    final f2 = ensureQuranRepositoryLoaded(repo);

    expect(repo.loadAssetCalls, 1);
    repo.gate.complete();
    await Future.wait([f1, f2]);
    expect(repo.isLoaded, isTrue);

    await ensureQuranRepositoryLoaded(repo);
    expect(repo.loadAssetCalls, 1);
  });

  group('Legacy fallback Tajweed rule filtering & config sync', () {
    const tashkeelErr = ReciterError(
      errorType: ErrorCategory.tashkeel,
      speechErrorType: SpeechErrorType.replace,
      expectedPh: 'بَ',
      predictedPh: 'بِ',
    );
    const letterSwapErr = ReciterError(
      errorType: ErrorCategory.normal,
      speechErrorType: SpeechErrorType.replace,
      expectedPh: 'قَ',
      predictedPh: 'كَ',
    );
    const maddErr = ReciterError(
      errorType: ErrorCategory.tajweed,
      speechErrorType: SpeechErrorType.replace,
      durationStatus: TajweedDurationStatus.underheld,
      expectedPh: 'اا',
      predictedPh: 'ا',
      expectedRule: MaddRule(
        ruleType: TajweedRuleType.maddMottasel,
        ruleId: 3,
        goldenLen: 4,
      ),
    );
    const ghunnahErr = ReciterError(
      errorType: ErrorCategory.tajweed,
      speechErrorType: SpeechErrorType.replace,
      durationStatus: TajweedDurationStatus.underheld,
      expectedPh: 'نننن',
      predictedPh: 'ن',
      expectedRule: MushaddadGhunnahRule(2),
    );
    const shaddahErr = ReciterError(
      errorType: ErrorCategory.tajweed,
      speechErrorType: SpeechErrorType.replace,
      durationStatus: TajweedDurationStatus.underheld,
      expectedPh: 'رر',
      predictedPh: 'ر',
      expectedRule: ShaddahRule(),
    );

    const allSampleErrors = [
      letterSwapErr,
      tashkeelErr,
      maddErr,
      ghunnahErr,
      shaddahErr,
    ];

    test('Tashkeel is never judged by the fallback, even when it is the only rule on', () {
      const tashkeelOnly = TajweedConfig(
        checkMadd: false,
        checkTashkeel: true,
        checkGhunnah: false,
        checkShaddah: false,
        checkQalqalah: false,
        checkLetterSwap: false,
        checkPlainLetters: false,
      );

      final filtered = LegacyRecitationEngine.filterTajweedErrors(
        allSampleErrors,
        tashkeelOnly,
      );
      expect(filtered, isEmpty);

      final classified = LegacyRecitationEngine.classifyYellowWordErrors(
        allSampleErrors,
        isTajweed: true,
        tajweedConfig: tashkeelOnly,
      );
      expect(classified.verdict, WordEvaluationVerdict.correct);
      expect(classified.errors, isNull);
    });

    test('word with only deselected rules downgrades cleanly from yellow to green', () {
      const tashkeelOnly = TajweedConfig(
        checkMadd: false,
        checkTashkeel: true,
        checkGhunnah: false,
        checkShaddah: false,
        checkQalqalah: false,
        checkLetterSwap: false,
        checkPlainLetters: false,
      );

      final classified = LegacyRecitationEngine.classifyYellowWordErrors(
        const [maddErr, ghunnahErr, shaddahErr, letterSwapErr],
        isTajweed: true,
        tajweedConfig: tashkeelOnly,
      );
      expect(classified.verdict, WordEvaluationVerdict.correct);
      expect(classified.errors, isNull);
    });

    const noTajweed = TajweedConfig(
      checkMadd: false,
      checkTashkeel: false,
      checkGhunnah: false,
      checkShaddah: false,
      checkQalqalah: false,
      checkLetterSwap: false,
      checkPlainLetters: false,
    );
    test('individual rule toggles match their exact ReciterError categories', () {
      expect(
        LegacyRecitationEngine.filterTajweedErrors(
          allSampleErrors,
          noTajweed.copyWith(checkMadd: true),
        ),
        [maddErr],
      );
      expect(
        LegacyRecitationEngine.filterTajweedErrors(
          allSampleErrors,
          noTajweed.copyWith(checkGhunnah: true),
        ),
        [ghunnahErr],
      );
      expect(
        LegacyRecitationEngine.filterTajweedErrors(
          allSampleErrors,
          noTajweed.copyWith(checkShaddah: true),
        ),
        [shaddahErr],
      );
      expect(
        LegacyRecitationEngine.filterTajweedErrors(
          allSampleErrors,
          noTajweed.copyWith(checkLetterSwap: true),
        ),
        [letterSwapErr],
      );
      expect(
        LegacyRecitationEngine.classifyYellowWordErrors(
          allSampleErrors,
          isTajweed: false,
          tajweedConfig: const TajweedConfig(),
        ),
        (verdict: WordEvaluationVerdict.correct, errors: null),
      );
    });

    test('Qalqalah-only config reports no fallback-supported checks without crashing', () {
      const qalqalahOnly = TajweedConfig(
        checkMadd: false,
        checkTashkeel: false,
        checkGhunnah: false,
        checkShaddah: false,
        checkQalqalah: true,
        checkLetterSwap: false,
        checkPlainLetters: false,
      );

      expect(
        LegacyRecitationEngine.hasAnySupportedFallbackCheck(qalqalahOnly),
        isFalse,
      );
      expect(
        LegacyRecitationEngine.hasAnySupportedFallbackCheck(
          qalqalahOnly.copyWith(checkTashkeel: true),
        ),
        isFalse,
      );
      expect(
        LegacyRecitationEngine.hasAnySupportedFallbackCheck(
          qalqalahOnly.copyWith(checkMadd: true),
        ),
        isTrue,
      );
      final classified = LegacyRecitationEngine.classifyYellowWordErrors(
        allSampleErrors,
        isTajweed: true,
        tajweedConfig: qalqalahOnly,
      );
      expect(classified.verdict, WordEvaluationVerdict.correct);
      expect(classified.errors, isNull);
    });

    test('LegacyRecitationEngine.mapLegacyRuleId uses runtime types instead of rule names', () {
      expect(
        LegacyRecitationEngine.mapLegacyRuleId(const rq_legacy.NormalMaddRule()),
        (1, 0),
      );
      expect(
        LegacyRecitationEngine.mapLegacyRuleId(const rq_legacy.MonfaselMaddRule()),
        (2, 0),
      );
      expect(
        LegacyRecitationEngine.mapLegacyRuleId(const rq_legacy.MottaselMaddRule()),
        (3, 0),
      );
      expect(
        LegacyRecitationEngine.mapLegacyRuleId(
          const rq_legacy.MottaselMaddPauseRule(),
        ),
        (4, 0),
      );
      expect(
        LegacyRecitationEngine.mapLegacyRuleId(const rq_legacy.AaredMaddRule()),
        (5, 0),
      );
      expect(
        LegacyRecitationEngine.mapLegacyRuleId(const rq_legacy.LazemMaddRule()),
        (6, 0),
      );
      expect(
        LegacyRecitationEngine.mapLegacyRuleId(const rq_legacy.LeenMaddRule()),
        (7, 0),
      );
      expect(
        LegacyRecitationEngine.mapLegacyRuleId(const rq_legacy.ShaddahRule()),
        (9, 0),
      );
      expect(
        LegacyRecitationEngine.mapLegacyRuleId(
          rq_legacy.MushaddadGhunnahRule.withNames(
            nameAr: 'arbitrary ar',
            nameEn: 'totally unrelated text',
          ),
        ),
        (10, 2),
      );
      // Even a generic MaddRule with an empty/unrelated display name maps by goldenLen.
      expect(
        LegacyRecitationEngine.mapLegacyRuleId(
          const rq_legacy.MaddRule(
            name: rq_legacy.LangName(ar: '', en: ''),
            goldenLen: 6,
          ),
        ),
        (6, 0),
      );
      expect(
        LegacyRecitationEngine.mapLegacyRuleId(
          const rq_legacy.MaddRule(
            name: rq_legacy.LangName(ar: '', en: ''),
            goldenLen: 4,
          ),
        ),
        (3, 0),
      );
      expect(
        LegacyRecitationEngine.mapLegacyRuleId(
          const rq_legacy.MaddRule(
            name: rq_legacy.LangName(ar: '', en: ''),
            goldenLen: 2,
          ),
        ),
        (1, 0),
      );
    });
  });
}

class _CountingQuranRepository extends QuranRepository {
  final Completer<void> gate = Completer<void>();
  int loadAssetCalls = 0;
  bool _loaded = false;

  @override
  bool get isLoaded => _loaded;

  @override
  Future<void> loadAsset({
    AssetBundle? bundle,
    String assetKey = QuranRepository.bundledAssetPath,
  }) async {
    loadAssetCalls++;
    await gate.future;
    if (_loaded) {
      throw StateError(
        'QuranRepository is already loaded. Pass forceReload: true to replace.',
      );
    }
    _loaded = true;
  }
}
