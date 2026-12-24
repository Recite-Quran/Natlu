import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:the_great_quran/core/app_state.dart';
import 'package:the_great_quran/l10n/l10n.dart';
import 'package:the_great_quran/main.dart';
import 'package:the_great_quran/ui/design/ui_style.dart';
import 'package:the_great_quran/ui/widgets/mic_bar.dart';
import 'package:the_great_quran/verse_list/verse_list_view.dart';

void setLanguage(AppLanguage lang) {
  AppState.instance.setLanguage(lang);
}

Widget host(Widget child) => MaterialApp(
      home: Directionality(
        textDirection: AppState.instance.lang.isRtl
            ? TextDirection.rtl
            : TextDirection.ltr,
        child: Scaffold(body: Center(child: child)),
      ),
    );

Widget dock({bool recording = false, bool maglis = false, int? mistakes}) =>
    BottomActionBar(
      isRecording: recording,
      c: AppState.instance.colors,
      onMic: () {},
      isBlur: true,
      onToggleBlur: () {},
      isTajweed: true,
      onToggleTajweed: () {},
      surahName: AppState.instance.lang.isRtl ? 'المنافقون' : 'Al-Munafiqun',
      onSurahTap: () {},
      onSettingsTap: () {},
      isInMaglis: maglis,
      mistakeCount: mistakes,
      maglisPeerCount: 4,
    );

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('app root follows the language', (tester) async {
    // Reads the root MaterialApp without booting the native Quran engine.
    for (final (lang, direction) in [
      (AppLanguage.ar, TextDirection.rtl),
      (AppLanguage.en, TextDirection.ltr),
    ]) {
      setLanguage(lang);
      late MaterialApp root;
      await tester.pumpWidget(
        Builder(
          builder: (context) {
            final shell = const QuranApp().build(context) as ListenableBuilder;
            expect(
              shell.listenable,
              same(AppState.instance.themeAndLanguageListenable),
            );
            root = shell.builder(context, null) as MaterialApp;
            return const SizedBox();
          },
        ),
      );
      final probe = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          locale: root.locale,
          supportedLocales: root.supportedLocales,
          localizationsDelegates: root.localizationsDelegates,
          home: SizedBox(key: probe),
        ),
      );
      expect(Directionality.of(probe.currentContext!), direction);
    }
  });

  testWidgets('disclosure chevron relies on Material mirroring', (
    tester,
  ) async {
    for (final lang in AppLanguage.values) {
      setLanguage(lang);
      await tester.pumpWidget(host(UiChevron(key: UniqueKey())));
      final icon = tester.widget<Icon>(find.byType(Icon)).icon!;
      expect(icon, Icons.chevron_right_rounded, reason: '$lang');
      expect(icon.matchTextDirection, isTrue);
    }
  });

  testWidgets('next surah is left in Arabic and right in English', (
    tester,
  ) async {
    int? opened;
    Widget nav() => SurahEndNavigation(
          surah: 3,
          onOpenSurah: (s) => opened = s,
          onScrollToTop: () {},
        );

    setLanguage(AppLanguage.ar);
    await tester.pumpWidget(host(nav()));
    expect(
      tester.getCenter(find.text('التالية')).dx,
      lessThan(tester.getCenter(find.text('السابقة')).dx),
    );
    await tester.tap(find.byIcon(Icons.chevron_right_rounded));
    expect(opened, 4);

    setLanguage(AppLanguage.en);
    await tester.pumpWidget(host(nav()));
    expect(
      tester.getCenter(find.text('Next')).dx,
      greaterThan(tester.getCenter(find.text('Previous')).dx),
    );
    await tester.tap(find.byIcon(Icons.chevron_left_rounded));
    expect(opened, 2);
  });

  testWidgets('dock keeps its places in both languages', (tester) async {
    for (final lang in AppLanguage.values) {
      setLanguage(lang);
      await tester.pumpWidget(host(dock()));
      await tester.pumpAndSettle();
      double x(IconData icon) => tester.getCenter(find.byIcon(icon)).dx;
      expect(
        x(Icons.settings_outlined),
        lessThan(x(Icons.keyboard_arrow_down_rounded)),
      );
      expect(
        x(Icons.keyboard_arrow_down_rounded),
        lessThan(x(Icons.mic_rounded)),
      );
    }
  });

  testWidgets('dock never overflows, in any mode, width or transition', (
    tester,
  ) async {
    addTearDown(tester.view.reset);
    tester.view.devicePixelRatio = 1;
    for (final double width in [280, 320, 360, 412, 900]) {
      tester.view.physicalSize = Size(width, 700);
      for (final lang in AppLanguage.values) {
        setLanguage(lang);
        for (final bar in [
          dock(),
          dock(recording: true),
          dock(),
          dock(maglis: true),
          dock(recording: true),
          dock(maglis: true, recording: true),
          dock(),
          dock(recording: true, mistakes: 128),
          dock(mistakes: 128),
        ]) {
          await tester.pumpWidget(host(bar));
          for (int i = 0; i < 6; i++) {
            await tester.pump(const Duration(milliseconds: 40));
            expect(tester.takeException(), isNull, reason: '$width $lang');
          }
        }
      }
    }
  });

  test('Arabic speed labels keep their sign on the right side', () {
    expect(lookupAppLocalizations(AppLanguage.ar.locale).speed(3), '١٫٥×');
    expect(lookupAppLocalizations(AppLanguage.en.locale).speed(3), '1.5x');
  });
}
