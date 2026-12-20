import 'package:flutter/material.dart';
import '../../../core/app_state.dart';
import '../../design/ui_style.dart';

// ══════════════════════════════════════════════════════════════════════════════
// 1. DESIGN TOKENS
// ══════════════════════════════════════════════════════════════════════════════

/// Centralized design tokens for all dialogs, modal sheets, and popups.
///
/// Every value here delegates to the shared [UiRadius] / [UiShadow] scale so
/// the whole app speaks one design language.
abstract final class DialogTokens {
  // ── Radii ──
  static const double dialogRadius = UiRadius.sheet;
  static const double sheetRadius = UiRadius.sheet;
  static const double handleRadius = UiRadius.pill;
  static const double cardRadius = UiRadius.lg;
  static const double buttonRadius = UiRadius.md;
  static const double pillRadius = UiRadius.pill;

  // ── Handle Dimensions ──
  static const double handleWidth = 38.0;
  static const double handleHeight = 4.0;

  // ── Insets & Sizing ──
  static const double defaultDialogMaxWidth = 404.0;
  static const double defaultSheetMaxHeightFactor = 0.88;

  /// The one height every bottom sheet in the app occupies.
  static const double sheetHeightFactor = 0.65;

  static const EdgeInsets dialogInsetPadding =
      EdgeInsets.symmetric(horizontal: 20, vertical: 24);
  static const EdgeInsets dialogContentPadding = EdgeInsets.all(22);

  // ── Barrier Dimming ──
  /// Light dim used by bottom sheets: the reading surface stays legible
  /// behind the sheet, exactly like WhatsApp / Google Meet.
  static const Color sheetBarrierColor = Color(0x4D000000); // black 30%

  /// Palette-aware modal dim for centred dialogs: deeper on the OLED Black
  /// theme so cards pop.
  static Color get barrierColor => Colors.black.withValues(
        alpha: AppState.instance.isDarkMode ? 0.72 : 0.42,
      );

  // ── Borders ──
  static BorderSide borderSide(ThemeColors c, bool isDark) => BorderSide(
        color: isDark
            ? Colors.white.withValues(alpha: 0.08)
            : c.border.withValues(alpha: 0.60),
        width: 1.0,
      );

  static BorderSide sheetBorderSide(ThemeColors c, bool isDark) => BorderSide(
        color: isDark
            ? Colors.white.withValues(alpha: 0.08)
            : c.border.withValues(alpha: 0.65),
        width: 1.0,
      );

  // ── Elevation Shadows ──
  static List<BoxShadow> dialogShadow(bool isDark) => UiShadow.card(isDark);

  static List<BoxShadow> sheetShadow(bool isDark) => UiShadow.upward(isDark);
}

/// The one way this app presents a bottom sheet.
///
/// Every sheet — settings, surah, tajweed, error detail and the Quran Meeting
/// sheet — goes through here, so they all share the same light dim, the same
/// 220ms-in / 160ms-out motion and the same transparent Material wrapper.
abstract final class AppSheets {
  static Future<T?> show<T>(
    BuildContext context, {
    required WidgetBuilder builder,
    bool useRootNavigator = false,
    bool isDismissible = true,
    bool enableDrag = true,
    BoxConstraints? constraints,
  }) {
    return showModalBottomSheet<T>(
      context: context,
      isScrollControlled: true,
      useRootNavigator: useRootNavigator,
      useSafeArea: false,
      backgroundColor: Colors.transparent,
      barrierColor: DialogTokens.sheetBarrierColor,
      elevation: 0,
      enableDrag: enableDrag,
      isDismissible: isDismissible,
      constraints: constraints,
      sheetAnimationStyle: UiMotion.sheetAnimation,
      builder: builder,
    );
  }
}

// ══════════════════════════════════════════════════════════════════════════════
// 2. ATOMIC MICRO-COMPONENTS
// ══════════════════════════════════════════════════════════════════════════════

/// Standardized drag handle bar for bottom sheets.
class AppDragHandle extends StatelessWidget {
  final double width;
  final double height;
  final EdgeInsetsGeometry padding;

  const AppDragHandle({
    super.key,
    this.width = DialogTokens.handleWidth,
    this.height = DialogTokens.handleHeight,
    this.padding = const EdgeInsets.only(top: 10, bottom: 8),
  });

  @override
  Widget build(BuildContext context) {
    final c = AppState.instance.colors;
    return Center(
      child: Padding(
        padding: padding,
        child: Container(
          width: width,
          height: height,
          decoration: BoxDecoration(
            color: c.muted.withValues(alpha: 0.35),
            borderRadius: BorderRadius.circular(DialogTokens.handleRadius),
          ),
        ),
      ),
    );
  }
}

