import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/app_state.dart';
import '../l10n/l10n.dart';
import '../mushaf/mushaf_provider.dart';
import 'hifz_revision.dart';

enum HifzTaskKind { newHifz, revision }

/// Resolved daily reading span (supports cross-surah, reverse-by-surah, and
/// page-aligned ranges).
class HifzPortion {
  final int startSurah;
  final int startAyah;
  final int endSurah;
  final int endAyah;
  final int? startPage;
  final int? endPage;
  final bool reverse;

  const HifzPortion({
    required this.startSurah,
    required this.startAyah,
    required this.endSurah,
    required this.endAyah,
    this.startPage,
    this.endPage,
    this.reverse = false,
  });

  bool get isSameSurah => startSurah == endSurah;
  bool get isSingleAyah => isSameSurah && startAyah == endAyah;

  /// Ordered list of all `(surah, ayah)` coordinates inside this portion.
  List<(int surah, int ayah)> get ayahs {
    final result = <(int, int)>[];
    var s = startSurah;
    var a = startAyah;
    // Hard safety cap prevents infinite loops on malformed coordinates.
    for (int i = 0; i < 600; i++) {
      result.add((s, a));
      if (s == endSurah && a == endAyah) break;
      final next = nextHifzAyah(s, a, reverse: reverse);
      if (next == null) break;
      (s, a) = next;
    }
    return result;
  }

  String format(AppLocalizations l10n) {
    if (isSingleAyah) {
      return '${l10n.surahName(startSurah)} · ${l10n.digits(l10n.verseNumber(startAyah))}';
    }
    if (isSameSurah) {
      return '${l10n.surahName(startSurah)} · ${l10n.digits(l10n.hifzRange(startAyah, endAyah))}';
    }
    return '${l10n.surahName(startSurah)} ${l10n.digits(startAyah)} – '
        '${l10n.surahName(endSurah)} ${l10n.digits(endAyah)}';
  }

  String? formatPages(AppLocalizations l10n) {
    final s = startPage;
    if (s == null) return null;
    final e = endPage;
    return l10n.digits(
      e == null || e == s ? l10n.pageNumber(s) : l10n.hifzPagesRange(s, e),
    );
  }
}

/// Advances one ayah in either forward order (`1:1 -> 114:6`) or
/// reverse-by-surah order (`114:1..6 -> 113:1..5 -> ... -> 1:1..7`).
(int surah, int ayah)? nextHifzAyah(
  int surah,
  int ayah, {
  bool reverse = false,
}) {
  if (!reverse) return QuranMetadata.getNextAyah(surah, ayah);
  final maxAyah = QuranMetadata.getAyahCount(surah);
  if (ayah < maxAyah) return (surah, ayah + 1);
  if (surah > QuranMetadata.minSurah) return (surah - 1, 1);
  return null;
}

/// A recently memorized portion held in the automatic Sabqi (Recent Link)
/// window until it stabilizes with clean reviews.
class SabqiEntry {
  final int startSurah;
  final int startAyah;
  final int endSurah;
  final int endAyah;
  final bool reverse;
  final int cleanCount;
  final String? lastDoneDate;
  final int lastMistakes;

  const SabqiEntry({
    required this.startSurah,
    required this.startAyah,
    required this.endSurah,
    required this.endAyah,
    this.reverse = false,
    this.cleanCount = 0,
    this.lastDoneDate,
    this.lastMistakes = 0,
  });

  String get id => '$startSurah:$startAyah-$endSurah:$endAyah';

  bool isDoneOn(String dateKey) => lastDoneDate == dateKey;

  HifzPortion toPortion() {
    final mushaf = MushafProvider.instance;
    return HifzPortion(
      startSurah: startSurah,
      startAyah: startAyah,
      endSurah: endSurah,
      endAyah: endAyah,
      startPage: mushaf.hasAtlas
          ? mushaf.getPageForAyah(startSurah, startAyah)
          : null,
      endPage: mushaf.hasAtlas
          ? mushaf.getPageForAyah(endSurah, endAyah)
          : null,
      reverse: reverse,
    );
  }

