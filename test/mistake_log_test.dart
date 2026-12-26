import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quran_tarteel/quran_tarteel.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:super_sliver_list/super_sliver_list.dart';
import 'package:the_great_quran/core/app_state.dart';
import 'package:the_great_quran/core/mistake_log.dart';
import 'package:the_great_quran/engine/recitation_engine.dart';
import 'package:the_great_quran/l10n/l10n.dart';
import 'package:the_great_quran/ui/design/app_theme.dart';
import 'package:the_great_quran/ui/widgets/dialogs/error_detail_dialog.dart';
import 'package:the_great_quran/ui/widgets/dialogs/mistake_log_sheet.dart';
import 'package:the_great_quran/ui/widgets/quran_words.dart';
import 'package:the_great_quran/verse_list/verse_row.dart';

final AppState app = AppState.instance;
final MistakeLog log = MistakeLog.instance;

const _shortMadd = ReciterError(
  errorType: ErrorCategory.tajweed,
  speechErrorType: SpeechErrorType.replace,
  expectedRule: MaddRule(goldenLen: 2),
  expectedPh: 'aa',
  predictedPh: 'a',
  expectedDuration: 0.8,
  actualDuration: 0.3,
  durationStatus: TajweedDurationStatus.underheld,
);

void hear(
  int surah,
  int ayah,
  int word,
  WordEvaluationVerdict verdict, {
  SkipReason? reason,
  bool isUpdate = false,
}) => log.add(
  WordJudged(
    surah: surah,
    ayah: ayah,
    wordInAyah: word,
    verdict: verdict,
    skipReason: reason,
    isUpdate: isUpdate,
    tajweedErrors: verdict == WordEvaluationVerdict.tajweedWarning
        ? const [_shortMadd]
        : null,
  ),
);

/// [kind]: 2 mushaddad, 3 ikhfaa or iqlab, 4 idgham, else plain.
ReciterError _ghunnah(int kind) => ReciterError(
  errorType: ErrorCategory.tajweed,
  speechErrorType: SpeechErrorType.replace,
  expectedRule: MushaddadGhunnahRule(kind),
  expectedPh: 'nn',
  predictedPh: 'n',
  durationStatus: TajweedDurationStatus.underheld,
);

const _correct = WordEvaluationVerdict.correct;
const _tajweed = WordEvaluationVerdict.tajweedWarning;
const _wrong = WordEvaluationVerdict.skipped;