/// Tactile button wrapper with spring scale press feedback.
class AppScaleButton extends StatefulWidget {
  final Widget child;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final double scaleDown;
  final Duration duration;

  const AppScaleButton({
    super.key,
    required this.child,
    required this.onTap,
    this.onLongPress,
    this.scaleDown = 0.96,
    this.duration = UiMotion.instant,
  });

  @override
  State<AppScaleButton> createState() => _AppScaleButtonState();
}

class _AppScaleButtonState extends State<AppScaleButton> {
  final ValueNotifier<bool> _isDown = ValueNotifier<bool>(false);

  @override
  void dispose() {
    _isDown.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: (_) => _isDown.value = true,
      onTapUp: (_) => _isDown.value = false,
      onTapCancel: () => _isDown.value = false,
      onTap: widget.onTap,
      onLongPress: widget.onLongPress,
      child: ValueListenableBuilder<bool>(
        valueListenable: _isDown,
        child: widget.child,
        builder: (_, isDown, child) => AnimatedScale(
          scale: isDown ? widget.scaleDown : 1.0,
          duration: widget.duration,
          curve: isDown ? Curves.easeOutQuad : Curves.easeOutBack,
          child: child,
        ),
      ),
    );
  }
}

/// Smooth segmented pill selector (iOS / Meet style).
class AppSegmentedPillSelector extends StatelessWidget {
  final List<String> labels;
  final List<IconData>? icons;
  final int selected;
  final ThemeColors c;
  final ValueChanged<int> onSelected;
  final double height;

