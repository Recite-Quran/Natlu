import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Minimal, zero-procedure Hifz memorization tracker.
///
/// Tracks only what the user has memorized:
/// - [memorizedSurahs]: set of Surah numbers (`1..114`)
/// - [memorizedJuzs]: set of Juz numbers (`1..30`)
///
/// Persists locally under `hifz_memorized_v1`.
class HifzStore extends ChangeNotifier {
  HifzStore._();
  static final HifzStore instance = HifzStore._();

  static const String _prefsKey = 'hifz_memorized_v1';

  final Set<int> _surahs = <int>{};
  final Set<int> _juzs = <int>{};
  bool _loaded = false;
  Future<void>? _loadFuture;

  Set<int> get memorizedSurahs => Set<int>.unmodifiable(_surahs);
  Set<int> get memorizedJuzs => Set<int>.unmodifiable(_juzs);

  int get surahCount => _surahs.length;
  int get juzCount => _juzs.length;
  bool get hasAny => _surahs.isNotEmpty || _juzs.isNotEmpty;

  bool isSurahMemorized(int surah) => _surahs.contains(surah);
  bool isJuzMemorized(int juz) => _juzs.contains(juz);

  Future<void> ensureLoaded() {
    if (_loaded) return Future.value();
    return _loadFuture ??= _load();
  }

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_prefsKey);
      if (raw != null && raw.isNotEmpty) {
        final map = jsonDecode(raw);
        if (map is Map<String, dynamic>) {
          final sList = map['surahs'];
          if (sList is List) {
            _surahs
              ..clear()
              ..addAll(sList.whereType<int>().where((s) => s >= 1 && s <= 114));
          }
          final jList = map['juzs'];
          if (jList is List) {
            _juzs
              ..clear()
              ..addAll(jList.whereType<int>().where((j) => j >= 1 && j <= 30));
          }
        }
      }
    } catch (_) {
      // Ignore corrupt storage and start clean.
    } finally {
      _loaded = true;
      notifyListeners();
    }
  }

  Future<void> toggleSurah(int surah) async {
    if (surah < 1 || surah > 114) return;
    await ensureLoaded();
    if (!_surahs.remove(surah)) {
      _surahs.add(surah);
    }
    notifyListeners();
    await _save();
  }

  Future<void> toggleJuz(int juz) async {
    if (juz < 1 || juz > 30) return;
    await ensureLoaded();
    if (!_juzs.remove(juz)) {
      _juzs.add(juz);
    }
    notifyListeners();
    await _save();
  }

  Future<void> _save() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final payload = jsonEncode(<String, dynamic>{
        'surahs': (_surahs.toList()..sort()),
        'juzs': (_juzs.toList()..sort()),
      });
      await prefs.setString(_prefsKey, payload);
    } catch (_) {
      // Best-effort persistence.
    }
  }

  @visibleForTesting
  void resetForTest() {
    _surahs.clear();
    _juzs.clear();
    _loaded = true;
    _loadFuture = null;
    notifyListeners();
  }
}
