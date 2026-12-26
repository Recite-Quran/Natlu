import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quran_tarteel/quran_tarteel.dart' show QuranVerse;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:the_great_quran/core/app_state.dart';
import 'package:the_great_quran/core/highlighting_controller.dart';
import 'package:the_great_quran/l10n/l10n.dart';
import 'package:the_great_quran/ui/design/app_theme.dart';
import 'package:the_great_quran/ui/design/ui_style.dart';
import 'package:the_great_quran/ui/feature_hints.dart';
import 'package:the_great_quran/ui/hint_pointer.dart';
import 'package:the_great_quran/ui/meeting_screen.dart';
import 'package:the_great_quran/ui/onboarding_screen.dart';
import 'package:the_great_quran/ui/widgets/dialogs/dialog_service.dart';
import 'package:the_great_quran/ui/widgets/meeting_guide.dart';
import 'package:the_great_quran/ui/widgets/mic_bar.dart';
import 'package:the_great_quran/verse_list/verse_row.dart';

final AppState app = AppState.instance;
final FeatureHints hints = FeatureHints.instance;
final GlobalKey shotKey = GlobalKey();

/// Set SHOTS to a folder to look at the screens as well.
final String? shots = Platform.environment['SHOTS'];

Future<void> shoot(WidgetTester tester, String name) async {
  if (shots == null) return;
  await tester.runAsync(() async {
    final boundary =
        shotKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: 1.5);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    File('$shots/$name.png').writeAsBytesSync(bytes!.buffer.asUint8List());
  });
}

