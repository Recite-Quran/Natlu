import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../core/app_state.dart';
import 'design/ui_style.dart';
import 'feature_hints.dart';

/// Something on the screen a hint can point at.
class HintSpot {
  /// The widget it is, or is drawn in; null while it is not there.
  final BuildContext? Function() context;

  /// Its place inside that widget, for words drawn on a canvas. It is asked for
  /// once, when the hint appears.
  final Rect? Function()? part;
  final double radius;

  /// Whether it shows the gold ring by itself; otherwise the note draws it.
  final bool hasOwnRing;

  const HintSpot(
    this.context, {
    this.part,
    required this.radius,
    this.hasOwnRing = false,
  });

  /// Where the widget of [context], or [part] of it, is on the screen.
  static Rect? rectOf(BuildContext? context, [Rect? part]) {
    final box = context?.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return null;
    return MatrixUtils.transformRect(
      box.getTransformTo(null),
      part ?? Offset.zero & box.size,
    );
  }
}

/// The hint being shown, and where the things hints talk about are.
class HintPointer extends ValueNotifier<FeatureHint?> {
  HintPointer([super.value]);

  void dismiss() => value = null;

  final Map<FeatureHint, Set<HintSpot>> _spots = {};

  Iterable<HintSpot> spotsOf(FeatureHint hint) => _spots[hint] ?? const {};

  void addSpot(FeatureHint hint, HintSpot spot) =>
      (_spots[hint] ??= {}).add(spot);

  void removeSpot(FeatureHint hint, HintSpot spot) =>
      _spots[hint]?.remove(spot);
}

/// Keeps a note on its button while the bar changes shape or the page moves. It
/// looks after frames that are drawn anyway and never asks for one itself.
mixin HintFollower<T extends StatefulWidget> on State<T> {
  bool _isFollowing = false;

  /// Finds the button again; false ends the following.
  bool look();

  void follow() {
    if (_isFollowing) return;
    _isFollowing = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _isFollowing = false;
      if (mounted && look()) follow();
    });
  }

  /// Whether the button moved enough to see, and not by a rounding error.
  static bool hasMoved(Offset? from, Offset? to) => from == null || to == null
      ? from != to
      : (from - to).distanceSquared > 0.25;
}

/// Gives a sheet or a demo its own pointer, apart from the reading screen's.
class HintPointerHost extends StatefulWidget {
  /// What to point at; tips inside a sheet choose it themselves.
  final FeatureHint? hint;
  final Widget child;

  const HintPointerHost({super.key, this.hint, required this.child});

  static HintPointer? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_HintPointerScope>()?.pointer;

  static HintPointer of(BuildContext context) =>
      maybeOf(context) ?? FeatureHints.instance;

  @override
  State<HintPointerHost> createState() => _HintPointerHostState();
}

class _HintPointerHostState extends State<HintPointerHost> {
  late final HintPointer _pointer = HintPointer(widget.hint);

  @override
  void didUpdateWidget(HintPointerHost old) {
    super.didUpdateWidget(old);
    if (old.hint == widget.hint) return;
    // Notifying during build is not allowed.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _pointer.value = widget.hint;
    });
  }

  @override
  void dispose() {
    _pointer.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      _HintPointerScope(pointer: _pointer, child: widget.child);
}

class _HintPointerScope extends InheritedWidget {
  final HintPointer pointer;

  const _HintPointerScope({required this.pointer, required super.child});

  @override
  bool updateShouldNotify(_HintPointerScope old) => old.pointer != pointer;
}

/// Marks the button [hints] talk about: the note points at it, and it wears a
/// gold ring meanwhile.
class HintGlow extends StatefulWidget {
  final Set<FeatureHint> hints;
  final double radius;
  final Widget child;

  const HintGlow({
    super.key,
    required this.hints,
    required this.radius,
    required this.child,
  });

  @override
  State<HintGlow> createState() => _HintGlowState();
}

class _HintGlowState extends State<HintGlow> {
  late final HintSpot _spot = HintSpot(
    () => mounted ? context : null,
    radius: widget.radius,
    hasOwnRing: true,
  );
  HintPointer? _pointer;

