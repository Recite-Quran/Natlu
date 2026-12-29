import 'package:flutter/material.dart';
import '../../../core/app_state.dart';
import '../../../l10n/l10n.dart';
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
  static const double dialogRadius = UiRadius.dialog;
  static const double sheetRadius = UiRadius.sheet;
  static const double handleRadius = UiRadius.pill;

  // ── Handle Dimensions ──
  static const double handleWidth = 38.0;
  static const double handleHeight = 4.0;

  // ── Insets & Sizing ──
  static const double defaultDialogMaxWidth = 404.0;
  static const double defaultSheetMaxHeightFactor = 0.88;

  /// Flutter's own limit; a wider screen shows the sheet in its middle.
  static const double sheetMaxWidth = 640.0;

  /// A rotated phone: little height, so dialogs drop what is decorative.
  static bool isShort(BuildContext context) =>
      MediaQuery.sizeOf(context).height < 440;

  /// A narrow phone, or a normal one with large text: rows have to give way.
  static bool isTight(BuildContext context) =>
      MediaQuery.sizeOf(context).width /
          MediaQuery.textScalerOf(context).scale(1) <
      340;

  // ── Barrier Dimming ──
  /// Light dim used by bottom sheets: the reading surface stays legible
  /// behind the sheet, exactly like WhatsApp / Google Meet.
  static const Color sheetBarrierColor = Color(0x4D000000); // black 30%

  /// Palette-aware modal dim for centred dialogs: a little deeper on the
  /// dark theme so cards stand out.
  static Color get barrierColor => Colors.black.withValues(
    alpha: AppState.instance.isDarkMode ? 0.60 : 0.40,
  );

  // ── Borders ──
  static BorderSide borderSide(ThemeColors c, bool isDark) =>
      BorderSide(color: UiFill.line(c, isDark));

  // ── Elevation Shadows ──
  static List<BoxShadow> sheetShadow(bool isDark) => UiShadow.upward(isDark);
}

