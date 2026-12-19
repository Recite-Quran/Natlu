import 'package:flutter/material.dart';
import 'package:quran_tarteel/quran_tarteel.dart' show TajweedConfig;
import '../../../core/app_state.dart';
import '../../design/ui_style.dart';
import 'dialog_base.dart';

/// Modal dialog for toggling Tajweed verification rules.
class TajweedRulesDialog extends StatefulWidget {
  const TajweedRulesDialog({super.key});

  /// Displays the Tajweed rules dialog modally.
  static Future<void> show(BuildContext context) {
    return showDialog<void>(
      context: context,
      barrierColor: DialogTokens.barrierColor,
      builder: (_) => const TajweedRulesDialog(),
    );
  }

  @override
  State<TajweedRulesDialog> createState() => _TajweedRulesDialogState();
}

class _TajweedRulesDialogState extends State<TajweedRulesDialog> {
  late TajweedConfig _config;

  static const List<({
    String key,
    String ar,
    String en,
    String? noticeAr,
    String? noticeEn,
    bool supportedOnFallback,
  })> _rules = [
    (
      key: 'checkTashkeel',
      ar: 'التشكيل والحركات',
      en: 'Tashkeel (Diacritics)',
      noticeAr: null,
      noticeEn: null,
      supportedOnFallback: true,
    ),
    (
      key: 'checkMadd',
      ar: 'المدود',
      en: 'Madd (Elongations)',
      noticeAr: null,
      noticeEn: null,
      supportedOnFallback: true,
    ),
    (
      key: 'checkShaddah',
      ar: 'الشدة',
      en: 'Shaddah (Gemination)',
      noticeAr: null,
      noticeEn: null,
      supportedOnFallback: true,
    ),
    (
      key: 'checkGhunnah',
      ar: 'الغنة',
      en: 'Ghunnah (Nasalization)',
      noticeAr: null,
      noticeEn: null,
      supportedOnFallback: true,
    ),
    (
      key: 'checkLetterSwap',
      ar: 'مخارج الحروف',
      en: 'Makharij & Letters',
      noticeAr: null,
      noticeEn: null,
      supportedOnFallback: true,
    ),
    (
      key: 'checkQalqalah',
      ar: 'القلقلة',
      en: 'Qalqalah (Echo)',
      noticeAr: 'تُفعّل في التلاوة البطيئة فقط',
      noticeEn: 'Enable in slow recitation only',
      supportedOnFallback: false,
    ),
  ];

  @override
  void initState() {
    super.initState();
    _config = AppState.instance.tajweedConfig;
  }

  static List<({
    String key,
    String ar,
    String en,
    String? noticeAr,
    String? noticeEn,
    bool supportedOnFallback,
  })> _visibleRulesFor(bool isUsingFallback) => isUsingFallback
      ? _rules
          .where((r) => r.supportedOnFallback)
          .toList(growable: false)
      : _rules;

  bool _isChecked(String key) => switch (key) {
        'checkMadd' => _config.checkMadd,
        'checkTashkeel' => _config.checkTashkeel,
        'checkGhunnah' => _config.checkGhunnah,
        'checkShaddah' => _config.checkShaddah,
        'checkQalqalah' => _config.checkQalqalah,
        _ => _config.checkLetterSwap,
      };

  void _toggle(String key) {
    setState(() {
      _config = switch (key) {
        'checkMadd' => _config.copyWith(checkMadd: !_config.checkMadd),
        'checkTashkeel' =>
          _config.copyWith(checkTashkeel: !_config.checkTashkeel),
        'checkGhunnah' => _config.copyWith(checkGhunnah: !_config.checkGhunnah),
        'checkShaddah' => _config.copyWith(checkShaddah: !_config.checkShaddah),
        'checkQalqalah' =>
          _config.copyWith(checkQalqalah: !_config.checkQalqalah),
        _ => _config.copyWith(checkLetterSwap: !_config.checkLetterSwap),
      };
    });
  }

  bool _allSelectedFor(
    List<({
      String key,
      String ar,
      String en,
      String? noticeAr,
      String? noticeEn,
      bool supportedOnFallback,
    })> rules,
  ) =>
      rules.every((r) => _isChecked(r.key));

  void _toggleAll(bool isUsingFallback) {
    final visibleRules = _visibleRulesFor(isUsingFallback);
    setState(() {
      final selectAll = !_allSelectedFor(visibleRules);
      _config = _config.copyWith(
        checkMadd: selectAll,
        checkTashkeel: selectAll,
        checkGhunnah: selectAll,
        checkShaddah: selectAll,
        // Preserve Qalqalah preference when hidden on fallback so Primary picks
        // up the user's prior choice automatically if it recovers.
        checkQalqalah: isUsingFallback ? _config.checkQalqalah : selectAll,
        checkLetterSwap: selectAll,
      );
    });
  }

  void _onDone(bool isUsingFallback) {
    final app = AppState.instance;
    app.setTajweedConfig(_config);
    final hasAnyVisibleCheck =
        _visibleRulesFor(isUsingFallback).any((r) => _isChecked(r.key));
    if (!hasAnyVisibleCheck) {
      app.setMode(AppMode.wordChecker);
      app.dismissTajweedBanner();
    } else {
      app.setMode(AppMode.tajweed);
      app.showTajweedBanner();
    }
    Navigator.of(context).pop();
  }