  SabqiEntry copyWith({
    int? cleanCount,
    String? lastDoneDate,
    bool clearLastDoneDate = false,
    int? lastMistakes,
  }) => SabqiEntry(
    startSurah: startSurah,
    startAyah: startAyah,
    endSurah: endSurah,
    endAyah: endAyah,
    reverse: reverse,
    cleanCount: cleanCount ?? this.cleanCount,
    lastDoneDate: clearLastDoneDate
        ? null
        : (lastDoneDate ?? this.lastDoneDate),
    lastMistakes: lastMistakes ?? this.lastMistakes,
  );

  Map<String, dynamic> toJson() => {
    'ss': startSurah,
    'sa': startAyah,
    'es': endSurah,
    'ea': endAyah,
    if (reverse) 'r': true,
    if (cleanCount > 0) 'cl': cleanCount,
    if (lastDoneDate != null) 'd': lastDoneDate,
    if (lastMistakes > 0) 'm': lastMistakes,
  };

  factory SabqiEntry.fromJson(Map<String, dynamic> json) {
    final ss = QuranMetadata.clampSurah((json['ss'] as num?)?.toInt() ?? 1);
    final es = QuranMetadata.clampSurah((json['es'] as num?)?.toInt() ?? ss);
    return SabqiEntry(
      startSurah: ss,
      startAyah: ((json['sa'] as num?)?.toInt() ?? 1).clamp(
        1,
        QuranMetadata.getAyahCount(ss),
      ),
      endSurah: es,
      endAyah: ((json['ea'] as num?)?.toInt() ?? 1).clamp(
        1,
        QuranMetadata.getAyahCount(es),
      ),
      reverse: json['r'] as bool? ?? false,
      cleanCount: ((json['cl'] as num?)?.toInt() ?? 0).clamp(0, 99),
      lastDoneDate: json['d'] as String?,
      lastMistakes: ((json['m'] as num?)?.toInt() ?? 0).clamp(0, 999),
    );
  }
}

/// Configuration and today's completion state for one daily track.
class HifzTask {
  final bool enabled;
  final int surah;
  final int startAyah;
  final int count;
  final bool byPage;
  final bool reverse;
  final String? doneDate;
  final bool finished;

  const HifzTask({
    this.enabled = false,
    this.surah = 1,
    this.startAyah = 1,
    this.count = 5,
    this.byPage = false,
    this.reverse = false,
    this.doneDate,
    this.finished = false,
  });

  HifzTask copyWith({
    bool? enabled,
    int? surah,
    int? startAyah,
    int? count,
    bool? byPage,
    bool? reverse,
    String? doneDate,
    bool clearDoneDate = false,
    bool? finished,
  }) {
    final s = QuranMetadata.clampSurah(surah ?? this.surah);
    final p = byPage ?? this.byPage;
    return HifzTask(
      enabled: enabled ?? this.enabled,
      surah: s,
      startAyah: (startAyah ?? this.startAyah).clamp(
        1,
        QuranMetadata.getAyahCount(s),
      ),
      count: (count ?? this.count).clamp(1, p ? 20 : 100),
      byPage: p,
      reverse: reverse ?? this.reverse,
      doneDate: clearDoneDate ? null : (doneDate ?? this.doneDate),
      finished: finished ?? this.finished,
    );
  }

  bool isDoneOn(String dateKey) => enabled && doneDate == dateKey;

  HifzPortion resolvePortion() => resolveHifzPortion(
    surah: surah,
    startAyah: startAyah,
    count: count,
    byPage: byPage,
    reverse: reverse,
  );

  /// Start coordinate for the next day's portion, or null if the plan ended.
  (int surah, int ayah)? nextStart(HifzTaskKind kind) {
    final portion = resolvePortion();
    if (!reverse &&
        byPage &&
        MushafProvider.instance.hasAtlas &&
        portion.endPage != null) {
      if (portion.endPage! < QuranMetadata.maxPage) {
        final next = MushafProvider.instance.getFirstAyahOnPage(
          portion.endPage! + 1,
        );
        if (next != null) return next;
      } else {
        return kind == HifzTaskKind.revision ? (1, 1) : null;
      }
    }
    return nextHifzAyah(portion.endSurah, portion.endAyah, reverse: reverse) ??
        (kind == HifzTaskKind.revision
            ? (reverse ? (QuranMetadata.maxSurah, 1) : (1, 1))
            : null);
  }

