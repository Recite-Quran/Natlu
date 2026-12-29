import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../../audio/quran_download_service.dart';
import '../../../core/app_state.dart';
import '../../../l10n/l10n.dart';
import '../../design/ui_style.dart';
import '../../feature_hints.dart';
import '../../onboarding_screen.dart';
import 'app_picker_dialogs.dart' show LanguageDialog, themeName;
import 'dialog_service.dart';

/// One row of the settings: an icon, its name, and the value or control.
class SettingTile extends StatelessWidget {
  final IconData icon;
  final String title;
  final int titleLines;

  /// A small line under a [title] of several lines.
  final String? note;
  final ThemeColors c;
  final Widget? trailing;
  final Widget? bottom;
  final VoidCallback? onTap;

  const SettingTile({
    super.key,
    required this.icon,
    required this.title,
    this.titleLines = 1,
    this.note,
    required this.c,
    this.trailing,
    this.bottom,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final style = UiType.body(
      c.text,
      size: 15.5,
      weight: FontWeight.w500,
      height: 1.35,
    );
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
        child: Column(
          children: [
            ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 42),
              child: Row(
                children: [
                  Icon(icon, size: 23, color: c.primary),
                  const SizedBox(width: 14),
                  Expanded(
                    child: titleLines > 1
                        ? Text.rich(
                            TextSpan(
                              text: title,
                              children: [
                                if (note != null)
                                  TextSpan(
                                    text: '\n$note',
                                    style: UiType.body(c.muted, size: 13),
                                  ),
                              ],
                            ),
                            maxLines: titleLines,
                            style: style,
                          )
                        : FittedBox(
                            // One word cannot wrap, so it shrinks instead.
                            fit: BoxFit.scaleDown,
                            alignment: AlignmentDirectional.centerStart,
                            child: Text(title, maxLines: 1, style: style),
                          ),
                  ),
                  if (trailing != null) ...[
                    const SizedBox(width: 12),
                    trailing!,
                  ],
                ],
              ),
            ),
            // The slider brings a tall touch area of its own.
            if (bottom != null) SizedBox(height: 34, child: bottom),
          ],
        ),
      ),
    );
  }
}

class QuranDownloadTile extends StatelessWidget {
  static final Listenable _downloadListenable = Listenable.merge([
    QuranDownloadService.instance.isDownloading,
    QuranDownloadService.instance.progress,
  ]);

  final ThemeColors c;
  final bool isDark;

