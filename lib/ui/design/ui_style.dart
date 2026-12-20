import 'package:flutter/material.dart';
import '../../core/app_state.dart';

// ══════════════════════════════════════════════════════════════════════════════
// NATLU UI DESIGN SYSTEM — TOKENS, TYPOGRAPHY, SHARED WIDGETS
// ══════════════════════════════════════════════════════════════════════════════

/// Font families used across the app.
///
/// `display` (Almarai) is used for titles, buttons and numbers — the clean,
/// friendly look of Zoom / WhatsApp. `body` (Cairo) is used for long-form
/// Arabic copy where Cairo reads best.
abstract final class UiFont {
  static const String display = 'almarai';
  static const String body = 'cairo';
}

/// The one corner-radius scale for the whole app.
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

  static TextStyle display(
    Color color, {
    required double size,
    FontWeight weight = FontWeight.w700,
    double height = 1.25,
    double letterSpacing = 0,
    List<FontFeature>? fontFeatures,
  }) =>
      _display(
        color,
        size: size,
        weight: weight,
        height: height,
        letterSpacing: letterSpacing,
        fontFeatures: fontFeatures,
      );

  static TextStyle hero(Color color, {bool isAr = false}) => _display(
        color,
        size: 26,
        weight: FontWeight.w800,
        height: 1.2,
        letterSpacing: isAr ? 0 : -0.5,
      );

  static TextStyle title(Color color, {bool isAr = false, double size = 19}) =>
      _display(
        color,
        size: size,
        weight: FontWeight.w700,
        height: 1.25,
        letterSpacing: isAr ? 0 : -0.25,
      );

  static TextStyle section(Color color, {bool isAr = false}) => _display(
        color,
        size: 12,
        weight: FontWeight.w700,
        height: 1.2,
        letterSpacing: isAr ? 0 : 0.5,
      );

  static TextStyle button(Color color, {double size = 14.5}) => _display(
        color,
        size: size,
        weight: FontWeight.w700,
        height: 1.2,
        letterSpacing: -0.1,
      );

  static TextStyle rowTitle(Color color, {bool isAr = false}) => _display(
        color,
        size: 15,
        weight: FontWeight.w700,
        height: 1.3,
        letterSpacing: isAr ? 0 : -0.1,
      );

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

  static TextStyle chip(Color color, {double size = 12}) => _display(
        color,
        size: size,
        weight: FontWeight.w700,
        height: 1.2,
      );
}

// ══════════════════════════════════════════════════════════════════════════════
// ZOOM-FAMILIAR MEETING LOGOS (SCULPTED VECTOR MARKS)
// ══════════════════════════════════════════════════════════════════════════════

/// Sculpted Zoom-proportioned meeting glyph crafted specifically for Natlu.
///
/// Uses Zoom's instantly recognizable horizontal rounded body (~1.16:1 ratio)
/// paired with a smoothly beveled detached right-side prism wedge. Stays crisp
/// from 16px dock buttons up to 64px hero badges, in both LTR and RTL.
class MeetingLogoIcon extends StatelessWidget {
  final double size;
  final Color color;
  final Color? lensColor;

  const MeetingLogoIcon({
    super.key,
    this.size = 20,
    required this.color,
    this.lensColor,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(
        painter: _MeetingLogoPainter(
          color: color,
          lensColor: lensColor ?? color,
        ),
      ),
    );
  }
}

class _MeetingLogoPainter extends CustomPainter {
  static final Paint _bodyPaint = Paint()
    ..style = PaintingStyle.fill
    ..isAntiAlias = true;
  static final Paint _lensPaint = Paint()
    ..style = PaintingStyle.fill
    ..isAntiAlias = true;
  static final Path _lensPath = Path();

  final Color color;
  final Color lensColor;

  const _MeetingLogoPainter({
    required this.color,
    required this.lensColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final double w = size.width;
    final double h = size.height;

    // 1. Authentic Zoom camera body: iconic diagonal-soft corners
    // (larger top-right & bottom-left radii, crisp top-left & bottom-right).
    final RRect body = RRect.fromRectAndCorners(
      Rect.fromLTWH(w * 0.06, h * 0.24, w * 0.60, h * 0.52),
      topLeft: Radius.circular(h * 0.10),
      topRight: Radius.circular(h * 0.22),
      bottomLeft: Radius.circular(h * 0.22),
      bottomRight: Radius.circular(h * 0.10),
    );
    _bodyPaint.color = color;
    canvas.drawRRect(body, _bodyPaint);

    // 2. Compact Zoom trapezoidal lens nestled closely to the right of body.
    _lensPath
      ..reset()
      ..moveTo(w * 0.70, h * 0.425)
      ..quadraticBezierTo(w * 0.70, h * 0.39, w * 0.735, h * 0.365)
      ..lineTo(w * 0.885, h * 0.27)
      ..quadraticBezierTo(w * 0.94, h * 0.235, w * 0.94, h * 0.305)
      ..lineTo(w * 0.94, h * 0.695)
      ..quadraticBezierTo(w * 0.94, h * 0.765, w * 0.885, h * 0.73)
      ..lineTo(w * 0.735, h * 0.635)
      ..quadraticBezierTo(w * 0.70, h * 0.61, w * 0.70, h * 0.575)
      ..close();

    _lensPaint.color = lensColor;
    canvas.drawPath(_lensPath, _lensPaint);
  }

  @override
  bool shouldRepaint(covariant _MeetingLogoPainter old) =>
      old.color != color || old.lensColor != lensColor;
}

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


// ══════════════════════════════════════════════════════════════════════════════
// ELEVATION & MOTION PRIMITIVES
// ══════════════════════════════════════════════════════════════════════════════

abstract final class UiShadow {
  static List<BoxShadow> card(bool isDark) => [
        BoxShadow(
          color: Colors.black.withValues(alpha: isDark ? 0.28 : 0.05),
          blurRadius: 12,
          offset: const Offset(0, 4),
        ),
      ];


