import 'dart:ui' as ui;
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:qvp_flutter/qvp_flutter.dart';

/// Reaches the picture of one page from outside the widget tree.
class MushafPictureController {
  _RenderMushafPicture? _box;

  /// Makes the picture before the page is seen. Call it after a frame.
  void drawAhead() => _box?._drawAhead();

  /// Gives the memory of the picture back until the page is seen again.
  void drop() => _box?._drop();
}

/// Shows the text of a page as a finished picture. A slow phone needs 60 ms to
/// draw the outlines of a page, and every frame of a swipe would draw them again.
///
/// The page itself draws the picture, so both look the same. When words change
/// their ink, it draws only the place they take, on a copy of the last picture.
class MushafPicture extends SingleChildRenderObjectWidget {
  const MushafPicture({
    super.key,
    required this.page,
    required this.view,
    required this.controller,
    required this.isKept,
    required QvpPageView super.child,
  });

  final QvpPage page;
  final QvpViewController view;
  final MushafPictureController controller;

  /// False draws the outlines in every frame and keeps no picture.
  final bool isKept;

  /// Whether a new picture may be made from the last one. Only Impeller lets go
  /// of the last one then, and draws an outline the same when part of it is cut
  /// off. Skia would keep every picture of a page in memory.
  @visibleForTesting
  static bool patches = ui.ImageFilter.isShaderFilterSupported;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      controller._box = _RenderMushafPicture(
        page,
        view,
        isKept,
        MediaQuery.devicePixelRatioOf(context),
      );

  @override
  void updateRenderObject(
    BuildContext context,
    covariant RenderObject renderObject,
  ) => (controller._box = renderObject as _RenderMushafPicture).follow(
    page,
    view,
    isKept,
    MediaQuery.devicePixelRatioOf(context),
  );

  @override
  void didUnmountRenderObject(covariant RenderObject renderObject) {
    if (identical(controller._box, renderObject)) controller._box = null;
  }
}

class _RenderMushafPicture extends RenderProxyBox {
  _RenderMushafPicture(this._page, this._view, this._isKept, this._pixelRatio);

  QvpPage _page;
  QvpViewController _view;
  bool _isKept;
  double _pixelRatio;

  ui.Image? _image;

  /// What [_image] was made for: where the text is, its default ink, the
  /// revision of the page, and the paths in another ink.
  Object? _place;
  int _revision = 0;
  Map<int, int> _inks = const {};

  bool _isLaidOut = false;

  void follow(
    QvpPage page,
    QvpViewController view,
    bool isKept,
    double pixelRatio,
  ) {
    if (page == _page &&
        view == _view &&
        isKept == _isKept &&
        pixelRatio == _pixelRatio) {
      return;
    }
    if (attached) _listen(false);
    if (page != _page || view != _view) _drop();
    _page = page;
    _view = view;
    _isKept = isKept;
    _pixelRatio = pixelRatio;
    if (attached) _listen(true);
    markNeedsPaint();
  }

  void _listen(bool listen) {
    for (final Listenable source in [_page, _view]) {
      listen
          ? source.addListener(markNeedsPaint)
          : source.removeListener(markNeedsPaint);
    }
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _listen(true);
  }

  @override
  void detach() {
    _listen(false);
    _drop();
    super.detach();
  }

  @override
  void dispose() {
    _drop();
    super.dispose();
  }

  @override
  void markNeedsLayout() {
    _isLaidOut = false;
    super.markNeedsLayout();
  }

  @override
  void performLayout() {
    super.performLayout();
    _isLaidOut = true;
  }

  void _drop() {
    _image?.dispose();
    _image = null;
  }

  /// The most pixels a page may have to be drawn ahead: 24 MB. Three pages that
  /// are far larger than the screen of a phone would take too much memory.
  static const int _mostAhead = 6 * 1000 * 1000;

  void _drawAhead() {
    if (!_isKept || !attached || !_isLaidOut || size.isEmpty) return;
    final double pixels = size.width * size.height * _pixelRatio * _pixelRatio;
    pixels > _mostAhead ? _drop() : _update();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (!_isKept || size.isEmpty) {
      _drop();
      return super.paint(context, offset);
    }
    _update();
    final image = _image;
    if (image == null) return;
    // Pixel for pixel, so that it is as sharp as the text itself. The nudge
    // keeps an edge that falls between two pixels from going either way.
    final pixels = Size(image.width.toDouble(), image.height.toDouble());
    final double nudge = 0.01 / _pixelRatio;
    context.canvas.drawImageRect(
      image,
      Offset.zero & pixels,
      offset.translate(nudge, nudge) & pixels / _pixelRatio,
      Paint()..filterQuality = FilterQuality.none,
    );
  }