  const AppSegmentedPillSelector({
    super.key,
    required this.labels,
    this.icons,
    required this.selected,
    required this.c,
    required this.onSelected,
    this.height = 40.0,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = AppState.instance.isDarkMode;
    return Container(
      height: height,
      padding: const EdgeInsets.all(3.5),
      decoration: BoxDecoration(
        color: isDark ? Colors.white.withValues(alpha: 0.05) : c.surfaceHigh,
        borderRadius: BorderRadius.circular(DialogTokens.pillRadius),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final pillWidth = constraints.maxWidth / labels.length;
          return Stack(
            children: [
              AnimatedPositioned(
                duration: UiMotion.normal,
                curve: UiMotion.curve,
                left: Directionality.of(context) == TextDirection.ltr
                    ? selected * pillWidth
                    : (labels.length - 1 - selected) * pillWidth,
                top: 0,
                bottom: 0,
                width: pillWidth,
                child: Container(
                  decoration: BoxDecoration(
                    color: isDark ? c.surfaceVariant : c.surface,
                    borderRadius: BorderRadius.circular(DialogTokens.pillRadius),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black
                            .withValues(alpha: isDark ? 0.32 : 0.07),
                        blurRadius: 8,
                        offset: const Offset(0, 2),
                      ),
                    ],
                  ),
                ),
              ),
              Row(
                children: List.generate(labels.length, (i) {
                  final isSel = i == selected;
                  return Expanded(
                    child: GestureDetector(
                      onTap: () => onSelected(i),
                      behavior: HitTestBehavior.opaque,
                      child: Center(
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            if (icons != null && i < icons!.length) ...[
                              Icon(
                                icons![i],
                                size: 16,
                                color: isSel ? c.primary : c.muted,
                              ),
                              const SizedBox(width: 6),
                            ],
                            Flexible(
                              child: AnimatedDefaultTextStyle(
                                duration: UiMotion.fast,
                                style: TextStyle(
                                  color: isSel ? c.text : c.muted,
                                  fontFamily: UiFont.display,
                                  fontSize: 13,
                                  fontWeight:
                                      isSel ? FontWeight.w700 : FontWeight.w500,
                                ),
                                child: Text(
                                  labels[i],
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  textAlign: TextAlign.center,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                }),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// Hero icon badge displayed prominently at the top of dialogs.
class AppDialogHeroIcon extends StatelessWidget {
  final IconData icon;
  final Color? color;
  final double iconSize;
  final double padding;
  final bool isCircle;

  const AppDialogHeroIcon({
    super.key,
    required this.icon,
    this.color,
    this.iconSize = 28,
    this.padding = 14,
    this.isCircle = true,
  });

  @override
  Widget build(BuildContext context) {
    final app = AppState.instance;
    final c = app.colors;
    final isDark = app.isDarkMode;
    final tint = color ?? c.primary;

    return Container(
      padding: EdgeInsets.all(padding * 0.30),
      decoration: BoxDecoration(
        shape: isCircle ? BoxShape.circle : BoxShape.rectangle,
        borderRadius: isCircle ? null : BorderRadius.circular(UiRadius.lg),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            tint.withValues(alpha: isDark ? 0.20 : 0.13),
            tint.withValues(alpha: isDark ? 0.09 : 0.06),
          ],
        ),
        border: Border.all(color: tint.withValues(alpha: 0.18)),
      ),
      child: Container(
        padding: EdgeInsets.all(padding * 0.70),
        decoration: BoxDecoration(
          shape: isCircle ? BoxShape.circle : BoxShape.rectangle,
          borderRadius: isCircle ? null : BorderRadius.circular(UiRadius.md),
          color: tint.withValues(alpha: isDark ? 0.16 : 0.10),
        ),
        child: Icon(icon, color: tint, size: iconSize),
      ),
    );
  }
}

/// Subtle informative banner used across dialogs to highlight tips or caveats.
class AppDialogInfoBanner extends StatelessWidget {
  final String text;
  final IconData? icon;
  final Color? accentColor;
  final TextAlign textAlign;

  const AppDialogInfoBanner({
    super.key,
    required this.text,
    this.icon,
    this.accentColor,
    this.textAlign = TextAlign.center,
  });

  @override
  Widget build(BuildContext context) {
    final app = AppState.instance;
    final c = app.colors;
    final isDark = app.isDarkMode;
    final accent = accentColor ?? c.muted;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: isDark
            ? Colors.white.withValues(alpha: 0.045)
            : c.surfaceHigh.withValues(alpha: 0.8),
        borderRadius: BorderRadius.circular(UiRadius.md),
        border: Border.all(color: accent.withValues(alpha: 0.12)),
      ),
      child: icon != null
          ? Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(icon, size: 17, color: accent),
                const SizedBox(width: 9),
                Expanded(
                  child: Text(
                    text,
                    textAlign: textAlign,
                    style: UiType.caption(
                      c.textSecondary,
                      size: 12.5,
                      weight: FontWeight.w500,
                      height: 1.4,
                    ),
                  ),
                ),
              ],
            )
          : Text(
              text,
              textAlign: textAlign,
              style: UiType.caption(
                c.textSecondary,
                size: 12.5,
                weight: FontWeight.w500,
                height: 1.4,
              ),
            ),
    );
  }
}

/// Action item specification for [AppDialogActionButtons].
class AppDialogActionItem {
  final String label;
  final VoidCallback onPressed;
  final bool isDestructive;
  final bool isLoading;

  const AppDialogActionItem({
    required this.label,
    required this.onPressed,
    this.isDestructive = false,
    this.isLoading = false,
  });
}

/// Unified dialog action button row (Primary + Optional Secondary).
class AppDialogActionButtons extends StatelessWidget {
  final AppDialogActionItem primary;
  final AppDialogActionItem? secondary;

  const AppDialogActionButtons({
    super.key,
    required this.primary,
    this.secondary,
  });

  @override
  Widget build(BuildContext context) {
    final app = AppState.instance;
    final c = app.colors;
    final isDark = app.isDarkMode;

    final Color face = primary.isDestructive ? c.red : c.primary;
    final Color ink = primary.isDestructive ? Colors.white : c.onPrimary;

    final primaryBtn = SizedBox(
      height: 52,
      child: FilledButton(
        onPressed: primary.isLoading ? null : primary.onPressed,
        style: FilledButton.styleFrom(
          backgroundColor: face,
          foregroundColor: ink,
          elevation: 0,
          shadowColor: Colors.transparent,
          minimumSize: const Size(0, 52),
          padding: const EdgeInsets.symmetric(horizontal: 16),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(DialogTokens.buttonRadius),
          ),
        ),
        child: primary.isLoading
            ? SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  valueColor: AlwaysStoppedAnimation<Color>(ink),
                ),
              )
            : FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  primary.label,
                  maxLines: 1,
                  style: UiType.button(ink, size: 15),
                ),
              ),
      ),
    );

    if (secondary == null) {
      return SizedBox(width: double.infinity, child: primaryBtn);
    }

    final secondaryBtn = SizedBox(
      height: 52,
      child: TextButton(
        onPressed: secondary!.isLoading ? null : secondary!.onPressed,
        style: TextButton.styleFrom(
          foregroundColor: secondary!.isDestructive ? c.red : c.textSecondary,
          backgroundColor: isDark
              ? Colors.white.withValues(alpha: 0.045)
              : c.surfaceHigh.withValues(alpha: 0.7),
          minimumSize: const Size(0, 52),
          padding: const EdgeInsets.symmetric(horizontal: 12),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(DialogTokens.buttonRadius),
          ),
        ),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            secondary!.label,
            maxLines: 1,
            style: UiType.button(
              secondary!.isDestructive ? c.red : c.textSecondary,
              size: 14.5,
            ),
          ),
        ),
      ),
    );

    return Row(
      children: [
        Expanded(child: secondaryBtn),
        const SizedBox(width: 10),
        Expanded(flex: 1, child: primaryBtn),
      ],
    );
  }
}

