import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:quran_tarteel/quran_tarteel.dart';
import 'package:the_great_quran/core/phoneme_letters.dart';

ReciterError _error(String expected, String heard, ErrorCategory type) =>
    ReciterError(
      errorType: type,
      speechErrorType: SpeechErrorType.replace,
      expectedPh: expected,
      predictedPh: heard,
    );

void main() {
  test('writes quran_tarteel phonemes', () {
    const cases = {
      'a': 'ـَـ',
      'i': 'ـِـ',
      'u': 'ـُـ',
      'aa': 'ا',
      'ii': 'ي',
      'uu': 'و',
      'دa': 'دَ',
      'دi': 'دِ',
      'دu': 'دُ',
      'دaa': 'دَا',
      'دii': 'دِي',
      'دuu': 'دُو',
      'ءa': 'أَ',
      'ءi': 'إِ',
      'ءu': 'أُ',
      'ءaa': 'آ',
      'ء': 'ء',
      'ں': 'ن',
      'ضiu': 'ضِـُـ',
      'لaلa': 'لَلَ',
      '': '',
    };
    cases.forEach((input, output) {
      expect(PhonemeLetters.write(input), output, reason: input);
    });
    expect(PhonemeLetters.write('ل', shaddah: true), 'لّ');
  });

  test('writes recite_quran phonemes', () {
    const cases = {
      'اااا': 'ا',
      'ۥۥ': 'و',
      'ۦۦ': 'ي',
      'ںںں': 'ن',
      '۾۾۾': 'م',
      'ببَ': 'ب\u0651\u064E',
      'قڇ': 'ق',
      'دِ': 'دِ',
      'نۜ': 'ن',
    };
    cases.forEach((input, output) {
      expect(PhonemeLetters.write(input), output, reason: input);
    });
  });

  test('the difference between the two readings can be seen', () {
    final noon = PhonemeLetters.compare(_error('ں', 'ن', ErrorCategory.normal));
    expect((noon.expected, noon.heard), ('ن', 'نْ'));
    final dropped = PhonemeLetters.compare(
      _error('دa', 'د', ErrorCategory.tashkeel),
    );
    expect((dropped.expected, dropped.heard), ('دَ', 'دْ'));
    final mark = PhonemeLetters.compare(_error('a', 'i', ErrorCategory.tashkeel));
    expect((mark.expected, mark.heard), ('ـَـ', 'ـِـ'));
    final missing = PhonemeLetters.compare(_error('مu', '', ErrorCategory.normal));
    expect((missing.expected, missing.heard), ('مُ', ''));
  });

  test('no word of the Quran leaves a Latin or private sign behind', () {
    final file = File('.dart_tool/package_config.json').absolute;
    final config = jsonDecode(file.readAsStringSync()) as Map;
    final root = (config['packages'] as List).firstWhere(
      (p) => p['name'] == 'quran_tarteel',
    )['rootUri'] as String;
    final data = jsonDecode(
      // A package beside this one has a path that starts at the file.
      File.fromUri(file.uri.resolve('$root/assets/words_phonemes.json'))
          .readAsStringSync(),
    ) as Map;
    final arabic = RegExp('^[\u0621-\u063A\u0640-\u0652]+\$');
    final seen = <String>{
      for (final words in data.values)
        for (final word in words as List) word['p'] as String,
    };
    expect(seen.length, greaterThan(10000));
    for (final p in seen) {
      expect(PhonemeLetters.write(p), matches(arabic), reason: p);
    }
  });
}
