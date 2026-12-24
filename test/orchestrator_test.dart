import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quran_tarteel/quran_tarteel.dart';
import 'package:record/record.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:the_great_quran/app/recitation_orchestrator.dart';
import 'package:the_great_quran/core/app_state.dart';
import 'package:the_great_quran/l10n/l10n.dart';
import 'package:the_great_quran/maglis/maglis_controller.dart';
import 'package:the_great_quran/maglis/maglis_packet.dart';
import 'package:the_great_quran/ui/onboarding_screen.dart';
import 'package:the_great_quran/ui/tracking_screen.dart';

import 'fakes.dart';

/// The whole app around a fake engine, a fake microphone and a fake meeting.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final app = AppState.instance;
  final maglis = MaglisController.instance;
  final repository = QuranRepository();
  late FakeMicrophone mic;
  late FakeEngine engine;

  setUpAll(() async {
    for (final name in ['messages', 'events']) {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
              MethodChannel('com.llfbandit.app_links/$name'), (_) async => null);
    }
    await repository.loadAsset();
    QuranWordId.load(repository);
  });

  Future<void> wait(WidgetTester tester, [int ms = 300]) async {
    for (int i = 0; i < ms; i += 50) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  TrackingScreen screen(WidgetTester tester) =>
      tester.widget(find.byType(TrackingScreen));

  void meet() => maglis.showSessionForTesting(MaglisActiveSession(
        roomCode: '12345',
        localPeerId: 'me',
        net: FakeNetwork(),
        page: 1,
        cursor: (surah: 1, ayah: 1, word: null),
      ));

  /// Runs [body] in the app, opened at its verse list.
  void inApp(String name, Future<void> Function(WidgetTester tester) body) =>
      testWidgets(name, (tester) async {
        SharedPreferences.setMockInitialValues({
          'mushafMode': false,
          OnboardingScreen.doneKey: true,
        });
        mic = RecordPlatform.instance = FakeMicrophone();
        await tester.runAsync(app.load);
        await tester.pumpWidget(MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: RecitationOrchestrator(
            engineFactory: (_, _) =>
                engine = FakeEngine()..repository = repository,
          ),
        ));
        for (int i = 0;
            i < 100 && find.byType(TrackingScreen).evaluate().isEmpty;
            i++) {
          await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 50)));
          await tester.pump(const Duration(milliseconds: 50));
        }
        await wait(tester);
        try {
          await body(tester);
        } finally {
          app.dismissBanner();
          await tester.pumpWidget(const SizedBox());
          await wait(tester);
          await tester.pump(const Duration(seconds: 20));
          maglis.showSessionForTesting(null);
        }
      }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  inApp('a press records, and another one stops', (tester) async {
    screen(tester).onToggleRecord();
    await wait(tester);
    expect(screen(tester).isRecording, isTrue);
    expect(mic.isOpen, isTrue);
    screen(tester).onToggleRecord();
    await wait(tester);
    expect(screen(tester).isRecording, isFalse);
    expect(mic.isOpen, isFalse);
  });

  inApp('a microphone that does not open gives the floor back', (tester) async {
    meet();
    mic.failure = StateError('in use');
    screen(tester).onToggleRecord();
    await wait(tester);
    expect(screen(tester).isRecording, isFalse);
    expect(maglis.isLocalReciting, isFalse);
    expect(maglis.activeReciterId, isNull);

    mic.failure = null;
    screen(tester).onToggleRecord();
    await wait(tester);
    expect(screen(tester).isRecording, isTrue);
    expect(maglis.isLocalReciting, isTrue);
  });

  inApp('stopped while the microphone opens, it closes again', (tester) async {
    mic.gate = Completer();
    screen(tester).onToggleRecord();
    await wait(tester);
    expect(mic.starts, 1);
    for (int i = 0; i < 2; i++) {
      // The second press must not start a take next to the one that is ending.
      screen(tester).onToggleRecord();
      await wait(tester);
      expect(screen(tester).isRecording, isFalse);
    }
    mic.gate!.complete();
    await wait(tester);
    expect(mic.isOpen, isFalse);
    expect(mic.starts, 1);

    screen(tester).onToggleRecord();
    await wait(tester);
    expect(mic.isOpen, isTrue);
    expect(screen(tester).isRecording, isTrue);
  });

  inApp('a meeting that ends stops the take without a word', (tester) async {
    meet();
    screen(tester).onToggleRecord();
    await wait(tester);
    expect(maglis.isLocalReciting, isTrue);
    unawaited(maglis.leaveSession());
    await wait(tester);
    expect(screen(tester).isRecording, isFalse);
    expect(mic.isOpen, isFalse);
    expect(find.textContaining('Someone else is reciting'), findsNothing);
  });

  inApp('an engine that fails closes a starting voice search', (tester) async {
    final gate = engine.searchGate = Completer();
    screen(tester).onVoiceSearchToggle();
    await wait(tester);
    expect(screen(tester).isVoiceSearching, isTrue);
    for (int i = 0; i < 2; i++) {
      engine.fail(StateError('broken')); // The first one is replaced unnoticed.
      await wait(tester);
    }
    expect(screen(tester).isVoiceSearching, isFalse);
    gate.complete();
    await wait(tester);
    expect(mic.isOpen, isFalse);
    expect(mic.starts, 0);
  });
}
