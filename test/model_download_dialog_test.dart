import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:the_great_quran/core/app_state.dart';
import 'package:the_great_quran/ui/widgets/dialogs/app_alert_dialogs.dart';
import 'package:the_great_quran/ui/widgets/dialogs/dialog_service.dart';
import 'package:the_great_quran/ui/widgets/engine_loading_bar.dart';
import 'package:the_great_quran/ui/widgets/mic_bar.dart';
import 'package:the_great_quran/ui/widgets/slow_steps.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    final app = AppState.instance;
    app.setLanguage(AppLanguage.en);
  });

  Future<bool?> openDialog(
    WidgetTester tester, {
    required bool? allowLater,
  }) async {
    tester.view.physicalSize = const Size(1080, 1920);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    bool? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                result = await showDialog<bool>(
                  context: context,
                  builder: (_) => ModelDownloadDialog(allowLater: allowLater),
                );
              },
              child: const Text('OpenDownloadPrompt'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('OpenDownloadPrompt'));
    await tester.pumpAndSettle();
    return result;
  }

  testWidgets('Native mode shows both Download and Later actions', (
    tester,
  ) async {
    await openDialog(tester, allowLater: true);

    expect(find.text('Download'), findsOneWidget);
    expect(find.text('Later'), findsOneWidget);
  });

  testWidgets('only a second no goes on without the model', (tester) async {
    bool? answer;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async =>
                answer = await DialogService.showModelDownload(context),
            child: const Text('Open'),
          ),
        ),
      ),
    );
    for (final download in [false, true]) {
      answer = null;
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(
        tester.getSize(find.widgetWithText(TextButton, 'Later')).height,
        lessThan(tester.getSize(find.byType(AppButton)).height),
      );

      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();
      expect(find.text('Later'), findsOneWidget, reason: 'a tap beside it');

      await tester.tap(find.text('Later'));
      await tester.pumpAndSettle();
      expect(answer, isNull);
      expect(find.text('Better recognition'), findsOneWidget);
      expect(find.text('Better tajweed correction'), findsOneWidget);

      await tester.tap(find.text(download ? 'Download' : 'Continue without it'));
      await tester.pumpAndSettle();
      expect(answer, download);
    }

    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    answer = null;
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(answer, isNull);
    expect(find.text('Better recognition'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(answer, isFalse, reason: 'back twice');
  });

  testWidgets('Web mode hides Later button and keeps only Download action', (
    tester,
  ) async {
    await openDialog(tester, allowLater: false);

    expect(find.text('Download'), findsOneWidget);
    expect(find.text('Later'), findsNothing);
  });

  group('ModelDownloadProgressTracker & MicBar loading UI', () {
    tearDown(() {
      AppState.instance.resetModelDownload();
    });

    test('cached prefetch completion does not trigger downloading state or 100%', () {
      final emitted = <ModelDownloadProgress>[];
      final tracker = ModelDownloadProgressTracker(onUpdate: emitted.add);

      tracker.onProgress(0, 56 * 1024 * 1024);
      tracker.onProgress(56 * 1024 * 1024, 56 * 1024 * 1024);

      expect(emitted, isEmpty);
    });

    test('real download emits intermediate progress then resets at completion', () {
      final emitted = <ModelDownloadProgress>[];
      final tracker = ModelDownloadProgressTracker(onUpdate: emitted.add);

      tracker.onProgress(0, 100);
      tracker.onProgress(25, 100);
      tracker.onProgress(75, 100);
      tracker.onProgress(100, 100);

      expect(emitted, hasLength(3));
      expect(emitted[0].isDownloading, isTrue);
      expect(emitted[0].percent, 25);
      expect(emitted[1].isDownloading, isTrue);
      expect(emitted[1].percent, 75);
      expect(emitted[2].isDownloading, isFalse);
      expect(emitted[2].loadedBytes, 0);
    });

    Future<void> pump(WidgetTester tester, {required bool isRecording}) =>
        tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Column(
                children: [
                  const EngineLoadingBar(),
                  BottomActionBar(
                    isRecording: isRecording,
                    isLoadingEngine: !isRecording,
                    c: AppState.instance.colors,
                    onMic: () {},
                    isBlur: false,
                    onToggleBlur: () {},
                    isTajweed: true,
                    onToggleTajweed: () {},
                    surahName: 'Al-Fatiha',
                    onSurahTap: () {},
                    onSettingsTap: () {},
                  ),
                ],
              ),
            ),
          ),
        );

    double? filled(WidgetTester tester) => tester
        .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
        .value;

    testWidgets('a download shows its size and can be cancelled', (
      tester,
    ) async {
      const mb = 1024 * 1024;
      final notifier = AppState.instance.modelDownloadNotifier;
      notifier.value = const ModelDownloadProgress(
        isDownloading: true,
        progress: 0.24,
        loadedBytes: 12 * mb,
        totalBytes: 50 * mb,
      );
      await pump(tester, isRecording: false);
      expect(find.text('12 / 50 MB'), findsOneWidget);
      expect(filled(tester), 0.24);
      expect(find.byIcon(Icons.close_rounded), findsOneWidget);

      notifier.value = const ModelDownloadProgress(
        isDownloading: true,
        loadedBytes: 5 * mb,
      );
      await tester.pump();
      expect(find.text('5 MB'), findsOneWidget);
      expect(filled(tester), isNull, reason: 'the size is not known');
    });

    testWidgets('opening an engine fills the bar, never quite', (tester) async {
      await pump(tester, isRecording: false);
      await tester.pump(const Duration(milliseconds: 100));
      expect(
        find.byType(LinearProgressIndicator),
        findsNothing,
        reason: 'an engine that is ready at once shows none',
      );
      double last = 0;
      for (final seconds in [1, 4, 8, 20]) {
        for (var i = 0; i < seconds * 10; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(filled(tester), allOf(greaterThan(last), lessThan(1)));
        last = filled(tester)!;
      }
    });

    testWidgets('the wave of a recitation moves without asking for every frame', (
      tester,
    ) async {
      await pump(tester, isRecording: true);
      await tester.pump(const Duration(seconds: 1));
      final wave = find.descendant(
        of: find.descendant(
          of: find.byType(BottomActionBar),
          matching: find.byType(SlowSteps),
        ),
        matching: find.byType(CustomPaint),
      );
      final before = tester.widget<CustomPaint>(wave).painter!;
      await tester.pump(SlowSteps.every);
      final after = tester.widget<CustomPaint>(wave).painter!;
      expect(after.shouldRepaint(before), isTrue);
      expect(tester.binding.hasScheduledFrame, isFalse);
    });
  });
}
