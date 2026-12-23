import 'dart:async';

import 'package:flutter/material.dart';

import '../../../core/app_state.dart';
import '../../../l10n/l10n.dart';
import '../../design/ui_style.dart';
import '../quran_words.dart';
import 'dialog_base.dart';

/// The name of a theme in the app's language.
String themeName(AppLocalizations l10n, AppTheme theme) => switch (theme) {
  AppTheme.white => l10n.themeLight,
  AppTheme.sepia => l10n.themeSepia,
  AppTheme.black => l10n.themeDark,
};

/// Every language under its own name, so a reader finds theirs in any other.
/// The one in use comes first; the rest scroll in a short list.
class LanguageDialog extends StatelessWidget {
  const LanguageDialog({super.key});

  static Future<void> show(BuildContext context) => showDialog<void>(
    context: context,
    barrierColor: DialogTokens.barrierColor,
    builder: (_) => const LanguageDialog(),
  );

  /// Ends in the middle of a row, which shows there is more below.
  static const double _maxHeight = 48 * 5.5;

  @override
  Widget build(BuildContext context) {
    final app = AppState.instance;
    final c = app.colors;
    final current = app.lang;
    final edge = DialogTokens.borderSide(c, app.isDarkMode);
    return AppDialog(
      pinned: true,
      title: context.l10n.settingsLanguage,
      content: Container(
        constraints: const BoxConstraints(maxHeight: _maxHeight),
        foregroundDecoration: BoxDecoration(
          border: Border(top: edge, bottom: edge),
        ),
        child: Scrollbar(
          thumbVisibility: true,
          child: ListView(
            primary: true,
            shrinkWrap: true,
            padding: EdgeInsets.zero,
            children: [
              for (final language in {current, ...AppLanguage.values})
                ListTile(
                  minTileHeight: 48,
                  contentPadding: const EdgeInsets.symmetric(horizontal: 24),
                  selected: language == current,
                  title: Text(
                    language.nativeName,
                    style: UiType.body(
                      language == current ? c.primary : c.text,
                      size: 16,
                      weight: language == current
                          ? FontWeight.w600
                          : FontWeight.w400,
                    ),
                  ),
                  trailing: language == current
                      ? Icon(Icons.check_rounded, size: 20, color: c.primary)
                      : null,
                  onTap: () {
                    Navigator.of(context).pop();
                    app.setLanguage(language);
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }
}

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

class _ThemeSelectionDialogState extends State<ThemeSelectionDialog> {
  Timer? _closeTimer;

  @override
  void dispose() {
    _closeTimer?.cancel();
    super.dispose();
  }

  void _pick(AppTheme theme) {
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
      builder: (context, _) => AppDialog(
        title: context.l10n.settingsTheme,
        content: _ChoiceRow(
          children: [
            for (final theme in AppTheme.values)
              _ChoiceCard(
                label: themeName(context.l10n, theme),
                selected: app.theme == theme,
                onTap: () => _pick(theme),
                child: _MiniMushaf(AppState.colorsOf(theme)),
              ),
          ],
        ),
        primaryAction: widget.showDoneAction
            ? AppDialogActionItem(
                label: context.l10n.done,
                onPressed: () => Navigator.of(context).pop(),
              )
            : null,
      ),
    );
  }
}

/// The reading screen in miniature: a real page and the bottom bar.
class _MiniMushaf extends StatelessWidget {
  final ThemeColors look;

  const _MiniMushaf(this.look);

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: look.bg,
    child: Column(
      children: [
        Expanded(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(10, 12, 10, 4),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                for (int ayah = 1; ayah <= 4; ayah++)
                  Flexible(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: QuranWords(
                        112,
                        ayah,
                        size: 17,
                        color: ayah == 2 ? look.primary : look.text,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
        Container(
          height: 18,
          margin: const EdgeInsets.fromLTRB(8, 0, 8, 8),
          alignment: Alignment.centerRight,
          decoration: BoxDecoration(
            color: look.surface,
            borderRadius: BorderRadius.circular(7),
            border: Border.all(color: look.border),
          ),
          child: Container(
            width: 18,
            decoration: BoxDecoration(
              gradient: UiFill.accent(look.primary),
              borderRadius: BorderRadius.circular(UiRadius.pill),
            ),
          ),
        ),
      ],
    ),
  );
}

class SpeedSelectionDialog extends StatefulWidget {
  final VoidCallback onSpeedSelected;

  const SpeedSelectionDialog({super.key, required this.onSpeedSelected});

  @override
  State<SpeedSelectionDialog> createState() => _SpeedSelectionDialogState();
}

class _SpeedSelectionDialogState extends State<SpeedSelectionDialog>
    with SingleTickerProviderStateMixin {
  static final List<(int, L10nText)> _speeds = [
    (1, (l) => l.speedSlow),
    (2, (l) => l.speedNormal),
    (4, (l) => l.speedFast),
  ];

  late final AnimationController _scroll = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 8),
  );
  int? _picked;
  Timer? _closeTimer;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _scroll.stop();
    } else if (!_scroll.isAnimating) {
      _scroll.repeat();
    }
  }

  @override
  void dispose() {
    _closeTimer?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  void _pick(int speed) {
    setState(() => _picked = speed);
    AppState.instance.setAutoScrollSpeed(speed);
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
      builder: (context, _) => AppDialog(
        title: context.l10n.settingsScrollSpeed,
        content: _ChoiceRow(
          children: [
            for (final (speed, name) in _speeds)
              _ChoiceCard(
                label: name(context.l10n),
                detail: context.l10n.speed(speed),
                selected: (_picked ?? app.autoScrollSpeed) == speed,
                onTap: () => _pick(speed),
                child: RepaintBoundary(
                  child: _ScrollingVerses(_scroll, linesPerLoop: speed * 4),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// A page of the Mushaf moving up at the speed it stands for.
class _ScrollingVerses extends StatelessWidget {
  final Animation<double> scroll;
  final int linesPerLoop;

  const _ScrollingVerses(this.scroll, {required this.linesPerLoop});

  static const double _line = 30;
  static const int _verses = 4;

  @override
  Widget build(BuildContext context) {
    final c = AppState.instance.colors;
    final verses = Column(
      children: [
        // The same four verses again and again, so the loop has no seam.
        for (int i = 0; i < _verses * 3; i++)
          SizedBox(
            height: _line,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: QuranWords(112, i % _verses + 1, size: 17, color: c.text),
            ),
          ),
      ],
    );
    return ExcludeSemantics(
      child: Container(
        color: c.bg,
        foregroundDecoration: BoxDecoration(
          // Lines fade in and out at the edges instead of being cut.
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              c.bg,
              c.bg.withValues(alpha: 0),
              c.bg.withValues(alpha: 0),
              c.bg,
            ],
            stops: const [0, 0.28, 0.72, 1],
          ),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 10),
        child: OverflowBox(
          alignment: Alignment.topCenter,
          maxHeight: double.infinity,
          child: AnimatedBuilder(
            animation: scroll,
            child: verses,
            builder: (_, child) => Transform.translate(
              offset: Offset(
                0,
                -(scroll.value * linesPerLoop % _verses) * _line,
              ),
              child: child,
            ),
          ),
        ),
      ),
    );
  }
}

class _ChoiceRow extends StatelessWidget {
  final List<Widget> children;

  const _ChoiceRow({required this.children});

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 18),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [for (final child in children) Expanded(child: child)],
    ),
  );
}

/// A picture of the option with its name below.
class _ChoiceCard extends StatelessWidget {
  final String label;
  final String? detail;
  final bool selected;
  final VoidCallback onTap;
  final Widget child;

  const _ChoiceCard({
    required this.label,
    this.detail,
    required this.selected,
    required this.onTap,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    final c = AppState.instance.colors;
    return Semantics(
      button: true,
      selected: selected,
      child: AppScaleButton(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 3),
          child: Column(
            children: [
              // The ring keeps a gap from the picture, so it reads as a choice.
              AnimatedContainer(
                duration: UiMotion.fast,
                height: DialogTokens.isShort(context) ? 96 : 150,
                padding: const EdgeInsets.all(3),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(UiRadius.lg),
                  border: Border.all(
                    width: 2.5,
                    color: selected ? c.primary : Colors.transparent,
                  ),
                ),
                child: DecoratedBox(
                  position: DecorationPosition.foreground,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(UiRadius.md),
                    border: Border.all(color: c.text.withValues(alpha: 0.14)),
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(UiRadius.md),
                    child: child,
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Text(
                label,
                maxLines: 1,
                style: UiType.display(
                  selected ? c.primary : c.text,
                  size: 14.5,
                ),
              ),
              if (detail != null) ...[
                const SizedBox(height: 2),
                Text(
                  detail!,
                  maxLines: 1,
                  style: UiType.caption(c.muted, size: 12.5),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
