import 'dart:async';

import 'package:flutter/foundation.dart';

import '../core/app_state.dart';
import '../core/mistake_log.dart';
import '../core/quran_coordinate.dart';
import '../engine/recitation_engine.dart' show WordJudged;
import 'hifz_looper.dart';
import 'hifz_plan.dart';

enum HifzSessionKind { newHifz, sabqi, revision, weakDrill }

/// Lightweight active Hifz session living on top of the Mushaf / Verse view.
///
/// Observes recitation verdicts read-only, tracks progress across the target
/// portion, auto-manages Hide Verses (restoring the user's prior blur setting
/// on exit), and surfaces weak ayahs from [MistakeLog] on completion.
class HifzSession extends ChangeNotifier {
  HifzSession._();
  static final HifzSession instance = HifzSession._();

  HifzSessionKind? _kind;
  HifzPortion? _portion;
  int? _manzilJuz;
  List<(int surah, int ayah)> _targetAyahs = const [];
  final Set<int> _targetKeys = <int>{};
  final Set<int> _coveredKeys = <int>{};

  bool _testMode = false;
  bool? _prevBlurMode;
  bool _isCompleted = false;
  int _mistakeCount = 0;
  List<(int surah, int ayah)> _mistakeAyahs = const [];

  bool get isActive => _kind != null && _portion != null;
  HifzSessionKind? get kind => _kind;
  HifzPortion? get portion => _portion;
  int? get manzilJuz => _manzilJuz;
  bool get isTestMode => _testMode;
  bool get isCompleted => _isCompleted;
  int get totalAyahs => _targetAyahs.length;
  int get coveredCount => _coveredKeys.length;
  double get progress =>
      totalAyahs == 0 ? 0 : (coveredCount / totalAyahs).clamp(0.0, 1.0);
  int get mistakeCount => _mistakeCount;
  List<(int surah, int ayah)> get mistakeAyahs =>
      List<(int, int)>.unmodifiable(_mistakeAyahs);

  /// Starts a guided Hifz session scoped to [portion].
  void start({
    required HifzSessionKind kind,
    required HifzPortion portion,
    bool testMode = false,
    int? manzilJuz,
  }) {
    unawaited(HifzLooper.instance.stop());
    final app = AppState.instance;
    if (!isActive) {
      _prevBlurMode = app.isBlurMode;
    }
    _kind = kind;
    _portion = portion;
    _manzilJuz = manzilJuz;
    _targetAyahs = portion.ayahs;
    _targetKeys
      ..clear()
      ..addAll(
        _targetAyahs.map((a) => QuranCoordinate.packAyahKey(a.$1, a.$2)),
      );
    _coveredKeys.clear();
    _isCompleted = false;
    _mistakeCount = 0;
    _mistakeAyahs = const [];
    _testMode = testMode;

    if (testMode && !app.isBlurMode) {
      app.toggleBlurMode();
    } else if (!testMode && app.isBlurMode && _prevBlurMode == false) {
      app.toggleBlurMode();
    }
    notifyListeners();
  }

  /// Toggles Hide Verses (Ghayban test mode) inside the active session.
  void toggleTestMode() {
    if (!isActive) return;
    _testMode = !_testMode;
    final app = AppState.instance;
    if (_testMode != app.isBlurMode) {
      app.toggleBlurMode();
    }
    notifyListeners();
  }

  /// Read-only hook called from [RecitationOrchestrator._onWordVerdict].
  void onWordVerdict(WordJudged e, int wordCount) {
    if (!isActive || _isCompleted) return;
    final key = QuranCoordinate.packAyahKey(e.surah, e.ayah);
    if (!_targetKeys.contains(key)) return;

    final bool ayahDone = wordCount > 0 && e.wordInAyah >= wordCount - 1;
    var changed = false;
    if (ayahDone && _coveredKeys.add(key)) {
      changed = true;
    }

    final portion = _portion!;
    if (ayahDone && e.surah == portion.endSurah && e.ayah == portion.endAyah) {
      _captureMistakesAndComplete();
      return;
    }
    if (changed) notifyListeners();
  }

