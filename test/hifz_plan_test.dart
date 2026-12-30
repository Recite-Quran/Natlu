import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:the_great_quran/core/app_state.dart';
import 'package:the_great_quran/l10n/l10n.dart';
import 'package:the_great_quran/mushaf/mushaf_provider.dart';
import 'package:the_great_quran/ui/design/app_theme.dart';
import 'package:the_great_quran/ui/design/ui_style.dart';
import 'package:the_great_quran/ui/widgets/dialogs/hifz_plan_sheet.dart';
import 'package:the_great_quran/ui/widgets/dialogs/surah_picker_sheet.dart';

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    AppState.instance.setLanguage(AppLanguage.en);
    AppState.instance.setTheme(AppTheme.white);
    await HifzPlanController.instance.resetForTest();
  });

  group('Hifz portion math', () {
    test('resolves single, same-surah, cross-surah, and byPage fallback', () {
      final single = resolveHifzPortion(
        surah: 1,
        startAyah: 1,
        count: 1,
        byPage: false,
      );
      expect(single.isSingleAyah, isTrue);
      expect(single.endSurah, 1);
      expect(single.endAyah, 1);

      final range = resolveHifzPortion(
        surah: 67,
        startAyah: 1,
        count: 5,
        byPage: false,
      );
      expect(range.isSameSurah, isTrue);
      expect(range.endAyah, 5);

      final cross = resolveHifzPortion(
        surah: 112,
        startAyah: 3,
        count: 5,
        byPage: false,
      );
      expect(cross.startSurah, 112);
      expect(cross.endSurah, 113);
      expect(cross.endAyah, 3);

      // When Mushaf atlas is not loaded, byPage safely falls back to 10 ayahs/page.
      final fallback = resolveHifzPortion(
        surah: 1,
        startAyah: 1,
        count: 2,
        byPage: true,
      );
      expect(fallback.startSurah, 1);
      expect(fallback.endSurah, 2);
      expect(fallback.endAyah, 13);
    });

    test('new Hifz stops at end of Quran while revision wraps', () {
      const endTask = HifzTask(
        enabled: true,
        surah: 114,
        startAyah: 4,
        count: 5,
      );
      expect(endTask.nextStart(HifzTaskKind.newHifz), isNull);
      expect(endTask.nextStart(HifzTaskKind.revision), (1, 1));
    });
  });

  group('HifzPlanController persistence, rollover & streak', () {
    String dayOffset(int days) {
      final now = DateTime.now();
      return HifzPlanController.dateKey(
        DateTime(now.year, now.month, now.day).add(Duration(days: days)),
      );
    }

    test('rolls over once, preserves streak on pace edit, and clears on move', () async {
      final yesterday = dayOffset(-1);
      final threeDaysAgo = dayOffset(-3);

      SharedPreferences.setMockInitialValues({
        'hifz_plan_v1': jsonEncode({
          'new': {'e': true, 's': 67, 'a': 1, 'c': 5, 'p': false, 'd': threeDaysAgo},
          'rev': {'e': true, 's': 78, 'a': 1, 'c': 10, 'p': false, 'd': yesterday},
          'days': [yesterday],
        }),
      });

      final ctrl = HifzPlanController.instance;
      await ctrl.ensureLoaded();
      expect(ctrl.needsRollover, isFalse);
      expect(ctrl.newHifz.surah, 67);
      expect(ctrl.newHifz.startAyah, 6);
      expect(ctrl.newHifz.doneDate, isNull);
      expect(ctrl.revision.surah, 78);
      expect(ctrl.revision.startAyah, 11);
      expect(ctrl.streak, 1);

      await ctrl.toggleDoneToday(HifzTaskKind.newHifz);
      expect(ctrl.completedTodayCount, 1);
      expect(ctrl.streak, 2);

      // Editing pace on the same start coordinate keeps today done & streak alive.
      await ctrl.saveTask(
        HifzTaskKind.newHifz,
        ctrl.newHifz.copyWith(count: 10),
      );
      expect(ctrl.completedTodayCount, 1);
      expect(ctrl.streak, 2);
      expect(ctrl.newHifz.count, 10);

      // Changing the start coordinate resets today's completion cleanly.
      await ctrl.saveTask(
        HifzTaskKind.newHifz,
        ctrl.newHifz.copyWith(surah: 68, startAyah: 1),
      );
      expect(ctrl.completedTodayCount, 0);
      expect(ctrl.streak, 1);
    });

    test('marks New Hifz finished after 114:6 instead of unchecking', () async {
      final yesterday = dayOffset(-1);
      SharedPreferences.setMockInitialValues({
        'hifz_plan_v1': jsonEncode({
          'new': {'e': true, 's': 114, 'a': 4, 'c': 5, 'p': false, 'd': yesterday},
          'rev': {'e': true, 's': 114, 'a': 4, 'c': 5, 'p': false, 'd': yesterday},
          'days': [yesterday],
        }),
      });

      final ctrl = HifzPlanController.instance;
      await ctrl.ensureLoaded();
      expect(ctrl.newHifz.finished, isTrue);
      expect(ctrl.newHifz.doneDate, isNull);
      expect(ctrl.revision.finished, isFalse);
      expect(ctrl.revision.surah, 1);
      expect(ctrl.revision.startAyah, 1);
    });

    test('ignores stale disk load if mutated before load finishes', () async {
      SharedPreferences.setMockInitialValues({
        'hifz_plan_v1': jsonEncode({
          'new': {'e': true, 's': 2, 'a': 1, 'c': 3, 'p': false},
        }),
      });

      final ctrl = HifzPlanController.instance;
      final loadFuture = ctrl.ensureLoaded();
      await ctrl.saveTask(
        HifzTaskKind.newHifz,
        const HifzTask(enabled: true, surah: 36, startAyah: 1, count: 7),
      );
      await loadFuture;
      expect(ctrl.newHifz.surah, 36);
      expect(ctrl.newHifz.count, 7);
    });

    test('defers byPage rollover instead of advancing with count*10 when atlas is unavailable', () async {
      final yesterday = dayOffset(-1);
      SharedPreferences.setMockInitialValues({
        'hifz_plan_v1': jsonEncode({
          'new': {'e': true, 's': 1, 'a': 1, 'c': 2, 'p': true, 'd': yesterday},
          'days': [yesterday],
        }),
      });

      final ctrl = HifzPlanController.instance;
      await ctrl.ensureLoaded();
      expect(ctrl.newHifz.surah, 1);
      expect(ctrl.newHifz.startAyah, 1);
      expect(ctrl.newHifz.doneDate, yesterday);
      expect(ctrl.needsRollover, isTrue);

      // toggleDoneToday must not overwrite yesterday's unrolled byPage completion
      // while the atlas is still unavailable.
      await ctrl.toggleDoneToday(HifzTaskKind.newHifz);
      expect(ctrl.newHifz.surah, 1);
      expect(ctrl.newHifz.startAyah, 1);
      expect(ctrl.newHifz.doneDate, yesterday);
      expect(ctrl.needsRollover, isTrue);
    });

    test('does not partially mutate other task or active days if mutated while load awaits atlas', () async {
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final gate = Completer<void>();
      messenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (_) async {
          await gate.future;
          throw MissingPluginException('test');
        },
      );
      addTearDown(() {
        if (!gate.isCompleted) gate.complete();
        messenger.setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        );
        MushafProvider.instance.resetForTest();
      });

      final yesterday = dayOffset(-1);
      SharedPreferences.setMockInitialValues({
        'hifz_plan_v1': jsonEncode({
          'new': {'e': true, 's': 1, 'a': 1, 'c': 2, 'p': true, 'd': yesterday},
          'rev': {'e': true, 's': 67, 'a': 1, 'c': 5, 'p': false},
          'days': [yesterday],
        }),
      });

      final ctrl = HifzPlanController.instance;
      final loadFuture = ctrl.ensureLoaded();
      await Future<void>.delayed(Duration.zero);
      await ctrl.saveTask(
        HifzTaskKind.newHifz,
        const HifzTask(enabled: true, surah: 36, startAyah: 1, count: 4),
      );
      gate.complete();
      await loadFuture;

      expect(ctrl.newHifz.surah, 36);
      expect(ctrl.revision.surah, 78);
      expect(ctrl.revision.enabled, isFalse);
      expect(ctrl.streak, 0);
    });

    test('toggleDoneToday aborts stale call when superseded by saveTask during atlas wait', () async {
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      Completer<void>? gate;
      messenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (_) async {
          if (gate != null) await gate.future;
          throw MissingPluginException('test');
        },
      );
      addTearDown(() {
        if (gate != null && !gate.isCompleted) gate.complete();
        messenger.setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        );
        MushafProvider.instance.resetForTest();
      });

      final yesterday = dayOffset(-1);
      SharedPreferences.setMockInitialValues({
        'hifz_plan_v1': jsonEncode({
          'new': {'e': true, 's': 1, 'a': 1, 'c': 2, 'p': true, 'd': yesterday},
        }),
      });

      final ctrl = HifzPlanController.instance;
      await ctrl.ensureLoaded();

      gate = Completer<void>();
      final toggleFuture = ctrl.toggleDoneToday(HifzTaskKind.newHifz);
      await Future<void>.delayed(Duration.zero);
      await ctrl.saveTask(
        HifzTaskKind.newHifz,
        const HifzTask(enabled: true, surah: 55, startAyah: 1, count: 5),
      );
      gate.complete();
      await toggleFuture;

      expect(ctrl.newHifz.surah, 55);
      expect(ctrl.newHifz.doneDate, isNull);
      expect(ctrl.completedTodayCount, 0);
    });

    test('enabling a byPage task does not extract pages.tar.xz speculatively', () async {
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      var archiveRequested = false;
      messenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (_) async => '${DateTime.now().microsecondsSinceEpoch}_missing',
      );
      messenger.setMockMessageHandler('flutter/assets', (message) async {
        final key = utf8.decode(message!.buffer.asUint8List());
        if (key == 'assets/pages.tar.xz') archiveRequested = true;
        return null;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        );
        messenger.setMockMessageHandler('flutter/assets', null);
        MushafProvider.instance.resetForTest();
      });

      MushafProvider.instance.resetForTest();
      final ctrl = HifzPlanController.instance;
      await ctrl.saveTask(
        HifzTaskKind.newHifz,
        const HifzTask(enabled: true, surah: 2, startAyah: 1, count: 1, byPage: true),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(archiveRequested, isFalse);
      expect(ctrl.newHifz.byPage, isTrue);
      expect(ctrl.newHifz.enabled, isTrue);
    });
  });

  group('SurahPickerSheet + HifzPlanSheet UI', () {
    Widget wrap(Widget child, AppLanguage lang) => MaterialApp(
      locale: lang.locale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme: AppThemeBuilder.themeFor(
        AppState.instance.theme,
        AppState.instance.colors,
        AppState.instance.isDarkMode,
      ),
      home: Scaffold(body: child),
    );

    for (final lang in [AppLanguage.en, AppLanguage.ar]) {
      testWidgets('renders bottom buttons beside each other in ${lang.name}', (
        tester,
      ) async {
        tester.view.physicalSize = const Size(360, 640);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        AppState.instance.setLanguage(lang);
        final l10n = lookupAppLocalizations(lang.locale);

        await tester.pumpWidget(
          wrap(
            SurahPickerSheet(
              current: 1,
              isRecording: false,
              isVoiceSearching: false,
              onToggleRecord: () {},
              onVoiceSearchToggle: () {},
              onPick: (_, {ayah}) {},
            ),
            lang,
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text(l10n.hifzTitle), findsOneWidget);
        expect(find.text(l10n.communityTitle), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('picks surah via reused SurahBrowser, accepts Arabic digits, and starts', (
      tester,
    ) async {
      (int, int?)? picked;
      final ctrl = HifzPlanController.instance;

      await tester.pumpWidget(
        wrap(HifzPlanSheet(onPick: (s, {ayah}) => picked = (s, ayah)), AppLanguage.en),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('New Hifz'));
      await tester.pumpAndSettle();

      // Open reused SurahBrowser and pick Surah 112 (Al-Ikhlas).
      await tester.tap(find.text('Surah'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '112');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Al-Ikhlas'));
      await tester.pumpAndSettle();

      // Enter Arabic-Indic digits for daily amount.
      await tester.enterText(find.byType(TextField).last, '٣');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      expect(ctrl.newHifz.enabled, isTrue);
      expect(ctrl.newHifz.surah, 112);
      expect(ctrl.newHifz.count, 3);

      await tester.tap(find.text('Al-Ikhlas · Ayah 1–3'));
      await tester.pumpAndSettle();
      expect(picked, (112, 1));

      await tester.tap(find.byType(UiCheck));
      await tester.pumpAndSettle();
      expect(ctrl.completedTodayCount, 1);
      expect(find.text('All done for today · 1 day streak'), findsOneWidget);
    });
  });
}
