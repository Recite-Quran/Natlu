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
import 'package:the_great_quran/ui/widgets/dialogs/voice_search_dialog.dart';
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
    for (final name in [
      'com.llfbandit.app_links/messages',
      'com.llfbandit.app_links/events',
      'com.ryanheise.just_audio.methods',
    ]) {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            MethodChannel(name),
            (_) async => name.contains('just_audio') ? <String, Object?>{} : null,
          );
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
  /// The teacher's sounds are files, and files take real time.
  Future<void> waitForTeacher(WidgetTester tester) async {
    for (int i = 0; i < 25; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await wait(tester, 100);
    }
  }

  void inApp(
    String name,
    Future<void> Function(WidgetTester tester) body, {
    TargetPlatform platform = TargetPlatform.windows,
  }) => testWidgets(name, (tester) async {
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
      }, variant: TargetPlatformVariant.only(platform));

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

  inApp('reciting in a meeting leaves the microphone as it was', (tester) async {
    for (final bool muted in [true, false]) {
      final net = FakeNetwork()..isMicMuted = muted;
      maglis.showSessionForTesting(MaglisActiveSession(
        roomCode: '12345',
        localPeerId: 'me',
        net: net,
        page: 1,
        cursor: (surah: 1, ayah: 1, word: null),
      ));
      screen(tester).onToggleRecord();
      await wait(tester);
      expect(net.isMicMuted, isFalse);
      screen(tester).onToggleRecord();
      await wait(tester);
      expect(net.isMicMuted, muted);
    }
  });

  inApp('after Later, the question comes at every second take', (
    tester,
  ) async {
    bool take() => app.asksForModel(isTake: true);
    for (int i = 0; i < 2; i++) {
      expect(take(), isTrue);
      app.postponeModelQuestion();
      expect(app.asksForModel(isTake: false), isFalse, reason: 'a search');
      expect(take(), isFalse);
    }
    expect(take(), isTrue);
  });

  inApp('the note about weaker listening comes every second time, briefly', (
    tester,
  ) async {
    for (final isShown in [true, false, true]) {
      app.showWeakerListeningBanner();
      expect(app.isBannerVisible, isShown);
      await wait(tester, 6500);
      expect(app.isBannerVisible, isFalse);
    }
    // Never over a more important one, and that does not cost it its turn.
    app.showWeakerListeningBanner();
    app.showEngineSetupErrorBanner();
    final important = app.currentBanner;
    app.showWeakerListeningBanner();
    expect(app.currentBanner, important);
    app.dismissBanner();
    app.showWeakerListeningBanner();
    expect(app.isBannerVisible, isTrue);
  });

  inApp('the scroll speeds are what they say', (tester) async {
    expect(
      [for (final l in AppState.speedLabels) double.parse(l.replaceAll('x', ''))],
      AppState.autoScrollMultipliers,
    );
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
    final button = find.text(appL10n.dockMistakes);
    expect(button, findsNothing);

    screen(tester).controller.selectCoordinate(1, 2);
    screen(tester).onToggleRecord();
    await wait(tester);
    expect(button, findsOneWidget);
    final before = bar();
    engine.misread(1, 2, 1);
    engine.misread(1, 3, 0);
    await wait(tester);
    Finder count(int n) => find.descendant(
      of: find.byType(BottomActionBar),
      matching: find.text(appL10n.digits(n)),
    );
    expect(count(2), findsOneWidget);
    expect(bar(), same(before), reason: 'only the number follows the log');

    // While reciting it goes back without closing the microphone.
    screen(tester).onReciteAgain(1, 2);
    await wait(tester);
    expect(engine.target, (surah: 1, ayah: 2, word: 0));
    expect(mic.starts, 1);
    engine.judge(1, 2, 1);
    await wait(tester);
    expect(count(1), findsOneWidget);

    screen(tester).onToggleRecord();
    await wait(tester);
    expect(
      button,
      findsNothing,
      reason: 'the button is only there while recording',
    );
    expect(log.byAyah(), hasLength(1));

    screen(tester).onToggleRecord();
    await wait(tester);
    expect(screen(tester).isRecording, isTrue);
    expect(log.isEmpty, isTrue, reason: 'a new take starts a new log');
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

  for (final platform in [TargetPlatform.windows, TargetPlatform.android]) {
    inApp('the teacher goes back to a wrong word', platform: platform, (
      tester,
    ) async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('flutter.baseflow.com/permissions/methods'),
            (_) async => 1,
          );
      final controller = screen(tester).controller;
      controller.selectCoordinate(1, 2);
      screen(tester).onToggleRecord();
      await wait(tester);
      unawaited(app.setTeacher(true));
      await waitForTeacher(tester);
      expect(engine.config?.reanchorStallThreshold, 20);
      expect(mic.isOpen, isTrue);
      final int starts = mic.starts;

      engine.judge(1, 2, 0);
      engine.misread(1, 2, 1);
      engine.judge(1, 2, 2);
      await tester.pump();
      // The page is there at once, before he has said anything.
      expect(engine.target, (surah: 1, ayah: 2, word: 1));
      expect(controller.leadWord, 1);
      expect(
        controller.wordVerdict(1, 2, 1),
        WordEvaluationVerdict.skipped,
        reason: 'red while he says it',
      );
      engine.heard.clear();
      mic.sound.add(Uint8List.fromList([7, 0]));
      expect(engine.heard, isEmpty, reason: 'or it would hear him');
      await waitForTeacher(tester);
      mic.sound.add(Uint8List.fromList([8, 0]));
      await wait(tester);
      expect(engine.heard, [8]);
      expect(controller.wordVerdict(1, 2, 2), isNull);
      expect(MistakeLog.instance.count.value, 1);
      expect((mic.isOpen, mic.starts), (true, starts), reason: 'never closed');

      engine.judge(1, 2, 1);
      await wait(tester);
      expect(MistakeLog.instance.isEmpty, isTrue);

      // Two ayahs left out, and he goes back to the first of them.
      engine.jump(1, 5, 0);
      await waitForTeacher(tester);
      expect(engine.target, (surah: 1, ayah: 2, word: 2));

      screen(tester).onToggleRecord();
      await wait(tester);
      expect(screen(tester).isRecording, isFalse);
      expect(mic.isOpen, isFalse);
      unawaited(app.setTeacher(false));
    });
  }

  inApp('stopped at once with the teacher on, nothing listens', (tester) async {
    unawaited(app.setTeacher(true));
    screen(tester).onToggleRecord();
    await tester.pump();
    screen(tester).onToggleRecord();
    await wait(tester, 1000);
    expect(screen(tester).isRecording, isFalse);
    expect(mic.isOpen, isFalse);
    screen(tester).onToggleRecord();
    await wait(tester, 1000);
    expect(mic.isOpen, isTrue);
    unawaited(app.setTeacher(false));
  });

  for (final isStarting in [false, true]) {
    inApp('Back ends a voice search, ${isStarting ? 'starting' : 'listening'}',
        (tester) async {
      final gate = Completer<void>();
      if (isStarting) engine.searchGate = gate;
      screen(tester).onVoiceSearchToggle();
      await wait(tester, 1000);
      expect(find.byType(VoiceSearchDialog), findsOneWidget);
      expect(mic.isOpen, !isStarting);
      await tester.binding.handlePopRoute();
      await wait(tester);
      gate.complete();
      await wait(tester, 1000);
      expect(find.byType(VoiceSearchDialog), findsNothing);
      expect(screen(tester).isVoiceSearching, isFalse);
      expect(mic.isOpen, isFalse);
      expect(app.bannerNotifier.value, isNull);

      // The microphone button records again.
      tester.widget<BottomActionBar>(find.byType(BottomActionBar)).onMic();
      await wait(tester, 1000);
      expect(screen(tester).isRecording, isTrue);
      expect(mic.isOpen, isTrue);
      screen(tester).onToggleRecord();
      await wait(tester);
    });
  }

  inApp('an engine that fails stops the recording, and a press starts again', (
    tester,
  ) async {
    screen(tester).onToggleRecord();
    await wait(tester);
    expect(screen(tester).isRecording, isTrue);
    engine.fail(StateError('broken'));
    await wait(tester);
    expect(screen(tester).isRecording, isFalse);
    expect(mic.isOpen, isFalse);
    expect(app.currentBanner?.id, 'recitation_stopped');
    screen(tester).onToggleRecord();
    await wait(tester);
    expect(screen(tester).isRecording, isTrue);
    expect(mic.isOpen, isTrue);
    screen(tester).onToggleRecord();
    await wait(tester);
  });

  inApp('an engine that fails while the microphone opens stops too', (
    tester,
  ) async {
    final gate = mic.gate = Completer<void>();
    screen(tester).onToggleRecord();
    await wait(tester);
    engine.fail(StateError('broken'));
    await wait(tester);
    gate.complete();
    await wait(tester);
    expect(screen(tester).isRecording, isFalse);
    expect(mic.isOpen, isFalse);
  });

  inApp('an engine that fails closes a starting voice search', (tester) async {
    final gate = engine.searchGate = Completer();
    screen(tester).onVoiceSearchToggle();
    await wait(tester);
    expect(screen(tester).isVoiceSearching, isTrue);
    engine.fail(StateError('broken'));
    await wait(tester);
    expect(screen(tester).isVoiceSearching, isFalse);
    gate.complete();
    await wait(tester);
    expect(mic.isOpen, isFalse);
    expect(mic.starts, 0);
  });
}
