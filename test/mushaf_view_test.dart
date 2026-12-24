import 'dart:convert';
import 'dart:ffi' show DynamicLibrary;
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quran_tarteel/quran_tarteel.dart' show WordEvaluationVerdict;
import 'package:qvp_flutter/qvp_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:the_great_quran/core/app_state.dart';
import 'package:the_great_quran/core/highlighting_controller.dart';
import 'package:the_great_quran/engine/recitation_engine.dart';
import 'package:the_great_quran/mushaf/mushaf_view.dart';

final AppState app = AppState.instance;
final MushafProvider provider = MushafProvider.instance;

/// The engine opens its library by name; Windows finds it once it is loaded.
void loadEngine() {
  final config = jsonDecode(
    File('.dart_tool/package_config.json').readAsStringSync(),
  ) as Map<String, dynamic>;
  final package = (config['packages'] as List).cast<Map<String, dynamic>>()
      .firstWhere((p) => p['name'] == 'qvp_flutter');
  final root = Directory.fromUri(Uri.parse(package['rootUri'] as String)).path;
  DynamicLibrary.open('$root/windows/qvp_ffi.dll');
}

Color inkOf(QvpPage page, QvpWordInfo word) =>
    QvpColor.toColor(page.colorOf(word.firstPath));

void setHifz(bool on) {
  app.isBlurMode = on;
  app.blurModeNotifier.value = on;
}