void main() {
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

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    app.setLanguage(AppLanguage.en);
    app.currentMode = AppMode.tajweed;
    log.clear();
  });
  tearDown(() => app.currentMode = AppMode.wordChecker);

  Mistake only() => log.byAyah().single.single;

  test('a word is listed once, with how often it went wrong', () {
    hear(2, 5, 1, _correct);
    expect(log.isEmpty, isTrue);
    hear(2, 5, 1, _wrong, reason: SkipReason.skipped);
    hear(2, 5, 1, _wrong, reason: SkipReason.mismatch);
    expect(only().times, 2);
    expect(only().word.skipReason, SkipReason.mismatch);
    expect(log.count.value, 1);
  });

  test('a rule has a short name in every language', () {
    for (final lang in AppLanguage.values) {
      app.setLanguage(lang);
      final names = {
        for (final kind in [0, 2, 3, 4])
          ErrorDetailDialog.nameOf(_ghunnah(kind), appL10n),
      };
      expect(names, hasLength(1), reason: '$lang: just ghunnah');
      expect(names.single, isNot(contains('(')), reason: '$lang');
      expect(names.single, isNotEmpty, reason: '$lang');
    }
    app.setLanguage(AppLanguage.en);
    expect(ErrorDetailDialog.nameOf(_ghunnah(4), appL10n), 'Ghunnah');
    expect(ErrorDetailDialog.nameOf(_shortMadd, appL10n), 'Normal Madd');
  });

  test('a later look at the same recitation is not another mistake', () {
    hear(2, 5, 1, _tajweed);
    hear(2, 5, 1, _tajweed, isUpdate: true);
    expect(only().times, 1);
  });

  test('a later look that says the same disturbs nobody', () {
    int told = 0;
    void listener() => told++;
    log.addListener(listener);
    addTearDown(() => log.removeListener(listener));
    hear(2, 5, 1, _wrong, reason: SkipReason.skipped);
    hear(2, 5, 1, _wrong, reason: SkipReason.skipped, isUpdate: true);
    expect(told, 1);
    hear(2, 5, 1, _wrong, reason: SkipReason.mismatch, isUpdate: true);
    expect(told, 2);
    expect(only().word.skipReason, SkipReason.mismatch);
    hear(2, 5, 2, _correct);
    expect(told, 2);
  });

  test('a corrected word leaves the list until it goes wrong again', () {
    hear(2, 5, 1, _wrong);
    hear(2, 5, 2, _wrong);
    hear(2, 5, 1, _correct);
    expect(only().word.wordInAyah, 2);
    expect(log.count.value, 1);
    hear(2, 5, 2, _correct);
    expect(log.isEmpty, isTrue);
    expect(log.count.value, 0);
    hear(2, 5, 1, _wrong);
    expect(only().times, 1);
  });

  test('only a take that checks tajweed corrects a tajweed mistake', () {
    hear(2, 5, 1, _tajweed);
    app.currentMode = AppMode.wordChecker;
    hear(2, 5, 1, _correct);
    expect(log.count.value, 1);
    app.currentMode = AppMode.tajweed;
    hear(2, 5, 1, _correct);
    expect(log.count.value, 0);
  });

  test('ayahs and words are in the order of the Mushaf', () {
    for (final (surah, ayah, word) in [
      (3, 1, 0),
      (2, 255, 4),
      (2, 5, 2),
      (2, 5, 0),
    ]) {
      hear(surah, ayah, word, _wrong);
    }
    expect(
      [
        for (final ayah in log.byAyah())
          for (final m in ayah) (m.word.surah, m.word.ayah, m.word.wordInAyah),
      ],
      [(2, 5, 0), (2, 5, 2), (2, 255, 4), (3, 1, 0)],
    );
  });

  void fill() {
    hear(1, 6, 1, _wrong, reason: SkipReason.skipped);
    hear(1, 7, 3, _tajweed);
    hear(1, 7, 3, _tajweed);
    hear(2, 255, 30, _wrong, reason: SkipReason.mismatch);
    hear(2, 255, 31, _wrong);
  }

  Widget page(
    void Function(int surah, int ayah) onRecite, {
    (int, int) current = (1, 7),
  }) => MaterialApp(
    key: UniqueKey(),
    theme: AppThemeBuilder.themeFor(app.theme, app.colors, app.isDarkMode),
    home: Scaffold(
      body: Builder(
        builder: (context) => TextButton(
          onPressed: () => MistakeLogSheet.show(
            context,
            current: current,
            onRecite: onRecite,
          ),
          child: const Text('open'),
        ),
      ),
    ),
  );

  Future<void> open(
    WidgetTester tester, {
    (int, int) current = (1, 7),
    void Function(int surah, int ayah)? onRecite,
  }) async {
    await tester.pumpWidget(page(onRecite ?? (_, _) {}, current: current));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  final Finder up = find.byIcon(Icons.keyboard_arrow_up_rounded);
  final Finder down = find.descendant(
    of: find.byType(IconButton),
    matching: find.byIcon(Icons.keyboard_arrow_down_rounded),
  );

  /// The ayahs in the list, each with its whole text.
  Finder verses([(int, int)? ayah]) => find.byWidgetPredicate(
    (w) =>
        w is QuranWords &&
        w.maxLines == 4 &&
        (ayah == null || (w.surah, w.ayah) == ayah),
  );

  testWidgets('the sheet says what went wrong and recites it again', (
    tester,
  ) async {
    (int, int)? recited;
    fill();
    await open(tester, onRecite: (surah, ayah) => recited = (surah, ayah));
    expect(find.text(appL10n.surahName(1)), findsOneWidget);
    expect(find.text('×2'), findsOneWidget);
    expect(find.text('Skipped'), findsNothing, reason: 'the others are closed');

    await tester.tap(find.text(appL10n.noteMaddNormal));
    await tester.pumpAndSettle();
    expect(find.byType(ErrorDetailDialog), findsOneWidget);
    Navigator.of(tester.element(find.byType(ErrorDetailDialog))).pop();
    await tester.pumpAndSettle();

    await tester.tap(up);
    await tester.pumpAndSettle();
    expect(find.text('Skipped'), findsOneWidget);
    expect(find.text('×2'), findsNothing, reason: 'only one is open');

    await tester.tap(find.text('Recite again'));
    await tester.pumpAndSettle();
    expect(recited, (1, 6));
    expect(find.byType(MistakeLogSheet), findsNothing);
    expect(log.isEmpty, isFalse);
  });

  testWidgets('clearing empties the log and closes the sheet', (tester) async {
    fill();
    await tester.pumpWidget(page((_, _) {}, current: (1, 6)));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Clear'));
    await tester.pump(const Duration(milliseconds: 60));
    expect(find.text('Skipped'), findsOneWidget, reason: 'it leaves as it was');
    await tester.pumpAndSettle();
    expect(find.byType(MistakeLogSheet), findsNothing);
    expect(log.isEmpty, isTrue);
  });

  /// Many ayahs of two surahs.
  void fillLong() {
    for (int ayah = 2; ayah <= 7; ayah++) {
      hear(1, ayah, 0, _wrong, reason: SkipReason.skipped);
    }
    for (int ayah = 2; ayah <= 60; ayah++) {
      hear(2, ayah, 0, _wrong, reason: SkipReason.mismatch);
      hear(2, ayah, 1, _wrong, reason: SkipReason.skipped);
      hear(2, ayah, 2, _wrong, reason: SkipReason.skipped);
    }
  }

  void usePhone(WidgetTester tester) {
    addTearDown(tester.view.reset);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
  }

  testWidgets('a long list opens at the ayah of the reader', (tester) async {
    usePhone(tester);
    fillLong();
    for (final (current, start) in const [
      ((1, 1), (1, 2)), // Nothing before it.
      ((1, 4), (1, 4)),
      ((2, 2), (2, 2)), // The first of its surah.
      ((2, 30), (2, 30)),
      ((2, 60), (2, 60)),
      ((2, 200), (2, 60)), // The last mistake before it.
    ]) {
      (int, int)? recited;
      await open(
        tester,
        current: current,
        onRecite: (surah, ayah) => recited = (surah, ayah),
      );
      expect(verses(start).hitTestable(), findsOneWidget, reason: '$current');
      expect(
        find.text(appL10n.surahName(current.$1)).hitTestable(),
        findsOneWidget,
        reason: '$current',
      );
      await tester.tap(find.text('Recite again'));
      await tester.pumpAndSettle();
      expect(recited, start);
    }
  });

  testWidgets('the arrows open the ayah before and after', (tester) async {
    usePhone(tester);
    fillLong();
    await open(tester, current: (2, 30));
    // Six of Al-Fatihah, then 2 to 30 of Al-Baqarah.
    expect(find.text('35 / 65'), findsOneWidget);
    for (final (arrow, ayah) in [(down, 31), (down, 32), (up, 31), (up, 30)]) {
      await tester.tap(arrow);
      await tester.pumpAndSettle();
      expect(find.text('${ayah + 5} / 65'), findsOneWidget);
      expect(verses((2, ayah)).hitTestable(), findsOneWidget);
      expect(find.text('Recite again').hitTestable(), findsOneWidget);
    }
  });

  testWidgets('an ayah that opens goes to the top and stays', (tester) async {
    usePhone(tester);
    fillLong();
    for (final current in const [(1, 3), (2, 30), (2, 60)]) {
      for (final scrolled in const [0.0, 700.0, -700.0]) {
        for (int i = 0; i < 6; i++) {
          await open(tester, current: current);
          final list = find.byType(SuperListView);
          // A drag of nothing would be a tap.
          if (scrolled != 0) await tester.drag(list, Offset(0, scrolled));
          await tester.pumpAndSettle();
          final shown = [
            for (final element in verses().evaluate())
              if (find.byWidget(element.widget).hitTestable().evaluate()
                  case final hits when hits.isNotEmpty)
                element.widget as QuranWords,
          ];
          if (i >= shown.length) break;
          final ayah = (shown[i].surah, shown[i].ayah);
          if (ayah == current) continue;

          final double top = tester.getRect(list).top;
          double at() => tester.getRect(verses(ayah)).top - top;
          final double from = at();
          await tester.tap(verses(ayah));
          for (int frame = 0; frame < 30; frame++) {
            await tester.pump(const Duration(milliseconds: 16));
            expect(
              at(),
              greaterThan(from < 0 ? from - 12 : -12),
              reason: '$current $scrolled $ayah',
            );
          }
          await tester.pumpAndSettle();
          final position = tester
              .state<ScrollableState>(
                find.descendant(of: list, matching: find.byType(Scrollable)),
              )
              .position;
          final bool isEnd = position.pixels >= position.maxScrollExtent - 1;
          expect(at(), inInclusiveRange(0, isEnd ? 600 : 20));
          expect(
            find.text('Recite again').hitTestable(),
            findsOneWidget,
            reason: '$current $scrolled $ayah from $from to ${at()}, $position',
          );
          expect(tester.takeException(), isNull);
        }
      }
    }
  });

  testWidgets('ayahs are whole, in 4 lines, and nearly one size', (
    tester,
  ) async {
    usePhone(tester);
    final sizes = <int, double>{};
    final cut = <int>[];
    for (int ayah = 1; ayah <= 286; ayah++) {
      final int words = VerseRow.getWordsForAyah(2, ayah).length;
      final int wrong = words ~/ 2;
      await tester.pumpWidget(
        MaterialApp(
          home: Center(
            child: SizedBox(
              width: 280,
              child: QuranWords(
                2,
                ayah,
                size: 15,
                minSize: 13,
                maxLines: 4,
                color: Colors.black,
                colorOf: (word) => word == wrong ? Colors.red : null,
                focus: (wrong, wrong),
              ),
            ),
          ),
        ),
      );
      final text = tester.renderObject<RenderParagraph>(
        find.descendant(
          of: find.byType(QuranWords),
          matching: find.byType(RichText),
        ),
      );
      final spans = <TextSpan>[];
      text.text.visitChildren((span) {
        if (span is TextSpan && span.text != null) spans.add(span);
        return true;
      });
      final verse = (text.text as TextSpan).children!.single as TextSpan;
      final double size = sizes[ayah] = verse.style!.fontSize!;
      expect(text.didExceedMaxLines, isFalse, reason: '2:$ayah');
      expect(
        spans.any((span) => span.style?.color == Colors.red),
        isTrue,
        reason: '2:$ayah must show the word',
      );
      if (spans.any((span) => span.text!.contains('…'))) {
        cut.add(ayah);
        expect(size, 13, reason: '2:$ayah must get smaller first');
      } else {
        expect(
          spans.map((span) => span.text).join().split(' '),
          hasLength(words),
          reason: '2:$ayah must be whole',
        );
      }
    }
    expect(sizes.values, everyElement(inInclusiveRange(13, 15)));
    final int normal = sizes.values.where((size) => size == 15).length;
    printOnFailure('$normal of 286 have the normal size, cut: $cut');
    expect(normal, greaterThan(250), reason: 'nearly all have one size');
    expect(cut, hasLength(lessThan(16)), reason: '$cut');
  });

  testWidgets('what is corrected leaves the open list at once', (tester) async {
    usePhone(tester);
    fillLong();
    await open(tester, current: (2, 30));
    final double top = tester.getRect(verses((2, 30))).top;
    expect(find.text('Misread'), findsOneWidget);

    // One word of the open ayah, then all of the next one.
    hear(2, 30, 0, _correct);
    await tester.pumpAndSettle();
    expect(find.text('Misread'), findsNothing);
    expect(find.text('Skipped'), findsOneWidget);
    for (int word = 0; word < 3; word++) {
      hear(2, 31, word, _correct);
    }
    await tester.pumpAndSettle();
    expect(verses((2, 31)), findsNothing);
    expect(verses((2, 32)).hitTestable(), findsOneWidget);
    expect(find.text('35 / 64'), findsOneWidget);
    expect(tester.getRect(verses((2, 30))).top, closeTo(top, 1));

    // The open ayah itself.
    hear(2, 30, 1, _correct);
    hear(2, 30, 2, _correct);
    await tester.pumpAndSettle();
    expect(verses((2, 30)), findsNothing);
    expect(find.text('Recite again'), findsNothing);
    await tester.tap(verses((2, 32)));
    await tester.pumpAndSettle();
    expect(find.text('Recite again').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the last corrected word empties the open list', (tester) async {
    hear(2, 5, 1, _wrong);
    await open(tester, current: (2, 5));
    expect(find.text('Clear'), findsOneWidget);
    hear(2, 5, 1, _correct);
    await tester.pumpAndSettle();
    expect(find.byType(QuranWords), findsNothing);
    expect(find.text('Clear'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('only the ayahs that change are built again', (tester) async {
    usePhone(tester);
    fillLong();
    await open(tester, current: (2, 30));
    final built = <int>{};
    debugOnRebuildDirtyWidget = (element, _) {
      if (element.widget case QuranWords(maxLines: 4, :final ayah)) {
        built.add(ayah);
      }
    };
    addTearDown(() => debugOnRebuildDirtyWidget = null);

    await tester.tap(verses((2, 32)));
    // Before the list moves and others come into view.
    await tester.pump();
    expect(built, {30, 32});
    await tester.pumpAndSettle();

    built.clear();
    hear(2, 33, 0, _correct);
    await tester.pump();
    expect(built, {33});

    built.clear();
    hear(2, 33, 1, _wrong, reason: SkipReason.skipped, isUpdate: true);
    await tester.pump();
    expect(built, isEmpty);
    debugOnRebuildDirtyWidget = null;
  });

  testWidgets('words skipped in a row share one line', (tester) async {
    fillLong();
    await open(tester, current: (2, 30));
    expect(find.text('Misread'), findsOneWidget);
    expect(find.text('Skipped'), findsOneWidget);
  });

  testWidgets('a color lists only its own mistakes', (tester) async {
    fill();
    await open(tester);
    await tester.tap(find.text('Words'));
    await tester.pumpAndSettle();
    expect(verses((1, 6)), findsOneWidget);
    expect(verses((1, 7)), findsNothing);

    // The last ones are corrected while only they are listed: the others show.
    hear(1, 6, 1, _correct);
    hear(2, 255, 30, _correct);
    hear(2, 255, 31, _correct);
    await tester.pumpAndSettle();
    expect(find.text('Words'), findsNothing);
    expect(verses((1, 6)), findsNothing);
    expect(verses((1, 7)), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final (size, scale) in const [
    (Size(320, 568), 1.0),
    (Size(360, 720), 1.5),
    (Size(780, 360), 1.0),
  ]) {
    testWidgets('the sheet fits $size at $scale in every language', (
      tester,
    ) async {
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearAllTestValues);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      for (final language in AppLanguage.values) {
        app.setLanguage(language);
        for (final isFilled in [true, false]) {
          log.clear();
          if (isFilled) fill();
          await tester.pumpWidget(page((_, _) {}, current: (2, 255)));
          await tester.tap(find.text('open'));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull, reason: '$language');
          if (!isFilled) continue;
          await tester.drag(find.byType(SuperListView), const Offset(0, -900));
          await tester.pumpAndSettle();
          expect(find.text(appL10n.mistakeUnclear), findsOneWidget);
          expect(tester.takeException(), isNull, reason: '$language');
        }
      }
    });
  }
}
