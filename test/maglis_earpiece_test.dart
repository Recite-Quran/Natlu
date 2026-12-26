import 'dart:async';

import 'package:fake_async/fake_async.dart'; // ignore: depend_on_referenced_packages
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:the_great_quran/maglis/maglis_controller.dart';
import 'package:the_great_quran/maglis/maglis_lifecycle.dart';
import 'package:the_great_quran/maglis/network/maglis_audio.dart';
import 'package:the_great_quran/maglis/network/maglis_platform.dart';

import 'fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const voices = MethodChannel('com.recitequran.app/maglis_service');
  const webrtc = MethodChannel('FlutterWebRTC.Method');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  /// What the app asked of the voices, oldest first.
  late List<Object?> asked;

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    asked = [];
    messenger
      ..setMockMethodCallHandler(voices, (call) async {
        if (call.method == 'setEarpiece') asked.add(call.arguments);
        return true;
      })
      ..setMockMethodCallHandler(webrtc, (_) async => null);
  });

  tearDown(() async {
    await MaglisPlatform.setUserSpeaker(true);
    for (final channel in [voices, webrtc]) {
      messenger.setMockMethodCallHandler(channel, null);
    }
    debugDefaultTargetPlatformOverride = null;
  });

  test('the earpiece button moves the voices, also of who comes later',
      () async {
    await MaglisPlatform.setUserSpeaker(false);
    expect(asked, [true]);
    // Every new connection asks again, as each new voice starts on the speaker.
    await MaglisPlatform.applyPreferredSpeaker();
    expect(asked, [true, true]);
    await MaglisPlatform.setUserSpeaker(true);
    expect(asked, [true, true, false]);
  });

  test('muting silences what the meeting sends, never the whole phone',
      () async {
    final calls = <String>[];
    messenger.setMockMethodCallHandler(webrtc, (call) async {
      calls.add(call.method);
      return switch (call.method) {
        'getUserMedia' => {
            'streamId': 'mic',
            'audioTracks': [
              {'id': 'track', 'label': 'mic', 'kind': 'audio', 'enabled': true},
            ],
            'videoTracks': <dynamic>[],
          },
        _ => null,
      };
    });
    final audio = MaglisAudio();
    final track = (await audio.openMicrophone())!.getAudioTracks().single;
    expect(track.enabled, isTrue);
    audio.isMuted = true;
    expect(track.enabled, isFalse);
    MaglisPlatform.onAudioInterrupted!(true); // A phone call.
    audio.isMuted = false;
    expect(track.enabled, isFalse);
    MaglisPlatform.onAudioInterrupted!(false);
    expect(track.enabled, isTrue);
    await audio.dispose();
    expect(calls, isNot(contains('setMicrophoneMute')));
  });

  test('coming back reconnects, even while the sound system is silent', () {
    fakeAsync((async) {
      final maglis = MaglisController.instance;
      final net = FakeNetwork()
        ..isMicMuted = false
        ..participantCount = 2;
      maglis.showSessionForTesting(MaglisActiveSession(
        roomCode: '12345',
        localPeerId: 'me',
        net: net,
        page: 1,
        cursor: (surah: 1, ayah: 1, word: null),
      ));
      for (final channel in [voices, webrtc]) {
        messenger.setMockMethodCallHandler(
            channel, (_) => Completer<void>().future);
      }
      final lifecycle = MaglisLifecycle()..onPaused();
      async.elapse(const Duration(seconds: 2));
      expect(net.isMicMuted, isTrue);
      lifecycle.onResumed();
      async.elapse(const Duration(seconds: 1));
      expect(net.isMicMuted, isFalse);
      expect(net.asked, contains(#retryConnections));
      lifecycle.dispose();
      maglis.showSessionForTesting(null);

      // The earpiece button works again once the phone answers.
      async.elapse(const Duration(seconds: 10));
      messenger.setMockMethodCallHandler(voices, (call) async {
        asked.add(call.arguments);
        return true;
      });
      unawaited(MaglisPlatform.setUserSpeaker(false));
      async.elapse(const Duration(seconds: 10));
      expect(asked, contains(true));
    });
  });

  test('a minimized meeting shows a reminder until it is reopened or left', () {
    fakeAsync((async) {
      final calls = <String>[];
      messenger.setMockMethodCallHandler(voices, (call) async {
        if (call.method.endsWith('Reminder')) calls.add(call.method);
        return true;
      });
      final maglis = MaglisController.instance;
      void join() => maglis.showSessionForTesting(MaglisActiveSession(
            roomCode: '12345',
            localPeerId: 'me',
            // Muted by the user: the reminder does not depend on it.
            net: FakeNetwork()
              ..isMicMuted = true
              ..participantCount = 2,
            page: 1,
            cursor: (surah: 1, ayah: 1, word: null),
          ));
      final lifecycle = MaglisLifecycle()..onPaused();
      async.elapse(const Duration(seconds: 2));
      expect(calls, isEmpty, reason: 'no meeting');
      lifecycle.onResumed();

      join();
      lifecycle.onPaused();
      async.elapse(const Duration(seconds: 1));
      lifecycle.onResumed();
      async.elapse(const Duration(seconds: 2));
      expect(calls, isEmpty, reason: 'only a quick system sheet');

      lifecycle.onPaused();
      async.elapse(const Duration(seconds: 2));
      expect(calls, ['showReminder']);
      lifecycle.onResumed();
      async.elapse(const Duration(seconds: 1));
      expect(calls, ['showReminder', 'hideReminder']);

      calls.clear();
      lifecycle.onPaused();
      async.elapse(const Duration(seconds: 2));
      messenger.handlePlatformMessage(
        voices.name,
        voices.codec.encodeMethodCall(const MethodCall('leave')),
        (_) {},
      );
      async.elapse(const Duration(seconds: 20));
      expect(maglis.inSession, isFalse);
      expect(calls, ['showReminder', 'hideReminder']);
      lifecycle.onResumed();

      calls.clear();
      lifecycle.onPaused(); // Minimized while still joining.
      async.elapse(const Duration(seconds: 5));
      expect(calls, isEmpty);
      join();
      async.elapse(const Duration(seconds: 2));
      expect(calls, ['showReminder']);
      // Whatever happens in the meeting, one the user swiped away stays away.
      unawaited(maglis.setMicMuted(true));
      async.elapse(const Duration(seconds: 5));
      expect(calls, ['showReminder']);
      maglis.showSessionForTesting(null);
      lifecycle.dispose();
      async.elapse(const Duration(seconds: 1));
      expect(calls, ['showReminder', 'hideReminder']);
    });
  });
}
