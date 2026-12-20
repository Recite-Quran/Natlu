import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../../audio/quran_download_service.dart';
import '../../../core/app_state.dart';
import '../../../core/onboarding_coach.dart';
import '../../design/ui_style.dart';
import 'dialog_service.dart';

class SettingTile extends StatelessWidget {
  final IconData? icon;
  final Widget? iconWidget;
  final String title;
  final Widget? titleWidget;
  final ThemeColors c;
  final Color? accent;
  final Widget? trailing;
  final Widget? bottom;
  final Widget? badge;
  final double? trailingWidth;
  final VoidCallback? onTap;

  const SettingTile({
    super.key,
    this.icon,
    this.iconWidget,
    required this.title,
    this.titleWidget,
    required this.c,
    this.accent,
    this.trailing,
    this.bottom,
    this.badge,
    this.trailingWidth,
    this.onTap,
  }) : assert(icon != null || iconWidget != null,
            'Either icon or iconWidget must be provided');

  @override
  Widget build(BuildContext context) {
    final app = AppState.instance;
    final accentColor = accent ?? c.primary;

    final content = Padding(
      padding: const EdgeInsetsDirectional.symmetric(horizontal: 16, vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              SizedBox(
                width: 42,
                height: 42,
                child: iconWidget != null
                    ? DecoratedBox(
                        decoration: BoxDecoration(
                          color: accentColor.withValues(
                            alpha: app.isDarkMode ? 0.18 : 0.11,
                          ),
                          borderRadius: BorderRadius.circular(UiRadius.sm),
                        ),
                        child: Center(child: iconWidget),
                      )
                    : UiIconBadge(
                        icon: icon!,
                        color: accentColor,
                        size: 42,
                        iconSize: 20,
                      ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Row(
                  children: [
                    Flexible(
                      child: titleWidget ??
                          Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: UiType.rowTitle(
                              c.text,
                              isAr: app.isArabic,
                            ),
                          ),
                    ),
                    if (badge != null) ...[
                      const SizedBox(width: 6),
                      badge!,
                    ],
                  ],
                ),
              ),
              if (trailing != null) ...[
                const SizedBox(width: 12),
                if (trailingWidth != null)
                  SizedBox(width: trailingWidth, child: trailing!)
                else if (trailing is AppSegmentedPillSelector)
                  SizedBox(width: 132, child: trailing!)
                else
                  trailing!,
              ],
            ],
          ),
          if (bottom != null) ...[
            const SizedBox(height: 10),
            bottom!,
          ],
        ],
      ),
    );

    if (onTap != null) {
      return Material(
        color: Colors.transparent,
        child: InkWell(onTap: onTap, child: content),
      );
    }
    return content;
  }
}

class QuranDownloadTile extends StatelessWidget {
  static final Listenable _downloadListenable = Listenable.merge([
    QuranDownloadService.instance.isDownloading,
    QuranDownloadService.instance.progress,
  ]);

  final ThemeColors c;
  final bool isAr;
  final bool isDark;

  const QuranDownloadTile({
    super.key,
    required this.c,
    required this.isAr,
    required this.isDark,
  });

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _downloadListenable,
      builder: (context, _) {
        final isDownloading = QuranDownloadService.instance.isDownloading.value;
        final progress = QuranDownloadService.instance.progress.value;
        final percent = (progress * 100).toInt();

        return SettingTile(
          icon: Icons.headphones_rounded,
          accent: c.secondary,
          title: isAr ? 'تحميل صوت التلاوة' : 'Download recitations',
          c: c,
          onTap: () => AudioDownloadDialog.show(context),
          trailing: isDownloading
              ? Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                  decoration: BoxDecoration(
                    color: c.primary.withValues(alpha: isDark ? 0.20 : 0.12),
                    borderRadius: BorderRadius.circular(UiRadius.pill),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox(
                        width: 12,
                        height: 12,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          value: progress.clamp(0.0, 1.0),
                          valueColor: AlwaysStoppedAnimation<Color>(c.primary),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        isAr
                            ? '${QuranTypography.toArabicDigits(percent)}٪'
                            : '$percent%',
                        style: UiType.number(
                          c.primary,
                          size: 12,
                          letterSpacing: 0.2,
                        ),
                      ),
                    ],
                  ),
                )
              : const UiChevron(),
        );
      },
    );
  }
}

