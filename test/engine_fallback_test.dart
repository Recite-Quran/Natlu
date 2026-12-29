import 'dart:async';
import 'dart:io';
import 'dart:math' show Random;
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart'; // ignore: depend_on_referenced_packages
import 'package:flutter/services.dart' show AssetBundle, rootBundle;
import 'package:flutter_test/flutter_test.dart';
import 'package:quran_tarteel/quran_tarteel.dart';
import 'package:recite_quran/recite_quran.dart' as rq_legacy;
import 'package:the_great_quran/core/platform_utils.dart';
import 'package:the_great_quran/engine/recitation_engine.dart';

import 'fakes.dart';

/// The Quran text of the app, which can be unreadable for a while.
class _FakeRepository extends QuranRepository {
  bool readable = true;
  bool _loaded = false;

  @override
  bool get isLoaded => _loaded;

  /// Every surah has 7 ayahs of 4 words.
  @override
  List<QuranVerse> getSurah(int surah) => [
    for (int ayah = 1; ayah <= 7; ayah++)
      QuranVerse(surah: surah, ayah: ayah, phonemeWords: List.filled(4, 'ب')),
  ];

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
  final List<FakeEngine> primaries = [];
  final List<FakeEngine> fallbacks = [];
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
    required FakeEngine Function(int build) primary,
    FakeEngine Function(int build)? fallback,
    bool hasBundledFallback = true,
    String apiKey = 'key',
    Duration openLimit = const Duration(milliseconds: 40),
    Duration answerLimit = const Duration(milliseconds: 80),
    Duration loadTimeout = const Duration(seconds: 5),
  }) {
    engine = FallbackRecitationEngine(
      repository: repository,
      apiKey: apiKey,
      initialConfig: const TrackerConfig(),
      initialTajweed: true,
      hasBundledFallback: hasBundledFallback,
      primaryOpenLimit: openLimit,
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
          (fallback ?? (_) => FakeEngine())(fallbacks.length)
            ..repository = repository,
        );
        return fallbacks.last;
      },
    );
    // The app ends the take.
    engine.onEngineError.listen((e) {
      errors.add(e);
      engine.finalize();
      capturing = false;
    });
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

  /// The first audio of a take.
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
    expect(of(TajweedErrorCode.modelMissing), PrimaryFailure.unavailable);
    expect(of(TajweedErrorCode.microphoneDenied), PrimaryFailure.microphone);
    expect(of(TajweedErrorCode.sessionClosed), PrimaryFailure.lifecycle);
  });

  group('Primary works', () {
    test('a model on the device is used, with no prompt and no Fallback', () async {
      final app = _App(primary: (_) => FakeEngine())..online = false;
      await app.engine.warmUp();
      expect(await app.press(), isTrue);
      expect(app.engine.isUsingFallback, isFalse);
      expect(app.prompts, 0);
      expect(app.fallbacks, isEmpty);
      expect(app.primaries, hasLength(1));
    });

    test('a press right at app start shares the warm-up attempt', () async {
      final app = _App(primary: (_) => FakeEngine());
      final warmUp = app.engine.warmUp();
      expect(await app.press(), isTrue);
      await warmUp;
      expect(app.engine.isUsingFallback, isFalse);
      expect(app.primaries.single.initCalls, 1);
    });

    test('a microphone error is reported and does not blame Primary', () async {
      for (final code in [
        TajweedErrorCode.microphoneUnavailable,
        TajweedErrorCode.microphoneDenied,
      ]) {
        final app = _App(primary: (_) => FakeEngine());
        await app.press();
        app.primaries.single.fail(TajweedError(code, ''));
        await _settle();
        expect(app.engine.isUsingFallback, isFalse, reason: '$code');
        expect(app.fallbacks, isEmpty, reason: '$code');
        expect(app.errors, hasLength(1), reason: '$code');
      }
    });

    test('a non-microphone failure still warms up offline fallback', () async {
      final app = _App(primary: (_) => FakeEngine());
      await app.press();
      app.primaries.single.fail(
        const TajweedError(TajweedErrorCode.connectionLost, 'dropped'),
      );
      await _settle();
      expect(app.fallbacks, isNotEmpty);
    });
  });

  group('The Quran text cannot be read', () {
    test('it blames no engine, and the next press works on Primary', () async {
      final app = _App(primary: (_) => FakeEngine());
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
              ? FakeEngine(initGate: gate, prepareError: StateError('tripped'))
              : FakeEngine(),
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

  group('An engine fails during a take', () {
    test('the take ends, and the next press is on Primary again', () async {
      for (final error in [_stuck, _crashed, _offline, StateError('decoder')]) {
        final app = _App(primary: (_) => FakeEngine());
        await app.press();
        app.hear(1);
        app.primaries.single
          ..fail(error)
          ..fail(error);
        app.hear(2);
        await _settle();
        expect(app.errors, [error], reason: 'told once');
        expect(app.capturing, isFalse);
        expect(app.primaries.first.destroyed, isTrue);
        expect(
          app.primaries.first.closedClient,
          error is TimeoutException,
          reason: 'only a stuck call needs a new client: $error',
        );
        expect(app.primaries.first.heard, [1]);

        expect(await app.press(), isTrue);
        app.hear(3);
        expect(app.engine.isUsingFallback, isFalse);
        expect(app.primaries, hasLength(2));
        expect(app.primaries.last.verifies, 1);
        expect(app.primaries.last.heard, [3]);
        expect(app.prompts, 0);
      }
    });

    test('nothing changes the engine of a running take', () async {
      final gate = Completer<void>();
      final app = _App(primary: (_) => FakeEngine(initGate: gate));
      await app.press();
      app.hear(1);
      gate.complete();
      await _settle();
      app.engine.refreshPrimary();
      await _settle();
      app.hear(2);
      expect(app.engine.isUsingFallback, isTrue);
      expect(app.fallbacks.single.heard, [1, 2]);
      expect(app.primaries.single.heard, isEmpty);
      app.stop();
      app.engine.refreshPrimary();
      await _settle();
      expect(app.engine.isUsingFallback, isFalse);
    });

    test('after Stop, Primary waits until Fallback scored the last word', () async {
      final gate = Completer<void>();
      final app = _App(primary: (_) => FakeEngine(initGate: gate));
      final words = <int>[];
      app.engine.onRecitationEvent.listen((e) => words.add(e.wordInAyah));
      await app.press();
      final fallback = app.fallbacks.single..place(2, 5, 0);
      final scored = Completer<void>();
      fallback.onFinish = () => scored.future;
      gate.complete();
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

    test('every press is on Primary, however many takes it broke', () async {
      final app = _App(primary: (_) => FakeEngine());
      for (var take = 1; take <= 5; take++) {
        expect(await app.press(), isTrue);
        expect(app.engine.isUsingFallback, isFalse, reason: 'take $take');
        app.primaries.last.fail(_stuck);
        await _settle();
        expect(app.errors, hasLength(take));
      }
      expect(app.prompts, 0);
    });

    test('a Primary that opens but takes no audio does not come back', () async {
      final app = _App(
        primary: (n) => FakeEngine(verifyError: TimeoutException('stuck')),
      );
      await app.press();
      app.primaries.first.fail(TimeoutException('8 s'));
      await _settle();
      expect(await app.press(), isTrue);
      await _settle();
      expect(app.engine.isUsingFallback, isTrue);
    });

    test('Fallback breaks: the take ends, and the next press has a new one', () async {
      final app = _App(primary: (_) => FakeEngine(initError: _offline));
      await app.press();
      app.hear(1);
      app.fallbacks.single.fail(_stuck);
      app.hear(2);
      await _settle();
      expect(app.errors, [_stuck]);
      expect(app.fallbacks.first.destroyed, isTrue);
      expect(await app.press(), isTrue);
      app.hear(3);
      expect(app.fallbacks.last.heard, [3]);
    });

    test('between takes a broken engine is replaced without a word', () async {
      final app = _App(primary: (_) => FakeEngine(initError: _offline));
      await app.press();
      app.stop();
      app.fallbacks.single.fail(_stuck);
      await _settle();
      expect(app.errors, isEmpty);
      expect(app.engine.isInitialized, isTrue);
      expect(app.fallbacks.first.destroyed, isTrue);
    });

    test('an engine that is not ready ends the take instead of hearing nothing', () async {
      final app = _App(primary: (_) => FakeEngine(initError: _offline));
      await app.press();
      app.fallbacks.single.initialized = false;
      app
        ..hear(1)
        ..hear(2);
      await _settle();
      expect(app.errors, hasLength(1));
      expect(app.fallbacks.first.heard, isEmpty);
      expect(await app.press(), isTrue);
    });

    test('only the active engine is listened to', () async {
      final app = _App(primary: (_) => FakeEngine());
      await app.press();
      app.primaries.single
        ..say('p')
        ..fail(_stuck)
        ..say('late');
      await _settle();
      expect(app.transcripts, ['p']);
    });

    test('Fallback can be forced on a working Primary and set back', () async {
      final app = _App(primary: (_) => FakeEngine());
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
      expect(app.engine.isWeakerThanUsual, isFalse, reason: 'it was asked for');
      expect(app.prompts, 0);
      app.stop();
      app.engine.forceFallback = false;
      await _settle();
      expect(app.engine.isUsingFallback, isFalse);
      app.engine.forceFallback = true;
      await _settle();
      expect(app.engine.isUsingFallback, isTrue, reason: 'at once when idle');
    });
  });

  group('Primary cannot open', () {
    test('a crash while opening is tried once more at once', () async {
      final app = _App(
        primary: (n) => FakeEngine(initError: n == 0 ? _crashed : null),
      );
      expect(await app.press(), isTrue);
      expect(app.engine.isUsingFallback, isFalse);
      expect(app.primaries, hasLength(2));
      expect(app.prompts, 0);
    });

    test('every press tries it again, however often it failed', () async {
      var works = false;
      final app = _App(
        primary: (_) => FakeEngine(initError: works ? null : _offline),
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

    test('a press waits for a Primary that opens, with Fallback ready', () async {
      final gate = Completer<void>();
      final app = _App(
        primary: (n) => FakeEngine(
          initError: n == 0 ? _offline : null,
          initGate: n == 0 ? null : gate,
        ),
        openLimit: const Duration(seconds: 2),
      );
      await app.engine.warmUp();
      expect(app.engine.isUsingFallback, isTrue);
      expect(app.engine.isInitialized, isTrue);
      expect(app.engine.mayWaitForPrimary, isTrue);
      Timer(const Duration(milliseconds: 150), gate.complete);
      expect(await app.press(), isTrue);
      expect(app.engine.isUsingFallback, isFalse);
    });

    test('it is tried after a take and on a resume, and not in between', () {
      fakeAsync((async) {
        final app = _App(
          primary: (n) => FakeEngine(initError: n < 2 ? _offline : null),
        );
        unawaited(app.engine.warmUp());
        async.elapse(const Duration(hours: 2));
        int tries() => app.primaries.where((p) => p.initCalls > 0).length;
        expect(tries(), 1);
        expect(async.pendingTimers, isEmpty);
        app.engine.refreshPrimary();
        async.elapse(const Duration(seconds: 1));
        expect(tries(), 2);
        expect(app.engine.isUsingFallback, isTrue);
        app.engine.refreshPrimary();
        async.elapse(const Duration(seconds: 1));
        expect(app.engine.isUsingFallback, isFalse);
        unawaited(app.engine.destroyAsync());
        async.flushMicrotasks();
      });
    });

    test('the SDK keeps its client unless that may be broken', () async {
      const slowLease = TajweedError(
        TajweedErrorCode.needsConnection,
        'slow',
        cause: TajweedErrorCause(stage: 'lease', reason: 'timeout'),
      );
      const newerModel =
          TajweedError(TajweedErrorCode.modelUnavailable, 'withdrawn');
      for (final (error, closes) in [
        (slowLease, false),
        (newerModel, false),
        (_offline, false),
        (_refused, false),
        (_crashed, true),
        (_stuck, true),
      ]) {
        final app = _App(primary: (_) => FakeEngine(initError: error));
        await app.press();
        await _settle();
        expect(app.primaries.first.closedClient, closes, reason: '$error');
      }
    });

    test('a press never waits for a hung Primary', () async {
      final app = _App(primary: (_) => FakeEngine(initGate: Completer()));
      final watch = Stopwatch()..start();
      expect(await app.press(), isTrue);
      expect(watch.elapsedMilliseconds, lessThan(500));
      expect(app.engine.isUsingFallback, isTrue);
      app.stop();

      watch.reset();
      expect(await app.press(), isTrue);
      expect(watch.elapsedMilliseconds, lessThan(500));
    });

    test('a press waits again for a Primary that was too slow before', () async {
      final gate = Completer<void>();
      final app = _App(
        primary: (_) => FakeEngine(initGate: gate),
        openLimit: const Duration(milliseconds: 500),
      );
      await app.press();
      expect(app.engine.isUsingFallback, isTrue);
      app.stop();
      Timer(const Duration(milliseconds: 100), gate.complete);
      expect(app.engine.mayWaitForPrimary, isTrue);
      expect(await app.press(), isTrue);
      expect(app.engine.isUsingFallback, isFalse);
    });

    test('a press does not wait for the teardown of the old Primary', () async {
      final teardown = Completer<void>();
      final app = _App(
        primary: (n) => FakeEngine(destroyGate: n == 0 ? teardown : null),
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
      final app = _App(primary: (_) => FakeEngine(prepareError: _crashed));
      expect(await app.press(), isTrue);
      expect(app.engine.isUsingFallback, isTrue);
      expect(app.errors, isEmpty);
    });

    test('without an API key Fallback serves alone', () async {
      final app = _App(primary: (_) => FakeEngine(), apiKey: ' ');
      await app.engine.warmUp();
      expect(await app.press(), isTrue);
      expect(app.engine.isUsingFallback, isTrue);
      expect(app.primaries, isEmpty);
      expect(app.prompts, 0);
    });

    test('on Android 7 Fallback serves alone', () async {
      addTearDown(() => PlatformCapabilities.readStartArguments([]));
      PlatformCapabilities.readStartArguments(['no-main-engine']);
      final app = _App(primary: (_) => FakeEngine());
      await app.engine.warmUp();
      expect(await app.press(), isTrue);
      app.capturing = false;
      app.engine.refreshPrimary();
      await pumpEventQueue();
      expect(app.engine.isUsingFallback, isTrue);
      expect(app.primaries, isEmpty);
      expect(app.prompts, 0);
      expect(app.errors, isEmpty);
    });

    test('only that exact word turns Primary off, and only for one start', () async {
      addTearDown(() => PlatformCapabilities.readStartArguments([]));
      for (final args in [<String>[], [''], ['24'], ['no-main-engine2']]) {
        PlatformCapabilities.readStartArguments(['no-main-engine']);
        PlatformCapabilities.readStartArguments(args);
        final app = _App(primary: (_) => FakeEngine());
        expect(await app.press(), isTrue);
        expect(app.engine.isUsingFallback, isFalse, reason: '$args');
      }
    });
  });

  group('Fallback is slow or broken', () {
    test('a Primary that opens first starts the take', () async {
      final opening = Completer<void>();
      final app = _App(
        primary: (_) => FakeEngine(initGate: opening),
        fallback: (_) => FakeEngine(initGate: Completer()),
      );
      final press = app.press();
      await Future<void>.delayed(const Duration(milliseconds: 80));
      opening.complete();
      expect(await press.timeout(const Duration(seconds: 1)), isTrue);
      expect(app.engine.isUsingFallback, isFalse);
    });

    test('one that never loads ends the press, and the next starts over', () async {
      final app = _App(
        primary: (_) => FakeEngine(initError: _offline),
        fallback: (n) => FakeEngine(initGate: n == 0 ? Completer() : null),
        loadTimeout: const Duration(milliseconds: 100),
      );
      await expectLater(app.press(), throwsA(isA<TimeoutException>()));
      expect(await app.press(), isTrue);
      expect(app.engine.isUsingFallback, isTrue);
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
        primary: (_) => FakeEngine(
          cached: healthy || random.nextInt(4) > 0,
          initError: failure(),
          verifyError: failure(),
          prepareError: failure(),
          initGate: delay(),
          destroyGate: delay(),
        ),
        fallback: (_) => FakeEngine(initGate: delay()),
        openLimit: const Duration(milliseconds: 4),
      );
      unawaited(app.engine.warmUp());
      for (var step = 0; step < 25; step++) {
        app
          ..online = random.nextBool()
          ..consent = random.nextBool();
        final ok = await app.press().timeout(const Duration(seconds: 30));
        expect(ok, isTrue, reason: 'seed $seed step $step');
        app.hear(step);
        if (random.nextBool()) {
          app.primaries.last.fail(random.nextBool() ? _crashed : _stuck);
        }
        if (app.fallbacks.isNotEmpty && random.nextInt(3) == 0) {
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

      // All trouble is over: at most the engine built before then still fails.
      healthy = true;
      app
        ..online = true
        ..consent = true;
      for (var i = 0; i < 3; i++) {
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
    // A busy computer needs longer, a stuck engine never ends.
  }, timeout: const Timeout(Duration(minutes: 2)));

  group('Primary comes back', () {
    test('it is tried again when the first question to it failed', () async {
      final app = _App(
        primary: (build) =>
            FakeEngine()..cacheError = build == 0 ? _offline : null,
      );
      await app.engine.warmUp();
      expect(app.engine.isUsingFallback, isTrue);
      expect(await app.press(), isTrue);
      expect(app.engine.isUsingFallback, isFalse);
    });

    test('a slow Primary has Fallback loaded beside it, and drops it', () {
      fakeAsync((time) {
        final gate = Completer<void>();
        final app = _App(primary: (_) => FakeEngine(initGate: gate));
        unawaited(app.engine.warmUp());
        time.elapse(const Duration(seconds: 5));
        expect(app.fallbacks, isEmpty);
        time.elapse(const Duration(seconds: 2));
        expect(app.fallbacks.single.isInitialized, isTrue);
        expect(app.engine.isUsingFallback, isFalse);
        gate.complete();
        time.elapse(const Duration(seconds: 1));
        expect(app.engine.isUsingFallback, isFalse);
        expect(app.engine.isInitialized, isTrue);
        expect(app.fallbacks.single.destroyed, isTrue);
        unawaited(app.engine.destroyAsync());
        time.elapse(const Duration(seconds: 1));
      });
    });

    test('the reader is told of Fallback only when nothing else explains it', () async {
      final fine = _App(primary: (_) => FakeEngine());
      await fine.press();
      expect(fine.engine.isWeakerThanUsual, isFalse);

      final offline = _App(primary: (_) => FakeEngine(initError: _offline));
      await offline.press();
      expect(offline.engine.isWeakerThanUsual, isTrue);

      final later = _App(primary: (_) => FakeEngine(cached: false))
        ..consent = false;
      await later.press();
      expect(later.engine.isUsingFallback, isTrue);
      expect(later.engine.isWeakerThanUsual, isFalse);

      final noKey = _App(primary: (_) => FakeEngine(), apiKey: '');
      await noKey.press();
      expect(noKey.engine.isWeakerThanUsual, isFalse);
    });

    test('changed Tajweed rules survive both switches', () async {
      const rules = TajweedConfig(checkMadd: false, checkShaddah: false);
      var works = false;
      final app = _App(
        primary: (_) => FakeEngine(initError: works ? null : _offline),
      );
      app.engine.updateTajweedConfig(rules);
      await app.press();
      expect(app.fallbacks.single.config?.tajweed, rules);
      app.stop();
      works = true;
      await app.press();
      expect(app.engine.isUsingFallback, isFalse);
      expect(app.primaries.last.config?.tajweed, rules);
    });
  });

  group('Model download', () {
    test('whoever went on without it finds Fallback ready at app start',
        () async {
      final app = _App(primary: (_) => FakeEngine(cached: false));
      await app.engine.warmUp();
      expect(app.fallbacks, isEmpty, reason: 'they may still want Primary');
      await app.engine.warmUp(recitesOffline: true);
      expect(app.fallbacks.single.isInitialized, isTrue);
      expect(app.prompts, 0);
    });

    test('"Later" records on Fallback, and the next press asks again', () async {
      final app = _App(primary: (_) => FakeEngine(cached: false))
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
        primary: (n) => FakeEngine(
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
      final app = _App(primary: (_) => FakeEngine(cached: false))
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
        primary: (_) => FakeEngine(cached: false, initGate: Completer()),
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

    test('a download that trips goes on, the yes still counts', () async {
      final progress = <int>[];
      final app = _App(
        primary: (build) => FakeEngine(
          cached: false,
          initError: build == 0 ? _crashed : null,
        ),
      )..capturing = true;
      await app.engine.prepareForCapture(
        confirmModelDownload: () async => true,
        onDownloadProgress: (done, _) => progress.add(done),
      );
      expect(app.engine.isUsingFallback, isFalse);
      expect(app.primaries, hasLength(2));
      expect(progress, hasLength(2));
    });

    test('a Fallback that loads late does not push out Primary', () async {
      final slow = Completer<void>();
      final app = _App(
        primary: (_) => FakeEngine(cached: false),
        fallback: (_) => FakeEngine(initGate: slow),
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
        primary: (n) => FakeEngine(initError: n < 2 ? _damaged : null),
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
        primary: (n) => FakeEngine(initError: n == 0 ? _damaged : null),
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
            ? FakeEngine(cached: false, initError: TimeoutException('open'))
            : FakeEngine(),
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
        primary: (_) => FakeEngine(cached: false, initError: _refused),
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
        primary: (n) => FakeEngine(initError: n < 2 ? _refused : null),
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
      final app = _App(primary: (_) => FakeEngine(cached: false));
      expect(await Future.wait([app.press(), app.press()]), [true, true]);
      expect(app.prompts, 1);
      expect(app.primaries.single.initCalls, 1);
    });
  });

  group('Voice search', () {
    test('moves to Fallback when Primary cannot start it', () async {
      final app = _App(primary: (_) => FakeEngine(searchError: _crashed));
      await app.press();
      await app.engine.startSearch();
      expect(app.engine.isUsingFallback, isTrue);
      expect(app.fallbacks.single.searches, 1);
    });

    test('ends when Primary fails during it', () async {
      final app = _App(primary: (_) => FakeEngine());
      await app.press();
      await app.engine.startSearch();
      app.primaries.single.fail(_stuck);
      app.engine.clearSearch();
      await _settle();
      expect(app.errors, [_stuck]);
      expect(await app.press(), isTrue);
      expect(app.engine.isUsingFallback, isFalse);
    });
  });

  group('Web, where Fallback is a download too', () {
    test('a Primary that cannot be reached leaves the download to Fallback', () async {
      final answer = Completer<void>();
      final app = _App(
        primary: (_) => FakeEngine(cacheGate: answer, initError: _offline),
        fallback: (_) => FakeEngine(cached: false),
        hasBundledFallback: false,
      );
      final press = app.press();
      await Future<void>.delayed(const Duration(milliseconds: 250));
      expect(app.prompts, 1);
      answer.completeError(TimeoutException('no host answers'));
      expect(await press, isTrue);
      expect(app.engine.isUsingFallback, isTrue);
      expect(app.prompts, 1);
      expect(app.primaries.fold(0, (sum, p) => sum + p.initCalls), 1);
    });

    test('a Primary that gave no answer is still downloaded before Fallback', () async {
      final answer = Completer<void>();
      final app = _App(
        primary: (n) =>
            FakeEngine(cached: false, cacheGate: n == 0 ? answer : null),
        fallback: (_) => FakeEngine(cached: false),
        hasBundledFallback: false,
      );
      final press = app.press();
      await Future<void>.delayed(const Duration(milliseconds: 250));
      expect(app.prompts, 1);
      answer.completeError(TimeoutException('storage() waits for a download'));
      expect(await press, isTrue);
      expect(app.engine.isUsingFallback, isFalse);
      expect(app.fallbacks.every((f) => f.initCalls == 0), isTrue);
    });

    test('a Primary that answers after the question is what gets downloaded', () async {
      final answer = Completer<void>();
      final app = _App(
        primary: (_) => FakeEngine(cached: false, cacheGate: answer),
        fallback: (_) => FakeEngine(cached: false),
        hasBundledFallback: false,
      );
      final press = app.press();
      await Future<void>.delayed(const Duration(milliseconds: 250));
      expect(app.prompts, 1);
      answer.complete();
      expect(await press, isTrue);
      expect(app.prompts, 1);
      expect(app.engine.isUsingFallback, isFalse);
      expect(app.fallbacks.every((f) => f.initCalls == 0), isTrue);
    });

    test('a Primary on the device that opens slowly is waited for', () async {
      final gate = Completer<void>();
      final app = _App(
        primary: (_) => FakeEngine(initGate: gate),
        fallback: (_) => FakeEngine(cached: false),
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
        primary: (_) => FakeEngine(cached: false),
        fallback: (_) => FakeEngine(cached: false),
        hasBundledFallback: false,
      )..consent = false;
      expect(await app.press(), isFalse);
      expect(await app.press(), isFalse);
      expect(app.prompts, 2);
      expect(app.fallbacks.every((f) => f.initCalls == 0), isTrue);
    });

    test('one consent covers Fallback when Primary fails to download', () async {
      final app = _App(
        primary: (_) => FakeEngine(cached: false, initError: _offline),
        fallback: (_) => FakeEngine(cached: false),
        hasBundledFallback: false,
      );
      expect(await app.press(), isTrue);
      expect(app.engine.isUsingFallback, isTrue);
      expect(app.prompts, 1);
    });

    test('cancelling while waiting on slow Primary answer after consent unblocks immediately', () async {
      final answer = Completer<void>();
      final app = _App(
        primary: (_) => FakeEngine(cached: false, cacheGate: answer),
        fallback: (_) => FakeEngine(cached: false),
        hasBundledFallback: false,
      );
      final press = app.press();
      await Future<void>.delayed(const Duration(milliseconds: 250));
      expect(app.prompts, 1);
      expect(app.engine.isDownloading, isTrue);

      await app.engine.cancelPendingDownload();
      expect(await press, isFalse);
      expect(app.engine.isDownloading, isFalse);
      expect(app.primaries.every((p) => p.initCalls == 0), isTrue);
      expect(app.fallbacks.every((f) => f.initCalls == 0), isTrue);

      answer.complete();
      await _settle();
      expect(app.primaries.every((p) => p.initCalls == 0), isTrue);
    });

    test('prepareTracker and startSearch failures without cached Fallback do not attach Fallback or emit mode change', () async {
      for (final trigger in ['prepareTracker', 'startSearch']) {
        final modeChanges = <(bool, Object?)>[];
        final repository = _FakeRepository();
        final primaries = <FakeEngine>[];
        final fallbacks = <FakeEngine>[];
        final engine = FallbackRecitationEngine(
          repository: repository,
          apiKey: 'key',
          initialConfig: const TrackerConfig(),
          initialTajweed: true,
          hasBundledFallback: false,
          isOnlineCheck: () async => true,
          isCaptureActive: () => false,
          onEngineModeChanged: (usingFallback, reason) {
            modeChanges.add((usingFallback, reason));
          },
          primaryFactory: (_, _) {
            final p = FakeEngine()..repository = repository;
            primaries.add(p);
            return p;
          },
          fallbackFactory: (_, _) {
            final f = FakeEngine(cached: false)..repository = repository;
            fallbacks.add(f);
            return f;
          },
        );
        addTearDown(engine.destroyAsync);

        await engine.warmUp();
        expect(engine.isUsingFallback, isFalse);

        if (trigger == 'prepareTracker') {
          primaries.single.prepareError = _offline;
        } else {
          primaries.single.searchError = _offline;
        }
        final call = trigger == 'prepareTracker'
            ? engine.prepareTracker(
                surah: 2,
                ayah: 1,
                config: const TrackerConfig(),
                isTajweed: true,
              )
            : engine.startSearch();
        await expectLater(call, throwsA(_offline), reason: trigger);
        expect(engine.isUsingFallback, isFalse, reason: trigger);
        expect(modeChanges, isEmpty, reason: trigger);
        expect(fallbacks.every((f) => !f.initialized), isTrue, reason: trigger);
      }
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
      // A web release loses the class of a rule: its name must say the same.
      for (final rule in <rq_legacy.TajweedRule>[
        const rq_legacy.NormalMaddRule(),
        const rq_legacy.MonfaselMaddRule(),
        const rq_legacy.MottaselMaddRule(),
        const rq_legacy.MottaselMaddPauseRule(),
        const rq_legacy.AaredMaddRule(),
        const rq_legacy.LazemMaddRule(),
        const rq_legacy.LeenMaddRule(),
        const rq_legacy.ShaddahRule(),
        for (final name in ['Mushaddad Noon', 'Mushaddad Meem'])
          rq_legacy.MushaddadGhunnahRule.withNames(nameAr: '', nameEn: name),
      ]) {
        expect(
          LegacyRecitationEngine.mapLegacyRuleId(
            rq_legacy.MaddRule(name: rule.name, goldenLen: rule.goldenLen),
          ),
          LegacyRecitationEngine.mapLegacyRuleId(rule),
          reason: rule.name.en,
        );
      }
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