Future<void> settle(WidgetTester tester, [int tenths = 8]) async {
  for (int i = 0; i < tenths; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Widget host(Widget home) => RepaintBoundary(
  key: shotKey,
  child: MaterialApp(
    key: UniqueKey(),
    debugShowCheckedModeBanner: false,
    theme: AppThemeBuilder.themeFor(app.theme, app.colors, app.isDarkMode),
    home: Directionality(textDirection: app.lang.direction, child: home),
  ),
);

Widget reading(
  HintPlace place, {
  bool recording = false,
  bool maglis = false,
  int mistakes = 0,
}) => Scaffold(
  body: Stack(
    fit: StackFit.expand,
    children: [
      Positioned(
        left: 0,
        right: 0,
        bottom: 0,
        child: BottomActionBar(
          isRecording: recording,
          c: app.colors,
          onMic: () {},
          isBlur: false,
          onToggleBlur: () {},
          isTajweed: true,
          onToggleTajweed: () {},
          surahName: appL10n.surahName(2),
          onSurahTap: () {},
          onSettingsTap: () {},
          isInMaglis: maglis,
          mistakeCount: ValueNotifier(mistakes),
        ),
      ),
      Positioned.fill(child: FeatureHintCard(place: place)),
    ],
  ),
);

/// The drawn note: its box, and where its beak ends.
({Rect box, Offset tip}) note(WidgetTester tester) {
  final finder = find.byWidgetPredicate(
    (w) =>
        w is DecoratedBox &&
        w.decoration is ShapeDecoration &&
        (w.decoration as ShapeDecoration).shape is HintBeakBorder,
  );
  final box = tester.getRect(finder);
  final decoration =
      tester.widget<DecoratedBox>(finder).decoration as ShapeDecoration;
  final shape = decoration.shape as HintBeakBorder;
  expect(shape.tip, isNotNull, reason: 'the note has a beak');
  return (
    box: box,
    tip: Offset(
      box.left + shape.tip!,
      shape.pointsUp
          ? box.top - HintBeakBorder.beak
          : box.bottom + HintBeakBorder.beak,
    ),
  );
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await VerseRow.ensureWordsLoaded();
    Future<ByteData> file(String name) async =>
        ByteData.sublistView(File('assets/fonts/$name').readAsBytesSync());
    for (final (family, data) in [
      ('onest', file('Onest-Variable.ttf')),
      ('vazirmatn', file('Vazirmatn-Variable.ttf')),
      ('HafsSmart', file('HafsSmart_08.ttf')),
      ('MaterialIcons', rootBundle.load('fonts/MaterialIcons-Regular.otf')),
    ]) {
      await (FontLoader(family)..addFont(data)).load();
    }
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await hints.reset();
    SharedPreferences.setMockInitialValues({});
  });

  for (final (size, tag) in const [
    (Size(390, 800), 'phone'),
    (Size(320, 568), 'small'),
    (Size(780, 360), 'wide'),
  ]) {
    for (final lang in [AppLanguage.ar, AppLanguage.en]) {
      testWidgets('each note touches its button, $tag ${lang.name}', (
        tester,
      ) async {
        addTearDown(tester.view.reset);
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = size;
        app.setLanguage(lang);
        for (final (hint, recording, maglis) in const [
          (FeatureHint.recite, false, false),
          (FeatureHint.voiceSearch, false, false),
          (FeatureHint.meeting, false, false),
          (FeatureHint.download, false, false),
          (FeatureHint.hideVerses, true, false),
          (FeatureHint.tajweed, true, false),
          (FeatureHint.teacher, true, false),
          (FeatureHint.mistakes, true, false),
          (FeatureHint.invite, false, true),
          (FeatureHint.takeTurn, false, true),
        ]) {
          await hints.reset();
          await tester.pumpWidget(
            host(
              reading(
                hint.place,
                recording: recording,
                maglis: maglis,
                mistakes: hint == FeatureHint.mistakes ? 3 : 0,
              ),
            ),
          );
          await settle(tester);
          expect(await hints.show(hint), isTrue);
          await settle(tester);
          final button = tester.getRect(
            find.byWidgetPredicate(
              (w) => w is HintGlow && w.hints.contains(hint),
            ),
          );
          final (:box, :tip) = note(tester);
          expect(tip.dx, closeTo(button.center.dx, 1), reason: hint.name);
          expect(
            button.top - tip.dy,
            inInclusiveRange(0, 6),
            reason: hint.name,
          );
          expect(box.top, greaterThan(0), reason: hint.name);
          expect(tester.takeException(), isNull);
          await shoot(tester, '${tag}_${lang.name}_${hint.name}');
          hints.dismiss();
        }
        await tester.pumpWidget(const SizedBox());
      });
    }
  }

  testWidgets('the Mushaf of the surah button stands on the right', (
    tester,
  ) async {
    for (final (lang, label) in [
      (AppLanguage.ar, 'اختر السورة'),
      (AppLanguage.en, 'Choose surah'),
    ]) {
      app.setLanguage(lang);
      await tester.pumpWidget(host(reading(HintPlace.reading)));
      await settle(tester);
      final name = tester.getRect(find.text(appL10n.surahName(2)));
      expect(find.text(label), findsOneWidget);
      final icon = find.descendant(
        of: find.byTooltip(label),
        matching: find.byType(CustomPaint),
      );
      expect(tester.getCenter(icon.last).dx, greaterThan(name.right));
      expect(
        tester.getCenter(find.byIcon(Icons.keyboard_arrow_down_rounded)).dx,
        lessThan(name.left),
      );
    }
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('verse notes point at a verse', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 800);
    addTearDown(tester.view.reset);
    app.setLanguage(AppLanguage.ar);
    const verse = Rect.fromLTWH(40, 300, 30, 30);
    final spot = HintSpot(
      () => shotKey.currentContext,
      part: () => verse,
      radius: UiRadius.pill,
    );
    hints.addSpot(FeatureHint.playAyah, spot);
    addTearDown(() => hints.removeSpot(FeatureHint.playAyah, spot));
    await tester.pumpWidget(host(reading(HintPlace.reading)));
    await settle(tester);
    await hints.show(FeatureHint.playAyah);
    await settle(tester);
    final tip = note(tester).tip;
    expect(tip.dx, closeTo(verse.center.dx, 1));
    expect(verse.top - tip.dy, inInclusiveRange(0, 6));
    await shoot(tester, 'verse');
    await tester.pumpWidget(const SizedBox());
    hints.dismiss();
  });

  testWidgets('in the verse list, notes point at one verse', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 800);
    addTearDown(tester.view.reset);
    app.setLanguage(AppLanguage.ar);
    final controller = HighlightingController(initialSurah: 2, initialAyah: 1);
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      host(
        Scaffold(
          body: Stack(
            fit: StackFit.expand,
            children: [
              ListView(
                children: [
                  for (int ayah = 1; ayah <= 7; ayah++)
                    VerseRow(
                      verse: QuranVerse(
                        surah: 2,
                        ayah: ayah,
                        phonemeWords: List.filled(
                          VerseRow.getWordsForAyah(2, ayah).length,
                          '',
                        ),
                      ),
                      controller: controller,
                      isAutoScrolling: false,
                    ),
                ],
              ),
              const FeatureHintCard(place: HintPlace.reading),
            ],
          ),
        ),
      ),
    );
    await settle(tester);
    for (final hint in [FeatureHint.playAyah, FeatureHint.playWord]) {
      hints.dismiss();
      expect(await hints.show(hint), isTrue);
      await settle(tester);
      final tip = note(tester).tip;
      final Rect ring = tester.getRect(
        find
            .byWidgetPredicate(
              (w) =>
                  w is DecoratedBox &&
                  w.decoration is BoxDecoration &&
                  (w.decoration as BoxDecoration).border?.top.color ==
                      app.colors.gold,
            )
            .last,
      );
      expect(tip.dx, closeTo(ring.center.dx, 1));
      expect(ring.top - tip.dy, inInclusiveRange(-1, 6));
      await shoot(tester, 'list_${hint.name}');
      hints.dismiss();
      await settle(tester);
    }
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a note with a button fits a rotated phone and large text', (
    tester,
  ) async {
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    addTearDown(() => hints.actions = const {});
    hints.actions = {FeatureHint.tajweed: () {}};
    tester.view.devicePixelRatio = 1;
    for (final (size, scale) in const [
      (Size(780, 360), 1.0),
      (Size(360, 720), 1.5),
    ]) {
      tester.view.physicalSize = size;
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      for (final lang in AppLanguage.values) {
        app.setLanguage(lang);
        await hints.reset();
        await tester.pumpWidget(
          host(reading(HintPlace.reciting, recording: true)),
        );
        await settle(tester);
        await hints.show(FeatureHint.tajweed);
        await settle(tester);
        expect(note(tester).box.top, greaterThan(0), reason: '$lang $size');
        expect(find.text(appL10n.hintTry), findsOneWidget);
        expect(tester.takeException(), isNull, reason: '$lang $size');
        await shoot(tester, 'try_${size.width.toInt()}_${lang.name}');
        hints.dismiss();
      }
    }
    await tester.pumpWidget(const SizedBox());
  });

  for (final lang in [AppLanguage.ar, AppLanguage.en]) {
    testWidgets('tips in sheets and the intro point too, ${lang.name}', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 800);
      addTearDown(tester.view.reset);
      app.setLanguage(lang);

      void expectInline(FeatureHint hint) {
        final box = find.descendant(
          of: find.byType(InlineHint),
          matching: find.byWidgetPredicate(
            (w) =>
                w is Container &&
                w.decoration is ShapeDecoration &&
                (w.decoration! as ShapeDecoration).shape is HintBeakBorder,
          ),
        );
        final shape =
            (tester.widget<Container>(box).decoration! as ShapeDecoration).shape
                as HintBeakBorder;
        final button = tester.getRect(
          find.byWidgetPredicate(
            (w) => w is HintGlow && w.hints.contains(hint),
          ),
        );
        expect(
          tester.getRect(box).left + shape.tip!,
          closeTo(button.center.dx, 1),
        );
        expect(shape.pointsUp, button.top < tester.getRect(box).top);
      }

      for (final (hint, open) in <(FeatureHint, void Function(BuildContext))>[
        (
          FeatureHint.searchBySpeaking,
          (c) => DialogService.showSurahPicker(
            c,
            current: 2,
            isRecording: false,
            isVoiceSearching: false,
            onToggleRecord: () {},
            onVoiceSearchToggle: () {},
            onPick: (_, {ayah}) {},
          ),
        ),
        (FeatureHint.startOrJoin, MeetingScreen.open),
      ]) {
        await tester.pumpWidget(
          host(
            Scaffold(
              body: Builder(
                builder: (c) => TextButton(
                  onPressed: () => open(c),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('open'));
        await settle(tester, 12);
        expectInline(hint);
        await shoot(tester, 'sheet_${lang.name}_${hint.name}');
      }
      await tester.pumpWidget(
        host(
          Scaffold(
            body: Center(
              child: MeetingSessionSheet(onHide: () {}, onLeave: () async {}),
            ),
          ),
        ),
      );
      await settle(tester);
      expectInline(FeatureHint.inRoom);
      await shoot(tester, 'sheet_${lang.name}_inRoom');

      await tester.pumpWidget(host(const OnboardingScreen()));
      await settle(tester, 4);
      for (final page in [1, 2, 3]) {
        await tester.tap(find.text(appL10n.next));
        await settle(tester, 6);
        note(tester);
        await shoot(tester, 'intro_${lang.name}_${page}a');
        await settle(tester, 90);
        await shoot(tester, 'intro_${lang.name}_${page}b');
        expect(tester.takeException(), isNull);
      }
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('a resting hint costs nothing and scrolling costs no search', (
    tester,
  ) async {
    int searches = 0;
    const verse = Rect.fromLTWH(40, 300, 30, 30);
    final spot = HintSpot(
      () => shotKey.currentContext,
      part: () {
        searches++;
        return verse;
      },
      radius: UiRadius.pill,
    );
    hints.addSpot(FeatureHint.playAyah, spot);
    addTearDown(() => hints.removeSpot(FeatureHint.playAyah, spot));
    int builds = 0;
    await tester.pumpWidget(
      host(
        HintPointerLayer(
          width: 300,
          room: 100,
          builder: (_, _) {
            builds++;
            return const SizedBox(height: 40);
          },
        ),
      ),
    );
    await hints.show(FeatureHint.playAyah);
    await settle(tester);
    builds = 0;
    for (int i = 0; i < 60; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect((builds, searches), (0, 1));
    await settle(tester, 100);
    expect(tester.binding.hasScheduledFrame, isFalse);
    await tester.pumpWidget(const SizedBox());
    hints.dismiss();
  });

  testWidgets('a demo rebuilds once a step', (tester) async {
    int builds = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: PlayOnce(
          steps: 5,
          builder: (_) {
            builds++;
            return const SizedBox();
          },
        ),
      ),
    );
    for (int i = 0; i < 300; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(builds, 6);
  });

  group('hints do not come back', () {
    /// How often [hint] shows over five openings of the app.
    Future<int> timesShown(
      FeatureHint hint, [
      Future<void> Function()? then,
    ]) async {
      int shown = 0;
      for (int opening = 0; opening < 5; opening++) {
        if (await hints.show(hint)) {
          shown++;
          await then?.call();
        }
        hints.dismiss();
      }
      return shown;
    }

    test('after close or one use, but being seen changes nothing', () async {
      const hint = FeatureHint.playAyah;
      expect(await timesShown(hint, () => hints.close(hint)), 1);
      await hints.reset();
      expect(await timesShown(hint, () => hints.used(hint)), 1);
      await hints.reset();
      await hints.used(hint);
      expect(await timesShown(hint), 0);
      await hints.reset();
      expect(await timesShown(hint), 5);
    });

    test('and using one never costs another', () async {
      expect(await hints.offer(HintPlace.reading), isTrue);
      expect(hints.value, FeatureHint.recite);
      await hints.used(FeatureHint.recite);
      expect(await hints.offer(HintPlace.reading), isTrue);
      expect(hints.value, FeatureHint.playAyah);
      await hints.close(FeatureHint.playAyah);
      expect(await hints.offer(HintPlace.reading), isTrue);
      expect(hints.value, FeatureHint.playWord);
      hints.dismiss();
      expect(hints.isNeeded(FeatureHint.playWord), isTrue);
    });

    testWidgets('the next one comes by itself, and stays', (tester) async {
      app.setLanguage(AppLanguage.en);
      await tester.pumpWidget(host(reading(HintPlace.reading)));
      await tester.pump(const Duration(seconds: 3));
      await settle(tester);
      expect(hints.value, FeatureHint.recite);
      await tester.pump(const Duration(minutes: 5));
      expect(hints.value, FeatureHint.recite);
      await tester.tap(find.byTooltip(appL10n.close));
      await settle(tester);
      await tester.pump(const Duration(seconds: 3));
      expect(hints.value, FeatureHint.playAyah);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('and point on when the page is turned', (tester) async {
      final pages = PageController();
      addTearDown(pages.dispose);
      const hint = FeatureHint.playAyah;
      await tester.pumpWidget(
        host(
          Scaffold(
            body: Stack(
              fit: StackFit.expand,
              children: [
                PageView(
                  controller: pages,
                  children: [
                    for (int i = 0; i < 3; i++)
                      const Center(
                        child: HintGlow(
                          hints: {hint},
                          radius: 8,
                          child: SizedBox.square(dimension: 30),
                        ),
                      ),
                  ],
                ),
                HintPointerLayer(
                  width: 300,
                  room: 100,
                  builder: (_, _) => const SizedBox(height: 40),
                ),
              ],
            ),
          ),
        ),
      );
      await hints.show(hint);
      await settle(tester);
      expect(note(tester).tip.dx, greaterThan(0));
      for (final page in [1, 2]) {
        pages.jumpToPage(page);
        await settle(tester);
        expect(hints.value, hint);
        expect(note(tester).tip.dx, greaterThan(0));
      }
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('and a note passes on swipes, but no taps', (tester) async {
      int taps = 0;
      final pages = PageController();
      addTearDown(pages.dispose);
      app.setLanguage(AppLanguage.en);
      await tester.pumpWidget(
        host(
          Scaffold(
            body: Stack(
              fit: StackFit.expand,
              children: [
                GestureDetector(
                  onTap: () => taps++,
                  child: PageView(
                    controller: pages,
                    children: const [ColoredBox(color: Colors.white), Card()],
                  ),
                ),
                const FeatureHintCard(place: HintPlace.reading),
              ],
            ),
          ),
        ),
      );
      const hint = FeatureHint.playAyah;
      await hints.show(hint);
      await settle(tester);
      await tester.tap(find.text(hint.body(appL10n)), warnIfMissed: false);
      expect(taps, 0);
      await tester.fling(
        find.text(hint.body(appL10n)),
        const Offset(-300, 0),
        2000,
        warnIfMissed: false,
      );
      await settle(tester);
      expect(pages.page!.round(), 1);
      expect(hints.value, hint);
      await tester.tapAt(const Offset(20, 20));
      expect(taps, 1);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('and the close button closes for good', (tester) async {
      app.setLanguage(AppLanguage.en);
      await tester.pumpWidget(host(reading(HintPlace.reading)));
      await hints.show(FeatureHint.playAyah);
      await settle(tester);
      await tester.tap(find.byTooltip(appL10n.close));
      await settle(tester);
      expect(hints.value, isNull);
      expect(hints.isNeeded(FeatureHint.playAyah), isFalse);
      await tester.pumpWidget(const SizedBox());
    });
  });
}