/// The one way this app presents a bottom sheet.
///
/// Every sheet — settings, surah, tajweed, error detail and the Quran Meeting
/// sheet — goes through here, so they all share the same light dim, the same
/// [UiMotion.sheetAnimation] motion and the same transparent Material wrapper.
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
    final c = context.colors;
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
    this.height = 44.0,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = AppState.instance.isDarkMode;
    return Container(
      height: height,
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: UiFill.quiet(c, isDark),
        borderRadius: BorderRadius.circular(UiRadius.sm),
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
                    color: isDark
                        ? Colors.white.withValues(alpha: 0.14)
                        : c.surface,
                    borderRadius: BorderRadius.circular(UiRadius.sm - 3),
                    boxShadow: isDark ? null : UiShadow.card(false),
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
                                color: isSel ? c.text : c.textSecondary,
                              ),
                              const SizedBox(width: 6),
                            ],
                            Flexible(
                              child: AnimatedDefaultTextStyle(
                                duration: UiMotion.fast,
                                style: TextStyle(
                                  color: isSel ? c.text : c.textSecondary,
                                  fontFamily: UiFont.display,
                                  fontFamilyFallback: UiFont.fallback,
                                  fontSize: 13,
                                  fontWeight: isSel
                                      ? FontWeight.w600
                                      : FontWeight.w500,
                                ),
                                child: FittedBox(
                                  fit: BoxFit.scaleDown,
                                  child: Text(labels[i], maxLines: 1),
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

/// A button of an [AppDialog].
class AppDialogActionItem {
  final String label;
  final IconData? icon;
  final VoidCallback? onPressed;
  final bool isDestructive;

  const AppDialogActionItem({
    required this.label,
    this.icon,
    required this.onPressed,
    this.isDestructive = false,
  });
}

// ══════════════════════════════════════════════════════════════════════════════
// 3. BASE DIALOG SHELL (Centered Modal)
// ══════════════════════════════════════════════════════════════════════════════

/// The one dialog of the app: a heading, its content, and one clear action.
class AppDialog extends StatelessWidget {
  /// Picture above the heading, which it centres. Left out on short screens.
  final IconData? icon;
  final String title;
  final String? subtitle;
  final Widget? trailing;
  final Widget? content;
  final AppDialogActionItem? primaryAction;
  final AppDialogActionItem? secondaryAction;
  final Widget? customActions;

  /// The content is a list that scrolls by itself under a fixed heading.
  /// Otherwise heading and content scroll together. The buttons never move.
  final bool pinned;

  /// One height whatever the content, as far as the screen allows. A dialog
  /// that then changes its [title] fades from one view to the other.
  final double? height;

  const AppDialog({
    super.key,
    this.icon,
    required this.title,
    this.subtitle,
    this.trailing,
    this.content,
    this.primaryAction,
    this.secondaryAction,
    this.customActions,
    this.pinned = false,
    this.height,
  });

  static const EdgeInsets _side = EdgeInsets.symmetric(horizontal: 24);

  @override
  Widget build(BuildContext context) {
    final app = AppState.instance;
    return ListenableBuilder(
      listenable: app.themeAndLanguageListenable,
      builder: (context, _) {
        final c = app.colors;
        final bool hasPicture = icon != null && !DialogTokens.isShort(context);
        final TextAlign align = hasPicture ? TextAlign.center : TextAlign.start;
        final body = Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(height: hasPicture ? 28 : 24),
            if (hasPicture) ...[
              Center(
                child: Container(
                  width: 64,
                  height: 64,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: c.primary.withValues(alpha: 0.12),
                  ),
                  child: Icon(icon, size: 30, color: c.primary),
                ),
              ),
              const SizedBox(height: 14),
            ],
            Padding(
              padding: _side,
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      title,
                      textAlign: align,
                      style: UiType.title(c.text, size: 20),
                    ),
                  ),
                  ?trailing,
                ],
              ),
            ),
            if (subtitle != null)
              Padding(
                padding: _side.copyWith(top: 6),
                child: Text(
                  subtitle!,
                  textAlign: align,
                  style: UiType.body(c.textSecondary, size: 14.5),
                ),
              ),
            if (content != null) ...[
              const SizedBox(height: 16),
              if (pinned) Flexible(child: content!) else content!,
            ],
          ],
        );
        final view = Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Flexible(
              fit: height == null ? FlexFit.loose : FlexFit.tight,
              child: pinned
                  ? body
                  : SingleChildScrollView(
                      physics: const ClampingScrollPhysics(),
                      child: body,
                    ),
            ),
            if (customActions != null || primaryAction != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
                child:
                    customActions ??
                    _Actions(primaryAction!, secondaryAction),
              ),
            const SizedBox(height: 20),
          ],
        );
        return Directionality(
          textDirection: app.lang.direction,
          child: Dialog(
            backgroundColor: app.isDarkMode ? c.surfaceHigh : c.surface,
            surfaceTintColor: Colors.transparent,
            elevation: 0,
            insetPadding: EdgeInsets.symmetric(
              horizontal: 20,
              vertical: DialogTokens.isShort(context) ? 10 : 24,
            ),
            constraints: const BoxConstraints(
              maxWidth: DialogTokens.defaultDialogMaxWidth,
            ),
            clipBehavior: Clip.antiAlias,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(DialogTokens.dialogRadius),
              side: app.isDarkMode
                  ? DialogTokens.borderSide(c, true)
                  : BorderSide.none,
            ),
            child: height == null
                ? view
                : AnimatedSwitcher(
                    duration: UiMotion.slow,
                    // The old view is gone before the new one shows.
                    switchInCurve: const Interval(0.4, 1, curve: Curves.easeOut),
                    switchOutCurve: const Interval(0.6, 1),
                    child: SizedBox(
                      key: ValueKey(title),
                      height: height,
                      child: view,
                    ),
                  ),
          ),
        );
      },
    );
  }
}

