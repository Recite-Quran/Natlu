import 'dart:convert';
import 'dart:ffi' show DynamicLibrary;
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quran_tarteel/quran_tarteel.dart' show WordEvaluationVerdict;
import 'package:qvp_flutter/qvp_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:the_great_quran/core/app_state.dart';
import 'package:the_great_quran/core/highlighting_controller.dart';
import 'package:the_great_quran/engine/recitation_engine.dart';
import 'package:the_great_quran/mushaf/mushaf_picture.dart';
import 'package:the_great_quran/mushaf/mushaf_view.dart';

final AppState app = AppState.instance;
final MushafProvider provider = MushafProvider.instance;

/// The engine opens its library by name; Windows finds it once it is loaded.
/// Elsewhere QVP_LIB has to say where it is, as in .github/workflows/deploy.yml.
void loadEngine() {
  if (!Platform.isWindows) return;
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

  testWidgets('opens at page 1 if it was the last one shown', (tester) async {
    await open(tester);
    await close(tester);
    app
      ..lastSurah = 18
      ..lastAyah = 40;
    addTearDown(() => app.lastSurah = app.lastAyah = 1);
    app.currentMushafPage.value = 1;
    await app.saveMushafPage(1);
    expect(provider.resolveInitialPage(), 1);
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

  testWidgets('on a phone lying on its side the page is large and follows', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    await open(tester);
    tester.view.physicalSize = const Size(860, 390);
    await settle(tester);
    expect(tester.takeException(), isNull);
    final pager = find.byType(PageView);
    expect(tester.getSize(pager), const Size(860, 860 * 1.6));
    double top() => tester.getTopLeft(pager).dy;
    final double start = top();
    expect(start, 8); // the title of the page is in view

    // The last word of the page comes into view when it is recited.
    final last = provider.getCachedPage(50)!.words.last;
    controller.selectCoordinate(last.surah, last.ayah);
    await settle(tester);
    expect(top(), lessThan(start - 100));

    // A finger moves it back, and a swipe turns to the top of the next page.
    await tester.dragFrom(const Offset(430, 150), const Offset(0, 2000));
    await settle(tester);
    expect(top(), start);
    await tester.dragFrom(const Offset(430, 150), const Offset(0, -200));
    await settle(tester);
    expect(top(), lessThan(start));
    await tester.dragFrom(const Offset(250, 150), const Offset(500, 0));
    await settle(tester);
    expect(app.currentMushafPage.value, 51);
    expect(top(), start);

    tester.view.physicalSize = const Size(390, 800);
    await settle(tester);
    expect(tester.getSize(pager).width, 390);
    expect(top(), start);
    await close(tester);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('an upright screen shows the whole page and never scrolls', (
    tester,
  ) async {
    for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
      debugDefaultTargetPlatformOverride = platform;
      await open(tester);
      final pager = find.byType(PageView);
      for (final (size, width) in const [
        (Size(390, 800), 390.0),
        (Size(360, 640), 360.0), // short phone
        (Size(393, 659), 393.0), // iPhone, under the bars of its browser
        (Size(673, 841), (841 - 82) * 0.72), // unfolded phone
        (Size(800, 1280), 800.0), // tablet
        (Size(1024, 1366), (1366 - 82) * 0.72), // iPad
      ]) {
        app.currentMushafPage.value = 50;
        await settle(tester);
        // From lying and scrolled down, as when the reader turns the device.
        tester.view.physicalSize = size.flipped;
        await settle(tester);
        await tester.dragFrom(const Offset(300, 200), const Offset(0, -3000));
        await settle(tester);
        tester.view.physicalSize = size;
        await settle(tester);
        final Rect page = Rect.fromLTWH(
          (size.width - width) / 2,
          8,
          width,
          size.height - 8 - 74,
        );
        void expectWhole() => expect(
          tester.getRect(pager),
          rectMoreOrLessEquals(page, epsilon: 0.01),
          reason: '$size',
        );
        expectWhole();

        // Neither a finger nor the recitation moves it.
        final finger = await tester.startGesture(const Offset(200, 300));
        await finger.moveBy(const Offset(0, -40));
        await finger.moveBy(const Offset(0, -200));
        await tester.pump();
        expectWhole();
        await finger.up();
        final last = provider.getCachedPage(50)!.words.last;
        controller.selectCoordinate(last.surah, last.ayah);
        await settle(tester);
        expectWhole();
        controller.selectCoordinate(3, 1);

        // The wheel of a mouse turns it.
        final wheel = TestPointer(1, PointerDeviceKind.mouse)
          ..hover(const Offset(200, 300));
        final int before = app.currentMushafPage.value;
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 250)),
        );
        await tester.sendEventToBinding(wheel.scroll(const Offset(0, 100)));
        await settle(tester);
        expect(app.currentMushafPage.value, before + 1, reason: '$size');
        expectWhole();
        expect(tester.takeException(), isNull);
      }
      await close(tester);
    }
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('a page takes the whole width of tablets and phones that lie', (
    tester,
  ) async {
    for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
      debugDefaultTargetPlatformOverride = platform;
      await open(tester);
      final pager = find.byType(PageView);
      for (final size in const [
        Size(640, 320), // small phone on its side
        Size(1280, 800), // tablet
        Size(1366, 1024), // iPad
      ]) {
        tester.view.physicalSize = size;
        app.currentMushafPage.value = 50;
        await settle(tester);
        final page = tester.getSize(pager);
        expect(page.width, size.width, reason: '$size');
        // Lower than this and the lines of some pages touch each other.
        expect(page.height, greaterThan(page.width * 1.57), reason: '$size');
        expect(tester.takeException(), isNull);

        // The whole page can be scrolled into view, above the bottom bar.
        await tester.dragFrom(const Offset(300, 200), const Offset(0, -3000));
        await settle(tester);
        expect(tester.getBottomLeft(pager).dy, closeTo(size.height - 74, 1));

        // The wheel of a mouse moves the page and does not turn it.
        final wheel = TestPointer(1, PointerDeviceKind.mouse)
          ..hover(const Offset(300, 200));
        await tester.sendEventToBinding(wheel.scroll(const Offset(0, -3000)));
        await settle(tester);
        expect(app.currentMushafPage.value, 50);
        expect(tester.getTopLeft(pager).dy, 8);
      }
      await close(tester);
    }
    // A window on a desk still shows a whole page.
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    expect(
      MushafView.pageSize(const Size(1600, 900), Orientation.landscape),
      const Size(900 * 0.72, 900),
    );
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('a page far larger than a phone keeps one picture', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    int kept = 0;
    ui.Image.onCreate = (_) => kept++;
    ui.Image.onDispose = (_) => kept--;
    addTearDown(() => ui.Image.onCreate = ui.Image.onDispose = null);
    await open(tester);
    tester.view
      ..devicePixelRatio = 2.5
      ..physicalSize = const Size(2150, 975);
    await settle(tester);
    expect(kept, 1);
    await tester.dragFrom(const Offset(250, 150), const Offset(500, 0));
    await settle(tester);
    await settle(tester); // a wide page takes longer to come to rest
    expect(app.currentMushafPage.value, 51);
    expect(kept, 1);
    await close(tester);
    expect(kept, 0);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('the finished picture of a page looks like the page itself', (
    tester,
  ) async {
    Future<List<Uint8List>> looks(TargetPlatform platform) async {
      debugDefaultTargetPlatformOverride = platform;
      await open(tester);
      final all = <Uint8List>[];
      Future<void> look() async {
        await tester.pump();
        final view = tester.element(find.byType(MushafView));
        final image = await captureImage(view);
        final data = await tester.runAsync(image.toByteData);
        all.add(data!.buffer.asUint8List());
        image.dispose();
      }

      final page = provider.getCachedPage(50)!;
      await look();
      judge(page.words[0], WordEvaluationVerdict.correct);
      await look();
      judge(page.words[1], WordEvaluationVerdict.skipped);
      await look();
      setHifz(true);
      await look();
      setHifz(false);
      app.setTheme(AppTheme.black);
      await look();
      await tester.drag(find.byType(PageView), const Offset(390, 0));
      await settle(tester);
      await look();
      await close(tester);
      debugDefaultTargetPlatformOverride = null;
      return all;
    }

    addTearDown(
      () => MushafPicture.patches = ui.ImageFilter.isShaderFilterSupported,
    );
    final texts = await looks(TargetPlatform.iOS);
    // Drawn whole for every change, then with only the changed words redrawn.
    for (final patches in [false, true]) {
      MushafPicture.patches = patches;
      final pictures = await looks(TargetPlatform.android);
      for (int i = 0; i < texts.length; i++) {
        int different = 0;
        for (int b = 0; b < texts[i].length; b++) {
          // One step in 255 is only how the colors were rounded.
          if ((texts[i][b] - pictures[i][b]).abs() > 1) different++;
        }
        expect(different, lessThan(50), reason: 'look $i');
        if (i > 0) expect(listEquals(texts[i], texts[i - 1]), isFalse);
      }
    }
  });

  testWidgets('a swipe never waits for the picture of a page', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    int made = 0, kept = 0;
    ui.Image.onCreate = (_) {
      made++;
      kept++;
    };
    ui.Image.onDispose = (_) => kept--;
    addTearDown(() => ui.Image.onCreate = ui.Image.onDispose = null);

    Future<void> swipe(double by) async {
      final int before = made;
      final finger = await tester.startGesture(Offset(195 - by * 6, 400));
      for (int i = 0; i < 12; i++) {
        await finger.moveBy(Offset(by, 0));
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(made, before);
      await finger.up();
      await settle(tester);
      expect(kept, 3); // the page and the two that a swipe can reach
    }

    await open(tester);
    expect(kept, 3);
    await swipe(25);
    await swipe(25);
    await swipe(-25);
    expect(app.currentMushafPage.value, 51);

    // Ink that changed on the pages beside is ready for the next swipe too.
    setHifz(true);
    await settle(tester);
    await swipe(25);
    expect(app.currentMushafPage.value, 52);
    await close(tester);
    expect(kept, 0);
    debugDefaultTargetPlatformOverride = null;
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

  testWidgets('it opens with the surah of its page, not the last one', (
    tester,
  ) async {
    await open(tester); // A controller at Al Imran, which page 50 opens.
    await close(tester);
    controller = HighlightingController(initialSurah: 1);
    await tester.pumpWidget(
      MaterialApp(home: MushafView(controller: controller, isRecording: false)),
    );
    await settle(tester);
    expect(app.currentMushafPage.value, 50);
    expect(controller.targetSurah, 3);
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

  testWidgets('tajweed colours apply on base layer, yield to verdicts and hifz', (
    tester,
  ) async {
    await open(tester);
    final page = provider.getCachedPage(50)!;
    expect(provider.tajweed.isLoaded, isFalse);

    Map<int, int> visibleStyled() => {
      for (final s in page.styledPaths())
        if (s.color != 0) s.path: s.color,
    };
    final hiddenCount = page.styledPaths().where((s) => s.color == 0).length;
    expect(hiddenCount, greaterThan(0));

    // Off by default: no visible base-layer styled paths (only hidden ornaments).
    await app.setTajweedColors(false);
    await settle(tester);
    expect(visibleStyled(), isEmpty);
    expect(provider.tajweed.isLoaded, isFalse);

    // Turning on lazy-loads the scheme, attaches letters and paints Dar al-Maarifa classes.
    await app.setTajweedColors(true);
    await settle(tester);
    expect(provider.tajweed.isLoaded, isTrue);
    final lightStyled = visibleStyled();
    expect(lightStyled, isNotEmpty);

    // Switching to dark theme swaps to calibrated dark overrides.
    app.setTheme(AppTheme.black);
    await tester.pump();
    final darkStyled = visibleStyled();
    expect(darkStyled, isNotEmpty);
    expect(darkStyled, isNot(equals(lightStyled)));

    // Verdicts on QvpLayer.theme override QvpLayer.base.
    judge(page.words[0], WordEvaluationVerdict.correct);
    judge(page.words[1], WordEvaluationVerdict.skipped);
    await tester.pump();
    expect(inkOf(page, page.words[0]).toARGB32(), app.colors.green.toARGB32());
    expect(inkOf(page, page.words[1]).toARGB32(), app.colors.red.toARGB32());

    // Hifz still hides unrecited words even with tajweed colours on.
    setHifz(true);
    await tester.pump();
    expect(inkOf(page, page.words[2]).a, 0);
    expect(inkOf(page, page.words[0]).a, 1);

    // Turning off clears tajweed without touching verdicts or hidden ornaments.
    setHifz(false);
    await app.setTajweedColors(false);
    await tester.pump();
    expect(inkOf(page, page.words[0]).toARGB32(), app.colors.green.toARGB32());
    expect(inkOf(page, page.words[2]).toARGB32(), app.colors.text.toARGB32());
    expect(page.styledPaths().where((s) => s.color == 0).length, hiddenCount);
    await close(tester);
  });
}
