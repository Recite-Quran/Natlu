import 'package:flutter/material.dart';
import '../../core/app_state.dart';

// ══════════════════════════════════════════════════════════════════════════════
// NATLU UI DESIGN SYSTEM — TOKENS, TYPOGRAPHY, SHARED WIDGETS
// ══════════════════════════════════════════════════════════════════════════════

/// Font families used across the app.
///
/// `display` (Almarai) is used for titles, buttons and numbers — the clean,
/// friendly look of WhatsApp / Google Meet. `body` (Cairo) is used for
/// long-form Arabic copy where Cairo reads best.
abstract final class UiFont {
  static const String display = 'almarai';
  static const String body = 'cairo';
}

/// The one corner-radius scale for the whole app.
///
/// Five values, nothing else: [hair] for 1-4px bars and handles, [sm] for
/// icon keys and inputs, [md] for buttons and tiles, [lg] for cards, and
/// [pill] for capsules. Sheets and dialogs use [sheet].
abstract final class UiRadius {
  static const double hair = 4;
  static const double xs = 8;
  static const double sm = 12;
  static const double md = 16;
  static const double lg = 20;
  static const double sheet = 28;
  static const double pill = 999;

  // Legacy aliases kept so existing call sites read naturally.
  static const double button = md;
  static const double card = lg;
  static const double dialog = sheet;
}

/// Shared motion tokens — one duration set for the whole app.
///
/// Press feedback is [instant]; in-place changes use [fast]; content entering
/// or leaving a surface uses [normal]; large layout moves use [slow]. Nothing
/// in the UI animates longer than [slow].
abstract final class UiMotion {
  static const Duration instant = Duration(milliseconds: 110);
  static const Duration fast = Duration(milliseconds: 180);
  static const Duration normal = Duration(milliseconds: 220);
  static const Duration slow = Duration(milliseconds: 300);

  /// Sheet enter / exit — the app's signature surface animation.
  static const Duration sheetIn = Duration(milliseconds: 220);
  static const Duration sheetOut = Duration(milliseconds: 160);

  static const Curve curve = Cubic(0.05, 0.7, 0.1, 1.0); // emphasized decelerate
  static const Curve accelerate = Cubic(0.3, 0.0, 0.8, 0.15);
  static const Curve spring = Curves.easeOutBack;

  /// The single [AnimationStyle] every bottom sheet in the app shares.
  static const AnimationStyle sheetAnimation = AnimationStyle(
    duration: sheetIn,
    reverseDuration: sheetOut,
  );
}

/// The Natlu type scale.
///
/// Every style opts into Almarai except long-form body copy, which keeps Cairo
/// for maximum Arabic legibility. Colors are always passed in from the active
/// [ThemeColors] palette so light, sepia and dark stay in sync.
abstract final class UiType {
  static TextStyle _display(
    Color color, {
    required double size,
    FontWeight weight = FontWeight.w700,
    double height = 1.25,
    double letterSpacing = 0,
    List<FontFeature>? fontFeatures,
  }) =>
      TextStyle(
        color: color,
        fontFamily: UiFont.display,
        fontSize: size,
        fontWeight: weight,
        height: height,
        letterSpacing: letterSpacing,
        fontFeatures: fontFeatures,
      );

  /// The display font with explicit metrics — for one-offs that sit outside
  /// the scale (dark call stages, letter-spaced room codes, tabular timers).
  /// Everything else should use a named style below.
  static TextStyle display(
    Color color, {
    required double size,
    FontWeight weight = FontWeight.w700,
    double height = 1.25,
    double letterSpacing = 0,
    List<FontFeature>? fontFeatures,
  }) => _display(
        color,
        size: size,
        weight: weight,
        height: height,
        letterSpacing: letterSpacing,
        fontFeatures: fontFeatures,
      );

  /// Largest screen title (e.g. Home header, Settings title).
  static TextStyle hero(Color color, {bool isAr = false}) => _display(
        color,
        size: 26,
        weight: FontWeight.w800,
        height: 1.2,
        letterSpacing: isAr ? 0 : -0.5,
      );

  /// Page / dialog title.
  static TextStyle title(Color color, {bool isAr = false, double size = 19}) =>
      _display(
        color,
        size: size,
        weight: FontWeight.w700,
        height: 1.25,
        letterSpacing: isAr ? 0 : -0.25,
      );

  /// Small all-caps style section label (Settings groups, sheet captions).
  static TextStyle section(Color color, {bool isAr = false}) => _display(
        color,
        size: 12,
        weight: FontWeight.w700,
        height: 1.2,
        letterSpacing: isAr ? 0 : 0.5,
      );

