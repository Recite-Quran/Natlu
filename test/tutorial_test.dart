import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:the_great_quran/core/app_state.dart';
import 'package:the_great_quran/l10n/l10n.dart';
import 'package:the_great_quran/ui/design/app_theme.dart';
import 'package:the_great_quran/ui/feature_hints.dart';
import 'package:the_great_quran/ui/meeting_screen.dart';
import 'package:the_great_quran/ui/onboarding_screen.dart';
import 'package:the_great_quran/ui/widgets/dialogs/app_guide_dialogs.dart';
import 'package:the_great_quran/ui/widgets/dialogs/app_picker_dialogs.dart'
    show themeName;
import 'package:the_great_quran/ui/widgets/dialogs/dialog_base.dart';
import 'package:the_great_quran/ui/widgets/meeting_guide.dart';
import 'package:the_great_quran/ui/widgets/mic_bar.dart';
import 'package:the_great_quran/ui/widgets/quran_words.dart';
import 'package:the_great_quran/verse_list/verse_row.dart';

final AppState app = AppState.instance;
final FeatureHints hints = FeatureHints.instance;

Widget page(void Function(BuildContext) open) => MaterialApp(
  key: UniqueKey(),
  theme: AppThemeBuilder.themeFor(app.theme, app.colors, app.isDarkMode),
  home: Directionality(
    textDirection: app.lang.direction,
    child: Scaffold(
      body: Builder(
        builder: (context) => TextButton(
          onPressed: () => open(context),
          child: const Text('open'),
        ),
      ),
    ),
  ),
);

/// The recording waveform never settles, so time is moved by hand.
Future<void> run(WidgetTester tester, int halfSeconds) async {
  for (int i = 0; i < halfSeconds; i++) {
    await tester.pump(const Duration(milliseconds: 500));
  }
}

