import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quran_tarteel/quran_tarteel.dart';
import 'package:the_great_quran/core/app_state.dart';
import 'package:the_great_quran/l10n/l10n.dart';
import 'package:the_great_quran/ui/widgets/dialogs/voice_search_dialog.dart';
import 'package:the_great_quran/ui/widgets/quran_words.dart';
import 'package:the_great_quran/verse_list/verse_row.dart';

AyahSearchMatch _match(int surah, int ayah, int first, int last, {int? endAyah}) =>
    AyahSearchMatch(
      surah: surah,
      ayah: ayah,
      score: 1,
      distance: 0,
      startWordIdx: first,
      endWordIdx: last,
      endAyah: endAyah,
    );

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await VerseRow.ensureWordsLoaded();
  });

  Future<void> open(
    WidgetTester tester,
    List<AyahSearchMatch> matches, {
    void Function(int, int)? onSelect,
  }) async {
    tester.view.physicalSize = const Size(390, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      await (FontLoader('HafsSmart')
            ..addFont(rootBundle.load('assets/fonts/HafsSmart_08.ttf')))
          .load();
      await VerseRow.ensureWordsLoaded();
    });
    await tester.pumpWidget(
      MaterialApp(
        home: VoiceSearchDialog(
          onStop: () {},
          onSelectCandidate: onSelect,
          searchResultNotifier: ValueNotifier(
            VoiceSearchResult(
              queryText: '',
              candidates: matches,
              isUnique: false,
              topMatch: matches.first,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  /// The words drawn on the first card, and those of them that are green.
  (List<String>, List<String>) drawn(WidgetTester tester) {
    final text = tester.widget<RichText>(
      find.descendant(
        of: find.byType(QuranWords).first,
        matching: find.byType(RichText),
      ),
    );
    final all = <String>[], green = <String>[];
    text.text.visitChildren((span) {
      // Words in a row with the same color are one span.
      final value = (span as TextSpan).text?.trim().split(' ');
      if (value != null) {
        all.addAll(value);
        if (span.style?.color == AppState.instance.colors.green) {
          green.addAll(value);
        }
      }
      return true;
    });
    return (all, green);
  }

  double height(WidgetTester tester) => tester
      .getSize(
        find.descendant(of: find.byType(Dialog), matching: find.byType(Material)).first,
      )
      .height;

  testWidgets('one height for two matches or eight', (tester) async {
    await open(tester, [_match(112, 1, 0, 1), _match(103, 3, 1, 3)]);
    final two = height(tester);
    await tester.pumpWidget(const SizedBox());
    await open(tester, [
      for (int ayah = 1; ayah <= 8; ayah++) _match(2, ayah, 0, 0),
    ]);
    expect(height(tester), two);
    await tester.pumpWidget(const SizedBox());
    // The view that listens is as high as the one that shows the matches.
    await tester.pumpWidget(
      MaterialApp(home: VoiceSearchDialog(onStop: () {})),
    );
    expect(height(tester), two);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('every verse has one text size', (tester) async {
    await open(tester, [_match(112, 1, 0, 1), _match(2, 25, 4, 7)]);
    double? size(int i) {
      final text = tester.widget<RichText>(
        find.descendant(
          of: find.byType(QuranWords).at(i),
          matching: find.byType(RichText),
        ),
      );
      return (text.text as TextSpan).children!.first.style!.fontSize;
    }

    expect(size(0), 20);
    expect(size(1), 20);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('scrolling holds the list; left alone it opens the first match', (
    tester,
  ) async {
    final matches = [for (int ayah = 1; ayah <= 8; ayah++) _match(2, ayah, 0, 0)];
    await open(tester, matches);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.drag(find.byType(ListView), const Offset(0, -150));
    await tester.pump();
    await tester.pump(const Duration(seconds: 20));
    expect(find.byType(QuranWords), findsWidgets);
    expect(find.text(appL10n.resume), findsOneWidget);
    await tester.pumpWidget(const SizedBox());

    (int, int)? opened;
    await open(tester, matches, onSelect: (s, a) => opened = (s, a));
    await tester.pump(const Duration(seconds: 8));
    await tester.pump();
    expect(opened, (2, 1));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('only the recited words are green', (tester) async {
    await open(tester, [_match(103, 3, 1, 3)]);
    final words = VerseRow.getWordsForAyah(103, 3);
    final (all, green) = drawn(tester);
    expect(all, words);
    expect(green, words.sublist(1, 4));
    await tester.pumpWidget(const SizedBox());

    await open(tester, [_match(112, 1, 2, 0, endAyah: 2)]);
    expect(drawn(tester).$2, VerseRow.getWordsForAyah(112, 1).sublist(2));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a very long verse shows the recited words and whole words only', (
    tester,
  ) async {
    final words = VerseRow.getWordsForAyah(2, 282);
    for (final (first, last) in [(0, 4), (60, 65), (words.length - 4, words.length - 1)]) {
      await open(tester, [_match(2, 282, first, last)]);
      final (all, green) = drawn(tester);
      expect(green, words.sublist(first, last + 1));
      expect(all.where((w) => w != '…').toSet().difference(words.toSet()), isEmpty);
      final text = tester.renderObject<RenderParagraph>(
        find.descendant(
          of: find.byType(QuranWords).first,
          matching: find.byType(RichText),
        ),
      );
      expect(text.didExceedMaxLines, isFalse);
      expect(all.last == '…', last < words.length - 1);
      expect(text.size.height, lessThanOrEqualTo(20 * 1.6 * 3 + 4));
      await tester.pumpWidget(const SizedBox());
    }
  });
}