  Map<String, dynamic> toJson() => {
    'e': enabled,
    's': surah,
    'a': startAyah,
    'c': count,
    'p': byPage,
    if (reverse) 'r': true,
    if (doneDate != null) 'd': doneDate,
    if (finished) 'f': true,
  };

  factory HifzTask.fromJson(Map<String, dynamic>? json, HifzTask fallback) {
    if (json == null) return fallback;
    final s = QuranMetadata.clampSurah(
      (json['s'] as num?)?.toInt() ?? fallback.surah,
    );
    final byPage = json['p'] as bool? ?? fallback.byPage;
    return HifzTask(
      enabled: json['e'] as bool? ?? false,
      surah: s,
      startAyah: ((json['a'] as num?)?.toInt() ?? 1).clamp(
        1,
        QuranMetadata.getAyahCount(s),
      ),
      count: ((json['c'] as num?)?.toInt() ?? fallback.count).clamp(
        1,
        byPage ? 20 : 100,
      ),
      byPage: byPage,
      reverse: json['r'] as bool? ?? false,
      doneDate: json['d'] as String?,
      finished: json['f'] as bool? ?? false,
    );
  }
}

HifzPortion resolveHifzPortion({
  required int surah,
  required int startAyah,
  required int count,
  required bool byPage,
  bool reverse = false,
}) {
  final s = QuranMetadata.clampSurah(surah);
  final a = startAyah.clamp(1, QuranMetadata.getAyahCount(s));
  final mushaf = MushafProvider.instance;

  if (!reverse && byPage && mushaf.hasAtlas) {
    final startPage = mushaf.getPageForAyah(s, a);
    if (startPage != null) {
      final endPage = (startPage + count - 1).clamp(
        QuranMetadata.minPage,
        QuranMetadata.maxPage,
      );
      final endAyahs = mushaf.ayahsOnPage(endPage);
      if (endAyahs != null && endAyahs.isNotEmpty) {
        final (endSurah, endAyah) = endAyahs.last;
        return HifzPortion(
          startSurah: s,
          startAyah: a,
          endSurah: endSurah,
          endAyah: endAyah,
          startPage: startPage,
          endPage: endPage,
          reverse: false,
        );
      }
    }
  }

  final steps = (byPage ? count * 10 : count) - 1;
  var endS = s, endA = a;
  for (int i = 0; i < steps; i++) {
    final next = nextHifzAyah(endS, endA, reverse: reverse);
    if (next == null) break;
    (endS, endA) = next;
  }
  return HifzPortion(
    startSurah: s,
    startAyah: a,
    endSurah: endS,
    endAyah: endA,
    startPage: mushaf.hasAtlas ? mushaf.getPageForAyah(s, a) : null,
    endPage: mushaf.hasAtlas ? mushaf.getPageForAyah(endS, endA) : null,
    reverse: reverse,
  );
}

/// Persisted local controller for Today's Hifz (single SharedPreferences key).
class HifzPlanController extends ChangeNotifier {
  HifzPlanController._();
  static final HifzPlanController instance = HifzPlanController._();

  static const _prefsKey = 'hifz_plan_v1';
  static const _maxHistoryDays = 365;
  static const int maxSabqiEntries = 5;

  HifzTask _newHifz = const HifzTask(surah: 1, startAyah: 1, count: 5);
  HifzTask _revision = const HifzTask(surah: 78, startAyah: 1, count: 10);
  final List<SabqiEntry> _sabqi = <SabqiEntry>[];
  final Map<int, JuzReviewState> _manzil = <int, JuzReviewState>{};
  final Set<String> _activeDays = <String>{};

  bool _loaded = false;
  int _mutationVersion = 0;
  Future<void>? _loading;

  bool get isLoaded => _loaded;
  HifzTask get newHifz => _newHifz;
  HifzTask get revision => _revision;
  List<SabqiEntry> get sabqiEntries => List<SabqiEntry>.unmodifiable(_sabqi);
  bool get hasSabqi => _sabqi.isNotEmpty;
  Set<int> get memorizedJuzs => Set<int>.unmodifiable(_manzil.keys);
  int get memorizedJuzCount => _manzil.length;
  bool get hasManzil => _manzil.isNotEmpty;
  JuzReviewState? juzState(int juz) => _manzil[juz];

