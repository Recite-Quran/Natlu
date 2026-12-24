import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quran_tarteel/quran_tarteel.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:the_great_quran/core/highlighting_controller.dart';
import 'package:the_great_quran/verse_list/verse_row.dart';

void main() {
  testWidgets('a verse never shows phonetic codes as Quran text', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final controller = HighlightingController(initialSurah: 1, initialAyah: 1);
    addTearDown(controller.dispose);
    const verse = QuranVerse(
      surah: 1,
      ayah: 2,
      phonemeWords: ['PHONETIC', 'PHONETIC', 'PHONETIC', 'PHONETIC'],
    );
    Widget row() => MaterialApp(
          home: Scaffold(
            body: ListView(
              children: [
                VerseRow(
                  verse: verse,
                  controller: controller,
                  isAutoScrolling: false,
                ),
              ],
            ),
          ),
        );
    String shown() => tester
        .widgetList<RichText>(find.byType(RichText))
        .map((w) => w.text.toPlainText())
        .join('|');

    // Built before the word dataset is ready.
    expect(VerseRow.wordsLoaded, isFalse);
    await tester.pumpWidget(row());
    expect(tester.takeException(), isNull);
    expect(shown(), isNot(contains('PHONETIC')));

    // The same row must pick up the real words once they arrive.
    await tester.runAsync(VerseRow.ensureWordsLoaded);
    await tester.pumpWidget(row());
    final words = VerseRow.getWordsForAyah(1, 2);
    expect(words, isNotEmpty);
    for (final word in words) {
      expect(shown(), contains(word));
    }
  });
}
