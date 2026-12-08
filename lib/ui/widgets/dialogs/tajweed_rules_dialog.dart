import 'package:flutter/material.dart';
import 'package:quran_tarteel/quran_tarteel.dart' show TajweedConfig;
import '../../../core/app_state.dart';
import 'dialog_base.dart';

// ══════════════════════════════════════════════════════════════════════════════
// TAJWEED VERIFICATION RULES MODAL DIALOG
// ══════════════════════════════════════════════════════════════════════════════

/// Ultra-lightweight modal dialog for toggling Tajweed verification rules.
///
/// Fingerprint:
/// - Built on [AppDialog] and [DialogTokens] for 100% theme consistency with [AudioDownloadDialog].
/// - Single unified rule column with instant reactive state persistence.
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

        return Directionality(
          textDirection: isAr ? TextDirection.rtl : TextDirection.ltr,
          child: AppDialog(
            maxWidth: 360,
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
            title: isAr ? 'أحكام التجويد' : 'Tajweed Rules',
            titleFontSize: 15.0,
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
                const SizedBox(height: 4),

                // ── Toolbar: Select All Toggle ──
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => _toggleAll(isUsingFallback),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 3),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          allSelected
                              ? Icons.check_box_rounded
                              : Icons.check_box_outline_blank_rounded,
                          size: 20,
                          color:
                              allSelected ? const Color(0xFF10B981) : c.muted,
                        ),
                        const SizedBox(width: 8),
                        Text(
                          allSelected
                              ? (isAr ? 'إلغاء تحديد الكل' : 'Deselect All')
                              : (isAr ? 'تحديد الكل' : 'Select All'),
                          style: TextStyle(
                            fontFamily: 'cairo',
                            color: c.textSecondary,
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),

                const SizedBox(height: 8),

                // ── Single Column Rules Container ──
                Container(
                  decoration: BoxDecoration(
                    color: isDark
                        ? Colors.white.withValues(alpha: 0.03)
                        : Colors.black.withValues(alpha: 0.02),
                    borderRadius:
                        BorderRadius.circular(DialogTokens.cardRadius),
                    border: Border.all(
                      color: isDark
                          ? Colors.white.withValues(alpha: 0.08)
                          : Colors.black.withValues(alpha: 0.06),
                      width: 1,
                    ),
                  ),
                  child: ClipRRect(
                    borderRadius:
                        BorderRadius.circular(DialogTokens.cardRadius),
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
                                horizontal: 16,
                                vertical: 12.5,
                              ),
                              decoration: BoxDecoration(
                                border: idx < visibleRules.length - 1
                                    ? Border(
                                        bottom: BorderSide(
                                          color: isDark
                                              ? Colors.white
                                                  .withValues(alpha: 0.05)
                                              : Colors.black
                                                  .withValues(alpha: 0.04),
                                          width: 0.6,
                                        ),
                                      )
                                    : null,
                              ),
                              child: Row(
                                children: [
                                  Icon(
                                    isSel
                                        ? Icons.check_box_rounded
                                        : Icons.check_box_outline_blank_rounded,
                                    size: 20,
                                    color: isSel
                                        ? const Color(0xFF10B981)
                                        : c.muted,
                                  ),
                                  const SizedBox(width: 14),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Text(
                                          isAr ? rule.ar : rule.en,
                                          style: TextStyle(
                                            fontFamily: 'cairo',
                                            color: isSel
                                                ? c.text
                                                : c.textSecondary,
                                            fontSize: 14.5,
                                            fontWeight: isSel
                                                ? FontWeight.w600
                                                : FontWeight.w500,
                                          ),
                                        ),
                                        if (notice != null) ...[
                                          const SizedBox(height: 2),
                                          Text(
                                            notice,
                                            style: TextStyle(
                                              fontFamily: 'cairo',
                                              color: c.muted,
                                              fontSize: 11.5,
                                              fontWeight: FontWeight.w400,
                                            ),
                                          ),
                                        ],
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        );
                      }),
                    ),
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