  /// Primary button / pill label.
  static TextStyle button(Color color, {double size = 14.5}) => _display(
        color,
        size: size,
        weight: FontWeight.w700,
        height: 1.2,
        letterSpacing: -0.1,
      );

  /// List row title (settings rows, participant names...).
  static TextStyle rowTitle(Color color, {bool isAr = false}) => _display(
        color,
        size: 15,
        weight: FontWeight.w700,
        height: 1.3,
        letterSpacing: isAr ? 0 : -0.1,
      );

  /// Long-form body copy — Cairo. 15px with a 1.55 line height for comfort.
  static TextStyle body(
    Color color, {
    double size = 15,
    FontWeight weight = FontWeight.w500,
    double height = 1.55,
  }) =>
      TextStyle(
        color: color,
        fontFamily: UiFont.body,
        fontSize: size,
        fontWeight: weight,
        height: height,
      );

  /// Small caption / helper text — Cairo. Never below 13px.
  static TextStyle caption(
    Color color, {
    double size = 13,
    FontWeight weight = FontWeight.w500,
    double height = 1.45,
  }) =>
      TextStyle(
        color: color,
        fontFamily: UiFont.body,
        fontSize: size,
        fontWeight: weight,
        height: height,
      );

  /// Tabular / code / counter text (meeting codes, timers, page numbers).
  static TextStyle number(
    Color color, {
    double size = 16,
    FontWeight weight = FontWeight.w800,
    double letterSpacing = 1.2,
  }) =>
      _display(
        color,
        size: size,
        weight: weight,
        height: 1.1,
        letterSpacing: letterSpacing,
      );

  /// Small badge / chip text.
  static TextStyle chip(Color color, {double size = 12}) => _display(
        color,
        size: size,
        weight: FontWeight.w700,
        height: 1.2,
      );
}

// ══════════════════════════════════════════════════════════════════════════════
// SHARED WIDGETS (used by home, sheets and dialogs)
// ══════════════════════════════════════════════════════════════════════════════

/// Rounded square icon badge with a soft tonal background.
class UiIconBadge extends StatelessWidget {
  final IconData icon;
  final Color color;
  final double size;
  final double iconSize;
  final bool circle;

  const UiIconBadge({
    super.key,
    required this.icon,
    required this.color,
    this.size = 40,
    this.iconSize = 20,
    this.circle = false,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = AppState.instance.isDarkMode;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: color.withValues(alpha: isDark ? 0.18 : 0.11),
        shape: circle ? BoxShape.circle : BoxShape.rectangle,
        borderRadius: circle ? null : BorderRadius.circular(size * 0.32),
      ),
      alignment: Alignment.center,
      child: Icon(icon, color: color, size: iconSize),
    );
  }
}

/// Muted section heading above a group of rows.
class UiSectionTitle extends StatelessWidget {
  final String text;
  final EdgeInsetsGeometry padding;

  const UiSectionTitle(
    this.text, {
    super.key,
    this.padding = const EdgeInsetsDirectional.fromSTEB(4, 8, 4, 8),
  });

  @override
  Widget build(BuildContext context) {
    final app = AppState.instance;
    return Padding(
      padding: padding,
      child: Text(
        text,
        style: UiType.section(app.colors.textSecondary, isAr: app.isArabic),
      ),
    );
  }
}

/// Grouped list container — WhatsApp / Telegram settings style.
class UiGroup extends StatelessWidget {
  final List<Widget> children;
  final EdgeInsetsGeometry margin;

  const UiGroup({
    super.key,
    required this.children,
    this.margin = EdgeInsets.zero,
  });

  @override
  Widget build(BuildContext context) {
    final app = AppState.instance;
    final c = app.colors;
    final isDark = app.isDarkMode;
    // WhatsApp 2026 style segmented container: first and last rows get the
    // rounded corners from the clip, middle rows stay square.
    return Container(
      margin: margin,
      decoration: BoxDecoration(
        color: isDark ? Colors.white.withValues(alpha: 0.05) : c.surface,
        borderRadius: BorderRadius.circular(UiRadius.card),
        border: Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: 0.06)
              : c.border.withValues(alpha: 0.55),
          width: 1,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (int i = 0; i < children.length; i++) ...[
            if (i > 0) UiGroupDivider(c: c),
            children[i],
          ],
        ],
      ),
    );
  }
}

/// Hairline divider aligned with row text.
class UiGroupDivider extends StatelessWidget {
  final ThemeColors c;

  const UiGroupDivider({super.key, required this.c});