// ══════════════════════════════════════════════════════════════════════════════
// 3. BASE DIALOG SHELL (Centered Modal)
// ══════════════════════════════════════════════════════════════════════════════

typedef AppDialogContentBuilder = Widget Function(
  BuildContext context,
  ThemeColors colors,
  bool isArabic,
  bool isDark,
);

/// Standardized, theme-reactive modal dialog shell for Natlu.
class AppDialog extends StatelessWidget {
  final Widget? heroIcon;
  final String? title;
  final double? titleFontSize;
  final TextStyle? titleStyle;
  final String? subtitle;
  final Widget? banner;
  final Widget? content;
  final AppDialogContentBuilder? contentBuilder;
  final Widget? topTrailing;
  final AppDialogActionItem? primaryAction;
  final AppDialogActionItem? secondaryAction;
  final Widget? customActions;
  final double maxWidth;
  final double? maxHeight;
  final EdgeInsetsGeometry padding;
  final bool scrollable;

  const AppDialog({
    super.key,
    this.heroIcon,
    this.title,
    this.titleFontSize,
    this.titleStyle,
    this.subtitle,
    this.banner,
    this.content,
    this.contentBuilder,
    this.topTrailing,
    this.primaryAction,
    this.secondaryAction,
    this.customActions,
    this.maxWidth = DialogTokens.defaultDialogMaxWidth,
    this.maxHeight,
    this.padding = DialogTokens.dialogContentPadding,
    this.scrollable = false,
  });

  @override
  Widget build(BuildContext context) {
    final app = AppState.instance;

    return RepaintBoundary(
      child: ListenableBuilder(
        listenable: app.themeAndLanguageListenable,
        builder: (context, _) {
          final c = app.colors;
          final isAr = app.isArabic;
          final isDark = app.isDarkMode;

          final effectiveContent = contentBuilder != null
              ? contentBuilder!(context, c, isAr, isDark)
              : content;

          final Widget dialogContent = Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (topTrailing != null) ...[
                Align(
                  alignment: AlignmentDirectional.topEnd,
                  child: topTrailing!,
                ),
                const SizedBox(height: 4),
              ],
              if (heroIcon != null) ...[
                Center(child: heroIcon!),
                const SizedBox(height: 16),
              ],
              if (title != null) ...[
                Text(
                  title!,
                  textAlign: TextAlign.center,
                  style: titleStyle ??
                      UiType.title(
                        c.text,
                        isAr: isAr,
                        size: titleFontSize ?? 19.5,
                      ),
                ),
                if (subtitle != null || banner != null || effectiveContent != null)
                  const SizedBox(height: 8),
              ],
              if (subtitle != null) ...[
                Text(
                  subtitle!,
                  textAlign: TextAlign.center,
                  style: UiType.body(c.textSecondary, size: 14),
                ),
                if (banner != null || effectiveContent != null)
                  const SizedBox(height: 14),
              ],
              if (banner != null) ...[
                banner!,
                if (effectiveContent != null) const SizedBox(height: 14),
              ],
              if (effectiveContent != null) ...[
                if (scrollable)
                  Flexible(
                    child: SingleChildScrollView(
                      physics: const BouncingScrollPhysics(),
                      child: effectiveContent,
                    ),
                  )
                else
                  effectiveContent,
              ],
              if (customActions != null) ...[
                const SizedBox(height: 20),
                customActions!,
              ] else if (primaryAction != null) ...[
                const SizedBox(height: 20),
                AppDialogActionButtons(
                  primary: primaryAction!,
                  secondary: secondaryAction,
                ),
              ],
            ],
          );

          return Directionality(
            textDirection: isAr ? TextDirection.rtl : TextDirection.ltr,
            child: Dialog(
              backgroundColor: Colors.transparent,
              elevation: 0,
              insetPadding: DialogTokens.dialogInsetPadding,
              child: Container(
                constraints: BoxConstraints(
                  maxWidth: maxWidth,
                  maxHeight: maxHeight ?? double.infinity,
                ),
                decoration: BoxDecoration(
                  color: c.surface,
                  borderRadius: BorderRadius.circular(DialogTokens.dialogRadius),
                  border: Border.all(
                    color: isDark
                        ? Colors.white.withValues(alpha: 0.08)
                        : c.border.withValues(alpha: 0.55),
                    width: 1,
                  ),
                  boxShadow: DialogTokens.dialogShadow(isDark),
                ),
                padding: padding,
                child: scrollable
                    ? dialogContent
                    : SingleChildScrollView(
                        physics: const ClampingScrollPhysics(),
                        child: dialogContent,
                      ),
              ),
            ),
          );
        },
      ),
    );
  }
}

