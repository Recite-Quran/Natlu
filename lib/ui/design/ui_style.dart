import 'dart:math' as math;

import 'package:flutter/material.dart';
import '../../core/app_state.dart';

// ══════════════════════════════════════════════════════════════════════════════
// NATLU UI DESIGN SYSTEM — TOKENS, TYPOGRAPHY, SHARED WIDGETS
// ══════════════════════════════════════════════════════════════════════════════

/// Latin letters come from Plus Jakarta Sans, Arabic ones from Almarai, and
/// scripts neither has (Russian, Hindi, Bengali) from the device.
abstract final class UiFont {
  static const String display = 'jakarta';
  static const List<String> fallback = ['almarai'];
}

/// Black or white, whichever reads better on a coloured fill.
abstract final class UiStyleInk {
  static Color on(Color fill) => fill.computeLuminance() > 0.35
      ? const Color(0xFF231700)
      : Colors.white;
}

/// The one corner-radius scale for the whole app.
abstract final class UiRadius {
  static const double xs = 10;
  static const double sm = 12;
  static const double md = 14;
  static const double lg = 16;
  static const double dialog = 20;
  static const double sheet = 22;

  /// Only for what is really round or a thin track.
  static const double pill = 999;

  /// Buttons, fields, and the notes that float above the bottom bar.
  static const double button = 14;
  static const double card = lg;

  /// The bottom bar, and the buttons nested inside it.
  static const double dock = 20;
  static const double dockButton = 14;

  static const OutlinedBorder buttonShape = RoundedRectangleBorder(
    borderRadius: BorderRadius.all(Radius.circular(button)),
  );
}

/// Shared motion tokens — one duration set for the whole app.
abstract final class UiMotion {
  static const Duration instant = Duration(milliseconds: 110);
  static const Duration fast = Duration(milliseconds: 180);
  static const Duration normal = Duration(milliseconds: 220);
  static const Duration slow = Duration(milliseconds: 300);

  /// Sheet enter / exit — the app's signature surface animation.
  static const Duration sheetIn = Duration(milliseconds: 280);
  static const Duration sheetOut = Duration(milliseconds: 190);

