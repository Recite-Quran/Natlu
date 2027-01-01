import 'dart:async';

import 'package:flutter/material.dart';

import '../core/app_state.dart';
import '../l10n/l10n.dart';
import '../ui/design/ui_style.dart';
import '../ui/widgets/dialogs/dialog_base.dart';
import 'hifz_revision.dart';
import 'hifz_store.dart';

/// Pure, zero-procedure Hifz checklist inspired by Google Tasks.
///
/// - **Progress bar** at top (`X / 114` Surahs or `X / 30` Juz)
/// - **Clean Surah / 30 Juz switch**
/// - **Tap the circle** on the left to mark memorized / unmemorized
/// - **Tap the row** to open that Surah or Juz straight in the Mushaf
///
/// Zero daily plans, zero active sessions, zero floating bars.
class HifzPlanSheet extends StatefulWidget {
  final void Function(int surah, {int? ayah}) onPick;
  final int? currentSurah;
  final int? currentAyah;

  const HifzPlanSheet({
    super.key,
    required this.onPick,
    this.currentSurah,
    this.currentAyah,
  });

  static Future<void> show(
    BuildContext context, {
    required void Function(int surah, {int? ayah}) onPick,
    int? currentSurah,
    int? currentAyah,
  }) => AppSheets.show<void>(
    context,
    constraints: const BoxConstraints(maxWidth: 480),
    builder: (_) => HifzPlanSheet(
      onPick: onPick,
      currentSurah: currentSurah,
      currentAyah: currentAyah,
    ),
  );

  @override
  State<HifzPlanSheet> createState() => _HifzPlanSheetState();
}

class _HifzPlanSheetState extends State<HifzPlanSheet> {
  final _store = HifzStore.instance;
  bool _byJuz = false;

  @override
  void initState() {
    super.initState();
    unawaited(_store.ensureLoaded());
  }

  void _openInMushaf(int surah, {int ayah = 1}) {
    Navigator.of(context).pop();
    widget.onPick(surah, ayah: ayah);
  }

  @override
  Widget build(BuildContext context) {
    return AppBottomSheet(
      maxHeightFactor: 0.78,
      isFixed: true,
      extraListenable: _store,
      headerBuilder: (context, c, isDark) =>
          AppSheetHeader(title: context.l10n.hifzTitle),
      builder: (context, c, isDark) {
        final l10n = context.l10n;
        final done = _byJuz ? _store.juzCount : _store.surahCount;
        final total = _byJuz ? 30 : 114;
        final ratio = (done / total).clamp(0.0, 1.0);

        return Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          l10n.digits('$done / $total'),
                          style: UiType.title(c.text, size: 20),
                        ),
                      ),
                      _ModePill(
                        leftLabel: l10n.dockSurah,
                        rightLabel: l10n.hifzTabJuz,
                        isRight: _byJuz,
                        c: c,
                        isDark: isDark,
                        onChanged: (v) => setState(() => _byJuz = v),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(UiRadius.pill),
                    child: LinearProgressIndicator(
                      value: ratio,
                      minHeight: 6,
                      backgroundColor: UiFill.quiet(c, isDark),
                      valueColor: AlwaysStoppedAnimation<Color>(c.primary),
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: _byJuz
                  ? _buildJuzList(context, c, isDark)
                  : _buildSurahList(context, c, isDark),
            ),
          ],
        );
      },
    );
  }

  Widget _buildSurahList(BuildContext context, ThemeColors c, bool isDark) {
    final l10n = context.l10n;
    return ListView.separated(
      physics: const BouncingScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
      itemCount: 114,
      separatorBuilder: (_, _) => const SizedBox(height: 3),
      itemBuilder: (_, index) {
        final surah = index + 1;
        final memorized = _store.isSurahMemorized(surah);
        final ayahCount = QuranMetadata.getAyahCount(surah);
        final isCurrent = widget.currentSurah == surah;
        return _ChecklistItem(
          index: index,
          totalCount: 114,
          title: '${l10n.digits(surah)}. ${l10n.surahName(surah)}',
          subtitle: '${l10n.digits(ayahCount)} ${l10n.hifzUnitAyahs}',
          checked: memorized,
          highlighted: isCurrent,
          c: c,
          isDark: isDark,
          onToggleCheck: () => unawaited(_store.toggleSurah(surah)),
          onTapRow: () => _openInMushaf(surah),
        );
      },
    );
  }

  Widget _buildJuzList(BuildContext context, ThemeColors c, bool isDark) {
    final l10n = context.l10n;
    return ListView.separated(
      physics: const BouncingScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
      itemCount: 30,
      separatorBuilder: (_, _) => const SizedBox(height: 3),
      itemBuilder: (_, index) {
        final juz = index + 1;
        final meta = HifzJuz.of(juz);
        final memorized = _store.isJuzMemorized(juz);
        return _ChecklistItem(
          index: index,
          totalCount: 30,
          title: l10n.digits(l10n.hifzJuzNumber(juz)),
          subtitle: l10n.surahName(meta.startSurah),
          checked: memorized,
          highlighted: false,
          c: c,
          isDark: isDark,
          onToggleCheck: () => unawaited(_store.toggleJuz(juz)),
          onTapRow: () => _openInMushaf(meta.startSurah, ayah: meta.startAyah),
        );
      },
    );
  }
}

