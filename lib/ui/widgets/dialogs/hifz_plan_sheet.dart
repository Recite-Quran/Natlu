import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/app_state.dart';
import '../../../l10n/l10n.dart';
import '../../../mushaf/mushaf_provider.dart';
import '../../design/ui_style.dart';
import 'dialog_base.dart';
import 'surah_picker_sheet.dart';

enum HifzTaskKind { newHifz, revision }

/// Resolved daily reading span (supports cross-surah and page-aligned ranges).
class HifzPortion {
  final int startSurah;
  final int startAyah;
  final int endSurah;
  final int endAyah;
  final int? startPage;
  final int? endPage;

  const HifzPortion({
    required this.startSurah,
    required this.startAyah,
    required this.endSurah,
    required this.endAyah,
    this.startPage,
    this.endPage,
  });

  bool get isSameSurah => startSurah == endSurah;
  bool get isSingleAyah => isSameSurah && startAyah == endAyah;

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

/// Configuration and today's completion state for one daily track.
class HifzTask {
  final bool enabled;
  final int surah;
  final int startAyah;
  final int count;
  final bool byPage;
  final String? doneDate;
  final bool finished;

  const HifzTask({
    this.enabled = false,
    this.surah = 1,
    this.startAyah = 1,
    this.count = 5,
    this.byPage = false,
    this.doneDate,
    this.finished = false,
  });

  HifzTask copyWith({
    bool? enabled,
    int? surah,
    int? startAyah,
    int? count,
    bool? byPage,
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
  );

  /// Start coordinate for the next day's portion, or null if the plan ended.
  (int surah, int ayah)? nextStart(HifzTaskKind kind) {
    final portion = resolvePortion();
    if (byPage && MushafProvider.instance.hasAtlas && portion.endPage != null) {
      if (portion.endPage! < QuranMetadata.maxPage) {
        final next = MushafProvider.instance.getFirstAyahOnPage(
          portion.endPage! + 1,
        );
        if (next != null) return next;
      } else {
        return kind == HifzTaskKind.revision ? (1, 1) : null;
      }
    }
    return QuranMetadata.getNextAyah(portion.endSurah, portion.endAyah) ??
        (kind == HifzTaskKind.revision ? (1, 1) : null);
  }

  Map<String, dynamic> toJson() => {
    'e': enabled,
    's': surah,
    'a': startAyah,
    'c': count,
    'p': byPage,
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
}) {
  final s = QuranMetadata.clampSurah(surah);
  final a = startAyah.clamp(1, QuranMetadata.getAyahCount(s));
  final mushaf = MushafProvider.instance;

  if (byPage && mushaf.hasAtlas) {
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
        );
      }
    }
  }

  final steps = (byPage ? count * 10 : count) - 1;
  var endS = s, endA = a;
  for (int i = 0; i < steps; i++) {
    final next = QuranMetadata.getNextAyah(endS, endA);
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
  );
}

/// Persisted local controller for Today's Hifz (single SharedPreferences key).
class HifzPlanController extends ChangeNotifier {
  HifzPlanController._();
  static final HifzPlanController instance = HifzPlanController._();

  static const _prefsKey = 'hifz_plan_v1';
  static const _maxHistoryDays = 365;

  HifzTask _newHifz = const HifzTask(surah: 1, startAyah: 1, count: 5);
  HifzTask _revision = const HifzTask(surah: 78, startAyah: 1, count: 10);
  final Set<String> _activeDays = <String>{};

  bool _loaded = false;
  int _mutationVersion = 0;
  Future<void>? _loading;

  bool get isLoaded => _loaded;
  HifzTask get newHifz => _newHifz;
  HifzTask get revision => _revision;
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