void main() {
  late HighlightingController controller;

  void judge(QvpWordInfo w, WordEvaluationVerdict verdict) =>
      controller.applyWordVerdict(
        WordJudged(
          surah: w.surah,
          ayah: w.ayah,
          wordInAyah: w.word - 1,
          verdict: verdict,
        ),
      );

  Future<void> settle(WidgetTester tester) async {
    for (int i = 0; i < 20; i++) {
      await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 5)));
      await tester.pump(const Duration(milliseconds: 40));
    }
  }

  /// Opens the Mushaf on page 50 with a recitation running.
  Future<void> open(WidgetTester tester) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(390, 800);
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    // Unpacked once, and kept for the next run.
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (_) async => '${Directory.current.path}/build/test_support',
    );
    app.currentMushafPage.value = 50;
    await tester.runAsync(provider.loadData);
    controller = HighlightingController(initialSurah: 3, initialAyah: 1);
    await tester.pumpWidget(
      MaterialApp(home: MushafView(controller: controller, isRecording: true)),
    );
    await settle(tester);
  }

  Future<void> close(WidgetTester tester) async {
    setHifz(false);
    app.setTheme(AppTheme.white);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  }

  setUpAll(loadEngine);

  testWidgets('a word wears the ink of its verdict, in every theme', (
    tester,
  ) async {
    await open(tester);
    final page = provider.getCachedPage(50)!;
    judge(page.words[0], WordEvaluationVerdict.correct);
    judge(page.words[1], WordEvaluationVerdict.tajweedWarning);
    judge(page.words[2], WordEvaluationVerdict.skipped);
    for (final theme in [AppTheme.white, AppTheme.black]) {
      app.setTheme(theme);
      await tester.pump();
      expect(
        [for (final w in page.words.take(4)) inkOf(page, w).toARGB32()],
        [
          for (final c in [
            app.colors.green,
            app.colors.warning,
            app.colors.red,
            app.colors.text,
          ])
            c.toARGB32(),
        ],
      );
    }
    controller.clearHighlightsForwardFrom(3, 1);
    expect(inkOf(page, page.words[0]), app.colors.text);
    await close(tester);
  });

  testWidgets('hifz mode hides what is not recited, on the next page too', (
    tester,
  ) async {
    await open(tester);
    final page = provider.getCachedPage(50)!;
    int shown(int number) {
      final page = provider.getCachedPage(number)!;
      return page.words.where((w) => inkOf(page, w).a > 0).length;
    }

    judge(page.words[0], WordEvaluationVerdict.correct);
    setHifz(true);
    expect([shown(49), shown(50), shown(51)], [0, 1, 0]);
    judge(page.words[1], WordEvaluationVerdict.correct);
    expect(shown(50), 2);
    setHifz(false);
    expect(shown(50), page.words.length);
    expect(shown(51), provider.getCachedPage(51)!.words.length);
    await close(tester);
  });

  testWidgets('pages 1 and 2 fit phones, tablets and wide windows', (
    tester,
  ) async {
    await open(tester);
    for (final size in const [Size(320, 568), Size(768, 1024), Size(1366, 768)]) {
      tester.view.physicalSize = size;
      for (final number in [1, 2]) {
        app.currentMushafPage.value = number;
        await settle(tester);
        final screen = tester.getRect(find.byType(PageView));
        final found = find.byWidgetPredicate(
          (w) => w is QvpPageView && w.page.page == number,
        );
        final view = tester.widget<QvpPageView>(found).controller!;
        final origin = tester.getTopLeft(found);
        final page = provider.getCachedPage(number)!;
        for (final w in page.words) {
          final box = page.wordBoundsView(w.index);
          for (final (x, y) in [(box.x0, box.y0), (box.x1, box.y1)]) {
            final at =
                origin +
                Offset(view.offsetX, view.offsetY) +
                Offset(x, y) * view.scale;
            expect(screen.contains(at), isTrue, reason: '$size, page $number');
          }
        }
      }
    }
    await close(tester);
  });

  testWidgets('progress that changes nothing draws nothing', (tester) async {
    await open(tester);
    await tester.pumpAndSettle();
    final revision = provider.getCachedPage(50)!.revision;
    controller.globalRevision.value++;
    // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
    controller.notifyListeners();
    expect(provider.getCachedPage(50)!.revision, revision);
    expect(tester.binding.hasScheduledFrame, isFalse);
    await close(tester);
  });

  testWidgets('the page follows the recitation and the arrow keys', (
    tester,
  ) async {
    await open(tester);
    final (surah, ayah) = provider.getFirstAyahOnPage(52)!;
    controller.selectCoordinate(surah, ayah);
    await settle(tester);
    expect(app.currentMushafPage.value, 52);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await settle(tester);
    expect(app.currentMushafPage.value, 51);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await settle(tester);
    expect(app.currentMushafPage.value, 52);
    await tester.dragFrom(const Offset(80, 400), const Offset(300, 0));
    await settle(tester);
    expect(app.currentMushafPage.value, 53);
    await close(tester);
  });

  testWidgets('an ayah stays selected only while its page is shown', (
    tester,
  ) async {
    await open(tester);
    final (surah, ayah) = provider.getFirstAyahOnPage(52)!;
    controller.selectCoordinate(surah, ayah);
    await settle(tester);
    expect(app.currentMushafPage.value, 52);
    expect(controller.selectedAyah, (surah, ayah)); // it turned by itself

    await tester.dragFrom(const Offset(80, 400), const Offset(300, 0));
    await settle(tester);
    expect(app.currentMushafPage.value, 53);
    expect(controller.selectedAyah, isNull);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await settle(tester);
    expect(app.currentMushafPage.value, 52);
    expect(controller.selectedAyah, isNull);

    // A peek that ends on the same page changes nothing.
    controller.selectCoordinate(surah, ayah);
    final finger = await tester.startGesture(const Offset(80, 400));
    for (int i = 0; i < 12; i++) {
      await finger.moveBy(const Offset(20, 0));
      await tester.pump(const Duration(milliseconds: 16));
    }
    for (int i = 0; i < 12; i++) {
      await finger.moveBy(const Offset(-20, 0));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await finger.up();
    await settle(tester);
    expect(app.currentMushafPage.value, 52);
    expect(controller.selectedAyah, (surah, ayah));

    // A surah that opens low on a page is the one shown, with no ayah.
    controller.setCoordinate(113, null);
    provider.syncPositionAndPage(113, 1);
    await settle(tester);
    expect(app.currentMushafPage.value, 604);
    expect(controller.recitationCoordinate, (113, null));
    await close(tester);
  });
}