  @override
  Widget build(BuildContext context) {
    final isDark = AppState.instance.isDarkMode;
    return Container(
      height: 1,
      margin: const EdgeInsetsDirectional.only(start: 68, end: 16),
      color: isDark
          ? Colors.white.withValues(alpha: 0.06)
          : c.border.withValues(alpha: 0.50),
    );
  }
}

/// Trailing chevron that flips automatically with the reading direction.
class UiChevron extends StatelessWidget {
  final Color? color;

  const UiChevron({super.key, this.color});

  @override
  Widget build(BuildContext context) {
    final app = AppState.instance;
    return Icon(
      app.isArabic ? Icons.chevron_left_rounded : Icons.chevron_right_rounded,
      size: 20,
      color: color ?? app.colors.muted.withValues(alpha: 0.75),
    );
  }
}

/// Forward arrow that flips with the reading direction (CTA affordance).
class UiForwardArrow extends StatelessWidget {
  final Color color;
  final double size;

  const UiForwardArrow({super.key, required this.color, this.size = 20});

  @override
  Widget build(BuildContext context) {
    return Icon(
      AppState.instance.isArabic
          ? Icons.arrow_back_rounded
          : Icons.arrow_forward_rounded,
      size: size,
      color: color,
    );
  }
}

// ══════════════════════════════════════════════════════════════════════════════
// ELEVATION & MOTION PRIMITIVES
// ══════════════════════════════════════════════════════════════════════════════

/// Elevation for cards and floating surfaces.
///
/// Deliberately light: modern surfaces read as "lifted" through a hairline
/// border plus one short, low-alpha shadow rather than a large blur. Large
/// blurs are the most expensive paint operation on low-end GPUs, so every
/// shadow here stays under a 16px radius.
abstract final class UiShadow {
  /// Resting card elevation — a single short shadow.
  static List<BoxShadow> card(bool isDark) => [
        BoxShadow(
          color: Colors.black.withValues(alpha: isDark ? 0.28 : 0.05),
          blurRadius: 12,
          offset: const Offset(0, 4),
        ),
      ];

  /// Floating dock / pill elevation.
  static List<BoxShadow> floating(bool isDark) => [
        BoxShadow(
          color: Colors.black.withValues(alpha: isDark ? 0.40 : 0.10),
          blurRadius: 16,
          offset: const Offset(0, 6),
        ),
      ];

  /// Upward shadow for sheets and bottom surfaces.
  static List<BoxShadow> upward(bool isDark) => [
        BoxShadow(
          color: Colors.black.withValues(alpha: isDark ? 0.40 : 0.14),
          blurRadius: 16,
          offset: const Offset(0, -5),
        ),
      ];

  /// Colored glow for primary surfaces.
  static List<BoxShadow> glow(Color color, {double alpha = 0.22}) => [
        BoxShadow(
          color: color.withValues(alpha: alpha),
          blurRadius: 16,
          offset: const Offset(0, 8),
        ),
      ];
}

/// Tactile press wrapper: subtle scale while the finger is held down.
/// Forgiving hit area and no gesture-arena delay.
class UiPressable extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final double scale;
  final HitTestBehavior behavior;

  const UiPressable({
    super.key,
    required this.child,
    this.onTap,
    this.onLongPress,
    this.scale = 0.97,
    this.behavior = HitTestBehavior.opaque,
  });

  @override
  State<UiPressable> createState() => _UiPressableState();
}

class _UiPressableState extends State<UiPressable> {
  bool _down = false;

  void _set(bool value) {
    if (_down == value || !mounted) return;
    setState(() => _down = value);
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: widget.behavior,
      onTapDown: widget.onTap == null ? null : (_) => _set(true),
      onTapCancel: widget.onTap == null ? null : () => _set(false),
      onTapUp: widget.onTap == null
          ? null
          : (_) {
              _set(false);
              widget.onTap!();
            },
      onLongPress: widget.onLongPress,
      child: AnimatedScale(
        scale: _down ? widget.scale : 1.0,
        duration: UiMotion.instant,
        curve: Curves.easeOutCubic,
        child: widget.child,
      ),
    );
  }
}

/// Text that shrinks its font size until the whole label fits inside
/// [maxLines] (and optionally [maxHeight]).
///
/// Used for labels that must never be clipped — e.g. the long Telegram tile
/// caption, which may wrap onto two or three lines on narrow phones. The
/// resolved size is cached per width so rebuilds stay free.
class UiAutoText extends StatefulWidget {
  final String text;
  final TextStyle style;
  final int maxLines;
  final double minFontSize;
  final double step;
  final TextAlign textAlign;
  final double? maxHeight;
  final TextDirection? textDirection;
  final TextOverflow overflow;