  @visibleForTesting
  Future<void> resetForTest() async {
    _newHifz = const HifzTask(surah: 1, startAyah: 1, count: 5);
    _revision = const HifzTask(surah: 78, startAyah: 1, count: 10);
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
      // Only load an already-extracted atlas so List mode on a fresh install
      // never unpacks pages.tar.xz speculatively.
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

  /// Advances any task completed on a previous local day by exactly one
  /// portion so missed days never skip unrecited verses.
  ///
  /// For `byPage` tasks, waits until the Mushaf atlas is loaded rather than
  /// shifting the saved pointer with the approximate `count * 10` preview.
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
      if (task.byPage && !MushafProvider.instance.hasAtlas) {
        return task;
      }
      changed = true;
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

  Future<void> saveTask(HifzTaskKind kind, HifzTask task) async {
    _mutationVersion++;
    final prev = taskOf(kind);
    final moved =
        !prev.enabled ||
        prev.surah != task.surah ||
        prev.startAyah != task.startAyah;
    // Keep today's completion & streak intact when only adjusting daily pace.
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
    _syncTodayActiveFlag();
    notifyListeners();
    await _save();
  }

  Future<void> toggleDoneToday(HifzTaskKind kind) async {
    final myVersion = ++_mutationVersion;
    if (_needsAtlasForRollover) {
      await MushafProvider.instance.ensureAtlas();
      if (_mutationVersion != myVersion) return;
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
      return;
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
  }

  void _syncTodayActiveFlag() {
    final today = todayKey;
    if (completedTodayCount > 0) {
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
          'days': _activeDays.toList(),
        }),
      );
    } catch (_) {}
  }
}

/// Minimal daily Hifz & Revision plan sheet matching Natlu's design system.
class HifzPlanSheet extends StatefulWidget {
  final void Function(int surah, {int? ayah}) onPick;

  const HifzPlanSheet({super.key, required this.onPick});

  static Future<void> show(
    BuildContext context, {
    required void Function(int surah, {int? ayah}) onPick,
  }) => AppSheets.show<void>(
    context,
    constraints: const BoxConstraints(maxWidth: 520),
    builder: (_) => HifzPlanSheet(onPick: onPick),
  );

  @override
  State<HifzPlanSheet> createState() => _HifzPlanSheetState();
}

class _HifzPlanSheetState extends State<HifzPlanSheet> {
  final _ctrl = HifzPlanController.instance;
  final _ayahCtrl = TextEditingController(text: '1');
  final _countCtrl = TextEditingController(text: '5');

  HifzTaskKind? _editingKind;
  bool _pickingSurah = false;
  int _draftSurah = 1;
  int _draftAyah = 1;
  int _draftCount = 5;
  bool _draftByPage = false;

  @override
  void initState() {
    super.initState();
    unawaited(_ctrl.ensureLoaded());
  }

  @override
  void dispose() {
    _ayahCtrl.dispose();
    _countCtrl.dispose();
    super.dispose();
  }

  int get _maxAyah => QuranMetadata.getAyahCount(_draftSurah);
  int get _maxCount => _draftByPage ? 20 : 100;

  void _openEditor(HifzTaskKind kind) {
    final existing = _ctrl.taskOf(kind);
    final app = AppState.instance;
    final s = existing.enabled
        ? existing.surah
        : (kind == HifzTaskKind.newHifz ? app.lastSurah : 78);
    final a = existing.enabled
        ? existing.startAyah
        : (kind == HifzTaskKind.newHifz
              ? app.lastAyah.clamp(1, QuranMetadata.getAyahCount(s))
              : 1);
    final c = existing.enabled
        ? existing.count
        : (kind == HifzTaskKind.newHifz ? 5 : 10);
    setState(() {
      _editingKind = kind;
      _pickingSurah = false;
      _draftSurah = s;
      _draftAyah = a;
      _draftCount = c;
      _draftByPage = existing.enabled && existing.byPage;
      _ayahCtrl.text = '$a';
      _countCtrl.text = '$c';
    });
  }

  void _back() {
    FocusScope.of(context).unfocus();
    setState(() {
      if (_pickingSurah) {
        _pickingSurah = false;
      } else {
        _editingKind = null;
      }
    });
  }

  void _syncField(TextEditingController c, int value) {
    final text = '$value';
    if (c.text != text) {
      c.text = text;
      c.selection = TextSelection.collapsed(offset: text.length);
    }
  }

