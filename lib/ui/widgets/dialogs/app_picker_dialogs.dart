import 'dart:async';
import 'package:flutter/material.dart';
import '../../../core/app_state.dart';
import '../../design/ui_style.dart';
import 'dialog_base.dart';

class ThemeSelectionDialog extends StatefulWidget {
  final VoidCallback onThemeSelected;
  final bool showDoneAction;

  const ThemeSelectionDialog({
    super.key,
    required this.onThemeSelected,
    this.showDoneAction = false,
  });

  @override
  State<ThemeSelectionDialog> createState() => _ThemeSelectionDialogState();
}

class _ThemeOption {
  final AppTheme theme;
  final Color bg;
  final Color surface;
  final Color ink;
  final Color accent;
  final String labelAr;
  final String labelEn;
  final IconData icon;

  const _ThemeOption({
    required this.theme,
    required this.bg,
    required this.surface,
    required this.ink,
    required this.accent,
    required this.labelAr,
    required this.labelEn,
    required this.icon,
  });
}

class _ThemeSelectionDialogState extends State<ThemeSelectionDialog> {
  AppTheme? _selected;
  Timer? _closeTimer;

  @override
  void dispose() {
    _closeTimer?.cancel();
    super.dispose();
  }

  static const List<_ThemeOption> _options = [
    _ThemeOption(
      theme: AppTheme.white,
      bg: Color(0xFFFAF8F5),
      surface: Color(0xFFFFFFFF),
      ink: Color(0xFF1E293B),
      accent: Color(0xFF047857),
      labelAr: 'فاتح',
      labelEn: 'Light',
      icon: Icons.light_mode_rounded,
    ),
    _ThemeOption(
      theme: AppTheme.sepia,
      bg: Color(0xFFF2ECDF),
      surface: Color(0xFFFAF6EC),
      ink: Color(0xFF33281B),
      accent: Color(0xFF0F766E),
      labelAr: 'رملي',
      labelEn: 'Sepia',
      icon: Icons.chrome_reader_mode_rounded,
    ),
    _ThemeOption(
      theme: AppTheme.black,
      bg: Color(0xFF000000),
      surface: Color(0xFF151922),
      ink: Color(0xFFE2E8F0),
      accent: Color(0xFF10B981),
      labelAr: 'داكن',
      labelEn: 'Dark',
      icon: Icons.dark_mode_rounded,
    ),
  ];

  void _pick(AppTheme theme) {
    setState(() => _selected = theme);
    AppState.instance.setTheme(theme);
    _closeTimer?.cancel();
    _closeTimer = Timer(const Duration(milliseconds: 150), () {
      if (mounted) widget.onThemeSelected();
    });
  }

  @override
  Widget build(BuildContext context) {
    final app = AppState.instance;

    return ListenableBuilder(
      listenable: app.themeAndLanguageListenable,
      builder: (context, _) {
        final isAr = app.isArabic;
        final active = _selected ?? app.theme;

        return AppDialog(
          title: isAr ? 'المظهر' : 'Theme',
          subtitle: isAr
              ? 'اختر المظهر المريح لعينيك'
              : 'Pick the look that suits your eyes',
          content: Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (int i = 0; i < _options.length; i++) ...[
                  if (i > 0) const SizedBox(width: 10),
                  Expanded(
                    child: _ThemePreviewCard(
                      option: _options[i],
                      selected: active == _options[i].theme,
                      isAr: isAr,
                      onTap: () => _pick(_options[i].theme),
                    ),
                  ),
                ],
              ],
            ),
          ),
          primaryAction: widget.showDoneAction
              ? AppDialogActionItem(
                  label: isAr ? 'تم' : 'Done',
                  onPressed: () => Navigator.of(context).pop(),
                )
              : null,
        );
      },
    );
  }
}

class _ThemePreviewCard extends StatelessWidget {
  final _ThemeOption option;
  final bool selected;
  final bool isAr;
  final VoidCallback onTap;

