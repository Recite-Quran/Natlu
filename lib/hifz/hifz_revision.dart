import 'dart:math' as math;

import 'hifz_plan.dart';

/// Strength tier for a memorized Juz in adaptive Manzil scheduling.
enum JuzStrength { unmemorized, strong, due, weak }

/// Canonical Madani Mushaf (604-page) boundaries for each of the 30 Juz.
class HifzJuz {
  final int number;
  final int startSurah;
  final int startAyah;
  final int endSurah;
  final int endAyah;
  final int startPage;
  final int endPage;

  const HifzJuz({
    required this.number,
    required this.startSurah,
    required this.startAyah,
    required this.endSurah,
    required this.endAyah,
    required this.startPage,
    required this.endPage,
  });

  HifzPortion toPortion() => HifzPortion(
    startSurah: startSurah,
    startAyah: startAyah,
    endSurah: endSurah,
    endAyah: endAyah,
    startPage: startPage,
    endPage: endPage,
  );

  static const List<HifzJuz> all = <HifzJuz>[
    HifzJuz(number: 1, startSurah: 1, startAyah: 1, endSurah: 2, endAyah: 141, startPage: 1, endPage: 21),
    HifzJuz(number: 2, startSurah: 2, startAyah: 142, endSurah: 2, endAyah: 252, startPage: 22, endPage: 41),
    HifzJuz(number: 3, startSurah: 2, startAyah: 253, endSurah: 3, endAyah: 92, startPage: 42, endPage: 61),
    HifzJuz(number: 4, startSurah: 3, startAyah: 93, endSurah: 4, endAyah: 23, startPage: 62, endPage: 81),
    HifzJuz(number: 5, startSurah: 4, startAyah: 24, endSurah: 4, endAyah: 147, startPage: 82, endPage: 101),
    HifzJuz(number: 6, startSurah: 4, startAyah: 148, endSurah: 5, endAyah: 81, startPage: 102, endPage: 121),
    HifzJuz(number: 7, startSurah: 5, startAyah: 82, endSurah: 6, endAyah: 110, startPage: 122, endPage: 141),
    HifzJuz(number: 8, startSurah: 6, startAyah: 111, endSurah: 7, endAyah: 87, startPage: 142, endPage: 161),
    HifzJuz(number: 9, startSurah: 7, startAyah: 88, endSurah: 8, endAyah: 40, startPage: 162, endPage: 181),
    HifzJuz(number: 10, startSurah: 8, startAyah: 41, endSurah: 9, endAyah: 92, startPage: 182, endPage: 201),
    HifzJuz(number: 11, startSurah: 9, startAyah: 93, endSurah: 11, endAyah: 5, startPage: 202, endPage: 221),
    HifzJuz(number: 12, startSurah: 11, startAyah: 6, endSurah: 12, endAyah: 52, startPage: 222, endPage: 241),
    HifzJuz(number: 13, startSurah: 12, startAyah: 53, endSurah: 14, endAyah: 52, startPage: 242, endPage: 261),
    HifzJuz(number: 14, startSurah: 15, startAyah: 1, endSurah: 16, endAyah: 128, startPage: 262, endPage: 281),
    HifzJuz(number: 15, startSurah: 17, startAyah: 1, endSurah: 18, endAyah: 74, startPage: 282, endPage: 301),
    HifzJuz(number: 16, startSurah: 18, startAyah: 75, endSurah: 20, endAyah: 135, startPage: 302, endPage: 321),
    HifzJuz(number: 17, startSurah: 21, startAyah: 1, endSurah: 22, endAyah: 78, startPage: 322, endPage: 341),
    HifzJuz(number: 18, startSurah: 23, startAyah: 1, endSurah: 25, endAyah: 20, startPage: 342, endPage: 361),
    HifzJuz(number: 19, startSurah: 25, startAyah: 21, endSurah: 27, endAyah: 55, startPage: 362, endPage: 381),
    HifzJuz(number: 20, startSurah: 27, startAyah: 56, endSurah: 29, endAyah: 45, startPage: 382, endPage: 401),
    HifzJuz(number: 21, startSurah: 29, startAyah: 46, endSurah: 33, endAyah: 30, startPage: 402, endPage: 421),
    HifzJuz(number: 22, startSurah: 33, startAyah: 31, endSurah: 36, endAyah: 27, startPage: 422, endPage: 441),
    HifzJuz(number: 23, startSurah: 36, startAyah: 28, endSurah: 39, endAyah: 31, startPage: 442, endPage: 461),
    HifzJuz(number: 24, startSurah: 39, startAyah: 32, endSurah: 41, endAyah: 46, startPage: 462, endPage: 481),
    HifzJuz(number: 25, startSurah: 41, startAyah: 47, endSurah: 45, endAyah: 37, startPage: 482, endPage: 501),
    HifzJuz(number: 26, startSurah: 46, startAyah: 1, endSurah: 51, endAyah: 30, startPage: 502, endPage: 521),
    HifzJuz(number: 27, startSurah: 51, startAyah: 31, endSurah: 57, endAyah: 29, startPage: 522, endPage: 541),
    HifzJuz(number: 28, startSurah: 58, startAyah: 1, endSurah: 66, endAyah: 12, startPage: 542, endPage: 561),
    HifzJuz(number: 29, startSurah: 67, startAyah: 1, endSurah: 77, endAyah: 50, startPage: 562, endPage: 581),
    HifzJuz(number: 30, startSurah: 78, startAyah: 1, endSurah: 114, endAyah: 6, startPage: 582, endPage: 604),
  ];

