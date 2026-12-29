import 'dart:async';
import 'dart:io' show sleep;
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quran_tarteel/quran_tarteel.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:the_great_quran/engine/tarteel_engine.dart';

const _incompleteKey = 'primary_model_download_incomplete';

Int16List _seconds(int n) => Int16List(16000 * n);

Future<void> _until(bool Function() done) async {
  final watch = Stopwatch()..start();
  while (!done()) {
    if (watch.elapsedMilliseconds > 4000) fail('Condition not reached.');
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  /// A runner on a ready model, with the errors it reports.
  Future<(AppSdkRunner, List<Object>)> open(
    _FakeSdkSession Function() session, {
    Duration? pushTimeout,
  }) async {
    final runner = AppSdkRunner(
      apiKey: 'qlk_v1_test',
      pushTimeout: pushTimeout,
      closeTimeout: const Duration(milliseconds: 20),
      clientFactory: (_, _) async =>
          _FakeSdkClient(readyModel: _FakeSdkModel(sessionFactory: session)),
    );
    final errors = <Object>[];
    runner.transcriptionStream.listen((_) {}, onError: errors.add);
    addTearDown(runner.destroyAsync);
    await runner.initialize();
    return (runner, errors);
  }

  group('Qalqalah', () {
    /// Recites on a model whose sessions give [heads]. [strict] refuses to
    /// open for another one, as the web SDK does.
    Future<(AppSdkRunner, List<Object>, int, List<List<String>?>)> recite(
      List<String> heads, {
      bool calibrated = true,
      bool strict = false,
    }) async {
      final asked = <List<String>?>[];
      final sessions = <_FakeSdkSession>[];
      final runner = AppSdkRunner(
        apiKey: 'qlk_v1_test',
        closeTimeout: const Duration(milliseconds: 20),
        clientFactory: (_, _) async => _FakeSdkClient(
          readyModel: _FakeSdkModel(
            calibration: calibrated ? _FakeSdkCalibration() : null,
            onSession: (options) {
              asked.add(options.heads);
              if (strict &&
                  options.heads!.contains('attr_qalqalah') &&
                  !heads.contains('attr_qalqalah')) {
                throw const TajweedError(
                  TajweedErrorCode.invalidArgument,
                  'unknown head "attr_qalqalah"',
                );
              }
            },
            sessionFactory: () {
              sessions.add(_FakeSdkSession(
                heads: heads,
                // The first one is verify's, which waits for an answer.
                onPush: sessions.isEmpty
                    ? () async => sessions.first.emitChunk(0)
                    : null,
              ));
              return sessions.last;
            },
          ),
        ),
      );
      addTearDown(runner.destroyAsync);
      final errors = <Object>[];
      var results = 0;
      runner.transcriptionStream.listen((_) => results++, onError: errors.add);
      await runner.initialize();
      await runner.verify(); // a session of its own
      runner.transcribe(_seconds(1));
      await _until(() => sessions.length == 2 && sessions.last.pushedCount > 0);
      sessions.last.emitChunk(0, speech: true, tokens: 1);
      await _until(() => results + errors.length > 0);
      return (runner, errors, results, asked);
    }

    test('is checked with its output and threshold', () async {
      final (runner, errors, results, asked) = await recite(const [
        'log_probs',
        'attr_qalqalah',
      ]);
      expect(errors, isEmpty);
      expect(results, 1);
      expect(runner.calibratedQalqalahTau, 0.433);
      expect(asked, everyElement(contains('attr_qalqalah')));
    });

    for (final strict in [false, true]) {
      test('a model without it still listens (refuses: $strict)', () async {
        final (runner, errors, results, _) = await recite(const [
          'log_probs',
        ], strict: strict);
        expect(errors, isEmpty);
        expect(results, 1);
        expect(runner.calibratedQalqalahTau, isNull);
      });
    }

    test('is not asked for without a threshold', () async {
      final (runner, errors, results, asked) = await recite(
        const ['log_probs'],
        calibrated: false,
        strict: true,
      );
      expect(errors, isEmpty);
      expect(results, 1);
      expect(runner.calibratedQalqalahTau, isNull);
      expect(asked, everyElement(isNot(contains('attr_qalqalah'))));
    });
  });

  group('Download', () {
    test('a partial download does not count as a model on the device', () async {
      final prefs = await SharedPreferences.getInstance();
      var prefetches = 0;
      final runner = AppSdkRunner(
        apiKey: 'qlk_v1_test',
        clientFactory: (_, _) async => _FakeSdkClient(
          stored: false,
          onPrefetch: (_) async {
            if (++prefetches == 1) throw TimeoutException('link down');
          },
          readyModel: _FakeSdkModel(sessionFactory: () => _FakeSdkSession()),
        ),
      );
      addTearDown(runner.destroyAsync);
      await expectLater(runner.initialize(), throwsA(isA<TimeoutException>()));
      // The SDK now lists the partial build, but it is not whole.
      expect(prefs.getBool(_incompleteKey), isTrue);
      expect(await runner.isModelCached(), isFalse);

      await runner.initialize();
      expect(prefetches, 2);
      expect(await runner.isModelCached(), isTrue);
    });

    test('cancelling ends it at once and the same client can go on', () async {
      late final _FakeSdkClient client;
      client = _FakeSdkClient(
        stored: false,
        onPrefetch: (_) => client.cancels == 0
            ? Completer<void>().future
            : Future<void>.value(),
        readyModel: _FakeSdkModel(sessionFactory: () => _FakeSdkSession()),
      );
      final runner = AppSdkRunner(
        apiKey: 'qlk_v1_test',
        clientFactory: (_, _) async => client,
      );
      addTearDown(runner.destroyAsync);
      final cancelled = expectLater(
        runner.initialize(),
        throwsA(
          isA<TajweedError>()
              .having((e) => e.code, 'code', TajweedErrorCode.cancelled),
        ),
      );
      await _until(() => client.prefetches == 1);
      await runner.cancelPendingDownload();
      await cancelled;
      expect(client.cancels, 1);
      expect(client.isClosed, isFalse);
      await runner.initialize();
      expect(runner.isInitialized, isTrue);
    });

    test('one that goes on after the cancel counts once it is whole', () async {
      // Only Android can stop the transfer itself.
      for (final (platform, goesOn) in [
        (TargetPlatform.windows, true),
        (TargetPlatform.android, false),
      ]) {
        debugDefaultTargetPlatformOverride = platform;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        SharedPreferences.setMockInitialValues({});
        final transfer = Completer<void>();
        final client = _FakeSdkClient(
          stored: false,
          onPrefetch: (_) => transfer.future,
          readyModel: _FakeSdkModel(sessionFactory: () => _FakeSdkSession()),
        );
        final runner = AppSdkRunner(
          apiKey: 'qlk_v1_test',
          clientFactory: (_, _) async => client,
        );
        final cancelled =
            expectLater(runner.initialize(), throwsA(isA<TajweedError>()));
        await _until(() => client.prefetches == 1);
        await runner.cancelPendingDownload();
        await cancelled;
        expect(await runner.isModelCached(), isFalse);
        expect(client.prefetches, goesOn ? 2 : 1);
        transfer.complete();
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(await runner.isModelCached(), goesOn, reason: '$platform');
        await runner.destroyAsync();
      }
      debugDefaultTargetPlatformOverride = null;
    });

    test('opening a stored model starts no download, also when cancelled', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      for (final cancel in [false, true]) {
        final opening = Completer<TajweedModel>();
        var asked = false;
        final client = _FakeSdkClient(
          onModel: (_) {
            asked = true;
            return opening.future;
          },
        );
        final runner = AppSdkRunner(
          apiKey: 'qlk_v1_test',
          clientFactory: (_, _) async => client,
        );
        final opened = runner.initialize().then((_) => true, onError: (_) => false);
        await _until(() => asked);
        if (cancel) await runner.cancelPendingDownload();
        opening.complete(_FakeSdkModel(sessionFactory: () => _FakeSdkSession()));
        expect(await opened, !cancel);
        expect(client.prefetches, 0);
        await runner.destroyAsync();
      }
      debugDefaultTargetPlatformOverride = null;
    });

    test('a model with a missing file is downloaded, not opened again', () async {
      var isMissing = true;
      final client = _FakeSdkClient(
        onPrefetch: (_) async => isMissing = false,
        onModel: (_) async => isMissing
            ? throw const TajweedError(TajweedErrorCode.modelMissing, 'gone')
            : _FakeSdkModel(sessionFactory: () => _FakeSdkSession()),
      );
      final runner = AppSdkRunner(
        apiKey: 'qlk_v1_test',
        clientFactory: (_, _) async => client,
      );
      addTearDown(runner.destroyAsync);
      expect(await runner.isModelCached(), isTrue);
      await expectLater(runner.initialize(), throwsA(isA<TajweedError>()));
      expect(await runner.isModelCached(), isFalse);
      await runner.initialize();
      expect(client.prefetches, 1);
    });

    test('damaged files that cannot be removed are not hidden', () async {
      const busy = TajweedError(TajweedErrorCode.storageFailed, 'busy');
      for (final failures in [1, 2]) {
        final client = _FakeSdkClient(removeFailures: List.filled(failures, busy));
        final runner = AppSdkRunner(
          apiKey: 'qlk_v1_test',
          clientFactory: (_, _) async => client,
        );
        addTearDown(runner.destroyAsync);
        final removed = await runner
            .removeCachedModels()
            .then((_) => true, onError: (_) => false);
        expect(removed, failures == 1, reason: 'asked twice, as the SDK says');
      }
    });

    test('one that moves forward is not cut off, with or without a listener', () async {
      for (final listen in [true, false]) {
        SharedPreferences.setMockInitialValues({});
        final runner = AppSdkRunner(
          apiKey: 'qlk_v1_test',
          modelConnectTimeout: const Duration(milliseconds: 400),
          modelStallTimeout: const Duration(milliseconds: 400),
          clientFactory: (_, _) async => _FakeSdkClient(
            stored: false,
            onPrefetch: (onProgress) async {
              for (var p = 25; p <= 100; p += 25) {
                await Future<void>.delayed(const Duration(milliseconds: 150));
                onProgress?.call(p, 100);
              }
            },
            readyModel: _FakeSdkModel(sessionFactory: () => _FakeSdkSession()),
          ),
        );
        final progress = <int>[];
        await runner.initialize(
          onDownloadProgress: listen ? (done, _) => progress.add(done) : null,
        );
        expect(progress, listen ? [25, 50, 75, 100] : isEmpty);
        await runner.destroyAsync();
      }
    });

    test('one that never starts fails and frees the way for the next', () async {
      late _FakeSdkClient hung;
      final first = AppSdkRunner(
        apiKey: 'qlk_v1_test',
        modelConnectTimeout: const Duration(milliseconds: 80),
        closeTimeout: const Duration(milliseconds: 20),
        clientFactory: (_, _) async => hung = _FakeSdkClient(
          stored: false,
          onPrefetch: (_) => Completer<void>().future,
        ),
      );
      await expectLater(first.initialize(), throwsA(isA<TimeoutException>()));
      expect(hung.isClosed, isTrue);
      final (second, _) = await open(_FakeSdkSession.new);
      expect(second.isInitialized, isTrue);
      await first.destroyAsync();
    });
  });

  group('Stuck engine', () {
    test('a model that never opens fails and closes its client', () async {
      late _FakeSdkClient hung;
      final runner = AppSdkRunner(
        apiKey: 'qlk_v1_test',
        modelOpenTimeout: const Duration(milliseconds: 80),
        closeTimeout: const Duration(milliseconds: 20),
        clientFactory: (_, _) async => hung = _FakeSdkClient(
          onModel: (_) => Completer<TajweedModel>().future,
        ),
      );
      await expectLater(runner.initialize(), throwsA(isA<TimeoutException>()));
      expect(hung.isClosed, isTrue);
      await runner.destroyAsync();
    });

    test('a push that never returns is reported once', () async {
      late _FakeSdkSession session;
      final (runner, errors) = await open(
        () => session = _FakeSdkSession(onPush: () => Completer<void>().future),
        pushTimeout: const Duration(milliseconds: 80),
      );
      runner
        ..transcribe(_seconds(1))
        ..transcribe(_seconds(1));
      await _until(() => errors.isNotEmpty);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(errors.single, isA<TimeoutException>());
      expect(session.wasCancelled, isTrue);
      expect(session.pushedCount, 1);
    });

    test('time the app was frozen by the OS does not count', () async {
      final (runner, errors) = await open(
        () => _FakeSdkSession(
          onPush: () => Future<void>.delayed(const Duration(milliseconds: 250)),
        ),
        pushTimeout: const Duration(milliseconds: 200),
      );
      runner.transcribe(_seconds(1));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      sleep(const Duration(milliseconds: 600));
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(errors, isEmpty);
    });

    test('a push that is slow while chunks still come out is not stuck', () async {
      late _FakeSdkSession session;
      final (runner, errors) = await open(
        () => session = _FakeSdkSession(
          onPush: () async {
            for (var i = 0; i < 6; i++) {
              await Future<void>.delayed(const Duration(milliseconds: 80));
              session.emitChunk(i);
            }
          },
        ),
        pushTimeout: const Duration(milliseconds: 250),
      );
      final heard = <TranscriptionResult>[];
      runner.transcriptionStream.listen(heard.add, onError: (_) {});
      runner.transcribe(_seconds(1));
      await _until(() => heard.length == 6);
      expect(errors, isEmpty);
    });

    test('audio that gets no answer is reported', () async {
      final (runner, errors) = await open(
        _FakeSdkSession.new,
        pushTimeout: const Duration(milliseconds: 80),
      );
      runner.transcribe(_seconds(11));
      await Future<void>.delayed(const Duration(milliseconds: 120));
      runner.transcribe(_seconds(1));
      await _until(() => errors.isNotEmpty);
      expect(errors.single, isA<TimeoutException>());
    });

    test('an engine that falls far behind is reported, no audio is dropped silently', () async {
      final gate = Completer<void>();
      final (runner, errors) = await open(
        () => _FakeSdkSession(onPush: () => gate.future),
      );
      for (var i = 0; i < 40; i++) {
        runner.transcribe(_seconds(1));
      }
      gate.complete();
      await _until(() => errors.isNotEmpty);
      expect(errors.single, isA<TimeoutException>());
    });

    test('verify passes a working model and throws for a stuck one', () async {
      late _FakeSdkSession session;
      final (good, _) = await open(
        () => session = _FakeSdkSession(
          onPush: () async => session.emitChunk(0),
        ),
      );
      await good.verify();
      expect(session.pushedCount, 1);
      expect(session.wasCancelled, isTrue);
      // One takes no audio, the other takes it and never answers.
      for (final onPush in [() => Completer<void>().future, null]) {
        final (stuck, _) = await open(
          () => _FakeSdkSession(onPush: onPush),
          pushTimeout: const Duration(milliseconds: 80),
        );
        await expectLater(stuck.verify(), throwsA(isA<TimeoutException>()));
      }
    });
  });

  group('Session lifecycle', () {
    test('after a crash the same model takes audio again in a new session', () async {
      final sessions = <_FakeSdkSession>[];
      final (runner, errors) = await open(() {
        sessions.add(
          _FakeSdkSession(
            pushError: sessions.isEmpty
                ? const TajweedError(TajweedErrorCode.engineFailed, 'crashed')
                : null,
          ),
        );
        return sessions.last;
      });
      runner.transcribe(_seconds(1));
      await _until(() => errors.isNotEmpty);

      runner.resetBuffer();
      for (var i = 0; i < 16; i++) {
        runner.transcribe(_seconds(1));
      }
      await _until(() => sessions.length == 2 && sessions.last.pushedCount == 16);
      expect(sessions.first.wasCancelled, isTrue);
      expect(errors, hasLength(1));
    });

    test('if that new session is closed at once, nothing of the voice is lost', () async {
      final sessions = <_FakeSdkSession>[];
      final (runner, errors) = await open(() {
        sessions.add(_FakeSdkSession(
          pushError: sessions.length == 1
              ? const TajweedError(TajweedErrorCode.sessionClosed, 'closed')
              : null,
        ));
        return sessions.last;
      });
      runner.transcribe(Int16List(5120));
      await _until(() => sessions.isNotEmpty && sessions.last.pushedCount == 1);
      for (var i = 0; i < 6; i++) {
        sessions.last.emitChunk(i, speech: i >= 2);
        await Future<void>.delayed(Duration.zero);
        if (i == 5) break;
        runner.transcribe(Int16List(5120));
        await _until(() => sessions.last.pushedCount == i + 2);
      }
      runner.transcribe(Int16List(5120));
      await _until(() => sessions.length == 3 && sessions.last.pushedCount == 7);
      expect(errors, isEmpty);
    });

    test('a voice the model writes nothing of is given to a new session', () async {
      final sessions = <_FakeSdkSession>[];
      final (runner, errors) = await open(() {
        sessions.add(_FakeSdkSession());
        return sessions.last;
      });
      final results = <TranscriptionResult>[];
      runner.transcriptionStream.listen(results.add);
      Future<void> hear(int chunks, {bool speech = true, int tokens = 0}) async {
        for (var i = 0; i < chunks; i++) {
          final session = sessions.isEmpty ? null : sessions.last;
          final int index = session?.pushedCount ?? 0;
          runner.transcribe(Int16List(5120));
          await _until(
            () => sessions.isNotEmpty && sessions.last.pushedCount > index,
          );
          sessions.last.emitChunk(index, speech: speech, tokens: tokens);
          await Future<void>.delayed(Duration.zero);
        }
      }

      // A long held sound, a pause and a voice that is written: all normal.
      await hear(12, tokens: 1);
      await hear(3, speech: false, tokens: 1);
      await hear(2, tokens: 1);
      await hear(9, tokens: 2);
      expect(sessions, hasLength(1));

      // A pause and a voice, and nothing is written.
      await hear(2, speech: false, tokens: 2);
      await hear(4, tokens: 2);
      expect(sessions, hasLength(1));
      runner.transcribe(Int16List(5120));
      await _until(() => sessions.length == 2 && sessions.last.pushedCount > 0);
      expect(sessions.first.wasCancelled, isTrue);
      // The voice, the end of the pause before it, and the newest audio.
      await _until(() => sessions.last.pushedCount == 4 + 2 + 1);

      // It is not tried over and over on a noise, though the new session hears
      // the pause before it again.
      sessions.last.emitChunk(0);
      for (var i = 1; i < 7; i++) {
        sessions.last.emitChunk(i, speech: true);
      }
      await hear(12);
      expect(sessions, hasLength(2));

      // What it writes goes on after what was written before.
      await hear(1, tokens: 1);
      await Future<void>.delayed(Duration.zero);
      expect(results.last.text, 'aaa');
      expect(results.last.timestamps.last, greaterThan(8));
      expect(results.last.streamEpoch, results.first.streamEpoch);
      expect(errors, isEmpty);
    });

    test('a new take hears nothing of a voice that was not written', () async {
      final sessions = <_FakeSdkSession>[];
      final (runner, _) = await open(() {
        sessions.add(_FakeSdkSession());
        return sessions.last;
      });
      runner.transcribe(Int16List(5120));
      await _until(() => sessions.isNotEmpty && sessions.last.pushedCount == 1);
      sessions.last.emitChunk(0);
      for (var i = 1; i < 6; i++) {
        sessions.last.emitChunk(i, speech: true);
      }
      await Future<void>.delayed(Duration.zero);
      runner.resetBuffer();
      runner.transcribe(Int16List(5120));
      await _until(() => sessions.length == 2);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(sessions.last.pushedCount, 1);
    });

    test('a client that fails to close is closed again', () async {
      var closes = 0;
      final runner = AppSdkRunner(
        apiKey: 'qlk_v1_test',
        clientFactory: (_, _) async => _FakeSdkClient(
          onClose: () async {
            if (++closes == 1) {
              throw const TajweedError(TajweedErrorCode.engineFailed, 'close');
            }
          },
          readyModel: _FakeSdkModel(sessionFactory: () => _FakeSdkSession()),
        ),
      );
      await runner.initialize();
      await runner.destroyAsync();
      expect(closes, 2);
    });

    test('a new client waits until the old one is closed', () async {
      final closing = Completer<void>();
      final first = AppSdkRunner(
        apiKey: 'qlk_v1_test',
        closeTimeout: const Duration(milliseconds: 20),
        clientFactory: (_, _) async => _FakeSdkClient(
          onClose: () => closing.future,
          readyModel: _FakeSdkModel(sessionFactory: () => _FakeSdkSession()),
        ),
      );
      await first.initialize();
      await first.destroyAsync();
      var opened = false;
      final second = open(_FakeSdkSession.new).then((_) => opened = true);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(opened, isFalse);
      closing.complete();
      await second;
      expect(opened, isTrue);
    });

    test('a hung client.close fails fast on retries until it completes', () async {
      final closing = Completer<void>();
      final first = AppSdkRunner(
        apiKey: 'qlk_v1_test',
        closeTimeout: const Duration(milliseconds: 20),
        clientCreateTimeout: const Duration(milliseconds: 80),
        clientFactory: (_, _) async => _FakeSdkClient(
          onClose: () => closing.future,
          readyModel: _FakeSdkModel(sessionFactory: () => _FakeSdkSession()),
        ),
      );
      await first.initialize();
      await first.destroyAsync();

      AppSdkRunner makeRetry() => AppSdkRunner(
            apiKey: 'qlk_v1_test',
            closeTimeout: const Duration(milliseconds: 20),
            clientCreateTimeout: const Duration(milliseconds: 80),
            clientFactory: (_, _) async => _FakeSdkClient(
              readyModel: _FakeSdkModel(sessionFactory: () => _FakeSdkSession()),
            ),
          );

      final retry1 = makeRetry();
      addTearDown(retry1.destroyAsync);
      await expectLater(retry1.initialize(), throwsA(isA<TimeoutException>()));

      // Subsequent retry must fail immediately instead of waiting another timeout.
      final retry2 = makeRetry();
      addTearDown(retry2.destroyAsync);
      final fastWatch = Stopwatch()..start();
      await expectLater(retry2.initialize(), throwsA(isA<TimeoutException>()));
      fastWatch.stop();
      expect(fastWatch.elapsedMilliseconds, lessThan(40));

      // Once the hung close finally completes, recovery works automatically.
      closing.complete();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final retry3 = makeRetry();
      addTearDown(retry3.destroyAsync);
      await retry3.initialize();
      expect(retry3.isInitialized, isTrue);
    });

    test('TajweedEnded with cancelled on active epoch allows reopening session cleanly', () async {
      final sessions = <_FakeSdkSession>[];
      final runner = AppSdkRunner(
        apiKey: 'qlk_v1_test',
        clientFactory: (_, _) async => _FakeSdkClient(
          readyModel: _FakeSdkModel(
            sessionFactory: () {
              final s = _FakeSdkSession();
              sessions.add(s);
              return s;
            },
          ),
        ),
      );

      final errors = <Object>[];
      final sub = runner.transcriptionStream.listen((_) {}, onError: errors.add);

      await runner.initialize();
      runner.transcribe(Int16List.fromList([100, 200, 300]));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(sessions, hasLength(1));

      // Simulate unexpected TajweedEnded(error, cancelled) on active epoch.
      sessions.first.emitEvent(
        const TajweedEnded(
          TajweedEndReason.error,
          TajweedError(TajweedErrorCode.cancelled, 'cancelled'),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(errors, isEmpty);

      // Next chunk must reopen a fresh session instead of silently dropping audio.
      expect(runner.currentStreamEpoch, 0);
      runner.transcribe(Int16List.fromList([400, 500, 600]));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(sessions, hasLength(2));
      expect(sessions[1].pushedCount, 1);
      expect(runner.currentStreamEpoch, 1);

      await sub.cancel();
      await runner.destroyAsync(closeClient: true);
    });

    test('persistent sessionClosed after reopen promotes to engineFailed so fallback triggers', () async {
      final runner = AppSdkRunner(
        apiKey: 'qlk_v1_test',
        clientFactory: (_, _) async => _FakeSdkClient(
          readyModel: _FakeSdkModel(
            sessionFactory: () => _FakeSdkSession(
              pushError: const TajweedError(
                TajweedErrorCode.sessionClosed,
                'Session permanently closed.',
              ),
            ),
          ),
        ),
      );

      final errors = <Object>[];
      final sub = runner.transcriptionStream.listen((_) {}, onError: errors.add);

      await runner.initialize();
      runner.transcribe(Int16List.fromList([100, 200, 300]));
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(errors, hasLength(1));
      expect(errors.single, isA<TajweedError>());
      expect(
        (errors.single as TajweedError).code,
        TajweedErrorCode.engineFailed,
      );

      await sub.cancel();
      await runner.destroyAsync(closeClient: true);
    });

    test('stale-epoch sessionClosed after resetBuffer does not surface error', () async {
      final pushGate = Completer<void>();
      var sessionCount = 0;
      final runner = AppSdkRunner(
        apiKey: 'qlk_v1_test',
        clientFactory: (_, _) async => _FakeSdkClient(
          readyModel: _FakeSdkModel(
            sessionFactory: () {
              sessionCount++;
              return _FakeSdkSession(
                onPush: () async {
                  await pushGate.future;
                  throw const TajweedError(
                    TajweedErrorCode.sessionClosed,
                    'Closed during reset.',
                  );
                },
              );
            },
          ),
        ),
      );

      final errors = <Object>[];
      final sub = runner.transcriptionStream.listen((_) {}, onError: errors.add);

      await runner.initialize();
      runner.transcribe(Int16List.fromList([100, 200, 300]));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(sessionCount, 1);

      // Bump epoch via resetBuffer before old push finishes with sessionClosed.
      runner.resetBuffer();
      pushGate.complete();
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(errors, isEmpty);

      await sub.cancel();
      await runner.destroyAsync(closeClient: true);
    });

    test('TajweedEnded(error, null) emits typed TajweedError(engineFailed), not StateError', () async {
      final sessions = <_FakeSdkSession>[];
      final runner = AppSdkRunner(
        apiKey: 'qlk_v1_test',
        clientFactory: (_, _) async => _FakeSdkClient(
          readyModel: _FakeSdkModel(
            sessionFactory: () {
              final s = _FakeSdkSession();
              sessions.add(s);
              return s;
            },
          ),
        ),
      );

      final errors = <Object>[];
      final sub = runner.transcriptionStream.listen((_) {}, onError: errors.add);

      await runner.initialize();
      runner.transcribe(Int16List.fromList([100, 200, 300]));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      sessions.first.emitEvent(const TajweedEnded(TajweedEndReason.error));
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(errors, hasLength(1));
      expect(
        errors.single,
        isA<TajweedError>().having(
          (e) => e.code,
          'code',
          TajweedErrorCode.engineFailed,
        ),
      );

      await sub.cancel();
      await runner.destroyAsync(closeClient: true);
    });

    test('transient sessionOpen while previous session closes retries once without falling back', () async {
      var sessionAttempts = 0;
      final sessions = <_FakeSdkSession>[];
      final runner = AppSdkRunner(
        apiKey: 'qlk_v1_test',
        clientFactory: (_, _) async => _FakeSdkClient(
          readyModel: _FakeSdkModel(
            sessionFactory: () {
              sessionAttempts++;
              if (sessionAttempts == 1) {
                throw const TajweedError(
                  TajweedErrorCode.sessionOpen,
                  'Previous session is still closing.',
                );
              }
              final s = _FakeSdkSession();
              sessions.add(s);
              return s;
            },
          ),
        ),
      );

      final errors = <Object>[];
      final sub = runner.transcriptionStream.listen((_) {}, onError: errors.add);

      await runner.initialize();
      runner.transcribe(Int16List.fromList([100, 200, 300]));
      await Future<void>.delayed(const Duration(milliseconds: 200));

      expect(sessionAttempts, 2);
      expect(sessions, hasLength(1));
      expect(sessions.single.pushedCount, 1);
      expect(errors, isEmpty);

      await sub.cancel();
      await runner.destroyAsync(closeClient: true);
    });

    test('cancelled during transcribe never escalates to engineFailed', () async {
      final runner = AppSdkRunner(
        apiKey: 'qlk_v1_test',
        clientFactory: (_, _) async => _FakeSdkClient(
          readyModel: _FakeSdkModel(
            sessionFactory: () => _FakeSdkSession(
              pushError: const TajweedError(
                TajweedErrorCode.cancelled,
                'Session cancelled.',
              ),
            ),
          ),
        ),
      );

      final errors = <Object>[];
      final sub = runner.transcriptionStream.listen((_) {}, onError: errors.add);

      await runner.initialize();
      runner.transcribe(Int16List.fromList([100, 200, 300]));
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(errors, isEmpty);

      await sub.cancel();
      await runner.destroyAsync(closeClient: true);
    });

    test('resetBuffer advances minAcceptedEpoch past a finished take', () async {
      final runner = AppSdkRunner(
        apiKey: 'qlk_v1_test',
        clientFactory: (_, _) async => _FakeSdkClient(
          readyModel: _FakeSdkModel(sessionFactory: () => _FakeSdkSession()),
        ),
      );
      await runner.initialize();

      expect(runner.currentStreamEpoch, 0);
      expect(runner.minAcceptedEpoch, 0);

      // A finished take stays eligible for its pending final result.
      unawaited(runner.finishTake());
      expect(runner.currentStreamEpoch, 1);
      expect(runner.minAcceptedEpoch, 0);

      // Hard stop/reset (finalize/resetBuffer) invalidates all prior epochs including flushes.
      runner.resetBuffer();
      expect(runner.currentStreamEpoch, 2);
      expect(runner.minAcceptedEpoch, 2);

      await runner.destroyAsync(closeClient: true);
    });

    test('a finished take hears its queued audio first, and fails silently', () async {
      final gate = Completer<void>();
      final session = _FakeSdkSession(onPush: () => gate.future);
      final (runner, errors) = await open(() => session);

      for (var i = 0; i < 3; i++) {
        runner.transcribe(Int16List.fromList([1, 2, 3]));
      }
      final finished = runner.finishTake();
      gate.complete();
      await finished;

      expect(session.pushedBeforeFinish, 3);
      expect(errors, isEmpty);
    });

    test('a new take drops what the finished one still had queued', () async {
      final gate = Completer<void>();
      final session = _FakeSdkSession(onPush: () => gate.future);
      final (runner, errors) = await open(() => session);

      runner.transcribe(Int16List.fromList([1]));
      await _until(() => session.pushedCount == 1);
      runner.transcribe(Int16List.fromList([2]));
      final finished = runner.finishTake();
      runner.resetBuffer();
      gate.complete();
      await finished;

      expect(session.pushedCount, 1);
      expect(session.pushedBeforeFinish, isNull);
      expect(session.wasCancelled, isTrue);
      expect(errors, isEmpty);
    });

    test('rapid stop and restart recovers from transient sessionOpen without error', () async {
      var sessionAttempts = 0;
      final sessions = <_FakeSdkSession>[];
      final runner = AppSdkRunner(
        apiKey: 'qlk_v1_test',
        clientFactory: (_, _) async => _FakeSdkClient(
          readyModel: _FakeSdkModel(
            asyncSessionFactory: () async {
              sessionAttempts++;
              // Simulate native session closing briefly when restarted right after stop.
              if (sessionAttempts == 2 || sessionAttempts == 3) {
                throw const TajweedError(
                  TajweedErrorCode.sessionOpen,
                  'Previous session still closing',
                );
              }
              final s = _FakeSdkSession();
              sessions.add(s);
              return s;
            },
            sessionFactory: () => _FakeSdkSession(),
          ),
        ),
      );

      final errors = <Object>[];
      final sub = runner.transcriptionStream.listen((_) {}, onError: errors.add);

      await runner.initialize();
      runner.transcribe(Int16List.fromList([10, 20, 30]));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(sessions, hasLength(1));

      // Stop then immediately restart recording.
      runner.resetBuffer();
      runner.transcribe(Int16List.fromList([40, 50, 60]));
      await Future<void>.delayed(const Duration(milliseconds: 450));

      expect(errors, isEmpty);
      expect(sessions, hasLength(2));
      expect(sessions[0].wasCancelled, isTrue);
      expect(sessions[1].pushedCount, 1);

      await sub.cancel();
      await runner.destroyAsync(closeClient: true);
    });
  });
}

class _FakeSdkTokens implements TajweedTokens {
  @override
  final List<String> names = const ['<blk>', '|', 'a'];
  @override
  int get blank => 0;
  @override
  int? get wordBar => 1;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeSdkSession implements TajweedSession {
  final TajweedError? pushError;
  final Future<void> Function()? onPush;
  final _chunks = StreamController<TajweedChunk>.broadcast();
  final _events = StreamController<TajweedEvent>.broadcast();
  int pushedCount = 0;
  bool wasCancelled = false;
  int? pushedBeforeFinish;

  final List<String> heads;

  _FakeSdkSession({
    this.pushError,
    this.onPush,
    this.heads = const ['log_probs', 'attr_qalqalah'],
  });

  void emitChunk(int index, {bool speech = false, int tokens = 0}) =>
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
      speech: speech,
      heads: TajweedHeads(
        [
          for (final name in heads)
            TajweedHead(
              name: name,
              kind: TajweedHeadKind.values.first,
              frameMs: 40,
              frames: 8,
              classes: 3,
              values: Float32List(8 * 3),
            ),
        ],
        null,
        const ['<blk>', '|', 'a'],
        0,
        index * 8,
      ),
      decoded: TajweedDecoded(
        tokens: [
          for (var i = 0; i < tokens; i++)
            const TajweedToken(
              id: 2,
              name: 'a',
              firstMs: 0,
              peakMs: 0,
              lastMs: 0,
              confidence: null,
            ),
        ],
        frames: const [],
        settled: 0,
        isFinal: false,
        wordBar: 1,
      ),
    ),
  );

  void emitEvent(TajweedEvent event) {
    if (!_events.isClosed) _events.add(event);
  }

  @override
  Stream<TajweedChunk> get chunks => _chunks.stream;
  @override
  Stream<TajweedEvent> get events => _events.stream;

  @override
  Future<void> pushInt16(Int16List samples) async {
    pushedCount++;
    if (onPush != null) {
      await onPush!();
    }
    if (pushError != null) {
      throw pushError!;
    }
  }

  @override
  Future<TajweedHeads> finish() async {
    pushedBeforeFinish = pushedCount;
    throw const TajweedError(TajweedErrorCode.engineFailed, 'finish failed');
  }

  @override
  Future<void> cancel() async {
    wasCancelled = true;
    await _chunks.close();
    await _events.close();
  }

  @override
  Future<void> reportRecited({
    required int surah,
    required int ayahFrom,
    required int ayahTo,
    TajweedRecitedOutcome? outcome,
    Map<int, TajweedRecitedOutcome> perAyah = const {},
  }) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeSdkModel implements TajweedModel {
  final TajweedSession Function() sessionFactory;
  final Future<TajweedSession> Function()? asyncSessionFactory;
  @override
  final TajweedTokens tokens = _FakeSdkTokens();
  @override
  final TajweedCalibration? calibration;
  @override
  String get defaultContext => 'c16_l128';
  final void Function(TajweedSessionOptions options)? onSession;

  _FakeSdkModel({
    required this.sessionFactory,
    this.asyncSessionFactory,
    this.calibration,
    this.onSession,
  });

  @override
  Future<TajweedSession> session({
    TajweedSessionOptions options = const TajweedSessionOptions(),
  }) async {
    onSession?.call(options);
    return asyncSessionFactory != null
        ? await asyncSessionFactory!()
        : sessionFactory();
  }

  @override
  Future<void> close() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeSdkCalibration implements TajweedCalibration {
  @override
  String get json => '{"contexts":{"c16_l128":{"qalqalah":{"tau":0.433}}}}';
  @override
  String? get defaultPreset => null;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeSdkClient implements TajweedClient {
  final Future<void> Function()? onClose;
  final Future<TajweedModel> Function(void Function(int done, int total)? onProgress)?
      onModel;
  final TajweedModel? readyModel;
  final Future<void> Function(void Function(int done, int total)? onProgress)?
      onPrefetch;
  bool stored;
  bool isClosed = false;
  int prefetches = 0;
  int cancels = 0;

  /// What the next calls to remove the model fail with.
  final List<Object> _removeFailures;

  _FakeSdkClient({
    List<Object> removeFailures = const [],
    this.onClose,
    this.onModel,
    this.readyModel,
    this.onPrefetch,
    this.stored = true,
  }) : _removeFailures = [...removeFailures];

  @override
  Future<void> removeModels() async {
    if (_removeFailures.isNotEmpty) throw _removeFailures.removeLast();
    stored = false;
  }

  @override
  Future<TajweedStorage> storage() async => _FakeSdkStorage(stored);

  @override
  Future<void> prefetch({
    void Function(int done, int total)? onProgress,
  }) async {
    prefetches++;
    stored = true; // the SDK lists a build from its first bytes
    await onPrefetch?.call(onProgress);
  }

  @override
  Future<void> cancelDownload() async => cancels++;


  @override
  Future<TajweedModel> model({
    String? version,
    void Function(int done, int total)? onProgress,
  }) async {
    if (onModel != null) {
      return onModel!(onProgress);
    }
    return readyModel!;
  }

  @override
  Future<void> close() async {
    isClosed = true;
    if (onClose != null) {
      await onClose!();
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeSdkStorage implements TajweedStorage {
  @override
  final List<TajweedStoredModel> models;
  _FakeSdkStorage(bool stored) : models = [if (stored) _FakeStoredModel()];
  @override
  int get sharingQueueBytes => 0;
}

class _FakeStoredModel implements TajweedStoredModel {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