  /// Always-available manual completion escape (for noisy rooms, Sheikh
  /// recitations, or offline practice).
  void finishNow() {
    if (!isActive) return;
    _captureMistakesAndComplete();
  }

  void _captureMistakesAndComplete() {
    unawaited(HifzLooper.instance.stop());
    final byAyah = MistakeLog.instance.byAyah();
    final weak = <(int, int)>[];
    var total = 0;
    for (final group in byAyah) {
      if (group.isEmpty) continue;
      final first = group.first.word;
      final key = QuranCoordinate.packAyahKey(first.surah, first.ayah);
      if (!_targetKeys.contains(key)) continue;
      weak.add((first.surah, first.ayah));
      total += group.length;
    }
    _mistakeAyahs = weak;
    _mistakeCount = total;
    _isCompleted = true;
    notifyListeners();
  }

  /// Starts a focused drill session covering only the mistake ayahs from the
  /// just-finished take. Returns the starting `(surah, ayah)` to jump to.
  (int surah, int ayah)? startWeakAyahDrill() {
    if (_mistakeAyahs.isEmpty) return null;
    final first = _mistakeAyahs.first;
    final last = _mistakeAyahs.last;
    final drillPortion = HifzPortion(
      startSurah: first.$1,
      startAyah: first.$2,
      endSurah: last.$1,
      endAyah: last.$2,
      reverse: _portion?.reverse ?? false,
    );
    MistakeLog.instance.clear();
    start(
      kind: HifzSessionKind.weakDrill,
      portion: drillPortion,
      testMode: true,
    );
    return first;
  }

  /// Marks the active session's underlying plan track done and closes the bar.
  Future<void> markDoneAndClose({bool advanceNext = false}) async {
    final k = _kind;
    final juz = _manzilJuz;
    final mistakes = _mistakeCount;
    final plan = HifzPlanController.instance;
    switch (k) {
      case HifzSessionKind.newHifz:
        if (advanceNext) {
          await plan.advanceNow(HifzTaskKind.newHifz, mistakes: mistakes);
        } else if (!plan.newHifz.isDoneOn(plan.todayKey)) {
          await plan.toggleDoneToday(HifzTaskKind.newHifz);
        }
      case HifzSessionKind.sabqi:
        if (!plan.isSabqiDoneToday) {
          await plan.toggleSabqiDoneToday(mistakes: mistakes);
        }
      case HifzSessionKind.revision:
        if (juz != null) {
          await plan.completeManzilJuz(juz, mistakes: mistakes);
        } else if (advanceNext) {
          await plan.advanceNow(HifzTaskKind.revision, mistakes: mistakes);
        } else if (!plan.revision.isDoneOn(plan.todayKey)) {
          await plan.toggleDoneToday(HifzTaskKind.revision);
        }
      case HifzSessionKind.weakDrill:
      case null:
        break;
    }
    end();
  }

  /// Ends the active session and restores the user's prior Hide Verses state.
  void end({bool restoreBlur = true}) {
    unawaited(HifzLooper.instance.stop());
    if (!isActive) return;
    final prev = _prevBlurMode;
    _kind = null;
    _portion = null;
    _manzilJuz = null;
    _targetAyahs = const [];
    _targetKeys.clear();
    _coveredKeys.clear();
    _isCompleted = false;
    _mistakeCount = 0;
    _mistakeAyahs = const [];
    _testMode = false;
    _prevBlurMode = null;

    if (restoreBlur && prev != null && AppState.instance.isBlurMode != prev) {
      AppState.instance.toggleBlurMode();
    }
    notifyListeners();
  }

  @visibleForTesting
  void resetForTest() {
    _kind = null;
    _portion = null;
    _manzilJuz = null;
    _targetAyahs = const [];
    _targetKeys.clear();
    _coveredKeys.clear();
    _isCompleted = false;
    _mistakeCount = 0;
    _mistakeAyahs = const [];
    _testMode = false;
    _prevBlurMode = null;
    notifyListeners();
  }
}