  void _onTurnOff() {
    final app = AppState.instance;
    app.setMode(AppMode.wordChecker);
    app.dismissTajweedBanner();
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final app = AppState.instance;
    final c = app.colors;
    final isAr = app.isArabic;
    final isDark = app.isDarkMode;
    final isTajweedActive = app.currentMode == AppMode.tajweed;

    return ValueListenableBuilder<bool>(
      valueListenable: app.isUsingFallbackNotifier,
      builder: (context, isUsingFallback, _) {
        final visibleRules = _visibleRulesFor(isUsingFallback);
        final allSelected = _allSelectedFor(visibleRules);
        final checkedCount = visibleRules.where((r) => _isChecked(r.key)).length;

        return Directionality(
          textDirection: isAr ? TextDirection.rtl : TextDirection.ltr,
          child: AppDialog(
            maxWidth: 390,
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 18),
            primaryAction: AppDialogActionItem(
              label: isAr ? 'تم' : 'Done',
              onPressed: () => _onDone(isUsingFallback),
            ),
            secondaryAction: isTajweedActive
                ? AppDialogActionItem(
                    label: isAr ? 'إيقاف التجويد' : 'Turn Off',
                    isDestructive: true,
                    onPressed: _onTurnOff,
                  )
                : AppDialogActionItem(
                    label: isAr ? 'إلغاء' : 'Cancel',
                    onPressed: () => Navigator.of(context).pop(),
                  ),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const SizedBox(height: 2),
                // ── Toolbar: Select All Toggle ──
                Material(
                  color: c.primary.withValues(alpha: isDark ? 0.14 : 0.08),
                  borderRadius: BorderRadius.circular(UiRadius.md),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(UiRadius.md),
                    onTap: () => _toggleAll(isUsingFallback),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      child: Row(
                        children: [
                          AnimatedContainer(
                            duration: UiMotion.fast,
                            width: 22,
                            height: 22,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: allSelected
                                  ? c.primary
                                  : Colors.transparent,
                              border: Border.all(
                                color: allSelected ? c.primary : c.muted,
                                width: 1.6,
                              ),
                            ),
                            alignment: Alignment.center,
                            child: allSelected
                                ? Icon(
                                    Icons.check_rounded,
                                    size: 14,
                                    color: c.onPrimary,
                                  )
                                : null,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              allSelected
                                  ? (isAr ? 'إلغاء تحديد الكل' : 'Deselect All')
                                  : (isAr ? 'تحديد الكل' : 'Select All'),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: UiType.rowTitle(
                                allSelected ? c.primary : c.textSecondary,
                                isAr: isAr,
                              ).copyWith(fontSize: 13.5),
                            ),
                          ),
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 2.5,
                            ),
                            decoration: BoxDecoration(
                              color: c.primary.withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(UiRadius.pill),
                            ),
                            child: Text(
                              '${QuranTypography.toArabicDigits(checkedCount)}/${QuranTypography.toArabicDigits(visibleRules.length)}',
                              style: UiType.number(c.primary, size: 11),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                // ── Rules list ──
                Container(
                  decoration: BoxDecoration(
                    color: isDark
                        ? Colors.white.withValues(alpha: 0.035)
                        : c.surfaceHigh.withValues(alpha: 0.55),
                    borderRadius: BorderRadius.circular(UiRadius.lg),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: Column(
                    children: List.generate(visibleRules.length, (idx) {
                      final rule = visibleRules[idx];
                      final isSel = _isChecked(rule.key);
                      final notice = isAr ? rule.noticeAr : rule.noticeEn;

                      return Material(
                        color: Colors.transparent,
                        child: InkWell(
                          onTap: () => _toggle(rule.key),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 11,
                            ),
                            decoration: BoxDecoration(
                              border: idx < visibleRules.length - 1
                                  ? Border(
                                      bottom: BorderSide(
                                        color: isDark
                                            ? Colors.white
                                                .withValues(alpha: 0.05)
                                            : c.border
                                                .withValues(alpha: 0.45),
                                        width: 0.8,
                                      ),
                                    )
                                  : null,
                            ),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text(
                                        isAr ? rule.ar : rule.en,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: UiType.rowTitle(
                                          isSel ? c.text : c.textSecondary,
                                          isAr: isAr,
                                        ).copyWith(fontSize: 13.5),
                                      ),
                                      if (notice != null) ...[
                                        const SizedBox(height: 2),
                                        Text(
                                          notice,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: UiType.caption(
                                            c.warning,
                                            size: 11,
                                            weight: FontWeight.w600,
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 8),
                                _RuleCheck(isSelected: isSel, color: c.primary),
                              ],
                            ),
                          ),
                        ),
                      );
                    }),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// Small animated toggle indicator used by rule rows.
class _RuleCheck extends StatelessWidget {
  final bool isSelected;
  final Color color;

  const _RuleCheck({required this.isSelected, required this.color});

  @override
  Widget build(BuildContext context) {
    final isDark = AppState.instance.isDarkMode;
    return AnimatedContainer(
      duration: UiMotion.fast,
      curve: Curves.easeOutCubic,
      width: 26,
      height: 26,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: isSelected ? color : Colors.transparent,
        border: Border.all(
          color: isSelected
              ? color
              : AppState.instance.colors.muted.withValues(alpha: 0.5),
          width: 1.6,
        ),
        boxShadow: isSelected
            ? [
                BoxShadow(
                  color: color.withValues(alpha: isDark ? 0.35 : 0.22),
                  blurRadius: 8,
                  offset: const Offset(0, 2),
                ),
              ]
            : null,
      ),
      alignment: Alignment.center,
      child: AnimatedScale(
        duration: UiMotion.fast,
        scale: isSelected ? 1 : 0,
        curve: Curves.easeOutBack,
        child: Icon(
          Icons.check_rounded,
          size: 15,
          color: AppState.instance.colors.onPrimary,
        ),
      ),
    );
  }
}