  void _setDraftAyah(int v) => setState(() {
    _draftAyah = v.clamp(1, _maxAyah);
    _syncField(_ayahCtrl, _draftAyah);
  });

  void _setDraftCount(int v) => setState(() {
    _draftCount = v.clamp(1, _maxCount);
    _syncField(_countCtrl, _draftCount);
  });

  void _saveDraft() {
    final kind = _editingKind;
    if (kind == null) return;
    final a =
        int.tryParse(QuranTypography.toWesternDigits(_ayahCtrl.text.trim())) ??
        _draftAyah;
    final cnt =
        int.tryParse(QuranTypography.toWesternDigits(_countCtrl.text.trim())) ??
        _draftCount;
    unawaited(
      _ctrl.saveTask(
        kind,
        HifzTask(
          enabled: true,
          surah: _draftSurah,
          startAyah: a.clamp(1, _maxAyah),
          count: cnt.clamp(1, _maxCount),
          byPage: _draftByPage,
        ),
      ),
    );
    _back();
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: _editingKind == null && !_pickingSurah,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _back();
      },
      child: AppBottomSheet(
        maxHeightFactor: _pickingSurah ? 0.72 : 0.78,
        isFixed: _pickingSurah,
        extraListenable: _ctrl,
        headerBuilder: (context, c, isDark) {
          final l10n = context.l10n;
          final title = _pickingSurah
              ? l10n.dockSelectSurah
              : switch (_editingKind) {
                  HifzTaskKind.newHifz => l10n.hifzNew,
                  HifzTaskKind.revision => l10n.hifzRevision,
                  null => l10n.hifzTitle,
                };
          if (_editingKind == null && !_pickingSurah) {
            return AppSheetHeader(title: title);
          }
          return AppSheetHeader(
            leading: AppSheetIconButton(
              icon: Icons.arrow_back_rounded,
              tooltip: l10n.communityBack,
              onPressed: _back,
            ),
            title: title,
          );
        },
        builder: (context, c, isDark) {
          if (_pickingSurah) {
            // Reuses the app's exact SurahBrowser (no duplicated search/list).
            return SurahBrowser(
              current: _draftSurah,
              showLayoutToggle: false,
              initialScrollIndex: (_draftSurah - 1).clamp(0, 113),
              onPick: (s) {
                FocusScope.of(context).unfocus();
                setState(() {
                  _draftSurah = s;
                  _draftAyah = 1;
                  _ayahCtrl.text = '1';
                  _pickingSurah = false;
                });
              },
            );
          }
          if (_editingKind != null) return _buildEditor(context, c, isDark);
          return _buildOverview(context, c, isDark);
        },
      ),
    );
  }

  Widget _buildOverview(BuildContext context, ThemeColors c, bool isDark) {
    final l10n = context.l10n;
    final streak = _ctrl.streak;

    Widget row(HifzTaskKind kind) {
      final task = _ctrl.taskOf(kind);
      return _TaskRow(
        kind: kind,
        task: task,
        todayKey: _ctrl.todayKey,
        c: c,
        l10n: l10n,
        onToggleDone: () => _ctrl.toggleDoneToday(kind),
        onEdit: () => _openEditor(kind),
        onOpen: () => widget.onPick(task.surah, ayah: task.startAyah),
      );
    }

    return SingleChildScrollView(
      physics: const BouncingScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_ctrl.hasPlan && (_ctrl.isAllDoneToday || streak > 0))
            Padding(
              padding: const EdgeInsetsDirectional.only(start: 4, bottom: 10),
              child: Text(
                [
                  if (_ctrl.isAllDoneToday) l10n.hifzAllDone,
                  if (streak > 0) l10n.digits(l10n.hifzStreak(streak)),
                ].join(' · '),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: UiType.caption(c.textSecondary, size: 12.5),
              ),
            ),
          Material(
            color: UiFill.card(c, isDark),
            clipBehavior: Clip.antiAlias,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(UiRadius.card),
              side: BorderSide(color: UiFill.line(c, isDark)),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                row(HifzTaskKind.newHifz),
                const UiDivider(indent: 58, endIndent: 14),
                row(HifzTaskKind.revision),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _stepperRow({
    required String label,
    required TextEditingController controller,
    required int value,
    required int max,
    required ThemeColors c,
    required bool isDark,
    required ValueChanged<int> onStep,
    required ValueChanged<int> onTyped,
  }) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
    child: Row(
      children: [
        Expanded(
          child: Text(label, style: UiType.body(c.textSecondary, size: 14.5)),
        ),
        _NumberStepper(
          controller: controller,
          c: c,
          isDark: isDark,
          onDecrement: value > 1 ? () => onStep(value - 1) : null,
          onIncrement: value < max ? () => onStep(value + 1) : null,
          onChanged: (raw) {
            final v = int.tryParse(QuranTypography.toWesternDigits(raw));
            if (v != null && v >= 1) onTyped(v.clamp(1, max));
          },
        ),
      ],
    ),
  );

  Widget _buildEditor(BuildContext context, ThemeColors c, bool isDark) {
    final l10n = context.l10n;
    final kind = _editingKind!;
    final preview = resolveHifzPortion(
      surah: _draftSurah,
      startAyah: _draftAyah,
      count: _draftCount,
      byPage: _draftByPage,
    );
    final pageTag = preview.formatPages(l10n);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Flexible(
          child: SingleChildScrollView(
            physics: const BouncingScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(16, 2, 16, 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                AppSegmentedPillSelector(
                  labels: [l10n.hifzUnitAyahs, l10n.hifzUnitPages],
                  selected: _draftByPage ? 1 : 0,
                  c: c,
                  onSelected: (i) {
                    final byPage = i == 1;
                    if (byPage == _draftByPage) return;
                    setState(() {
                      _draftByPage = byPage;
                      _draftCount = byPage ? 1 : 5;
                      _countCtrl.text = '$_draftCount';
                    });
                  },
                ),
                const SizedBox(height: 12),
                Material(
                  color: UiFill.card(c, isDark),
                  clipBehavior: Clip.antiAlias,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(UiRadius.card),
                    side: BorderSide(color: UiFill.line(c, isDark)),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      InkWell(
                        onTap: () => setState(() => _pickingSurah = true),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 14,
                          ),
                          child: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  l10n.dockSurah,
                                  style: UiType.body(c.textSecondary, size: 14.5),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Flexible(
                                child: Text(
                                  l10n.surahName(_draftSurah),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  textAlign: TextAlign.end,
                                  style: UiType.rowTitle(c.text),
                                ),
                              ),
                              const SizedBox(width: 4),
                              const UiChevron(),
                            ],
                          ),
                        ),
                      ),
                      const UiDivider(indent: 14, endIndent: 14),
                      _stepperRow(
                        label: l10n.hifzFromAyah,
                        controller: _ayahCtrl,
                        value: _draftAyah,
                        max: _maxAyah,
                        c: c,
                        isDark: isDark,
                        onStep: _setDraftAyah,
                        onTyped: (v) => setState(() => _draftAyah = v),
                      ),
                      const UiDivider(indent: 14, endIndent: 14),
                      _stepperRow(
                        label: l10n.hifzPerDay,
                        controller: _countCtrl,
                        value: _draftCount,
                        max: _maxCount,
                        c: c,
                        isDark: isDark,
                        onStep: _setDraftCount,
                        onTyped: (v) => setState(() => _draftCount = v),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  [
                    l10n.hifzTodayLabel(preview.format(l10n)),
                    ?pageTag,
                  ].join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: UiType.caption(c.textSecondary, size: 12.5),
                ),
              ],
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
          child: Row(
            children: [
              if (_ctrl.taskOf(kind).enabled) ...[
                AppTextButton(
                  label: l10n.hifzRemove,
                  isDestructive: true,
                  onPressed: () {
                    unawaited(_ctrl.removeTask(kind));
                    _back();
                  },
                ),
                const SizedBox(width: 10),
              ],
              Expanded(child: AppButton(label: l10n.save, onPressed: _saveDraft)),
            ],
          ),
        ),
      ],
    );
  }
}

