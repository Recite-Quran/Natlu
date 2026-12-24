import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quran_tarteel/quran_tarteel.dart';
import 'package:record/record.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:the_great_quran/app/recitation_orchestrator.dart';
import 'package:the_great_quran/core/app_state.dart';
import 'package:the_great_quran/core/mistake_log.dart';
import 'package:the_great_quran/l10n/l10n.dart';
import 'package:the_great_quran/maglis/maglis_controller.dart';
import 'package:the_great_quran/maglis/maglis_packet.dart';
import 'package:the_great_quran/ui/onboarding_screen.dart';
import 'package:the_great_quran/ui/tracking_screen.dart';
import 'package:the_great_quran/ui/widgets/mic_bar.dart';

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
          MistakeLog.instance.clear();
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

  inApp('the last word of a surah is judged before the next one', (tester) async {
    final controller = screen(tester).controller;
    controller.selectCoordinate(1, 7);
    screen(tester).onToggleRecord();
    await wait(tester);
    for (int word = 0; word < 9; word++) {
      engine.judge(1, 7, word);
    }
    await wait(tester);
    expect(controller.judgedWords().last.wordInAyah, 8);
    expect(controller.recitationCoordinate, (2, 1));
    expect(engine.target?.surah, 2);
    screen(tester).onToggleRecord();
    await wait(tester);
  });

  inApp('mistakes of a take alone can be recited again', (tester) async {
    final log = MistakeLog.instance;
    BottomActionBar bar() => tester.widget(find.byType(BottomActionBar));
    expect(bar().mistakeCount, isNull);

    screen(tester).controller.selectCoordinate(1, 2);
    screen(tester).onToggleRecord();
    await wait(tester);
    engine.misread(1, 2, 1);
    engine.misread(1, 3, 0);
    await wait(tester);
    expect(bar().mistakeCount, 2);

    // While reciting it goes back without closing the microphone.
    screen(tester).onReciteAgain(1, 2);
    await wait(tester);
    expect(engine.target, (surah: 1, ayah: 2, word: 0));
    expect(mic.starts, 1);
    engine.judge(1, 2, 1);
    await wait(tester);
    expect(bar().mistakeCount, 1);

    screen(tester).onToggleRecord();
    await wait(tester);
    expect(
      find.text(appL10n.dockMistakes),
      findsNothing,
      reason: 'the button is only there while recording',
    );
    expect(log.byAyah(), hasLength(2));

    screen(tester).onToggleRecord();
    await wait(tester);
    expect(screen(tester).isRecording, isTrue);
    expect(bar().mistakeCount, isNull, reason: 'a new take starts a new log');
  });

  inApp('the mistakes open at the ayah just recited', (tester) async {
    screen(tester).controller.selectCoordinate(1, 2);
    screen(tester).onToggleRecord();
    await wait(tester);
    engine.misread(1, 2, 1);
    engine.misread(1, 5, 0);
    engine.judge(1, 6, 0);
    await wait(tester);

    await tester.tap(find.text(appL10n.dockMistakes));
    await wait(tester);
    await wait(tester);
    // 6 has no mistake, so it is the one before: the second of two.
    expect(find.text(appL10n.digits('2 / 2')), findsOneWidget);
  });

  inApp('a meeting leaves the mistakes alone', (tester) async {
    meet();
    screen(tester).onToggleRecord();
    await wait(tester);
    engine.misread(1, 2, 1);
    await wait(tester);
    expect(screen(tester).isRecording, isTrue);
    expect(MistakeLog.instance.isEmpty, isTrue);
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
