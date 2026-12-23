/// Dedicated high-performance typography formatter for Eastern Arabic numbers and Quran text.
abstract final class QuranTypography {
  static const String quranWordsFont = 'HafsSmart';
  static const List<String> _easternDigits = [
    '٠',
    '١',
    '٢',
    '٣',
    '٤',
    '٥',
    '٦',
    '٧',
    '٨',
    '٩',
  ];

  static final List<String> _arabicDigitsCache = List<String>.generate(
    650,
    (i) => i
        .toString()
        .split('')
        .map((e) => _easternDigits[int.parse(e)])
        .join(''),
  );

  static String toArabicDigits(Object value) {
    if (value is int && value >= 0 && value < _arabicDigitsCache.length) {
      return _arabicDigitsCache[value];
    }
    final s = value.toString();
    final buffer = StringBuffer();
    for (int i = 0; i < s.length; i++) {
      final code = s.codeUnitAt(i);
      if (code >= 48 && code <= 57) {
        buffer.write(_easternDigits[code - 48]);
      } else {
        buffer.writeCharCode(code);
      }
    }
    return buffer.toString();
  }

  /// The digits of every keyboard the app's readers use: ٣ ۳ ३ ৩ → 3.
  static String toWesternDigits(String input) =>
      input.replaceAllMapped(RegExp('[٠-٩۰-۹०-९০-৯]'), (m) {
        final int code = m[0]!.codeUnitAt(0);
        return '${(code & 0xF) - (code < 0x0900 ? 0 : 6)}';
      });
}

/// Compact 32-bit integer packing for Quran word and ayah coordinates.
///
/// Key layout used by `HighlightingController`.
abstract final class QuranCoordinate {
  static int packWordKey(int surah, int ayah, int word0) =>
      ((surah & 0xFF) << 20) | ((ayah & 0xFFF) << 8) | (word0 & 0xFF);

  static (int surah, int ayah, int word0) unpackWordKey(int key) => (
        (key >> 20) & 0xFF,
        (key >> 8) & 0xFFF,
        key & 0xFF,
      );

  static int packAyahKey(int surah, int ayah) =>
      ((surah & 0xFFFF) << 16) | (ayah & 0xFFFF);

  static (int surah, int ayah) unpackAyahKey(int key) => (
        (key >> 16) & 0xFFFF,
        key & 0xFFFF,
      );
}