  bool get isManzilDoneToday {
    if (_manzil.isEmpty) return false;
    final today = todayKey;
    return _manzil.values.any((s) => s.isReviewedOn(today));
  }

  List<JuzReviewState> dueManzil({DateTime? now, int limit = 3}) =>
      HifzManzilScheduler.pickDue(_manzil.values, now: now, limit: limit);

  JuzReviewState? get nextManzilJuz {
    final due = dueManzil(limit: 1);
    return due.isEmpty ? null : due.first;
  }

  HifzTask taskOf(HifzTaskKind k) =>
      k == HifzTaskKind.newHifz ? _newHifz : _revision;

  void _setTask(HifzTaskKind k, HifzTask t) {
    if (k == HifzTaskKind.newHifz) {
      _newHifz = t;
    } else {
      _revision = t;
    }
  }

  String get todayKey => dateKey(DateTime.now());

  static String dateKey(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';

  /// Combined Recent Link (Sabqi) portion covering the rolling window of
  /// recently completed new portions, or null if none yet.
  HifzPortion? get sabqiPortion {
    if (_sabqi.isEmpty) return null;
    final first = _sabqi.first;
    final last = _sabqi.last;
    final mushaf = MushafProvider.instance;
    return HifzPortion(
      startSurah: first.startSurah,
      startAyah: first.startAyah,
      endSurah: last.endSurah,
      endAyah: last.endAyah,
      startPage: mushaf.hasAtlas
          ? mushaf.getPageForAyah(first.startSurah, first.startAyah)
          : null,
      endPage: mushaf.hasAtlas
          ? mushaf.getPageForAyah(last.endSurah, last.endAyah)
          : null,
      reverse: first.reverse,
    );
  }

  bool get isSabqiDoneToday {
    if (_sabqi.isEmpty) return false;
    final today = todayKey;
    return _sabqi.every((e) => e.isDoneOn(today));
  }

  bool get needsRollover {
    final today = todayKey;
    return (_newHifz.enabled &&
            !_newHifz.finished &&
            _newHifz.doneDate != null &&
            _newHifz.doneDate != today) ||
        (_revision.enabled &&
            !_revision.finished &&
            _revision.doneDate != null &&
            _revision.doneDate != today);
  }

  int get configuredCount =>
      (_newHifz.enabled ? 1 : 0) + (_revision.enabled ? 1 : 0);

  int get completedTodayCount {
    final today = todayKey;
    return (_newHifz.isDoneOn(today) ? 1 : 0) +
        (_revision.isDoneOn(today) ? 1 : 0);
  }

  bool get hasPlan => configuredCount > 0;

  bool get isAllDoneToday {
    if (!hasPlan) return false;
    final today = todayKey;
    return (!_newHifz.enabled || _newHifz.finished || _newHifz.isDoneOn(today)) &&
        (!_revision.enabled ||
            _revision.finished ||
            _revision.isDoneOn(today));
  }

  /// Consecutive local days with at least one task completed.
  int get streak {
    final now = DateTime.now();
    var cursor = DateTime(now.year, now.month, now.day);
    if (!_activeDays.contains(dateKey(cursor))) {
      cursor = cursor.subtract(const Duration(days: 1));
    }
    var count = 0;
    while (_activeDays.contains(dateKey(cursor))) {
      count++;
      cursor = cursor.subtract(const Duration(days: 1));
    }
    return count;
  }

  /// Cumulative active days in the current calendar month (never resets to 0
  /// on a missed day).
  int get activeDaysThisMonth {
    final now = DateTime.now();
    final prefix =
        '${now.year.toString().padLeft(4, '0')}-${now.month.toString().padLeft(2, '0')}-';
    return _activeDays.where((d) => d.startsWith(prefix)).length;
  }

  @visibleForTesting
  Future<void> resetForTest() async {
    _newHifz = const HifzTask(surah: 1, startAyah: 1, count: 5);
    _revision = const HifzTask(surah: 78, startAyah: 1, count: 10);
    _sabqi.clear();
    _manzil.clear();
    _activeDays.clear();
    _loaded = false;
    _loading = null;
    _mutationVersion++;
    notifyListeners();
  }

  static bool _isPendingByPageRollover(HifzTask t, String today) =>
      t.enabled &&
      !t.finished &&
      t.byPage &&
      !t.reverse &&
      t.doneDate != null &&
      t.doneDate != today;

  bool get _needsAtlasForRollover {
    if (MushafProvider.instance.hasAtlas) return false;
    final today = todayKey;
    return _isPendingByPageRollover(_newHifz, today) ||
        _isPendingByPageRollover(_revision, today);
  }

  void _warmAtlasIfNeeded() {
    if (MushafProvider.instance.hasAtlas) return;
    if ((_newHifz.enabled && _newHifz.byPage) ||
        (_revision.enabled && _revision.byPage)) {
      unawaited(
        MushafProvider.instance.ensureAtlas(allowExtract: false).then((ok) {
          if (ok) notifyListeners();
        }),
      );
    }
  }

  Future<void> ensureLoaded() async {
    if (_loaded) {
      final versionAtStart = _mutationVersion;
      if (_needsAtlasForRollover) {
        await MushafProvider.instance.ensureAtlas();
        if (_mutationVersion != versionAtStart) return;
      }
      if (rollOverIfNeeded()) {
        notifyListeners();
        unawaited(_save());
      } else {
        _warmAtlasIfNeeded();
      }
      return;
    }
    await (_loading ??= _load().whenComplete(() => _loading = null));
  }

  Future<void> _load() async {
    final versionAtStart = _mutationVersion;
    try {
      final prefs = await SharedPreferences.getInstance();
      if (_mutationVersion != versionAtStart) {
        _loaded = true;
        return;
      }
      HifzTask loadedNew = _newHifz;
      HifzTask loadedRev = _revision;
      List<SabqiEntry>? loadedSabqi;
      Map<int, JuzReviewState>? loadedManzil;
      Set<String>? loadedDays;
      final raw = prefs.getString(_prefsKey);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw) as Map<String, dynamic>;
        loadedNew = HifzTask.fromJson(
          decoded['new'] as Map<String, dynamic>?,
          _newHifz,
        );
        loadedRev = HifzTask.fromJson(
          decoded['rev'] as Map<String, dynamic>?,
          _revision,
        );
        final sabqiRaw = decoded['sabqi'] as List<dynamic>?;
        if (sabqiRaw != null) {
          loadedSabqi = sabqiRaw
              .whereType<Map<String, dynamic>>()
              .map(SabqiEntry.fromJson)
              .toList();
        }
        final manzilRaw = decoded['manzil'] as List<dynamic>?;
        if (manzilRaw != null) {
          loadedManzil = <int, JuzReviewState>{
            for (final item in manzilRaw.whereType<Map<String, dynamic>>())
              ((item['j'] as num?)?.toInt() ?? 1).clamp(1, 30):
                  JuzReviewState.fromJson(item),
          };
        }
        final days = decoded['days'] as List<dynamic>?;
        if (days != null) {
          loadedDays = days.whereType<String>().toSet();
        }
      }
      final today = todayKey;
      final needsAtlas =
          !MushafProvider.instance.hasAtlas &&
          (_isPendingByPageRollover(loadedNew, today) ||
              _isPendingByPageRollover(loadedRev, today));
      if (needsAtlas) {
        await MushafProvider.instance.ensureAtlas();
      }
      if (_mutationVersion != versionAtStart) {
        _loaded = true;
        return;
      }
      _newHifz = loadedNew;
      _revision = loadedRev;
      if (loadedSabqi != null) {
        _sabqi
          ..clear()
          ..addAll(loadedSabqi);
      }
      if (loadedManzil != null) {
        _manzil
          ..clear()
          ..addAll(loadedManzil);
      }
      if (loadedDays != null) {
        _activeDays
          ..clear()
          ..addAll(loadedDays);
      }
      final rolled = rollOverIfNeeded();
      _loaded = true;
      notifyListeners();
      if (rolled) unawaited(_save());
      _warmAtlasIfNeeded();
    } catch (_) {
      _loaded = true;
    }
  }

  /// Records a completed New Hifz portion into the automatic Recent Link
  /// (Sabqi) window so the learner reinforces it over the next several days.
  void _recordSabqi(HifzPortion portion, {int mistakes = 0}) {
    final entry = SabqiEntry(
      startSurah: portion.startSurah,
      startAyah: portion.startAyah,
      endSurah: portion.endSurah,
      endAyah: portion.endAyah,
      reverse: portion.reverse,
      lastMistakes: mistakes,
    );
    _sabqi.removeWhere((e) => e.id == entry.id);
    _sabqi.add(entry);
    while (_sabqi.length > maxSabqiEntries) {
      _sabqi.removeAt(0);
    }
  }

  /// Advances any task completed on a previous local day by exactly one
  /// portion so missed days never skip unrecited verses.
  bool rollOverIfNeeded() {
    final today = todayKey;
    var changed = false;
    HifzTask advance(HifzTask task, HifzTaskKind kind) {
      if (!task.enabled ||
          task.finished ||
          task.doneDate == null ||
          task.doneDate == today) {
        return task;
      }
      if (task.byPage && !task.reverse && !MushafProvider.instance.hasAtlas) {
        return task;
      }
      changed = true;
      if (kind == HifzTaskKind.newHifz) {
        _recordSabqi(task.resolvePortion());
      }
      final next = task.nextStart(kind);
      return next == null
          ? task.copyWith(clearDoneDate: true, finished: true)
          : task.copyWith(
              surah: next.$1,
              startAyah: next.$2,
              clearDoneDate: true,
            );
    }

    _newHifz = advance(_newHifz, HifzTaskKind.newHifz);
    _revision = advance(_revision, HifzTaskKind.revision);
    return changed;
  }

  /// Quick-start preset: Juz 30 in reverse order (An-Nas -> An-Naba).
  Future<void> startJuz30Reverse({int count = 5}) => saveTask(
    HifzTaskKind.newHifz,
    HifzTask(
      enabled: true,
      surah: QuranMetadata.maxSurah,
      startAyah: 1,
      count: count,
      byPage: false,
      reverse: true,
    ),
  );

  Future<void> saveTask(HifzTaskKind kind, HifzTask task) async {
    _mutationVersion++;
    final prev = taskOf(kind);
    final moved =
        !prev.enabled ||
        prev.surah != task.surah ||
        prev.startAyah != task.startAyah ||
        prev.reverse != task.reverse;
    final updated = task.copyWith(
      enabled: true,
      finished: false,
      doneDate: moved ? null : prev.doneDate,
      clearDoneDate: moved,
    );
    _setTask(kind, updated);
    _syncTodayActiveFlag();
    notifyListeners();
    _warmAtlasIfNeeded();
    await _save();
  }

  Future<void> removeTask(HifzTaskKind kind) async {
    _mutationVersion++;
    _setTask(
      kind,
      taskOf(kind).copyWith(
        enabled: false,
        finished: false,
        clearDoneDate: true,
      ),
    );
    if (kind == HifzTaskKind.newHifz) {
      _sabqi.clear();
    }
    _syncTodayActiveFlag();
    notifyListeners();
    await _save();
  }

  Future<bool> toggleDoneToday(HifzTaskKind kind) async {
    final myVersion = ++_mutationVersion;
    if (_needsAtlasForRollover) {
      await MushafProvider.instance.ensureAtlas();
      if (_mutationVersion != myVersion) return false;
    }
    final rolled = rollOverIfNeeded();
    final today = todayKey;
    final current = taskOf(kind);
    if (!current.enabled ||
        (!MushafProvider.instance.hasAtlas &&
            _isPendingByPageRollover(current, today))) {
      if (rolled) {
        notifyListeners();
        await _save();
      }
      return false;
    }
    final wasDone = current.finished || current.isDoneOn(today);
    _setTask(
      kind,
      wasDone
          ? current.copyWith(clearDoneDate: true, finished: false)
          : current.copyWith(doneDate: today, finished: false),
    );
    _syncTodayActiveFlag();
    notifyListeners();
    await _save();
    return true;
  }

  /// Marks today's Recent Link (Sabqi) reviewed, recording mistake count and
  /// graduating older stabilized entries automatically.
  Future<void> toggleSabqiDoneToday({int mistakes = 0}) async {
    if (_sabqi.isEmpty) return;
    _mutationVersion++;
    final today = todayKey;
    final wasDone = isSabqiDoneToday;
    for (int i = 0; i < _sabqi.length; i++) {
      final e = _sabqi[i];
      if (wasDone) {
        _sabqi[i] = e.copyWith(clearLastDoneDate: true);
      } else {
        final isClean = mistakes <= 1;
        _sabqi[i] = e.copyWith(
          lastDoneDate: today,
          lastMistakes: mistakes,
          cleanCount: isClean ? e.cleanCount + 1 : 0,
        );
      }
    }
    _syncTodayActiveFlag();
    notifyListeners();
    await _save();
  }

  /// Advances a task immediately by one portion so users never have to wait
  /// for the next local day or manually edit surah/ayah to keep moving.
  Future<bool> advanceNow(HifzTaskKind kind, {int mistakes = 0}) async {
    final myVersion = ++_mutationVersion;
    if (_needsAtlasForRollover ||
        (taskOf(kind).byPage &&
            !taskOf(kind).reverse &&
            !MushafProvider.instance.hasAtlas)) {
      await MushafProvider.instance.ensureAtlas();
      if (_mutationVersion != myVersion) return false;
    }
    final current = taskOf(kind);
    if (!current.enabled || current.finished) return false;
    if (current.byPage && !current.reverse && !MushafProvider.instance.hasAtlas) {
      return false;
    }

    final wasDoneToday = current.isDoneOn(todayKey);
    if (kind == HifzTaskKind.newHifz) {
      _recordSabqi(current.resolvePortion(), mistakes: mistakes);
    }
    final next = current.nextStart(kind);
    _setTask(
      kind,
      next == null
          ? current.copyWith(clearDoneDate: true, finished: true)
          : current.copyWith(
              surah: next.$1,
              startAyah: next.$2,
              clearDoneDate: true,
            ),
    );
    if (!wasDoneToday) {
      _syncTodayActiveFlag();
    }
    notifyListeners();
    await _save();
    return true;
  }

  /// Toggles whether [juz] (`1..30`) is marked as memorized for Manzil revision.
  Future<void> toggleMemorizedJuz(int juz) async {
    final j = juz.clamp(1, 30);
    _mutationVersion++;
    if (_manzil.containsKey(j)) {
      _manzil.remove(j);
    } else {
      _manzil[j] = JuzReviewState(juz: j);
    }
    _syncTodayActiveFlag();
    notifyListeners();
    await _save();
  }

  /// Replaces the memorized Juz set (e.g. quick All-30 or Clear actions).
  Future<void> setMemorizedJuzs(Iterable<int> juzs) async {
    _mutationVersion++;
    final nextSet = juzs.map((j) => j.clamp(1, 30)).toSet();
    _manzil.removeWhere((k, _) => !nextSet.contains(k));
    for (final j in nextSet) {
      _manzil.putIfAbsent(j, () => JuzReviewState(juz: j));
    }
    _syncTodayActiveFlag();
    notifyListeners();
    await _save();
  }

  /// Records a completed adaptive Manzil review for [juz] with [mistakes].
  Future<void> completeManzilJuz(int juz, {int mistakes = 0}) async {
    final j = juz.clamp(1, 30);
    _mutationVersion++;
    final current = _manzil[j] ?? JuzReviewState(juz: j);
    _manzil[j] = current.recordReview(
      todayKey: todayKey,
      mistakes: mistakes,
    );
    _syncTodayActiveFlag();
    notifyListeners();
    await _save();
  }

  void _syncTodayActiveFlag() {
    final today = todayKey;
    if (completedTodayCount > 0 || isSabqiDoneToday || isManzilDoneToday) {
      _activeDays.add(today);
    } else {
      _activeDays.remove(today);
    }
    if (_activeDays.length > _maxHistoryDays) {
      final sorted = _activeDays.toList()..sort();
      for (int i = 0; i < sorted.length - _maxHistoryDays; i++) {
        _activeDays.remove(sorted[i]);
      }
    }
  }

  Future<void> _save() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _prefsKey,
        jsonEncode({
          'new': _newHifz.toJson(),
          'rev': _revision.toJson(),
          if (_sabqi.isNotEmpty)
            'sabqi': _sabqi.map((e) => e.toJson()).toList(),
          if (_manzil.isNotEmpty)
            'manzil': (_manzil.values.toList()..sort((a, b) => a.juz.compareTo(b.juz)))
                .map((e) => e.toJson())
                .toList(),
          'days': _activeDays.toList(),
        }),
      );
    } catch (_) {}
  }
}
