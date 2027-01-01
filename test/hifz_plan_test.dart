import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:quran_tarteel/quran_tarteel.dart' show WordEvaluationVerdict;
import 'package:the_great_quran/core/app_state.dart';
import 'package:the_great_quran/core/mistake_log.dart';
import 'package:the_great_quran/engine/recitation_engine.dart' show WordJudged;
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
    MistakeLog.instance.clear();
    HifzLooper.instance.resetForTest();
    HifzSession.instance.resetForTest();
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

      // Advance immediately to next portion while preserving today's streak.
      await tester.tap(find.byTooltip('Next'));
      await tester.pumpAndSettle();
      expect(ctrl.newHifz.surah, 112);
      expect(ctrl.newHifz.startAyah, 4);
      expect(ctrl.newHifz.doneDate, isNull);
      expect(ctrl.streak, 1);
    });

    testWidgets('supports pace preset chips and use-current shortcut', (
      tester,
    ) async {
      final ctrl = HifzPlanController.instance;
      await ctrl.saveTask(
        HifzTaskKind.newHifz,
        const HifzTask(enabled: true, surah: 2, startAyah: 1, count: 5),
      );

      await tester.pumpWidget(
        wrap(
          HifzPlanSheet(
            onPick: (_, {ayah}) {},
            currentSurah: 36,
            currentAyah: 12,
          ),
          AppLanguage.en,
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Edit'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Ya-Sin · 12'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('10'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      expect(ctrl.newHifz.surah, 36);
      expect(ctrl.newHifz.startAyah, 12);
      expect(ctrl.newHifz.count, 10);
    });

    test('advanceNow returns false for byPage when atlas is unavailable', () async {
      final ctrl = HifzPlanController.instance;
      await ctrl.saveTask(
        HifzTaskKind.newHifz,
        const HifzTask(enabled: true, surah: 1, startAyah: 1, count: 1, byPage: true),
      );
      final ok = await ctrl.advanceNow(HifzTaskKind.newHifz);
      expect(ok, isFalse);
      expect(ctrl.newHifz.surah, 1);
      expect(ctrl.newHifz.startAyah, 1);
    });

    test('reverse-by-surah math advances ayahs forward and surahs backward', () {
      // An-Nas (114) has 6 ayahs; 8 ayahs in reverse moves into Al-Falaq (113:1..2).
      final portion = resolveHifzPortion(
        surah: 114,
        startAyah: 1,
        count: 8,
        byPage: false,
        reverse: true,
      );
      expect(portion.startSurah, 114);
      expect(portion.startAyah, 1);
      expect(portion.endSurah, 113);
      expect(portion.endAyah, 2);
      expect(portion.ayahs.length, 8);
      expect(portion.ayahs[5], (114, 6));
      expect(portion.ayahs[6], (113, 1));
      expect(portion.ayahs[7], (113, 2));
    });

    test('startJuz30Reverse and advanceNow automatically populate Recent Link (Sabqi)', () async {
      final ctrl = HifzPlanController.instance;
      await ctrl.startJuz30Reverse(count: 6);
      expect(ctrl.newHifz.surah, 114);
      expect(ctrl.newHifz.reverse, isTrue);
      expect(ctrl.hasSabqi, isFalse);

      // Advancing records An-Nas (114:1..6) in Sabqi and moves to Al-Falaq (113:1).
      final ok = await ctrl.advanceNow(HifzTaskKind.newHifz);
      expect(ok, isTrue);
      expect(ctrl.newHifz.surah, 113);
      expect(ctrl.newHifz.startAyah, 1);
      expect(ctrl.hasSabqi, isTrue);
      expect(ctrl.sabqiEntries.length, 1);
      expect(ctrl.sabqiPortion!.startSurah, 114);
      expect(ctrl.sabqiPortion!.endAyah, 6);

      await ctrl.toggleSabqiDoneToday(mistakes: 0);
      expect(ctrl.isSabqiDoneToday, isTrue);
      expect(ctrl.sabqiEntries.first.cleanCount, 1);
    });

    test('HifzSession tracks progress, auto-completes, captures MistakeLog, and restores blur', () async {
      final app = AppState.instance;
      if (app.isBlurMode) app.toggleBlurMode();
      expect(app.isBlurMode, isFalse);

      final session = HifzSession.instance;
      const portion = HifzPortion(
        startSurah: 112,
        startAyah: 1,
        endSurah: 112,
        endAyah: 2,
      );
      session.start(
        kind: HifzSessionKind.newHifz,
        portion: portion,
        testMode: true,
      );
      expect(session.isActive, isTrue);
      expect(app.isBlurMode, isTrue);
      expect(session.totalAyahs, 2);

      // Log a mistake on ayah 1, then complete ayah 1 & ayah 2.
      const errWord = WordJudged(
        surah: 112,
        ayah: 1,
        wordInAyah: 1,
        verdict: WordEvaluationVerdict.skipped,
      );
      MistakeLog.instance.add(errWord);
      session.onWordVerdict(
        const WordJudged(
          surah: 112,
          ayah: 1,
          wordInAyah: 3,
          verdict: WordEvaluationVerdict.correct,
        ),
        4,
      );
      expect(session.coveredCount, 1);
      expect(session.isCompleted, isFalse);

      session.onWordVerdict(
        const WordJudged(
          surah: 112,
          ayah: 2,
          wordInAyah: 1,
          verdict: WordEvaluationVerdict.correct,
        ),
        2,
      );
      expect(session.isCompleted, isTrue);
      expect(session.mistakeCount, 1);
      expect(session.mistakeAyahs, [(112, 1)]);

      // Weak ayah drill narrows to just the mistake ayah.
      final drillStart = session.startWeakAyahDrill();
      expect(drillStart, (112, 1));
      expect(session.kind, HifzSessionKind.weakDrill);
      expect(session.isCompleted, isFalse);

      // Ending session restores blur back to false.
      session.end();
      expect(session.isActive, isFalse);
      expect(app.isBlurMode, isFalse);
    });
  });

  group('HifzLooper', () {
    test('buildPlaylist generates range, perAyah, and cumulative chain sequences', () {
      const ayahs = [(112, 1), (112, 2), (112, 3)];

      final range = HifzLooper.buildPlaylist(
        ayahs,
        mode: HifzLoopMode.range,
        repeats: 2,
      );
      expect(range, [(112, 1), (112, 2), (112, 3), (112, 1), (112, 2), (112, 3)]);

      final perAyah = HifzLooper.buildPlaylist(
        ayahs,
        mode: HifzLoopMode.perAyah,
        repeats: 2,
      );
      expect(perAyah, [(112, 1), (112, 1), (112, 2), (112, 2), (112, 3), (112, 3)]);

      final chain = HifzLooper.buildPlaylist(
        ayahs,
        mode: HifzLoopMode.chain,
        repeats: 2,
      );
      expect(chain, [
        (112, 1), (112, 1),
        (112, 2), (112, 2),
        (112, 1), (112, 2),
        (112, 3), (112, 3),
        (112, 1), (112, 2), (112, 3),
      ]);
    });

    test('advances across steps, yields on external ayah tap, and stops on session end', () async {
      final fake = _FakeHifzAudioDriver();
      final looper = HifzLooper.instance;
      looper.setDriverForTest(fake);
      // Cycle gap to 0s so test steps advance immediately without waiting.
      while (looper.gapSeconds != 0) {
        looper.cycleGap();
      }
      // Switch to range mode.
      while (looper.mode != HifzLoopMode.range) {
        looper.cycleMode();
      }

      const portion = HifzPortion(
        startSurah: 112,
        startAyah: 1,
        endSurah: 112,
        endAyah: 2,
      );
      await looper.start(portion);
      expect(looper.isActive, isTrue);
      expect(looper.currentStep, 1);
      expect(fake.played, [(112, 1)]);

      // Simulate first ayah completing naturally -> advances to (112, 2).
      fake.completeCurrent();
      await Future<void>.delayed(Duration.zero);
      expect(looper.currentStep, 2);
      expect(fake.played, [(112, 1), (112, 2)]);

      // External user tap on another ayah stops the looper without calling stop().
      fake.simulateExternalTap(1, 1);
      await Future<void>.delayed(Duration.zero);
      expect(looper.isActive, isFalse);
      expect(fake.stopCalls, 0);

      // Starting inside a HifzSession and ending the session stops the looper.
      HifzSession.instance.start(
        kind: HifzSessionKind.newHifz,
        portion: portion,
      );
      await looper.start(portion);
      expect(looper.isActive, isTrue);
      HifzSession.instance.end();
      await Future<void>.delayed(Duration.zero);
      expect(looper.isActive, isFalse);
    });
  });

  group('Phase 3 Adaptive Manzil & 30-Juz', () {
    test('JuzReviewState enforces 30-day interval cap and mistake grading', () {
      var state = const JuzReviewState(juz: 30, intervalDays: 20);
      state = state.recordReview(todayKey: '2026-12-31', mistakes: 0);
      expect(state.intervalDays, 30); // Capped at 30 days.

      state = state.recordReview(todayKey: '2027-01-05', mistakes: 2);
      expect(state.intervalDays, 30);

      state = state.recordReview(todayKey: '2027-01-10', mistakes: 4);
      expect(state.intervalDays, 1); // Needs Work resets to 1 day.
    });

    test('HifzManzilScheduler applies 70/30 anti-starvation split and 30-day ceiling', () {
      final today = DateTime(2026, 12, 31);
      final states = [
        // Two weak Juzs reviewed 2 days ago (high mistake urgency).
        const JuzReviewState(juz: 1, lastReviewedDate: '2026-12-29', intervalDays: 1, lastMistakes: 4),
        const JuzReviewState(juz: 2, lastReviewedDate: '2026-12-29', intervalDays: 1, lastMistakes: 3),
        // One older Juz not reviewed for 32 days (must never starve!).
        const JuzReviewState(juz: 30, lastReviewedDate: '2026-11-29', intervalDays: 30, lastMistakes: 0),
        // One recently reviewed strong Juz.
        const JuzReviewState(juz: 29, lastReviewedDate: '2026-12-30', intervalDays: 10, lastMistakes: 0),
      ];

      // Batch of 3: 70% weak (2 slots) + 30% oldest (1 slot) includes Juz 30.
      final batch = HifzManzilScheduler.pickDue(states, now: today, limit: 3);
      expect(batch.length, 3);
      expect(batch.map((e) => e.juz), contains(30));

      // Single daily pick: Juz 30 crossed the 30-day ceiling so it gets top priority.
      final single = HifzManzilScheduler.pickDue(states, now: today, limit: 1);
      expect(single.single.juz, 30);
    });

    test('HifzPlanController persists memorized Juzs and records Manzil completion', () async {
      final ctrl = HifzPlanController.instance;
      await ctrl.toggleMemorizedJuz(30);
      await ctrl.toggleMemorizedJuz(29);
      expect(ctrl.memorizedJuzCount, 2);
      expect(ctrl.nextManzilJuz, isNotNull);

      final dueJuz = ctrl.nextManzilJuz!.juz;
      await ctrl.completeManzilJuz(dueJuz, mistakes: 0);
      expect(ctrl.isManzilDoneToday, isTrue);
      expect(ctrl.juzState(dueJuz)!.reviews, 1);
      expect(ctrl.streak, 1);
    });
  });
}