class _SettingsEntry {
  final Widget child;
  const _SettingsEntry({required this.child});
}

class _SettingsSection {
  final String title;
  final List<_SettingsEntry> entries;
  const _SettingsSection({required this.title, required this.entries});
}

class SettingsPage extends StatefulWidget {
  final double bottomPadding;

  const SettingsPage({super.key, this.bottomPadding = 16});

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  late final Listenable _listenable = Listenable.merge([
    AppState.instance.themeAndLanguageListenable,
    AppState.instance.mushafModeNotifier,
  ]);

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _listenable,
      builder: (context, _) {
        final app = AppState.instance;
        final c = app.colors;
        final isAr = app.isArabic;
        final isDark = app.isDarkMode;
        final sections = _buildSections(context, c, isAr, isDark, app);
        return SingleChildScrollView(
          physics: const BouncingScrollPhysics(),
          padding: EdgeInsets.fromLTRB(16, 8, 16, widget.bottomPadding),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final section in sections) _buildSection(section, c),
              const SizedBox(height: 4),
              _buildTelegramTile(context, c, isAr, isDark),
              const SizedBox(height: 10),
              _buildBottomLabels(context, c, isAr),
            ],
          ),
        );
      },
    );
  }

  List<_SettingsSection> _buildSections(
    BuildContext context,
    ThemeColors c,
    bool isAr,
    bool isDark,
    AppState app,
  ) {
    return [
      _SettingsSection(
        title: isAr ? 'المظهر واللغة' : 'Appearance & language',
        entries: [
          _SettingsEntry(
            child: SettingTile(
              icon: Icons.palette_rounded,
              accent: c.gold,
              title: isAr ? 'المظهر' : 'Theme',
              c: c,
              onTap: () {
                DialogService.showThemeSelection(
                  context,
                  onThemeSelected: () {},
                  barrierDismissible: true,
                  allowDone: true,
                );
              },
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    switch (app.theme) {
                      AppTheme.white => isAr ? 'فاتح' : 'Light',
                      AppTheme.sepia => isAr ? 'رملي' : 'Sepia',
                      AppTheme.black => isAr ? 'داكن' : 'Dark',
                    },
                    maxLines: 1,
                    style: UiType.chip(c.textSecondary, size: 12.5),
                  ),
                  const SizedBox(width: 2),
                  const UiChevron(),
                ],
              ),
            ),
          ),
          _SettingsEntry(
            child: SettingTile(
              icon: Icons.language_rounded,
              accent: c.indigo,
              title: isAr ? 'اللغة' : 'Language',
              c: c,
              trailing: AppSegmentedPillSelector(
                labels: const ['عربي', 'English'],
                selected: isAr ? 0 : 1,
                height: 36,
                c: c,
                onSelected: (i) {
                  if ((i == 0 && !isAr) || (i == 1 && isAr)) {
                    AppState.instance.toggleLanguage();
                  }
                },
              ),
            ),
          ),
        ],
      ),
      _SettingsSection(
        title: isAr ? 'الصوت' : 'Audio',
        entries: [
          _SettingsEntry(
            child: QuranDownloadTile(c: c, isAr: isAr, isDark: isDark),
          ),
        ],
      ),
      if (!app.isMushafMode)
        _SettingsSection(
          title: isAr ? 'القراءة' : 'Reading',
          entries: [
            _SettingsEntry(
              child: FontSliderTile(c: c, app: app, isAr: isAr),
            ),
            _SettingsEntry(
              child: AutoScrollSliderTile(c: c, app: app, isAr: isAr),
            ),
          ],
        ),
    ];
  }

  Widget _buildTelegramTile(
    BuildContext context,
    ThemeColors c,
    bool isAr,
    bool isDark,
  ) {
    const tgBlue = Color(0xFF229ED9);
    final String label =
        isAr ? 'وأمرهم شورى بينهم' : 'Their affair is mutual consultation';
    return LayoutBuilder(
      builder: (context, constraints) {
        final bool compact = constraints.maxWidth < 380.0;
        final Widget trailing = compact
            ? Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: tgBlue.withValues(alpha: isDark ? 0.24 : 0.12),
                  borderRadius: BorderRadius.circular(UiRadius.xs),
                ),
                alignment: Alignment.center,
                child: const Icon(
                  Icons.arrow_outward_rounded,
                  size: 17,
                  color: tgBlue,
                ),
              )
            : Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 11, vertical: 6.5),
                decoration: BoxDecoration(
                  gradient: const LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [Color(0xFF2AA7E3), Color(0xFF1E8FC7)],
                  ),
                  borderRadius: BorderRadius.circular(UiRadius.xs),
                  boxShadow: [
                    BoxShadow(
                      color: tgBlue.withValues(alpha: isDark ? 0.40 : 0.24),
                      blurRadius: 10,
                      offset: const Offset(0, 3),
                    ),
                  ],
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.send_rounded,
                        size: 13, color: Colors.white),
                    const SizedBox(width: 5),
                    Text(
                      isAr ? 'مراسلة' : 'Message',
                      maxLines: 1,
                      style: UiType.button(Colors.white, size: 11.5),
                    ),
                  ],
                ),
              );
        return UiGroup(
          children: [
            SettingTile(
              iconWidget: const Icon(Icons.telegram, color: tgBlue, size: 22),
              accent: tgBlue,
              title: label,
              titleWidget: UiAutoText(
                text: label,
                style: UiType.rowTitle(c.text, isAr: isAr),
                maxLines: 3,
                minFontSize: 10,
                textAlign: isAr ? TextAlign.right : TextAlign.left,
              ),
              c: c,
              onTap: () async {
                final uri = Uri.parse('https://t.me/AlQuranElMageed');
                try {
                  await launchUrl(uri, mode: LaunchMode.externalApplication);
                } catch (_) {}
              },
              trailing: trailing,
            ),
          ],
        );
      },
    );
  }

  Widget _bottomLabel(
    BuildContext context,
    ThemeColors c, {
    required IconData icon,
    required String text,
    required VoidCallback onTap,
  }) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(UiRadius.xs),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 13, color: c.textSecondary.withValues(alpha: 0.65)),
              const SizedBox(width: 4),
              Text(
                text,
                style: TextStyle(
                  color: c.textSecondary.withValues(alpha: 0.70),
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                  height: 1.1,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildBottomLabels(BuildContext context, ThemeColors c, bool isAr) {
    final app = AppState.instance;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        alignment: Alignment.center,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          mainAxisSize: MainAxisSize.min,
          children: [
            _bottomLabel(
              context,
              c,
              icon: Icons.help_outline_rounded,
              text: isAr ? 'دليل الاستخدام' : 'How to Use',
              onTap: () {
                final rootCtx = Navigator.of(context, rootNavigator: true).context;
                Navigator.of(context).pop();
                if (rootCtx.mounted) {
                  DialogService.showAppGuide(rootCtx);
                }
              },
            ),
            Container(
              width: 3,
              height: 3,
              margin: const EdgeInsets.symmetric(horizontal: 4),
              decoration: BoxDecoration(
                color: c.textSecondary.withValues(alpha: 0.35),
                shape: BoxShape.circle,
              ),
            ),
            _bottomLabel(
              context,
              c,
              icon: Icons.refresh_rounded,
              text: isAr ? 'إعادة ضبط الإعدادات' : 'Reset Settings',
              onTap: () async {
                final prefs = await SharedPreferences.getInstance();
                const settingsKeys = [
                  'lang',
                  'app_mode',
                  'tajweed_click_count',
                  'has_clicked_tajweed_word',
                  'theme',
                  'blurMode',
                  'mushafMode',
                  'autoScrollSpeed',
                  'has_chosen_speed',
                  'has_seen_maglis_explanation',
                  'fontSize',
                  'tajweed_has_custom_config',
                  'tajweed_check_madd',
                  'tajweed_check_tashkeel',
                  'tajweed_check_ghunnah',
                  'tajweed_check_shaddah',
                  'tajweed_check_qalqalah',
                  'tajweed_check_letter_swap',
                  'tajweed_check_plain_letters',
                  'seen_banner_ids',
                  'has_chosen_theme',
                  'has_seen_app_guide_v1',
                ];
                for (final key in settingsKeys) {
                  await prefs.remove(key);
                }
                await OnboardingCoach.instance.resetAll();
                if (context.mounted) {
                  await app.load();
                  if (context.mounted) {
                    Navigator.of(context).pop();
                    app.showSettingsResetBanner();
                  }
                }
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSection(_SettingsSection section, ThemeColors c) {
    final entries = section.entries;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        UiSectionTitle(section.title),
        UiGroup(children: [for (final e in entries) e.child]),
        const SizedBox(height: 10),
      ],
    );
  }
}

class SettingsSheet extends StatelessWidget {
  const SettingsSheet({super.key});

  @override
  Widget build(BuildContext context) {
    return AppBottomSheet(
      maxHeightFactor: 0.65,
      isFixed: false,
      headerBuilder: (context, c, isAr, isDark) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 14, 8),
        child: Row(
          children: [
            Expanded(
              child: Text(
                isAr ? 'الإعدادات' : 'Settings',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: UiType.title(c.text, isAr: isAr, size: 19),
              ),
            ),
            IconButton(
              tooltip: isAr ? 'إغلاق' : 'Close',
              style: IconButton.styleFrom(
                backgroundColor: isDark
                    ? Colors.white.withValues(alpha: 0.07)
                    : c.surfaceHigh,
                foregroundColor: c.textSecondary,
                shape: const CircleBorder(),
                minimumSize: const Size(40, 40),
                padding: EdgeInsets.zero,
              ),
              onPressed: () => Navigator.of(context).pop(),
              icon: const Icon(Icons.close_rounded, size: 20),
            ),
          ],
        ),
      ),
      child: const SettingsPage(),
    );
  }
}

class FontSliderTile extends StatefulWidget {
  final ThemeColors c;
  final AppState app;
  final bool isAr;

  const FontSliderTile({
    super.key,
    required this.c,
    required this.app,
    required this.isAr,
  });

  @override
  State<FontSliderTile> createState() => _FontSliderTileState();
}

class _FontSliderTileState extends State<FontSliderTile> {
  late double _localSize;

  @override
  void initState() {
    super.initState();
    _localSize = widget.app.fontSize.clamp(16.0, 42.0);
    widget.app.fontSizeNotifier.addListener(_onExternalChange);
  }

  void _onExternalChange() {
    final next = widget.app.fontSize.clamp(16.0, 42.0);
    if (mounted && (next - _localSize).abs() > 0.01) {
      setState(() => _localSize = next);
    }
  }

  @override
  void dispose() {
    widget.app.fontSizeNotifier.removeListener(_onExternalChange);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.c;
    final app = widget.app;
    final isAr = widget.isAr;
    final isDark = app.isDarkMode;

    return SettingTile(
      iconWidget: Text(
        'Aa',
        style: TextStyle(
          fontFamily: UiFont.display,
          color: c.primary,
          fontSize: 14.5,
          fontWeight: FontWeight.w800,
          letterSpacing: -0.5,
        ),
      ),
      title: isAr ? 'حجم الخط' : 'Font size',
      c: c,
      trailing: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: c.primary.withValues(alpha: isDark ? 0.18 : 0.10),
          borderRadius: BorderRadius.circular(UiRadius.xs),
        ),
        child: Text(
          isAr
              ? QuranTypography.toArabicDigits(_localSize.toStringAsFixed(0))
              : _localSize.toStringAsFixed(0),
          style: UiType.number(c.primary, size: 12, letterSpacing: 0),
        ),
      ),
      bottom: Row(
        children: [
          Text(
            'أ',
            style: TextStyle(
              fontFamily: 'HafsSmart',
              color: c.muted,
              fontSize: 12,
            ),
          ),
          Expanded(
            child: SliderTheme(
              data: SliderThemeData(
                thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
                overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
                trackHeight: 3.5,
                activeTrackColor: c.primary,
                inactiveTrackColor:
                    isDark ? Colors.white.withValues(alpha: 0.12) : c.border,
                thumbColor: c.primary,
                overlayColor: c.primary.withValues(alpha: 0.15),
              ),
              child: Slider(
                value: _localSize,
                min: 16.0,
                max: 42.0,
                onChanged: (v) {
                  setState(() => _localSize = v);
                  app.setFontSize(v);
                },
                onChangeEnd: (v) {
                  app.setFontSize(v, persistImmediately: true);
                },
              ),
            ),
          ),
          Text(
            'أ',
            style: TextStyle(
              fontFamily: 'HafsSmart',
              color: c.muted,
              fontSize: 20,
            ),
          ),
        ],
      ),
    );
  }
}