  static const Curve curve = Cubic(0.05, 0.7, 0.1, 1.0); // emphasized decelerate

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
    FontWeight weight = FontWeight.w600,
    double height = 1.25,
    double letterSpacing = 0,
    List<FontFeature>? fontFeatures,
  }) =>
      TextStyle(
        color: color,
        fontFamily: UiFont.display,
        fontFamilyFallback: UiFont.fallback,
        fontSize: size,
        fontWeight: weight,
        height: height,
        letterSpacing: letterSpacing,
        fontFeatures: fontFeatures,
      );

  static TextStyle display(
    Color color, {
    required double size,
    FontWeight weight = FontWeight.w600,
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

  /// Joined letters, as in Arabic, must keep their natural spacing.
  static double _spacing(double latin) =>
      AppState.instance.lang.direction == TextDirection.rtl ? 0 : latin;

  static TextStyle hero(Color color) => _display(
        color,
        size: 26,
        weight: FontWeight.w700,
        height: 1.2,
        letterSpacing: _spacing(-0.5),
      );

  static TextStyle title(Color color, {double size = 19}) =>
      _display(
        color,
        size: size,
        weight: FontWeight.w600,
        height: 1.25,
        letterSpacing: _spacing(-0.25),
      );

  static TextStyle button(Color color, {double size = 14.5}) => _display(
        color,
        size: size,
        weight: FontWeight.w600,
        height: 1.2,
      );

  static TextStyle rowTitle(Color color) => _display(
        color,
        size: 15,
        weight: FontWeight.w600,
        height: 1.3,
        letterSpacing: _spacing(-0.1),
      );

  static TextStyle body(
    Color color, {
    double size = 15,
    FontWeight weight = FontWeight.w400,
    double height = 1.55,
  }) =>
      TextStyle(
        color: color,
        fontFamily: UiFont.display,
        fontFamilyFallback: UiFont.fallback,
        fontSize: size,
        fontWeight: weight,
        height: height,
      );

  static TextStyle caption(
    Color color, {
    double size = 13,
    FontWeight weight = FontWeight.w400,
    double height = 1.45,
  }) =>
      TextStyle(
        color: color,
        fontFamily: UiFont.display,
        fontFamilyFallback: UiFont.fallback,
        fontSize: size,
        fontWeight: weight,
        height: height,
      );

  static TextStyle number(
    Color color, {
    double size = 16,
    FontWeight weight = FontWeight.w700,
    double letterSpacing = 1.2,
  }) =>
      _display(
        color,
        size: size,
        weight: weight,
        height: 1.1,
        letterSpacing: letterSpacing,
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

/// Number in a circle, like the verse marks of a Mushaf; solid for the one in
/// use.
class UiNumber extends StatelessWidget {
  final String text;
  final bool filled;
  final double size;

  const UiNumber(this.text, {super.key, this.filled = false, this.size = 38});

  @override
  Widget build(BuildContext context) {
    final app = AppState.instance;
    final c = app.colors;
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: filled ? c.primary : null,
        border: filled
            ? null
            : Border.all(color: c.muted.withValues(alpha: 0.4), width: 1.2),
      ),
      child: Text(
        text,
        maxLines: 1,
        textScaler: TextScaler.noScaling,
        style: UiType.number(
          filled ? c.onPrimary : c.textSecondary,
          size: size * 0.36,
          weight: FontWeight.w600,
          letterSpacing: 0,
        ),
      ),
    );
  }
}

/// The calm surface behind the pictures of the introduction: a soft wash of the
/// accent under a faint girih pattern.
class UiBackdrop extends StatelessWidget {
  final Widget child;
  final BorderRadius borderRadius;

  const UiBackdrop({
    super.key,
    required this.child,
    this.borderRadius = BorderRadius.zero,
  });

  @override
  Widget build(BuildContext context) {
    final c = AppState.instance.colors;
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: borderRadius,
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Color.alphaBlend(c.primary.withValues(alpha: 0.20), c.bg),
            Color.alphaBlend(c.primary.withValues(alpha: 0.07), c.bg),
          ],
        ),
      ),
      child: ClipRRect(
        borderRadius: borderRadius,
        child: CustomPaint(
          painter: _GirihPainter(c.primary.withValues(alpha: 0.10)),
          child: child,
        ),
      ),
    );
  }
}

/// Eight-pointed stars, two squares each, joined point to point.
class _GirihPainter extends CustomPainter {
  final Color color;

  const _GirihPainter(this.color);

  static const double _cell = 76;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2
      ..color = color;
    final path = Path();
    const double r = _cell / 2;
    const double half = r * math.sqrt1_2;
    for (double y = size.height % _cell / 2 - r; y < size.height + r; y += _cell) {
      for (double x = size.width % _cell / 2 - r; x < size.width + r; x += _cell) {
        path
          ..addRect(Rect.fromLTRB(x - half, y - half, x + half, y + half))
          ..addPolygon([
            Offset(x, y - r),
            Offset(x + r, y),
            Offset(x, y + r),
            Offset(x - r, y),
          ], true);
      }
    }
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(_GirihPainter old) => old.color != color;
}

/// Checkbox mark; the whole row around it is the touch target.
class UiCheck extends StatelessWidget {
  final bool checked;

  const UiCheck(this.checked, {super.key});

  @override
  Widget build(BuildContext context) {
    final c = AppState.instance.colors;
    return AnimatedContainer(
      duration: UiMotion.fast,
      width: 24,
      height: 24,
      decoration: BoxDecoration(
        color: checked ? c.primary : c.primary.withValues(alpha: 0),
        borderRadius: BorderRadius.circular(7),
        border: Border.all(
          color: checked ? c.primary : c.muted.withValues(alpha: 0.6),
          width: 1.8,
        ),
      ),
      alignment: Alignment.center,
      child: checked
          ? Icon(Icons.check_rounded, size: 17, color: c.onPrimary)
          : null,
    );
  }
}