void main() {
  // The default test font is far wider than the real ones.
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await VerseRow.ensureWordsLoaded();
    for (final (family, file) in const [
      ('onest', 'Onest-Variable.ttf'),
      ('vazirmatn', 'Vazirmatn-Variable.ttf'),
      ('HafsSmart', 'HafsSmart_08.ttf'),
    ]) {
      final bytes = File('assets/fonts/$file').readAsBytesSync();
      await (FontLoader(
        family,
      )..addFont(Future.value(ByteData.sublistView(bytes)))).load();
    }
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    app.setLanguage(AppLanguage.en);
    await hints.reset();
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('the introduction ends on how a meeting goes', (tester) async {
    await tester.pumpWidget(page(OnboardingScreen.showIfNeeded));
    await tester.tap(find.text('open'));
    await run(tester, 2);
    for (int i = 0; i < 4; i++) {
      await tester.tap(find.text('Next'));
      await run(tester, 2);
    }
    expect(find.byType(MeetingDemo), findsOneWidget);
    expect(find.text('One recites, everyone follows'), findsOneWidget);
    await run(tester, 12);
    await tester.tap(find.text('Start reading'));
    await run(tester, 2);
    expect(find.byType(OnboardingScreen), findsNothing);
    await tester.tap(find.text('open'));
    await run(tester, 2);
    expect(find.byType(OnboardingScreen), findsNothing);
  });

  testWidgets('the introduction follows the theme picked in it', (
    tester,
  ) async {
    addTearDown(() => app.setTheme(AppTheme.white));
    app.setTheme(AppTheme.black);
    await tester.pumpWidget(
      ListenableBuilder(
        listenable: app.themeAndLanguageListenable,
        builder: (_, _) => MaterialApp(
          theme: AppThemeBuilder.themeFor(
            app.theme,
            app.colors,
            app.isDarkMode,
          ),
          home: const OnboardingScreen(),
        ),
      ),
    );
    await run(tester, 2);
    for (final theme in [AppTheme.white, AppTheme.sepia, AppTheme.black]) {
      await tester.tap(find.text(themeName(appL10n, theme)));
      await run(tester, 3);
      final c = AppState.colorsOf(theme);
      expect(app.theme, theme);
      expect(
        tester.widgetList<QuranWords>(find.byType(QuranWords)).map((w) => w.color),
        [c.primary, c.text],
      );
      final picker = tester.widget<AppSegmentedPillSelector>(
        find.byType(AppSegmentedPillSelector),
      );
      expect((picker.selected, picker.c), (theme.index, c));
      expect(
        tester.widget<Text>(find.text(app.lang.nativeName)).style!.color,
        c.text,
      );
      expect(
        tester.widget<Icon>(find.byIcon(Icons.chevron_right_rounded)).color,
        c.muted.withValues(alpha: 0.75),
      );
    }
  });

  testWidgets('demos stand still when the device turns animations off', (
    tester,
  ) async {
    final seen = <int>[];
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(disableAnimations: true),
        child: PlayOnce(
          steps: 5,
          builder: (step) {
            seen.add(step);
            return const SizedBox();
          },
        ),
      ),
    );
    await run(tester, 4);
    expect(seen, [5]);
  });

  testWidgets('a meeting teaches inviting alone and turns in company', (
    tester,
  ) async {
    Widget reading(HintPlace place) => MaterialApp(
      home: Scaffold(
        body: Stack(
          fit: StackFit.expand,
          alignment: Alignment.bottomCenter,
          children: [
            Positioned.fill(child: FeatureHintCard(place: place)),
            Positioned(left: 0, right: 0, bottom: 0, child: BottomActionBar(
              isRecording: false,
              c: app.colors,
              onMic: () {},
              isBlur: false,
              onToggleBlur: () {},
              isTajweed: true,
              onToggleTajweed: () {},
              surahName: 'Al-Kahf',
              onSurahTap: () {},
              onSettingsTap: () {},
              isInMaglis: true,
            )),
          ],
        ),
      ),
    );
    await tester.pumpWidget(reading(HintPlace.meetingAlone));
    await run(tester, 6);
    expect(hints.value, FeatureHint.invite);

    await tester.pumpWidget(reading(HintPlace.meeting));
    await run(tester, 6);
    expect(hints.value, FeatureHint.takeTurn);
    expect(find.text(FeatureHint.takeTurn.body(appL10n)), findsOneWidget);
    expect(
      find.ancestor(
        of: find.byIcon(Icons.mic_rounded),
        matching: find.byWidgetPredicate(
          (w) => w is HintGlow && w.hints.contains(FeatureHint.takeTurn),
        ),
      ),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox());
    hints.dismiss();
  });

  testWidgets('the tip in the meeting sheet opens the explanation', (
    tester,
  ) async {
    await tester.pumpWidget(page(MeetingScreen.open));
    await tester.tap(find.text('open'));
    await run(tester, 3);
    await tester.tap(find.text('How it works'));
    await run(tester, 14);
    expect(find.byType(MaglisExplanationDialog), findsOneWidget);
    await tester.tap(find.text('Got it'));
    await run(tester, 2);
    expect(find.byType(MaglisExplanationDialog), findsNothing);
  });

  test('the guide lists every hint that floats over the page', () {
    // A new hint has to be put in one of the guide's sections.
    final listed = {
      for (final (_, _, all) in FeatureGuideSheet.sections(appL10n, app.colors))
        ...all,
    };
    expect(listed, {
      for (final hint in FeatureHint.values)
        if (hint.place != HintPlace.surahSheet &&
            hint.place != HintPlace.meetingSheet &&
            hint.place != HintPlace.settingsSheet)
          hint,
    });
  });

  test('meeting steps name the buttons as they are written on them', () {
    for (final language in AppLanguage.values) {
      final l = lookupAppLocalizations(language.locale);
      for (final (text, label) in [
        (l.meetingGuideStartBody, l.meetingNew),
        (l.meetingGuideShareBody, l.meetingInvite),
        (l.meetingGuideHideBody, l.hide),
        (l.meetingGuideHideBody, l.dockMeeting),
        (l.meetingGuideReciteBody, l.dockRecite),
        (l.hintInRoomBody, l.meetingInvite),
        (l.hintInRoomBody, l.hide),
      ]) {
        expect(text, contains(label), reason: language.name);
      }
    }
  });

  for (final (size, scale) in const [
    (Size(320, 568), 1.0),
    (Size(360, 720), 1.5),
    (Size(780, 360), 1.0),
  ]) {
    testWidgets('tutorials fit $size at $scale in every language', (
      tester,
    ) async {
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearAllTestValues);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      for (final language in AppLanguage.values) {
        app.setLanguage(language);
        for (final (name, open) in <(String, void Function(BuildContext))>[
          ('intro', OnboardingScreen.show),
          ('guide', FeatureGuideSheet.show),
          ('meeting', MeetingScreen.open),
          (
            'explanation',
            (context) => showDialog<void>(
              context: context,
              builder: (_) => const MaglisExplanationDialog(),
            ),
          ),
        ]) {
          await tester.pumpWidget(page(open));
          await tester.tap(find.text('open'));
          await run(tester, 2);
          for (int i = 0; i < (name == 'intro' ? 4 : 0); i++) {
            await tester.tap(find.text(appL10n.next));
            await run(tester, 2);
            expect(tester.takeException(), isNull, reason: '$name $language');
          }
          await run(tester, 12);
          expect(tester.takeException(), isNull, reason: '$name $language');
        }
      }
      await tester.pumpWidget(const SizedBox());
    });
  }
}