  void _move(HintPointer? pointer, Set<FeatureHint> from) {
    for (final hint in from) {
      _pointer?.removeSpot(hint, _spot);
    }
    _pointer = pointer;
    for (final hint in widget.hints) {
      _pointer?.addSpot(hint, _spot);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final pointer = HintPointerHost.of(context);
    if (pointer != _pointer) _move(pointer, widget.hints);
  }

  @override
  void didUpdateWidget(HintGlow old) {
    super.didUpdateWidget(old);
    if (!setEquals(old.hints, widget.hints)) _move(_pointer, old.hints);
  }

  @override
  void dispose() {
    for (final hint in widget.hints) {
      _pointer?.removeSpot(hint, _spot);
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<FeatureHint?>(
    valueListenable: _pointer!,
    child: widget.child,
    builder: (context, shown, child) => Stack(
      fit: StackFit.passthrough,
      children: [
        child!,
        if (widget.hints.contains(shown))
          Positioned.fill(child: _PulseRing(radius: widget.radius)),
      ],
    ),
  );
}

class _PulseRing extends StatefulWidget {
  final double radius;

  const _PulseRing({required this.radius});

  @override
  State<_PulseRing> createState() => _PulseRingState();
}

class _PulseRingState extends State<_PulseRing>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
    value: 1,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!MediaQuery.disableAnimationsOf(context) && !_pulse.isAnimating) {
      // Five beats draw the eye; after that the ring just stays.
      unawaited(
        _pulse.repeat(reverse: true, count: 10).orCancel.catchError((_) {}),
      );
    }
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  /// On a layer of its own, so its beats do not repaint what is around it.
  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: RepaintBoundary(
      child: FadeTransition(
        opacity: Tween<double>(begin: 0.25, end: 1).animate(_pulse),
        child: DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(widget.radius),
            border: Border.all(
              color: AppState.instance.colors.gold,
              width: 2.4,
            ),
          ),
        ),
      ),
    ),
  );
}

/// A rounded box whose beak ends at [tip], measured along its width. Without a
/// tip it is a plain rounded box.
class HintBeakBorder extends ShapeBorder {
  static const double beak = 11;
  static const double _halfBase = 10;

  final double radius;
  final double? tip;
  final bool pointsUp;

  const HintBeakBorder({required this.radius, this.tip, this.pointsUp = false});

  @override
  EdgeInsetsGeometry get dimensions => EdgeInsets.zero;

  @override
  Path getOuterPath(Rect rect, {TextDirection? textDirection}) {
    final box = Path()
      ..addRRect(RRect.fromRectAndRadius(rect, Radius.circular(radius)));
    final double inset = radius + _halfBase;
    if (tip == null || rect.width < 2 * inset) return box;
    // The base stays off the round corners even when the tip is over one.
    final double base = rect.left + tip!.clamp(inset, rect.width - inset);
    final double edge = pointsUp ? rect.top : rect.bottom;
    final double inside = pointsUp ? 1 : -1;
    final beakPath = Path()
      ..moveTo(base - _halfBase, edge + inside)
      ..lineTo(
        rect.left + tip!.clamp(4.0, rect.width - 4),
        edge - inside * beak,
      )
      ..lineTo(base + _halfBase, edge + inside)
      ..close();
    return Path.combine(PathOperation.union, box, beakPath);
  }

  @override
  Path getInnerPath(Rect rect, {TextDirection? textDirection}) =>
      getOuterPath(rect, textDirection: textDirection);

  @override
  void paint(Canvas canvas, Rect rect, {TextDirection? textDirection}) {}

  @override
  ShapeBorder scale(double t) =>
      HintBeakBorder(radius: radius * t, tip: tip, pointsUp: pointsUp);

  @override
  bool operator ==(Object other) =>
      other is HintBeakBorder &&
      other.radius == radius &&
      other.tip == tip &&
      other.pointsUp == pointsUp;

  @override
  int get hashCode => Object.hash(radius, tip, pointsUp);
}

/// Fills the screen it teaches and puts a note right beside the thing the
/// current hint is about, with a beak that touches it.
class HintPointerLayer extends StatefulWidget {
  final Widget Function(BuildContext context, FeatureHint hint) builder;
  final double width;
  final double radius;

  /// The height a note may need; it goes above its button if this much is free.
  final double room;

  /// How far from the bottom the note rests when there is nothing to point at.
  final double restBottom;

  const HintPointerLayer({
    super.key,
    required this.builder,
    required this.width,
    this.radius = UiRadius.dialog,
    required this.room,
    this.restBottom = 0,
  });

  @override
  State<HintPointerLayer> createState() => _HintPointerLayerState();
}

class _HintPointerLayerState extends State<HintPointerLayer> with HintFollower {
  static const double _margin = 12;
  static const double _away = HintBeakBorder.beak + 3;

  HintPointer? _pointer;
  FeatureHint? _hint;
  HintSpot? _spot;
  Rect? _part;
  Rect? _rect;

