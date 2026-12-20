import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Every one-time contextual tutorial in Natlu, tracked in one place.
enum CoachTipId {
  /// Phase 1: Main opening 3-step coach mark (Recite · Play Ayah/Word · Meeting).
  openingTour,

  /// Phase 2: Shown once on first Recite tap (explains Tajweed & Hide/Blur tools).
  recordingTools,

  /// Phase 2: Shown once the first time a yellow Tajweed word appears.
  yellowTajweedWord,

  /// Phase 2: Shown once inside the Meeting Entry sheet.
  meetingEntry,

  /// Phase 2: Shown once inside a live Meeting session sheet.
  meetingRoom,

  /// Phase 2: Shown once inside the Surah Picker (explains Voice Search).
  surahVoiceSearch,
}

/// Centralized, zero-spaghetti onboarding & contextual tutorial coordinator.
///
/// Enforces:
/// 1. Single source of truth for persistence (`natlu_coach_v3_<id>`).
/// 2. Single-slot lock on the main Mushaf screen (max 1 active tip at a time).
/// 3. Action-driven completion: performing an action marks its tip seen silently.
class OnboardingCoach extends ChangeNotifier {
  OnboardingCoach._();
  static final OnboardingCoach instance = OnboardingCoach._();

  static const String _kPrefix = 'natlu_coach_v3_';

  final Set<CoachTipId> _seen = <CoachTipId>{};
  bool _loaded = false;
  Future<void>? _loadFuture;

  /// Currently active floating tip on the main Mushaf screen (single-slot lock).
  CoachTipId? _activeMainTip;
  CoachTipId? get activeMainTip => _activeMainTip;

  bool get isLoaded => _loaded;

  Future<void> ensureLoaded() {
    if (_loaded) return Future<void>.value();
    return _loadFuture ??= _loadInternal();
  }

  Future<void> _loadInternal() async {
    final prefs = await SharedPreferences.getInstance();
    for (final id in CoachTipId.values) {
      if (prefs.getBool('$_kPrefix${id.name}') ?? false) {
        _seen.add(id);
      }
    }
    // Respect legacy completion keys so existing users are not re-spammed.
    if ((prefs.getBool('natlu_coach_v2_seen') ?? false) ||
        ((prefs.getBool('natlu_dock_legend_seen') ?? false) &&
            (prefs.getBool('natlu_mushaf_hint_seen') ?? false))) {
      _seen.add(CoachTipId.openingTour);
    }
    if (prefs.getBool('has_seen_meeting_tutorial_v2') ?? false) {
      _seen.add(CoachTipId.meetingEntry);
    }
    _loaded = true;
    notifyListeners();
  }

  bool isSeen(CoachTipId id) => _seen.contains(id);

  /// Marks [id] as completed (either dismissed or performed naturally).
  Future<void> markSeen(CoachTipId id) async {
    final bool added = _seen.add(id);
    final bool cleared = _activeMainTip == id;
    if (cleared) {
      _activeMainTip = null;
    }
    if (added || cleared) {
      notifyListeners();
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('$_kPrefix${id.name}', true);
    if (id == CoachTipId.openingTour) {
      await prefs.setBool('natlu_coach_v2_seen', true);
      await prefs.setBool('natlu_dock_legend_seen', true);
      await prefs.setBool('natlu_mushaf_hint_seen', true);
    } else if (id == CoachTipId.meetingEntry) {
      await prefs.setBool('has_seen_meeting_tutorial_v2', true);
      await prefs.setBool('has_seen_maglis_explanation', true);
    }
  }

  /// Requests showing a main-screen floating tip.
  /// Ignored if already seen or if another main-screen tip is currently active.
  Future<void> requestMainTip(
    CoachTipId id, {
    bool replaceOpeningTour = false,
  }) async {
    await ensureLoaded();
    if (_seen.contains(id)) return;
    if (_activeMainTip != null) {
      if (replaceOpeningTour && _activeMainTip == CoachTipId.openingTour) {
        _activeMainTip = id;
        notifyListeners();
      }
      return;
    }
    _activeMainTip = id;
    notifyListeners();
  }

  /// Dismisses the currently visible main-screen tip.
  void dismissActiveMainTip({bool markAsSeen = true}) {
    final current = _activeMainTip;
    if (current == null) return;
    _activeMainTip = null;
    if (markAsSeen) {
      _seen.add(current);
      SharedPreferences.getInstance().then((prefs) {
        prefs.setBool('$_kPrefix${current.name}', true);
        if (current == CoachTipId.openingTour) {
          prefs.setBool('natlu_coach_v2_seen', true);
        }
      });
    }
    notifyListeners();
  }

  /// Resets all tutorial flags (useful for settings reset or testing).
  Future<void> resetAll() async {
    _seen.clear();
    _activeMainTip = null;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    for (final id in CoachTipId.values) {
      await prefs.remove('$_kPrefix${id.name}');
    }
    await prefs.remove('natlu_coach_v2_seen');
    await prefs.remove('natlu_dock_legend_seen');
    await prefs.remove('natlu_mushaf_hint_seen');
    await prefs.remove('has_seen_meeting_tutorial_v2');
    await prefs.remove('has_seen_maglis_explanation');
  }
}
