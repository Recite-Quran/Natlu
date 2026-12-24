import 'package:quran_tarteel/quran_tarteel.dart'
    show ErrorCategory, ReciterError;

/// Writes the sounds the engines report in Arabic letters, for every language.
///
/// `quran_tarteel` sends Arabic consonants with Latin vowels: `a` `i` `u` are
/// the short ones (fathah, kasrah, dammah) and `aa` `ii` `uu` the long ones
/// (alif, yaa, waaw). `recite_quran` sends Arabic marks, repeats a letter for
/// its length, and adds a few signs of its own.
abstract final class PhonemeLetters {
  static const String _shaddah = '\u0651';
  static const String _sukoon = '\u0652';

  /// Carries a mark that has no letter of its own.
  static const String _carrier = '\u0640';

  static const Map<String, String> _marks = {
    'a': '\u064E',
    'i': '\u0650',
    'u': '\u064F',
    '\u064E': '\u064E',
    '\u0650': '\u0650',
    '\u064F': '\u064F',
  };

  static const Map<String, String> _longVowels = {
    'a': 'ا',
    'i': 'ي',
    'u': 'و',
  };

  /// Letters whose repetition is only length: never a shaddah.
  static const Map<String, String> _heldLetters = {
    'ا': 'ا',
    '\u06E5': 'و', // small waaw
    '\u06E6': 'ي', // small yaa
    _hiddenNoon: 'ن',
    '\u06FE': 'م', // hidden meem
  };

  static const String _hiddenNoon = '\u06BA';

  /// Signs that say how a letter sounds, not which letter it is.
  static final RegExp _signs = RegExp(
    '[\u0640\u0687\u06DC\u06EA\u0619\u200B-\u200D\\s]',
  );

  /// [phonemes] in Arabic letters, such as `دِ` for `دi`.
  ///
  /// [shaddah] doubles a lone letter, [clearNoon] marks a noon that is
  /// pronounced in full, and [vowelDropped] ends in a sukoon.
  static String write(
    String phonemes, {
    bool shaddah = false,
    bool clearNoon = false,
    bool vowelDropped = false,
  }) {
    final String text = phonemes.replaceAll(_signs, '');
    final out = StringBuffer();
    // Whether the last thing written is a letter still without a mark.
    bool isBare = false;

    int i = 0;
    while (i < text.length) {
      final String ch = text[i];
      int end = i + 1;
      while (end < text.length && text[end] == ch) {
        end++;
      }
      final int length = end - i;
      final String? next = end < text.length ? text[end] : null;
      i = end;

      final String? mark = _marks[ch];
      if (mark != null) {
        final String? longVowel = length > 1 ? _longVowels[ch] : null;
        if (isBare) {
          out.write(mark);
        } else if (longVowel == null) {
          out.write('$_carrier$mark$_carrier');
        }
        if (longVowel != null) out.write(longVowel);
        isBare = false;
        continue;
      }

      if (ch == 'ء') {
        // The seat of the hamzah follows its vowel.
        if (next == 'a' && end + 1 < text.length && text[end + 1] == 'a') {
          out.write('آ');
          while (i < text.length && text[i] == 'a') {
            i++;
          }
          isBare = false;
          continue;
        }
        out.write(switch (_marks[next]) {
          null => 'ء',
          '\u0650' => 'إ',
          _ => 'أ',
        });
        isBare = true;
        continue;
      }

      final String? held = _heldLetters[ch];
      out.write(held ?? (ch == 'ٲ' ? 'أ' : ch));
      if (held == null && (length > 1 || (shaddah && text.length == length))) {
        out.write(_shaddah);
      } else if (clearNoon && ch == 'ن' && !_marks.containsKey(next)) {
        out.write(_sukoon);
      }
      isBare = ch != 'ا';
    }

    if (vowelDropped && (isBare || out.isEmpty)) {
      out.write(isBare ? _sukoon : '$_carrier$_sukoon$_carrier');
    }
    return out.toString();
  }

  /// What had to be said and what was heard, written so that the difference
  /// between the two can be seen.
  static ({String expected, String heard}) compare(ReciterError error) {
    final String expected = error.expectedPh;
    final String heard = error.predictedPh;
    // Both noons are the same letter, and the Mushaf tells them apart the same
    // way: only the one pronounced in full has a sukoon.
    final bool noons =
        expected.contains(_hiddenNoon) != heard.contains(_hiddenNoon);
    return (
      expected: write(expected, clearNoon: noons),
      heard: write(
        heard,
        clearNoon: noons,
        vowelDropped:
            error.errorType == ErrorCategory.tashkeel &&
            _hasVowel(expected) &&
            !_hasVowel(heard),
      ),
    );
  }

  static bool _hasVowel(String phonemes) =>
      phonemes.split('').any(_marks.containsKey);
}