class _Actions extends StatelessWidget {
  final AppDialogActionItem primary;
  final AppDialogActionItem? secondary;

  const _Actions(this.primary, this.secondary);

  @override
  Widget build(BuildContext context) {
    final main = AppButton(
      label: primary.label,
      icon: primary.icon,
      isDestructive: primary.isDestructive,
      onPressed: primary.onPressed,
    );
    if (secondary == null) return SizedBox(width: double.infinity, child: main);
    final other = AppTextButton(
      label: secondary!.label,
      onPressed: secondary!.onPressed,
      isDestructive: secondary!.isDestructive,
    );
    if (DialogTokens.isTight(context)) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [main, const SizedBox(height: 8), other],
      );
    }
    return Row(
      children: [
        other,
        const SizedBox(width: 10),
        Expanded(child: main),
      ],
    );
  }
}

/// The app's filled button.
class AppButton extends StatelessWidget {
  final String label;
  final IconData? icon;
  final VoidCallback? onPressed;
  final bool isDestructive;

  const AppButton({
    super.key,
    required this.label,
    this.icon,
    required this.onPressed,
    this.isDestructive = false,
  });

  @override
  Widget build(BuildContext context) {
    final c = AppState.instance.colors;
    final Color fill = isDestructive ? UiFill.stop : c.primary;
    final Color ink = onPressed == null
        ? c.muted
        : (isDestructive ? Colors.white : c.onPrimary);
    return FilledButton(
      onPressed: onPressed,
      style: FilledButton.styleFrom(
        backgroundColor: fill,
        disabledBackgroundColor: c.muted.withValues(alpha: 0.18),
        elevation: 0,
        minimumSize: const Size(0, 52),
        padding: const EdgeInsets.symmetric(horizontal: 26),
        shape: UiRadius.buttonShape,
        backgroundBuilder: isDestructive
            ? (context, states, child) =>
                  states.contains(WidgetState.disabled)
                  ? child ?? const SizedBox.shrink()
                  : Ink(
                      decoration: ShapeDecoration(
                        shape: UiRadius.buttonShape,
                        gradient: UiFill.accent(UiFill.stop),
                      ),
                      child: child,
                    )
            : null,
      ),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(icon, size: 20, color: ink),
              const SizedBox(width: 8),
            ],
            Text(label, maxLines: 1, style: UiType.button(ink, size: 15.5)),
          ],
        ),
      ),
    );
  }
}

/// The quiet action next to an [AppButton]: the same shape, only tinted.
class AppTextButton extends StatelessWidget {
  final String label;
  final VoidCallback? onPressed;
  final bool isDestructive;

  const AppTextButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.isDestructive = false,
  });

  @override
  Widget build(BuildContext context) {
    final c = AppState.instance.colors;
    final Color ink = isDestructive ? c.red : c.textSecondary;
    return TextButton(
      onPressed: onPressed,
      style: TextButton.styleFrom(
        foregroundColor: ink,
        backgroundColor: ink.withValues(alpha: 0.08),
        minimumSize: const Size(88, 52),
        padding: const EdgeInsets.symmetric(horizontal: 22),
        shape: UiRadius.buttonShape,
      ),
      child: Text(label, maxLines: 1, style: UiType.button(ink, size: 15)),
    );
  }
}

// ══════════════════════════════════════════════════════════════════════════════
// 4. BASE BOTTOM SHEET SHELL
// ══════════════════════════════════════════════════════════════════════════════

typedef AppBottomSheetContentBuilder =
    Widget Function(
      BuildContext context,
      ThemeColors colors,
      bool isDark,
    );

/// Sheet title with optional leading button, action, and close button.
class AppSheetHeader extends StatelessWidget {
  final String title;

  /// Optional button before the title (e.g. a back arrow).
  final Widget? leading;

  /// A second button before the close button.
  final Widget? action;

  const AppSheetHeader({
    super.key,
    required this.title,
    this.leading,
    this.action,
  });