  /// The size it was measured in; null before the first time.
  Size? _size;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final pointer = HintPointerHost.of(context);
    if (pointer == _pointer) return;
    _pointer?.removeListener(_onHint);
    _pointer = pointer..addListener(_onHint);
    _hint = pointer.value;
    _size = null;
    follow();
  }

  @override
  void dispose() {
    _pointer?.removeListener(_onHint);
    super.dispose();
  }

  void _onHint() => setState(() {
    _hint = _pointer!.value;
    _spot = null;
    if (_hint == null) return;
    _measure();
    follow();
  });

  @override
  bool look() {
    if (_hint == null) return false;
    final (rect, size) = (_rect, _size);
    _measure();
    // The reader turned the page or scrolled on: point at the next one there.
    if (rect != null && _rect == null) {
      _spot = null;
      _measure();
      if (_rect == null) {
        _pointer!.dismiss();
        return false;
      }
    }
    if (size != _size ||
        HintFollower.hasMoved(rect?.topLeft, _rect?.topLeft) ||
        HintFollower.hasMoved(rect?.bottomRight, _rect?.bottomRight)) {
      setState(() {});
    } else {
      _rect = rect;
    }
    return true;
  }

  void _measure() {
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return;
    final toLocal = Matrix4.tryInvert(box.getTransformTo(null));
    if (toLocal == null) return;
    if (_size != box.size) _spot = _rect = null;
    final Size size = _size = box.size;
    final Rect screen = (Offset.zero & size).inflate(1);

    /// Null when it is off the screen or leaves no room for the note.
    Rect? placeOf(HintSpot spot, Rect? part) {
      final global = HintSpot.rectOf(spot.context(), part);
      if (global == null || global.isEmpty) return null;
      final rect = MatrixUtils.transformRect(toLocal, global);
      return screen.contains(rect.topLeft) &&
              screen.contains(rect.bottomRight) &&
              math.max(rect.top, size.height - rect.bottom) >= widget.room
          ? rect
          : null;
    }

    if (_spot case final spot?) {
      _rect = placeOf(spot, _part);
      return;
    }
    _spot = _rect = null;
    double nearest = double.infinity;
    for (final spot in _pointer!.spotsOf(_hint!)) {
      if (spot.context() == null) continue;
      final part = spot.part?.call();
      if (part == null && spot.part != null) continue;
      final rect = placeOf(spot, part);
      if (rect == null) continue;
      final double distance =
          (rect.center - size.center(Offset.zero)).distanceSquared;
      if (distance >= nearest) continue;
      nearest = distance;
      _spot = spot;
      _part = part;
      _rect = rect;
    }
  }

  @override
  Widget build(BuildContext context) {
    final (hint, size, rect) = (_hint, _size, _rect);
    // The note grows out of its button.
    final origin = size == null || rect == null
        ? Alignment.bottomCenter
        : FractionalOffset.fromOffsetAndSize(rect.center, size);
    return RepaintBoundary(
      child: AnimatedSwitcher(
        duration: UiMotion.slow,
        switchInCurve: UiMotion.curve,
        switchOutCurve: Curves.easeIn,
        layoutBuilder: (current, previous) => Stack(
          fit: StackFit.expand,
          children: [
            for (final child in previous) IgnorePointer(child: child),
            ?current,
          ],
        ),
        transitionBuilder: (child, animation) => FadeTransition(
          opacity: animation,
          child: ScaleTransition(
            alignment: origin,
            scale: Tween<double>(begin: 0.9, end: 1).animate(animation),
            child: child,
          ),
        ),
        child: hint == null || size == null
            ? const SizedBox.shrink()
            : KeyedSubtree(key: ValueKey(hint), child: _note(hint, size, rect)),
      ),
    );
  }

  Widget _note(FeatureHint hint, Size size, Rect? rect) {
    final app = AppState.instance;
    final double x = rect?.center.dx ?? size.width / 2;
    final double width = math.min(widget.width, size.width - 2 * _margin);
    final double left = (x - width / 2).clamp(
      _margin,
      size.width - _margin - width,
    );
    final bool isBelow =
        rect != null &&
        rect.top < widget.room &&
        size.height - rect.bottom > rect.top;
    return Stack(
      children: [
        if (rect != null && !_spot!.hasOwnRing)
          Positioned.fromRect(
            rect: rect.inflate(3),
            child: _PulseRing(radius: _spot!.radius),
          ),
        Positioned(
          left: left,
          width: width,
          top: isBelow ? rect.bottom + _away : null,
          bottom: isBelow
              ? null
              : rect == null
              ? widget.restBottom
              : size.height - rect.top + _away,
          // A tap stays on the note, a swipe still turns the page under it.
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            excludeFromSemantics: true,
            onTap: () {},
            child: Stack(
              children: [
                // Coloured, so it reads as a note and not as part of the page.
                Positioned.fill(
                  child: IgnorePointer(
                    child: DecoratedBox(
                      decoration: ShapeDecoration(
                        gradient: UiGradient.note(app.colors, app.isDarkMode),
                        shadows: UiShadow.floating(app.isDarkMode),
                        shape: HintBeakBorder(
                          radius: widget.radius,
                          tip: rect == null ? null : x - left,
                          pointsUp: isBelow,
                        ),
                      ),
                    ),
                  ),
                ),
                widget.builder(context, hint),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