// ══════════════════════════════════════════════════════════════════════════════
// 4. BASE BOTTOM SHEET SHELL
// ══════════════════════════════════════════════════════════════════════════════

typedef AppBottomSheetContentBuilder = Widget Function(
  BuildContext context,
  ThemeColors colors,
  bool isArabic,
  bool isDark,
);

/// Standardized, theme-reactive modal bottom sheet shell for Natlu.
class AppBottomSheet extends StatefulWidget {
  final Widget? child;
  final AppBottomSheetContentBuilder? builder;
  final Widget? header;
  final AppBottomSheetContentBuilder? headerBuilder;
  final double maxHeightFactor;
  final bool isFixed;
  final bool showHandle;
  final EdgeInsetsGeometry padding;
  final Listenable? extraListenable;

  const AppBottomSheet({
    super.key,
    this.child,
    this.builder,
    this.header,
    this.headerBuilder,
    this.maxHeightFactor = DialogTokens.defaultSheetMaxHeightFactor,
    this.isFixed = false,
    this.showHandle = true,
    this.padding = EdgeInsets.zero,
    this.extraListenable,
  }) : assert(child != null || builder != null, 'Provide either child or builder');

  @override
  State<AppBottomSheet> createState() => _AppBottomSheetState();
}

class _AppBottomSheetState extends State<AppBottomSheet> {
  late Listenable _listenable;

  @override
  void initState() {
    super.initState();
    _listenable = _buildListenable(widget.extraListenable);
  }

  @override
  void didUpdateWidget(covariant AppBottomSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.extraListenable != widget.extraListenable) {
      _listenable = _buildListenable(widget.extraListenable);
    }
  }

  static Listenable _buildListenable(Listenable? extra) {
    final base = AppState.instance.themeAndLanguageListenable;
    return extra != null ? Listenable.merge([base, extra]) : base;
  }

  @override
  Widget build(BuildContext context) {
    final app = AppState.instance;

    return RepaintBoundary(
      child: ListenableBuilder(
        listenable: _listenable,
        builder: (context, _) {
          final c = app.colors;
          final isAr = app.isArabic;
          final isDark = app.isDarkMode;
          final screenHeight = MediaQuery.sizeOf(context).height;

          final effectiveHeader = widget.headerBuilder != null
              ? widget.headerBuilder!(context, c, isAr, isDark)
              : widget.header;

          final effectiveChild = widget.builder != null
              ? widget.builder!(context, c, isAr, isDark)
              : widget.child!;

          return Directionality(
            textDirection: isAr ? TextDirection.rtl : TextDirection.ltr,
            child: Padding(
              padding: EdgeInsets.only(
                bottom: MediaQuery.viewInsetsOf(context).bottom,
              ),
              child: Container(
                height: widget.isFixed ? screenHeight * widget.maxHeightFactor : null,
                constraints: widget.isFixed
                    ? null
                    : BoxConstraints(
                        maxHeight: screenHeight * widget.maxHeightFactor,
                      ),
                decoration: BoxDecoration(
                  color: c.surface,
                  borderRadius: const BorderRadius.vertical(
                    top: Radius.circular(DialogTokens.sheetRadius),
                  ),
                  border: Border(
                    top: BorderSide(
                      color: isDark
                          ? Colors.white.withValues(alpha: 0.08)
                          : c.border.withValues(alpha: 0.60),
                    ),
                  ),
                  boxShadow: DialogTokens.sheetShadow(isDark),
                ),
                child: Material(
                  color: Colors.transparent,
                  child: SafeArea(
                    top: false,
                    child: widget.isFixed
                        ? Column(
                            children: [
                              if (widget.showHandle) const AppDragHandle(),
                              ?effectiveHeader,
                              Expanded(
                                child: Padding(
                                  padding: widget.padding,
                                  child: effectiveChild,
                                ),
                              ),
                            ],
                          )
                        : Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (widget.showHandle) const AppDragHandle(),
                              ?effectiveHeader,
                              Flexible(
                                child: Padding(
                                  padding: widget.padding,
                                  child: effectiveChild,
                                ),
                              ),
                            ],
                          ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}