class AutoScrollSliderTile extends StatefulWidget {
  final ThemeColors c;
  final AppState app;
  final bool isAr;

  const AutoScrollSliderTile({
    super.key,
    required this.c,
    required this.app,
    required this.isAr,
  });

  @override
  State<AutoScrollSliderTile> createState() => _AutoScrollSliderTileState();
}

class _AutoScrollSliderTileState extends State<AutoScrollSliderTile> {
  late double _localSpeed;

  @override
  void initState() {
    super.initState();
    _localSpeed = widget.app.autoScrollSpeed
        .clamp(0, AppState.speedLabels.length - 1)
        .toDouble();
    widget.app.autoScrollSpeedNotifier.addListener(_onExternalChange);
  }

  void _onExternalChange() {
    final next = widget.app.autoScrollSpeed
        .clamp(0, AppState.speedLabels.length - 1)
        .toDouble();
    if (mounted && (next - _localSpeed).abs() > 0.01) {
      setState(() => _localSpeed = next);
    }
  }

  @override
  void dispose() {
    widget.app.autoScrollSpeedNotifier.removeListener(_onExternalChange);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.c;
    final app = widget.app;
    final isAr = widget.isAr;
    final isDark = app.isDarkMode;
    const labels = AppState.speedLabels;
    final Color accent = c.info;

    return SettingTile(
      icon: Icons.speed_rounded,
      accent: accent,
      title: isAr ? 'سرعة التمرير التلقائي' : 'Auto-scroll speed',
      c: c,
      trailing: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: accent.withValues(alpha: isDark ? 0.18 : 0.10),
          borderRadius: BorderRadius.circular(UiRadius.xs),
        ),
        child: Text(
          labels[_localSpeed.toInt()],
          maxLines: 1,
          style: UiType.number(accent, size: 12, letterSpacing: 0),
        ),
      ),
      bottom: SliderTheme(
        data: SliderThemeData(
          thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
          overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
          trackHeight: 3.5,
          activeTrackColor: accent,
          inactiveTrackColor:
              isDark ? Colors.white.withValues(alpha: 0.12) : c.border,
          thumbColor: accent,
          overlayColor: accent.withValues(alpha: 0.15),
          tickMarkShape: const RoundSliderTickMarkShape(tickMarkRadius: 1.5),
          activeTickMarkColor: Colors.white,
          inactiveTickMarkColor: isDark
              ? Colors.white.withValues(alpha: 0.15)
              : c.muted.withValues(alpha: 0.30),
        ),
        child: Slider(
          value: _localSpeed,
          min: 0,
          max: (labels.length - 1).toDouble(),
          divisions: labels.length - 1,
          label: labels[_localSpeed.toInt()],
          onChanged: (v) {
            setState(() => _localSpeed = v);
          },
          onChangeEnd: (v) {
            app.setAutoScrollSpeed(v.toInt());
          },
        ),
      ),
    );
  }
}