  const QuranDownloadTile({
    super.key,
    required this.c,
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
        final l10n = context.l10n;

        return SettingTile(
          icon: Icons.headphones_outlined,
          title: l10n.settingsDownload,
          c: c,
          onTap: () {
            unawaited(FeatureHints.instance.used(FeatureHint.download));
            unawaited(AudioDownloadDialog.show(context));
          },
          trailing: isDownloading
              ? Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      l10n.digits(l10n.percent(percent)),
                      style: UiType.number(
                        c.primary,
                        size: 14,
                        letterSpacing: 0,
                      ),
                    ),
                    const SizedBox(width: 8),
                    SizedBox.square(
                      dimension: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2.6,
                        value: progress.clamp(0.0, 1.0),
                        color: c.primary,
                        backgroundColor: c.primary.withValues(alpha: 0.18),
                      ),
                    ),
                  ],
                )
              : const UiChevron(),
        );
      },
    );
  }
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
    AppState.instance.tajweedColorsNotifier,
    AppState.instance.forceFallbackNotifier,
  ]);

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _listenable,
      builder: (context, _) {
        final app = AppState.instance;
        final c = app.colors;
        final l10n = context.l10n;
        final isDark = app.isDarkMode;
        final groups = _buildGroups(context, c, l10n, isDark, app);
        return SingleChildScrollView(
          physics: const BouncingScrollPhysics(),
          padding: EdgeInsets.only(bottom: widget.bottomPadding),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _SettingsCard(groups.first, c, isDark),
              if (app.isMushafMode) ...[
                const InlineHint(
                  FeatureHint.tajweedColors,
                  padding: EdgeInsets.fromLTRB(16, 0, 16, 10),
                ),
                HintGlow(
                  hints: const {FeatureHint.tajweedColors},
                  radius: UiRadius.card,
                  child: _SettingsCard(
                    [_buildTajweedColorsTile(c, l10n, app)],
                    c,
                    isDark,
                  ),
                ),
              ],
              for (final group in groups.skip(1)) _SettingsCard(group, c, isDark),
              _SettingsCard([_buildTelegramTile(c, l10n)], c, isDark),
              _buildBottomLabels(context, c, l10n),
            ],
          ),
        );
      },
    );
  }

  /// What is chosen now, on a row that opens the choices.
  static Widget _value(String text, ThemeColors c) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Text(
        text,
        maxLines: 1,
        style: UiType.body(c.textSecondary, size: 14.5),
      ),
      const SizedBox(width: 2),
      const UiChevron(),
    ],
  );

  /// The rows, one card for each group.
  List<List<Widget>> _buildGroups(
    BuildContext context,
    ThemeColors c,
    AppLocalizations l10n,
    bool isDark,
    AppState app,
  ) {
    return [
      [
        SettingTile(
          icon: Icons.palette_outlined,
          title: l10n.settingsTheme,
          c: c,
          onTap: () => DialogService.showThemeSelection(
            context,
            onThemeSelected: () {},
            barrierDismissible: true,
            allowDone: true,
          ),
          trailing: _value(themeName(l10n, app.theme), c),
        ),
        SettingTile(
          icon: Icons.language_rounded,
          title: l10n.settingsLanguage,
          c: c,
          onTap: () => LanguageDialog.show(context),
          trailing: _value(app.lang.nativeName, c),
        ),
        // A browser cannot keep the recordings.
        if (!kIsWeb) QuranDownloadTile(c: c, isDark: isDark),
      ],
      if (!app.isMushafMode)
        [
          FontSliderTile(c: c, app: app),
          AutoScrollSliderTile(c: c, app: app),
        ],
      // For testing the offline engine; the released app does not have it.
      if (!kReleaseMode)
        [
          SettingTile(
            icon: Icons.bug_report_outlined,
            title: 'Force offline engine (test)',
            c: c,
            onTap: () => app.forceFallbackNotifier.value =
                !app.forceFallbackNotifier.value,
            trailing: Switch(
              value: app.forceFallbackNotifier.value,
              activeTrackColor: c.primary,
              onChanged: (on) => app.forceFallbackNotifier.value = on,
            ),
          ),
        ],
    ];
  }

  Widget _buildTajweedColorsTile(
    ThemeColors c,
    AppLocalizations l10n,
    AppState app,
  ) {
    void toggle(bool on) {
      unawaited(FeatureHints.instance.used(FeatureHint.tajweedColors));
      unawaited(app.setTajweedColors(on));
    }

    return SettingTile(
      icon: Icons.format_color_text_rounded,
      title: l10n.settingsTajweedColors,
      c: c,
      onTap: () => toggle(!app.isTajweedColorsOn),
      trailing: Switch(
        value: app.isTajweedColorsOn,
        activeTrackColor: c.primary,
        onChanged: toggle,
      ),
    );
  }

  Widget _buildTelegramTile(ThemeColors c, AppLocalizations l10n) => SettingTile(
    icon: Icons.telegram,
    title: l10n.settingsTelegram,
    note: l10n.settingsTelegramNote,
    // Small phones with large letters need them all.
    titleLines: 5,
    c: c,
    onTap: () async {
      final uri = Uri.parse('https://t.me/AlQuranElMageed');
      try {
        await launchUrl(uri, mode: LaunchMode.externalApplication);
      } catch (_) {}
    },
    trailing: UiMirrorInRtl(
      child: Icon(Icons.arrow_outward_rounded, size: 19, color: c.muted),
    ),
  );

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
              Icon(icon, size: 16, color: c.textSecondary),
              const SizedBox(width: 4),
              Text(text, style: UiType.body(c.textSecondary, size: 13.5)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildBottomLabels(BuildContext context, ThemeColors c, AppLocalizations l10n) {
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
              text: l10n.guideTitle,
              onTap: () {
                final rootCtx = Navigator.of(
                  context,
                  rootNavigator: true,
                ).context;
                Navigator.of(context).pop();
                if (rootCtx.mounted) {
                  unawaited(FeatureGuideSheet.show(rootCtx));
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
              text: l10n.settingsReset,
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
                  'fontSize',
                  'tajweed_check_madd',
                  'tajweed_check_tashkeel',
                  'tajweed_check_ghunnah',
                  'tajweed_check_shaddah',
                  'tajweed_check_qalqalah',
                  'tajweed_check_letter_swap',
                  'tajweed_check_plain_letters',
                  AppState.strictMatchingKey,
                  AppState.teacherKey,
                  AppState.tajweedColorsKey,
                  'seen_banner_ids',
                  OnboardingScreen.doneKey,
                ];
                for (final key in settingsKeys) {
                  await prefs.remove(key);
                }
                await FeatureHints.instance.reset();
                await DockLabels.instance.reset();
                await app.load();
                if (!context.mounted) return;
                final navigator = Navigator.of(context)..pop();
                app.showSettingsResetBanner();
                if (navigator.mounted) {
                  await OnboardingScreen.showIfNeeded(navigator.context);
                }
              },
            ),
          ],
        ),
      ),
    );
  }
}