class _TaskRow extends StatelessWidget {
  final HifzTaskKind kind;
  final HifzTask task;
  final String todayKey;
  final ThemeColors c;
  final AppLocalizations l10n;
  final VoidCallback onToggleDone;
  final VoidCallback onEdit;
  final VoidCallback onOpen;

  const _TaskRow({
    required this.kind,
    required this.task,
    required this.todayKey,
    required this.c,
    required this.l10n,
    required this.onToggleDone,
    required this.onEdit,
    required this.onOpen,
  });

  @override
  Widget build(BuildContext context) {
    final isNew = kind == HifzTaskKind.newHifz;
    final title = isNew ? l10n.hifzNew : l10n.hifzRevision;

    if (!task.enabled) {
      return InkWell(
        onTap: onEdit,
        child: Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(16, 16, 14, 16),
          child: Row(
            children: [
              Icon(
                isNew ? Icons.auto_stories_outlined : Icons.history_rounded,
                size: 22,
                color: c.muted,
              ),
              const SizedBox(width: 18),
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: UiType.rowTitle(c.text),
                ),
              ),
              const SizedBox(width: 8),
              Icon(Icons.add_rounded, color: c.primary, size: 22),
            ],
          ),
        ),
      );
    }

    final isDone = task.finished || task.isDoneOn(todayKey);
    final portion = task.resolvePortion();

    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(4, 6, 4, 6),
      child: Row(
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(UiRadius.sm),
            onTap: onToggleDone,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: UiCheck(isDone),
            ),
          ),
          Expanded(
            child: InkWell(
              borderRadius: BorderRadius.circular(UiRadius.xs),
              onTap: onOpen,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      task.finished ? '$title · ${l10n.hifzCompletedPlan}' : title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: UiType.caption(c.textSecondary, size: 12),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      portion.format(l10n),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: UiType.rowTitle(
                        isDone ? c.textSecondary : c.text,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          IconButton(
            tooltip: l10n.hifzEdit,
            onPressed: onEdit,
            icon: Icon(
              Icons.edit_outlined,
              size: 19,
              color: c.muted,
            ),
          ),
        ],
      ),
    );
  }
}