  /// Brings [_image] up to date with the page.
  void _update() {
    // A page that is gone keeps the picture it had.
    if (_page.isDisposed) return;
    final place = (
      size,
      _pixelRatio,
      _page.currentLayout,
      _view.scale,
      _view.offsetX,
      _view.offsetY,
      _page.defaultInk,
    );
    final last = place == _place ? _image : null;
    if (last != null && _revision == _page.revision) return;

    final inks = {for (final s in _page.styledPaths()) s.path: s.color};
    final area = last == null || !MushafPicture.patches
        ? null
        : _areaOfChange(inks, last);
    final image = _draw(last, area);
    _image?.dispose();
    _image = image;
    _place = place;
    _revision = _page.revision;
    _inks = inks;
  }

  /// The pixels of [last] that the paths with a new ink take, or null if the
  /// whole page has to be drawn: something else changed, or most of the page.
  Rect? _areaOfChange(Map<int, int> inks, ui.Image last) {
    final layout = _page.currentLayout;
    if (layout == null) return null;
    final changed = {
      for (final MapEntry(key: path, value: ink) in inks.entries)
        if (_inks[path] != ink) path,
      for (final path in _inks.keys)
        if (!inks.containsKey(path)) path,
    };
    final places = _page.layoutPlacements();
    Rect? area;
    for (final d in _page.layoutDrawList()) {
      if (!changed.contains(d.path)) continue;
      final box = _page.path(d.path).getBounds();
      if (box.isEmpty) continue;
      final p = d.placement < places.length
          ? places[d.placement]
          : QvpPlacement.identity;
      Offset pixel(Offset at) =>
          Offset(
            _view.offsetX +
                _view.scale *
                    (layout.offsetX + layout.scale * (p.kx * at.dx + p.dx)),
            _view.offsetY +
                _view.scale *
                    (layout.offsetY + layout.scale * (p.ky * at.dy + p.dy)),
          ) *
          _pixelRatio;
      final rect = Rect.fromPoints(pixel(box.topLeft), pixel(box.bottomRight));
      area = area?.expandToInclude(rect) ?? rect;
    }
    if (area == null) return null;
    final page = Offset.zero & Size(last.width + 0.0, last.height + 0.0);
    // Whole pixels, with the soft edge of the outlines.
    area = Rect.fromLTRB(
      area.left.floorToDouble() - 2,
      area.top.floorToDouble() - 2,
      area.right.ceilToDouble() + 2,
      area.bottom.ceilToDouble() + 2,
    ).intersect(page);
    if (area.isEmpty) return null;
    return area.width * area.height > page.width * page.height / 2
        ? null
        : area;
  }

  /// Has the page draw itself: the whole of it, or only [area] over [last].
  ui.Image _draw(ui.Image? last, Rect? area) {
    final layer = OffsetLayer();
    final context = PaintingContext(layer, Offset.zero & size);
    if (last == null || area == null) {
      super.paint(context, Offset.zero);
    } else {
      final double point = 1 / _pixelRatio;
      context.canvas
        ..save()
        ..scale(point)
        ..drawImage(last, Offset.zero, Paint())
        ..drawRect(
          area,
          Paint()
            ..blendMode = BlendMode.clear
            ..isAntiAlias = false,
        )
        ..restore();
      context.pushClipRect(
        true,
        Offset.zero,
        Rect.fromLTRB(
          area.left * point,
          area.top * point,
          area.right * point,
          area.bottom * point,
        ),
        super.paint,
        clipBehavior: Clip.hardEdge,
      );
    }
    // Flutter's own SnapshotWidget ends its recording this way too.
    // ignore: invalid_use_of_protected_member
    context.stopRecordingIfNeeded();
    final image = layer.toImageSync(
      Offset.zero & size,
      pixelRatio: _pixelRatio,
    );
    layer.dispose();
    return image;
  }
}