  @override
  Widget build(BuildContext context) {
    final app = AppState.instance;
    final c = app.colors;
    return Padding(
      padding: EdgeInsetsDirectional.fromSTEB(
        leading != null ? 14 : 22,
        2,
        14,
        10,
      ),
      child: Row(
        children: [
          if (leading != null) ...[leading!, const SizedBox(width: 10)],
          Expanded(
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: UiType.title(c.text, size: leading != null ? 20 : 21),
            ),
          ),
          ?action,
          AppSheetIconButton(
            icon: Icons.close_rounded,
            tooltip: context.l10n.close,
            onPressed: () => Navigator.of(context).pop(),
          ),
        ],
      ),
    );
  }
}

/// Transient pill toast overlaid near the top of a bottom sheet.
class ToastPillOverlay extends StatelessWidget {
  final String? toast;
  final ThemeColors c;
  final double topOffset;

  const ToastPillOverlay({
    super.key,
    required this.toast,
    required this.c,
    this.topOffset = 4,
  });

  @override
  Widget build(BuildContext context) {
    return Positioned(
      left: 16,
      right: 16,
      top: topOffset,
      child: IgnorePointer(
        child: AnimatedSwitcher(
          duration: UiMotion.fast,
          child: toast == null
              ? const SizedBox.shrink(key: ValueKey('no_toast'))
              : Align(
                  key: const ValueKey('toast'),
                  alignment: Alignment.center,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: c.text,
                      borderRadius: BorderRadius.circular(UiRadius.pill),
                    ),
                    child: Text(
                      toast!,
                      maxLines: 2,
                      textAlign: TextAlign.center,
                      style: UiType.display(
                        c.surface,
                        size: 12,
                        weight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
        ),
      ),
    );
  }
}

/// Round quiet button of an [AppSheetHeader].
class AppSheetIconButton extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;

  const AppSheetIconButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    final app = AppState.instance;
    return IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      style: IconButton.styleFrom(
        backgroundColor: UiFill.quiet(app.colors, app.isDarkMode),
        fixedSize: const Size.square(40),
      ),
      icon: Icon(icon, size: 20, color: app.colors.textSecondary),
    );
  }
}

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
  }) : assert(
         child != null || builder != null,
         'Provide either child or builder',
       );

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
          final isDark = app.isDarkMode;
          final screenHeight = MediaQuery.sizeOf(context).height;
          // A sheet as wide as the screen keeps clear of a notch at its side.
          final bool isFullWidth =
              MediaQuery.sizeOf(context).width <= DialogTokens.sheetMaxWidth;
          // A rotated phone is short, so the sheet takes nearly all of it.
          final double heightFactor = screenHeight < 520
              ? 0.94
              : widget.maxHeightFactor;

          final effectiveHeader = widget.headerBuilder != null
              ? widget.headerBuilder!(context, c, isDark)
              : widget.header;

          final effectiveChild = widget.builder != null
              ? widget.builder!(context, c, isDark)
              : widget.child!;

          return Directionality(
            textDirection: app.lang.direction,
            child: Padding(
              padding: EdgeInsets.only(
                bottom: MediaQuery.viewInsetsOf(context).bottom,
              ),
              child: Container(
                height: widget.isFixed ? screenHeight * heightFactor : null,
                constraints: widget.isFixed
                    ? null
                    : BoxConstraints(maxHeight: screenHeight * heightFactor),
                decoration: BoxDecoration(
                  color: UiFill.sheet(c, isDark),
                  borderRadius: const BorderRadius.vertical(
                    top: Radius.circular(DialogTokens.sheetRadius),
                  ),
                  border: Border(
                    top: DialogTokens.borderSide(c, isDark),
                  ),
                  boxShadow: DialogTokens.sheetShadow(isDark),
                ),
                child: Material(
                  color: Colors.transparent,
                  child: SafeArea(
                    left: isFullWidth,
                    top: false,
                    right: isFullWidth,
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