/// A group of rows on one card, with a hairline between them.
class _SettingsCard extends StatelessWidget {
  final List<Widget> rows;
  final ThemeColors c;
  final bool isDark;

  const _SettingsCard(this.rows, this.c, this.isDark);

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
    child: Material(
      color: UiFill.card(c, isDark),
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(UiRadius.card),
        side: BorderSide(color: UiFill.line(c, isDark)),
      ),
      child: Column(
        children: [
          for (final (i, row) in rows.indexed) ...[
            if (i > 0) const UiDivider(indent: 51, endIndent: 14),
            row,
          ],
        ],
      ),
    ),
  );
}

class SettingsSheet extends StatelessWidget {
  const SettingsSheet({super.key});

  @override
  Widget build(BuildContext context) {
    return AppBottomSheet(
      maxHeightFactor: 0.65,
      headerBuilder: (context, c, isDark) =>
          AppSheetHeader(title: context.l10n.dockSettings),
      child: const HintPointerHost(child: SettingsPage()),
    );
  }
}

class FontSliderTile extends StatefulWidget {
  final ThemeColors c;
  final AppState app;

  const FontSliderTile({
    super.key,
    required this.c,
    required this.app,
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
    final l10n = context.l10n;
    final isDark = app.isDarkMode;

    return SettingTile(
      icon: Icons.format_size_rounded,
      title: l10n.settingsFontSize,
      c: c,
      trailing: Text(
        l10n.digits(_localSize.round()),
        style: UiType.number(c.primary, size: 15, letterSpacing: 0),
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
                thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 10),
                overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
                trackHeight: 5,
                activeTrackColor: c.primary,
                inactiveTrackColor: isDark
                    ? Colors.white.withValues(alpha: 0.12)
                    : c.border,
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

  const AutoScrollSliderTile({
    super.key,
    required this.c,
    required this.app,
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
    final l10n = context.l10n;
    final isDark = app.isDarkMode;
    const labels = AppState.speedLabels;
    final Color accent = c.primary;

    return SettingTile(
      icon: Icons.speed_rounded,
      title: l10n.settingsScrollSpeed,
      c: c,
      trailing: Text(
        context.l10n.speed(_localSpeed.toInt()),
        maxLines: 1,
        style: UiType.number(accent, size: 15, letterSpacing: 0),
      ),
      bottom: SliderTheme(
        data: SliderThemeData(
          thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 10),
          overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
          trackHeight: 5,
          activeTrackColor: accent,
          inactiveTrackColor: isDark
              ? Colors.white.withValues(alpha: 0.12)
              : c.border,
          thumbColor: accent,
          overlayColor: accent.withValues(alpha: 0.15),
          tickMarkShape: const RoundSliderTickMarkShape(tickMarkRadius: 1.5),
          activeTickMarkColor: c.onPrimary,
          inactiveTickMarkColor: isDark
              ? Colors.white.withValues(alpha: 0.15)
              : c.muted.withValues(alpha: 0.30),
        ),
        child: Slider(
          value: _localSpeed,
          min: 0,
          max: (labels.length - 1).toDouble(),
          divisions: labels.length - 1,
          label: context.l10n.speed(_localSpeed.toInt()),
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