class _NumberStepper extends StatelessWidget {
  static final RegExp _digitChars = RegExp(r'[0-9٠-٩۰-۹०-९০-৯]');

  final TextEditingController controller;
  final ThemeColors c;
  final bool isDark;
  final VoidCallback? onDecrement;
  final VoidCallback? onIncrement;
  final ValueChanged<String> onChanged;

  const _NumberStepper({
    required this.controller,
    required this.c,
    required this.isDark,
    required this.onDecrement,
    required this.onIncrement,
    required this.onChanged,
  });

  Widget _btn(IconData icon, VoidCallback? onTap) => InkWell(
    borderRadius: BorderRadius.circular(UiRadius.xs),
    onTap: onTap,
    child: SizedBox(
      width: 34,
      height: 36,
      child: Icon(
        icon,
        size: 18,
        color: onTap == null ? c.muted.withValues(alpha: 0.4) : c.primary,
      ),
    ),
  );

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: UiFill.quiet(c, isDark),
      borderRadius: BorderRadius.circular(UiRadius.sm),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _btn(Icons.remove_rounded, onDecrement),
        SizedBox(
          width: 44,
          child: TextField(
            controller: controller,
            onChanged: onChanged,
            textAlign: TextAlign.center,
            keyboardType: TextInputType.number,
            inputFormatters: [
              FilteringTextInputFormatter.allow(_digitChars),
              LengthLimitingTextInputFormatter(3),
            ],
            style: UiType.number(c.text, size: 15, letterSpacing: 0),
            decoration: const InputDecoration(
              border: InputBorder.none,
              enabledBorder: InputBorder.none,
              focusedBorder: InputBorder.none,
              filled: false,
              isDense: true,
              contentPadding: EdgeInsets.symmetric(vertical: 8),
            ),
          ),
        ),
        _btn(Icons.add_rounded, onIncrement),
      ],
    ),
  );
}