class _FakeHifzAudioDriver extends ChangeNotifier implements HifzAudioDriver {
  final List<(int, int)> played = <(int, int)>[];
  int stopCalls = 0;

  @override
  bool isPlaying = false;
  @override
  bool isBuffering = false;
  @override
  bool isPaused = false;
  @override
  int? activeSurah;
  @override
  int? activeAyah;

  @override
  Future<void> playSingleAyah(int surah, int ayah) async {
    played.add((surah, ayah));
    activeSurah = surah;
    activeAyah = ayah;
    isPlaying = true;
    isBuffering = false;
    isPaused = false;
    notifyListeners();
  }

  void completeCurrent() {
    activeSurah = null;
    activeAyah = null;
    isPlaying = false;
    isBuffering = false;
    isPaused = false;
    notifyListeners();
  }

  void simulateExternalTap(int surah, int ayah) {
    activeSurah = surah;
    activeAyah = ayah;
    isPlaying = true;
    isBuffering = false;
    isPaused = false;
    notifyListeners();
  }

  @override
  Future<void> pause() async {
    isPlaying = false;
    isPaused = true;
    notifyListeners();
  }

  @override
  Future<void> resume() async {
    isPlaying = true;
    isPaused = false;
    notifyListeners();
  }

  @override
  Future<void> stop() async {
    stopCalls++;
    completeCurrent();
  }
}