  const UiAutoText({
    super.key,
    required this.text,
    required this.style,
    this.maxLines = 3,
    this.minFontSize = 10,
    this.step = 0.5,
    this.textAlign = TextAlign.start,
    this.maxHeight,
    this.textDirection,
    this.overflow = TextOverflow.visible,
  });

  @override
  State<UiAutoText> createState() => _UiAutoTextState();
}

class _UiAutoTextState extends State<UiAutoText> {
  double? _cachedSize;
  double? _cachedWidth;
  String? _cachedText;
  double? _cachedScale;

  double _resolveSize(
    BuildContext context,
    double width,
    TextScaler scaler,
  ) {
    // 1.0 == no scaling in every TextScaler implementation; cache on the
    // effective scale factor so system font-size changes re-measure.
    final double scaleKey = scaler.scale(1000) / 1000;
    if (_cachedSize != null &&
        _cachedWidth == width &&
        _cachedText == widget.text &&
        _cachedScale == scaleKey) {
      return _cachedSize!;
    }
    final double base = widget.style.fontSize ?? 14;
    final TextDirection dir =
        widget.textDirection ?? Directionality.of(context);
    double size = base;
    while (size > widget.minFontSize) {
      final tp = TextPainter(
        text: TextSpan(
          text: widget.text,
          style: widget.style.copyWith(fontSize: size),
        ),
        maxLines: widget.maxLines,
        textDirection: dir,
        textAlign: widget.textAlign,
        textScaler: scaler,
      )..layout(maxWidth: width);
      final bool fitsHeight =
          widget.maxHeight == null || tp.height <= widget.maxHeight!;
      if (!tp.didExceedMaxLines && fitsHeight) break;
      size -= widget.step;
    }
    _cachedSize = size;
    _cachedWidth = width;
    _cachedText = widget.text;
    _cachedScale = scaleKey;
    return size;
  }

  @override
  Widget build(BuildContext context) {
    // Respect the user's system font scale: measure with the same scaler the
    // Text widget will render with, so the auto-fit result stays exact.
    final TextScaler scaler = MediaQuery.textScalerOf(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final double width =
            constraints.maxWidth.isFinite ? constraints.maxWidth : 320.0;
        final double size = _resolveSize(context, width, scaler);
        return Text(
          widget.text,
          maxLines: widget.maxLines,
          overflow: widget.overflow,
          textAlign: widget.textAlign,
          textDirection: widget.textDirection,
          textScaler: scaler,
          style: widget.style.copyWith(fontSize: size),
        );
      },
    );
  }
}

/// A soft, breathing ring drawn behind [child] — the gentle "live" cue used by
/// meeting tiles and the home meeting card. One controller per ring, GPU-only
/// transforms, and it fully stops when [enabled] is false.
class UiPulseRing extends StatefulWidget {
  final Widget child;
  final Color color;
  final double size;
  final double minScale;
  final double maxScale;
  final Duration duration;
  final bool enabled;
  final double strokeWidth;

  const UiPulseRing({
    super.key,
    required this.child,
    required this.color,
    required this.size,
    this.minScale = 0.92,
    this.maxScale = 1.28,
    this.duration = const Duration(milliseconds: 1700),
    this.enabled = true,
    this.strokeWidth = 2,
  });

  @override
  State<UiPulseRing> createState() => _UiPulseRingState();
}

class _UiPulseRingState extends State<UiPulseRing>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(vsync: this, duration: widget.duration);
    _sync();
  }

  @override
  void didUpdateWidget(covariant UiPulseRing oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.enabled != widget.enabled ||
        oldWidget.duration != widget.duration) {
      _sync();
    }
  }

  void _sync() {
    if (widget.enabled) {
      if (!_controller.isAnimating) _controller.repeat();
    } else {
      _controller.stop();
      _controller.value = 0;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled) return widget.child;
    return RepaintBoundary(
      child: Stack(
        alignment: Alignment.center,
        clipBehavior: Clip.none,
        children: [
          AnimatedBuilder(
            animation: _controller,
            builder: (context, _) {
              final double t = Curves.easeOut.transform(_controller.value);
              return Opacity(
                opacity: (1.0 - t) * 0.45,
                child: Transform.scale(
                  scale: widget.minScale +
                      (widget.maxScale - widget.minScale) * t,
                  child: Container(
                    width: widget.size,
                    height: widget.size,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: widget.color,
                        width: widget.strokeWidth,
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
          widget.child,
        ],
      ),
    );
  }
}