class _ModePill extends StatelessWidget {
  final String leftLabel;
  final String rightLabel;
  final bool isRight;
  final ThemeColors c;
  final bool isDark;
  final ValueChanged<bool> onChanged;

  const _ModePill({
    required this.leftLabel,
    required this.rightLabel,
    required this.isRight,
    required this.c,
    required this.isDark,
    required this.onChanged,
  });

  Widget _item(String label, bool active, VoidCallback onTap) => GestureDetector(
    behavior: HitTestBehavior.opaque,
    onTap: onTap,
    child: AnimatedContainer(
      duration: UiMotion.fast,
      curve: UiMotion.curve,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
      decoration: ShapeDecoration(
        color: active ? c.primary : Colors.transparent,
        shape: const StadiumBorder(),
      ),
      child: Text(
        label,
        style: UiType.button(
          active ? c.onPrimary : c.textSecondary,
          size: 13,
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(3),
    decoration: ShapeDecoration(
      color: UiFill.quiet(c, isDark),
      shape: const StadiumBorder(),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _item(leftLabel, !isRight, () => onChanged(false)),
        _item(rightLabel, isRight, () => onChanged(true)),
      ],
    ),
  );
}

class _ChecklistItem extends StatelessWidget {
  final int index;
  final int totalCount;
  final String title;
  final String subtitle;
  final bool checked;
  final bool highlighted;
  final ThemeColors c;
  final bool isDark;
  final VoidCallback onToggleCheck;
  final VoidCallback onTapRow;

  const _ChecklistItem({
    required this.index,
    required this.totalCount,
    required this.title,
    required this.subtitle,
    required this.checked,
    required this.highlighted,
    required this.c,
    required this.isDark,
    required this.onToggleCheck,
    required this.onTapRow,
  });

  BorderRadius get _radius {
    const outer = Radius.circular(18);
    const inner = Radius.circular(4);
    if (totalCount == 1) return const BorderRadius.all(outer);
    if (index == 0) {
      return const BorderRadius.vertical(top: outer, bottom: inner);
    }
    if (index == totalCount - 1) {
      return const BorderRadius.vertical(top: inner, bottom: outer);
    }
    return const BorderRadius.all(inner);
  }

  @override
  Widget build(BuildContext context) => Material(
    color: highlighted
        ? c.primary.withValues(alpha: isDark ? 0.14 : 0.08)
        : UiFill.card(c, isDark),
    clipBehavior: Clip.antiAlias,
    borderRadius: _radius,
    child: InkWell(
      onTap: onTapRow,
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(14, 14, 14, 14),
        child: Row(
          children: [
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onToggleCheck,
              child: Padding(
                padding: const EdgeInsetsDirectional.only(
                  start: 2,
                  end: 14,
                  top: 4,
                  bottom: 4,
                ),
                child: AnimatedContainer(
                  duration: UiMotion.fast,
                  width: 24,
                  height: 24,
                  decoration: BoxDecoration(
                    color: checked ? c.primary : Colors.transparent,
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: checked
                          ? c.primary
                          : c.muted.withValues(alpha: 0.55),
                      width: 2,
                    ),
                  ),
                  child: checked
                      ? Icon(Icons.check_rounded, size: 15, color: c.onPrimary)
                      : null,
                ),
              ),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: UiType.title(
                      checked ? c.textSecondary : c.text,
                      size: 15.5,
                    ),
                  ),
                  const SizedBox(height: 1),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: UiType.caption(c.textSecondary, size: 12.5),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            const UiChevron(),
          ],
        ),
      ),
    ),
  );
}