  static HifzJuz of(int juz) => all[juz.clamp(1, 30) - 1];
}

/// Persisted adaptive Manzil review record for one memorized Juz (`1..30`).
class JuzReviewState {
  static const int maxIntervalDays = 30;

  final int juz;
  final String? lastReviewedDate;
  final int intervalDays;
  final int lastMistakes;
  final int reviews;

  const JuzReviewState({
    required this.juz,
    this.lastReviewedDate,
    this.intervalDays = 3,
    this.lastMistakes = 0,
    this.reviews = 0,
  });

  bool isReviewedOn(String dateKey) => lastReviewedDate == dateKey;

  /// Days elapsed since [lastReviewedDate], or `999` if never reviewed yet.
  int daysSince(DateTime today) {
    final raw = lastReviewedDate;
    if (raw == null) return 999;
    final parsed = _parseDateKey(raw);
    if (parsed == null) return 999;
    final todayDay = DateTime(today.year, today.month, today.day);
    return math.max(0, todayDay.difference(parsed).inDays);
  }

  JuzStrength strengthOn(DateTime today) {
    final elapsed = daysSince(today);
    if (lastMistakes >= 3 || elapsed >= maxIntervalDays) {
      return JuzStrength.weak;
    }
    if (elapsed >= intervalDays) {
      return JuzStrength.due;
    }
    return JuzStrength.strong;
  }

  /// Records a completed review with [mistakes] and computes the next interval
  /// capped at [maxIntervalDays] (30 days).
  ///
  /// - `0` mistakes (Strong): doubles interval (`3..30` days)
  /// - `1–2` mistakes (Good): adds `+2` days (`2..30` days)
  /// - `3+` mistakes (Needs Work): resets interval to `1` day
  JuzReviewState recordReview({
    required String todayKey,
    required int mistakes,
  }) {
    final int nextInterval;
    if (mistakes <= 0) {
      nextInterval = math.max(3, intervalDays * 2).clamp(3, maxIntervalDays);
    } else if (mistakes <= 2) {
      nextInterval = (intervalDays + 2).clamp(2, maxIntervalDays);
    } else {
      nextInterval = 1;
    }
    return JuzReviewState(
      juz: juz,
      lastReviewedDate: todayKey,
      intervalDays: nextInterval,
      lastMistakes: mistakes.clamp(0, 999),
      reviews: (reviews + 1).clamp(0, 9999),
    );
  }

  Map<String, dynamic> toJson() => {
    'j': juz,
    if (lastReviewedDate != null) 'd': lastReviewedDate,
    'i': intervalDays,
    if (lastMistakes > 0) 'm': lastMistakes,
    if (reviews > 0) 'n': reviews,
  };

