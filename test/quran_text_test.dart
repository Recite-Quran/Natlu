import 'package:flutter_test/flutter_test.dart';
import 'package:quran_tarteel/quran_tarteel.dart';
import 'package:the_great_quran/engine/recitation_engine.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('the text parsed in the background is the same', () async {
    final expected = await QuranRepository.loadBundled();
    final text = BackgroundQuranRepository();
    expect(text.isLoaded, isFalse);
    expect(() => text.getSurah(1), throwsA(isA<QuranTarteelException>()));

    await Future.wait([
      ensureQuranRepositoryLoaded(text),
      ensureQuranRepositoryLoaded(text),
    ]);
    expect(text.isLoaded, isTrue);
    expect(text.surahCount, 114);
    for (int surah = 1; surah <= 114; surah++) {
      final a = expected.buildSurahTrack(surah);
      final b = text.buildSurahTrack(surah);
      expect(b.fullPhonemes, a.fullPhonemes);
      expect(b.wordKeys, a.wordKeys);
      expect(b.wordBoundaries, a.wordBoundaries);
      expect(b.charRuleClasses, a.charRuleClasses);
    }
    expect(
      text.getVerse(2, 255).phonemeWords,
      expected.getVerse(2, 255).phonemeWords,
    );
    expect(text.wordOffsetInSurah(2, 3), expected.wordOffsetInSurah(2, 3));
  });
}
