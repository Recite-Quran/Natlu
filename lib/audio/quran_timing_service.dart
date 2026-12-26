import 'dart:convert';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;

/// When one word is recited, from the start of its ayah's recording.
class WordTiming {
  /// 0-based position of the word in the ayah.
  final int wordIndex;
  final int startMs;
  final int endMs;

  const WordTiming(this.wordIndex, this.startMs, this.endMs);
}

/// The words of one ayah in the order they are heard; never empty. A word the
/// reciter goes back to is listed again.
class AyahTiming {
  final List<WordTiming> words;

  const AyahTiming(this.words);

  /// The word heard at [ms]. It stays the current one through the silence
  /// after it, so the highlight never flickers.
  int wordAt(int ms) {
    final i = words.lastIndexWhere((word) => word.startMs <= ms);
    return words[i < 0 ? 0 : i].wordIndex;
  }

  /// When the word after the one heard at [ms] begins, or null at the last one.
  int? nextWordMs(int ms) =>
      words.where((word) => word.startMs > ms).firstOrNull?.startMs;

  /// When to play [wordIndex] alone. A few words are not timed by themselves
  /// but together with the one before them.
  WordTiming timingOf(int wordIndex) => words.firstWhere(
    (word) => word.wordIndex == wordIndex,
    orElse: () => words.lastWhere(
      (word) => word.wordIndex < wordIndex,
      orElse: () => words.first,
    ),
  );
}

/// Word timings of Al-Husary's recitation, bundled with the app: one file per
/// surah. Published by mp3quran.net (API v4) for whole surahs, and shifted to
/// where each ayah's everyayah.com recording begins.
class QuranTimingService {
  QuranTimingService._();
  static final QuranTimingService instance = QuranTimingService._();

  static const int _maxSurahs = 5;

  /// Least recently used first.
  final Map<int, Map<int, AyahTiming>> _surahs = {};
  final Map<int, Future<void>> _loading = {};

  /// The timing of an ayah, or null while its surah is not loaded.
  AyahTiming? timingOf(int surah, int ayah) {
    final ayahs = _surahs[surah];
    if (ayahs != null && _surahs.keys.last != surah) {
      _surahs.remove(surah);
      _surahs[surah] = ayahs;
    }
    return ayahs?[ayah];
  }

  Future<void> ensureSurahLoaded(int surah) async {
    if (surah < 1 || surah > 114 || _surahs.containsKey(surah)) return;
    await (_loading[surah] ??= _load(surah).whenComplete(() {
      _loading.remove(surah);
    }));
  }

  Future<void> _load(int surah) async {
    try {
      final json = await rootBundle.loadString(
        'assets/audio_timings/husary/$surah.json',
        cache: false,
      );
      // Long surahs are parsed away from the UI.
      _surahs[surah] = kIsWeb || json.length < 12000
          ? _parse(json)
          : await Isolate.run(() => _parse(json));
      if (_surahs.length > _maxSurahs) _surahs.remove(_surahs.keys.first);
    } catch (e) {
      // Only on the web, when the connection is lost: the next call retries.
      debugPrint('[QuranTimingService] Surah $surah: $e');
    }
  }

  /// `{"ayah": [[word, startMs, endMs], ...]}`: words count from 1, and times
  /// from the start of the ayah's own recording.
  static Map<int, AyahTiming> _parse(String json) => {
    for (final MapEntry(:key, :value)
        in (jsonDecode(json) as Map<String, dynamic>).entries)
      int.parse(key): AyahTiming([
        for (final [int word, int startMs, int endMs] in value as List)
          WordTiming(word - 1, startMs, endMs),
      ]),
  };
}