  factory JuzReviewState.fromJson(Map<String, dynamic> json) => JuzReviewState(
    juz: ((json['j'] as num?)?.toInt() ?? 1).clamp(1, 30),
    lastReviewedDate: json['d'] as String?,
    intervalDays: ((json['i'] as num?)?.toInt() ?? 3).clamp(1, maxIntervalDays),
    lastMistakes: ((json['m'] as num?)?.toInt() ?? 0).clamp(0, 999),
    reviews: ((json['n'] as num?)?.toInt() ?? 0).clamp(0, 9999),
  );

  static DateTime? _parseDateKey(String key) {
    final parts = key.split('-');
    if (parts.length != 3) return null;
    final y = int.tryParse(parts[0]);
    final m = int.tryParse(parts[1]);
    final d = int.tryParse(parts[2]);
    if (y == null || m == null || d == null) return null;
    return DateTime(y, m, d);
  }
}

/// Adaptive Manzil scheduler with a 30-day interval cap and 70/30
/// anti-starvation split (70% weakest/most-overdue + 30% oldest-unreviewed).
class HifzManzilScheduler {
  const HifzManzilScheduler._();

  /// Picks up to [limit] memorized Juzs to review today.
  ///
  /// Excludes Juzs already reviewed today unless [includeReviewedToday] is true.
  /// Any Juz at or past the 30-day ceiling is guaranteed top priority so older
  /// portions can never starve behind repeatedly missed weak Juzs.
  static List<JuzReviewState> pickDue(
    Iterable<JuzReviewState> states, {
    DateTime? now,
    int limit = 3,
    bool includeReviewedToday = false,
  }) {
    if (limit <= 0) return const [];
    final today = now ?? DateTime.now();
    final todayKey = HifzPlanController.dateKey(today);

    final candidates = states
        .where((s) => includeReviewedToday || !s.isReviewedOn(todayKey))
        .toList();
    if (candidates.isEmpty) return const [];
    if (candidates.length <= limit) {
      candidates.sort((a, b) => _compareUrgency(a, b, today));
      return candidates;
    }

    // 70% weakest/most-overdue + 30% oldest-unreviewed anti-starvation split.
    final int weakSlots = limit == 1
        ? 1
        : math.max(1, (limit * 0.7).round()).clamp(1, limit - 1);
    final int oldestSlots = limit - weakSlots;

    final byUrgency = List<JuzReviewState>.of(candidates)
      ..sort((a, b) => _compareUrgency(a, b, today));
    final byOldest = List<JuzReviewState>.of(candidates)
      ..sort((a, b) => _compareOldest(a, b, today));

    // When limit == 1, if any Juz has hit the 30-day anti-starvation ceiling
    // (or was never reviewed), prioritize the oldest unreviewed Juz directly.
    if (limit == 1) {
      final oldest = byOldest.first;
      if (oldest.daysSince(today) >= JuzReviewState.maxIntervalDays) {
        return [oldest];
      }
      return [byUrgency.first];
    }

    final picked = <JuzReviewState>[];
    final pickedJuzs = <int>{};

    for (final s in byUrgency) {
      if (picked.length >= weakSlots) break;
      if (pickedJuzs.add(s.juz)) picked.add(s);
    }
    for (final s in byOldest) {
      if (picked.length >= weakSlots + oldestSlots) break;
      if (pickedJuzs.add(s.juz)) picked.add(s);
    }
    for (final s in byUrgency) {
      if (picked.length >= limit) break;
      if (pickedJuzs.add(s.juz)) picked.add(s);
    }
    return picked;
  }

  static double _urgencyScore(JuzReviewState s, DateTime today) {
    final elapsed = s.daysSince(today);
    final overdueRatio = elapsed / math.max(1, s.intervalDays);
    final mistakeBoost = s.lastMistakes >= 3
        ? 2.0
        : (s.lastMistakes > 0 ? 0.5 : 0.0);
    return overdueRatio + mistakeBoost;
  }

  static int _compareUrgency(
    JuzReviewState a,
    JuzReviewState b,
    DateTime today,
  ) {
    final cmp = _urgencyScore(b, today).compareTo(_urgencyScore(a, today));
    if (cmp != 0) return cmp;
    return _compareOldest(a, b, today);
  }

  static int _compareOldest(
    JuzReviewState a,
    JuzReviewState b,
    DateTime today,
  ) {
    final cmp = b.daysSince(today).compareTo(a.daysSince(today));
    if (cmp != 0) return cmp;
    return a.juz.compareTo(b.juz);
  }
}