  const _ThemePreviewCard({
    required this.option,
    required this.selected,
    required this.isAr,
    required this.onTap,
  });

  Widget _line(double alpha, double widthFactor) {
    return FractionallySizedBox(
      widthFactor: widthFactor,
      child: Container(
        height: 3,
        decoration: BoxDecoration(
          color: option.ink.withValues(alpha: alpha),
          borderRadius: BorderRadius.circular(UiRadius.pill),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AppScaleButton(
      onTap: onTap,
      child: AnimatedContainer(
        duration: UiMotion.normal,
        curve: UiMotion.curve,
        padding: const EdgeInsets.all(7),
        decoration: BoxDecoration(
          color: option.bg,
          borderRadius: BorderRadius.circular(UiRadius.lg),
          border: Border.all(
            color: selected
                ? option.accent
                : option.ink.withValues(alpha: 0.10),
            width: selected ? 2 : 1,
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: selected ? 0.16 : 0.05),
              blurRadius: selected ? 14 : 6,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Stack(
              clipBehavior: Clip.none,
              children: [
                Container(
                  height: 82,
                  padding: const EdgeInsets.all(9),
                  decoration: BoxDecoration(
                    color: option.surface,
                    borderRadius: BorderRadius.circular(UiRadius.sm),
                    border: Border.all(
                      color: option.ink.withValues(alpha: 0.07),
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Container(
                            width: 8,
                            height: 8,
                            decoration: BoxDecoration(
                              color: option.accent,
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 5),
                          Expanded(
                            child: Container(
                              height: 4,
                              decoration: BoxDecoration(
                                color: option.ink.withValues(alpha: 0.65),
                                borderRadius:
                                    BorderRadius.circular(UiRadius.pill),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 9),
                      _line(0.24, 1.0),
                      const SizedBox(height: 5),
                      _line(0.17, 0.82),
                      const SizedBox(height: 5),
                      _line(0.13, 0.58),
                      const Spacer(),
                      Align(
                        alignment: AlignmentDirectional.centerEnd,
                        child: Container(
                          width: 30,
                          height: 9,
                          decoration: BoxDecoration(
                            color: option.accent,
                            borderRadius: BorderRadius.circular(UiRadius.hair),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                if (selected)
                  Positioned(
                    top: -6,
                    right: -6,
                    child: Container(
                      width: 20,
                      height: 20,
                      decoration: BoxDecoration(
                        color: option.accent,
                        shape: BoxShape.circle,
                        border: Border.all(color: option.bg, width: 2),
                      ),
                      alignment: Alignment.center,
                      child: const Icon(
                        Icons.check_rounded,
                        size: 11,
                        color: Colors.white,
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 9),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  option.icon,
                  size: 13,
                  color: selected
                      ? option.accent
                      : option.ink.withValues(alpha: 0.55),
                ),
                const SizedBox(width: 4),
                Flexible(
                  child: Text(
                    isAr ? option.labelAr : option.labelEn,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: UiType.chip(
                      selected ? option.accent : option.ink,
                      size: 12,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class SpeedSelectionDialog extends StatefulWidget {
  final VoidCallback onSpeedSelected;

  const SpeedSelectionDialog({super.key, required this.onSpeedSelected});

  @override
  State<SpeedSelectionDialog> createState() => _SpeedSelectionDialogState();
}

class _SpeedSelectionDialogState extends State<SpeedSelectionDialog> {
  int? _selectedIndex;
  Timer? _closeTimer;

  @override
  void dispose() {
    _closeTimer?.cancel();
    super.dispose();
  }

  void _selectSpeed(AppState app, int speedIndex) {
    setState(() => _selectedIndex = speedIndex);
    app.setAutoScrollSpeed(speedIndex);
    _closeTimer?.cancel();
    _closeTimer = Timer(const Duration(milliseconds: 100), () {
      if (mounted) widget.onSpeedSelected();
    });
  }

  @override
  Widget build(BuildContext context) {
    final app = AppState.instance;

    return ListenableBuilder(
      listenable: app.themeAndLanguageListenable,
      builder: (context, _) {
        final c = app.colors;
        final isAr = app.isArabic;

        return AppDialog(
          maxWidth: 348,
          title: isAr ? 'سرعة التمرير التلقائي' : 'Auto-scroll speed',
          subtitle: isAr
              ? 'حدد سرعة تمرير الصفحة أثناء القراءة'
              : 'Choose how fast the page scrolls while you read',
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _SpeedTile(
                icon: Icons.eco_rounded,
                title: isAr ? 'بطيء' : 'Slow',
                speedBadge: AppState.speedLabels[1],
                isSelected: _selectedIndex == 1 ||
                    (_selectedIndex == null && app.autoScrollSpeed == 1),
                c: c,
                onTap: () => _selectSpeed(app, 1),
              ),
              const SizedBox(height: 8),
              _SpeedTile(
                icon: Icons.balance_rounded,
                title: isAr ? 'عادي' : 'Normal',
                speedBadge: AppState.speedLabels[2],
                isSelected: _selectedIndex == 2 ||
                    (_selectedIndex == null && app.autoScrollSpeed == 2),
                c: c,
                onTap: () => _selectSpeed(app, 2),
              ),
              const SizedBox(height: 8),
              _SpeedTile(
                icon: Icons.bolt_rounded,
                title: isAr ? 'سريع' : 'Fast',
                speedBadge: AppState.speedLabels[4],
                isSelected: _selectedIndex == 4 ||
                    (_selectedIndex == null && app.autoScrollSpeed == 4),
                c: c,
                onTap: () => _selectSpeed(app, 4),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _SpeedTile extends StatelessWidget {
  final IconData icon;
  final String title;
  final String speedBadge;
  final bool isSelected;
  final ThemeColors c;
  final VoidCallback onTap;

  const _SpeedTile({
    required this.icon,
    required this.title,
    required this.speedBadge,
    required this.isSelected,
    required this.c,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final app = AppState.instance;
    final isDark = app.isDarkMode;
    return AppScaleButton(
      onTap: onTap,
      child: AnimatedContainer(
        duration: UiMotion.normal,
        curve: UiMotion.curve,
        height: 56,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          color: isSelected
              ? c.primary.withValues(alpha: isDark ? 0.18 : 0.08)
              : (isDark
                  ? Colors.white.withValues(alpha: 0.04)
                  : c.surfaceHigh.withValues(alpha: 0.75)),
          borderRadius: BorderRadius.circular(UiRadius.md),
          border: Border.all(
            color: isSelected
                ? c.primary.withValues(alpha: 0.7)
                : Colors.transparent,
            width: 1.5,
          ),
        ),
        child: Row(
          children: [
            UiIconBadge(
              icon: icon,
              color: isSelected ? c.primary : c.muted,
              size: 34,
              iconSize: 17,
            ),
            const SizedBox(width: 11),
            Expanded(
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: UiType.rowTitle(
                  isSelected ? c.primary : c.text,
                  isAr: app.isArabic,
                ),
              ),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: isSelected
                    ? c.primary.withValues(alpha: isDark ? 0.20 : 0.12)
                    : (isDark
                        ? Colors.white.withValues(alpha: 0.05)
                        : c.surface),
                borderRadius: BorderRadius.circular(UiRadius.pill),
              ),
              child: Text(
                speedBadge,
                style: UiType.number(
                  isSelected ? c.primary : c.textSecondary,
                  size: 12,
                  letterSpacing: 0,
                ),
              ),
            ),
            const SizedBox(width: 8),
            AnimatedSwitcher(
              duration: UiMotion.fast,
              child: Icon(
                isSelected
                    ? Icons.check_circle_rounded
                    : Icons.radio_button_unchecked_rounded,
                key: ValueKey(isSelected),
                color: isSelected ? c.primary : c.muted.withValues(alpha: 0.5),
                size: 20,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