/// Hairline between rows, starting where the row text starts.
class UiDivider extends StatelessWidget {
  final double indent;
  final double endIndent;

  const UiDivider({super.key, this.indent = 0, this.endIndent = 0});

  @override
  Widget build(BuildContext context) {
    final app = AppState.instance;
    return Container(
      height: 1,
      margin: EdgeInsetsDirectional.only(start: indent, end: endIndent),
      color: app.isDarkMode
          ? Colors.white.withValues(alpha: 0.08)
          : app.colors.border.withValues(alpha: 0.7),
    );
  }
}

/// Trailing chevron that flips automatically with the reading direction.
class UiChevron extends StatelessWidget {
  final Color? color;

  const UiChevron({super.key, this.color});

  @override
  Widget build(BuildContext context) {
    // Material's directional icons (chevron_*, arrow_back/forward) already
    // mirror themselves in RTL. Never swap them by language as well: the two
    // flips cancel out and the arrow points the wrong way in Arabic.
    return Icon(
      Icons.chevron_right_rounded,
      size: 20,
      color: color ??
          AppState.instance.colors.muted.withValues(alpha: 0.75),
    );
  }
}

/// Mirrors its child in RTL, for directional glyphs Material does not flip
/// itself (such as `arrow_outward`).
class UiMirrorInRtl extends StatelessWidget {
  final Widget child;

  const UiMirrorInRtl({super.key, required this.child});

  @override
  Widget build(BuildContext context) => Transform.flip(
        flipX: Directionality.of(context) == TextDirection.rtl,
        child: child,
      );
}


// ══════════════════════════════════════════════════════════════════════════════
// ELEVATION & MOTION PRIMITIVES
// ══════════════════════════════════════════════════════════════════════════════

abstract final class UiShadow {
  /// Two layers, a tight one and a wide one: softer than a single dark blur.
  static List<BoxShadow> floating(bool isDark) => [
    BoxShadow(
      color: _ink.withValues(alpha: isDark ? 0.40 : 0.10),
      blurRadius: 18,
      offset: const Offset(0, 5),
    ),
    BoxShadow(
      color: _ink.withValues(alpha: isDark ? 0.30 : 0.05),
      blurRadius: 5,
      offset: const Offset(0, 1),
    ),
  ];

  static List<BoxShadow> card(bool isDark) => [
    BoxShadow(
      color: _ink.withValues(alpha: isDark ? 0.24 : 0.05),
      blurRadius: 14,
      offset: const Offset(0, 4),
    ),
  ];

  static List<BoxShadow> upward(bool isDark) => [
    BoxShadow(
      color: _ink.withValues(alpha: isDark ? 0.45 : 0.14),
      blurRadius: 28,
      offset: const Offset(0, -6),
    ),
  ];

  static const Color _ink = Color(0xFF0B0D0E);
}

/// Fills shared by sheets, their cards and their fields.
abstract final class UiFill {
  static Color sheet(ThemeColors c, bool isDark) =>
      isDark ? c.surfaceHigh : c.bg;

  /// A card or a field on top of [sheet].
  static Color card(ThemeColors c, bool isDark) =>
      isDark ? Colors.white.withValues(alpha: 0.05) : c.surface;

  /// A control that is not switched on, or the track behind one that is.
  static Color quiet(ThemeColors c, bool isDark) =>
      isDark ? Colors.white.withValues(alpha: 0.07) : c.surfaceHigh;

  /// The main action. Barely a gradient: just enough light on the top edge to
  /// make it look pressable.
  static LinearGradient accent(Color base) => LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: [Color.lerp(base, Colors.white, 0.07)!, base],
  );

  /// Stop reciting, leave a meeting. White ink on every theme.
  static const Color stop = Color(0xFFB5434A);

  static Color line(ThemeColors c, bool isDark) => isDark
      ? Colors.white.withValues(alpha: 0.07)
      : c.border.withValues(alpha: 0.7);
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