  static List<BoxShadow> upward(bool isDark) => [
        BoxShadow(
          color: Colors.black.withValues(alpha: isDark ? 0.40 : 0.14),
          blurRadius: 16,
          offset: const Offset(0, -5),
        ),
      ];

  static List<BoxShadow> glow(Color color, {double alpha = 0.22}) => [
        BoxShadow(
          color: color.withValues(alpha: alpha),
          blurRadius: 16,
          offset: const Offset(0, 8),
        ),
      ];
}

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
  final ValueNotifier<bool> _down = ValueNotifier<bool>(false);

  void _set(bool value) {
    if (_down.value == value || !mounted) return;
    _down.value = value;
  }

  @override
  void dispose() {
    _down.dispose();
    super.dispose();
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
      child: ValueListenableBuilder<bool>(
        valueListenable: _down,
        child: widget.child,
        builder: (context, down, child) => AnimatedScale(
          scale: down ? widget.scale : 1.0,
          duration: UiMotion.instant,
          curve: Curves.easeOutCubic,
          child: child,
        ),
      ),
    );
  }
}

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
  TextStyle? _cachedStyle;
  int? _cachedMaxLines;
  double? _cachedMinFontSize;
  double? _cachedStep;
  double? _cachedMaxHeight;
  TextAlign? _cachedTextAlign;
  TextDirection? _cachedDir;

  bool _fits(
    double size,
    double width,
    TextDirection dir,
    TextScaler scaler,
  ) {
    final tp = TextPainter(
      text: TextSpan(
        text: widget.text,
        style: widget.style.copyWith(fontSize: size),
      ),
      maxLines: widget.maxLines,
      textDirection: dir,
      textAlign: widget.textAlign,
      textScaler: scaler,
    );
    try {
      tp.layout(maxWidth: width);
      final bool fitsHeight =
          widget.maxHeight == null || tp.height <= widget.maxHeight!;
      return !tp.didExceedMaxLines && fitsHeight;
    } finally {
      tp.dispose();
    }
  }

  double _resolveSize(
    BuildContext context,
    double width,
    TextScaler scaler,
  ) {
    final double scaleKey = scaler.scale(1000) / 1000;
    final TextDirection dir =
        widget.textDirection ?? Directionality.of(context);
    if (_cachedSize != null &&
        _cachedWidth == width &&
        _cachedText == widget.text &&
        _cachedScale == scaleKey &&
        _cachedStyle == widget.style &&
        _cachedMaxLines == widget.maxLines &&
        _cachedMinFontSize == widget.minFontSize &&
        _cachedStep == widget.step &&
        _cachedMaxHeight == widget.maxHeight &&
        _cachedTextAlign == widget.textAlign &&
        _cachedDir == dir) {
      return _cachedSize!;
    }
    final double base = widget.style.fontSize ?? 14;
    final double step = widget.step > 0 ? widget.step : 0.5;
    double size = base;
    if (base > widget.minFontSize && !_fits(base, width, dir, scaler)) {
      final int maxSteps = ((base - widget.minFontSize) / step).ceil();
      int lo = 1;
      int hi = maxSteps;
      int best = maxSteps;
      while (lo <= hi) {
        final int mid = (lo + hi) >> 1;
        final double candidate =
            (base - mid * step).clamp(widget.minFontSize, base);
        if (_fits(candidate, width, dir, scaler)) {
          best = mid;
          hi = mid - 1;
        } else {
          lo = mid + 1;
        }
      }
      size = (base - best * step).clamp(widget.minFontSize, base);
    }
    _cachedSize = size;
    _cachedWidth = width;
    _cachedText = widget.text;
    _cachedScale = scaleKey;
    _cachedStyle = widget.style;
    _cachedMaxLines = widget.maxLines;
    _cachedMinFontSize = widget.minFontSize;
    _cachedStep = widget.step;
    _cachedMaxHeight = widget.maxHeight;
    _cachedTextAlign = widget.textAlign;
    _cachedDir = dir;
    return size;
  }

  @override
  Widget build(BuildContext context) {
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
