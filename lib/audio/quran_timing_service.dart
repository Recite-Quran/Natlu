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
/// surah, as published by Quran.com.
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

  static Map<int, AyahTiming> _parse(String json) {
    final Map<int, AyahTiming> ayahs = {};
    for (final item in jsonDecode(json)['audio_file']['timestamps'] as List) {
      // The source times whole surahs; the app plays one file per ayah.
      final int start = (item['timestamp_from'] as num).round();
      final words = [
        for (final segment in item['segments'] as List)
          WordTiming(
            (segment[0] as num).toInt() - 1,
            ((segment[1] as num).round() - start).clamp(0, 9999999),
            ((segment[2] as num).round() - start).clamp(0, 9999999),
          ),
      ]..sort((a, b) => a.startMs.compareTo(b.startMs));

      // The first word is highlighted from the first moment, also in the few
      // ayahs whose timings begin with the second one.
      final first = words.first;
      if (first.wordIndex > 0) {
        final int end = first.startMs > 0 ? first.startMs : first.endMs;
        words.insert(0, WordTiming(0, 0, end));
      } else {
        words[0] = WordTiming(0, 0, first.endMs);
      }
      final int ayah = int.parse((item['verse_key'] as String).split(':').last);
      ayahs[ayah] = AyahTiming(words);
    }
    return ayahs;
  }
}
