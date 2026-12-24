import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:the_great_quran/core/app_state.dart';
import 'package:the_great_quran/ui/widgets/dialogs/app_alert_dialogs.dart';
import 'package:the_great_quran/ui/widgets/mic_bar.dart';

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

    testWidgets('BottomActionBar hides 0% when totalBytes is unknown', (
      tester,
    ) async {
      AppState.instance.modelDownloadNotifier.value = const ModelDownloadProgress(
        isDownloading: true,
        progress: null,
        loadedBytes: 5 * 1024 * 1024,
        totalBytes: 0,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: BottomActionBar(
              isRecording: false,
              isLoadingEngine: true,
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
          ),
        ),
      );

      expect(find.text('5 MB'), findsOneWidget);
      expect(find.text('0%'), findsNothing);
    });
  });
}
