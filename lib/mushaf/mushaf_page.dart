import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:qvp_flutter/qvp_flutter.dart';
import '../core/app_state.dart';
import '../core/highlighting_controller.dart';
import '../core/platform_utils.dart';
import '../ui/design/ui_style.dart' show UiRadius;
import '../ui/feature_hints.dart';
import '../ui/hint_pointer.dart';
import 'mushaf_overlays.dart';
import 'mushaf_picture.dart';
import 'mushaf_provider.dart';
import 'tap_zones.dart';

/// One page in the pager: its text, the thin layers around it, and its taps.
class MushafPage extends StatefulWidget {
  MushafPage({
    required this.number,
    required this.live,
    required this.controller,
    required this.onReady,
    required this.onWordTap,
    required this.onAyahTap,
  }) : super(key: ValueKey(number));

  final int number;
  final MushafLive live;
  final HighlightingController controller;

  /// Called with the decoded page, before it is first shown.
  final void Function(QvpPage page) onReady;
  final void Function(QvpWordInfo word) onWordTap;
  final void Function(int surah, int ayah) onAyahTap;

  @override
  State<MushafPage> createState() => _MushafPageState();
}

class _MushafPageState extends State<MushafPage>
    with AutomaticKeepAliveClientMixin {
  QvpPage? _page;
  bool _isLoading = false;
  final QvpViewController _view = QvpViewController();

  final MushafPictureController _picture = MushafPictureController();
  final bool _keepsPicture = PlatformCapabilities.isAndroid;
  Timer? _inkTimer;
  late final Listenable _reader = Listenable.merge([
    widget.live.page,
    widget.live.window,
  ]);

  /// Where the page starts inside this item, and where it was last touched.
  Offset _origin = Offset.zero;
  double _tapX = 0;

  int get _distance => (widget.number - widget.live.page.value).abs();

  @override
  bool get wantKeepAlive => _distance <= 2;

  @override
  void initState() {
    super.initState();
    _reader.addListener(_onReaderMoved);
    _hintSpots.forEach(FeatureHints.instance.addSpot);
    _view.addListener(_onLookChanged);
    if (_isDue) _load();
  }

  @override
  void didUpdateWidget(MushafPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_page?.isDisposed ?? false) _load();
  }

  @override
  void dispose() {
    _reader.removeListener(_onReaderMoved);
    _hintSpots.forEach(FeatureHints.instance.removeSpot);
    _page?.removeListener(_onLookChanged);
    _inkTimer?.cancel();
    _view.dispose();
    super.dispose();
  }

  // ── Loading ──

  /// True when the page has to be decoded and laid out now: it is on screen, or
  /// it is next to the reader and no swipe is running. Until then the item is an
  /// empty box, so a swipe never pays for a page nobody sees yet.
  bool get _isDue {
    final window = widget.live.window.value;
    return _distance == 0 ||
        (widget.number >= window.first && widget.number <= window.last) ||
        (window.atRest && _distance == 1);
  }

  void _onReaderMoved() {
    if (!mounted) return;
    updateKeepAlive();
    // The memory of a picture is only spent on pages a swipe can reach.
    if (_distance > 1 && widget.live.window.value.atRest) _picture.drop();
    _drawAhead();
    if (_isLoading || !_isDue || !(_page?.isDisposed ?? true)) return;
    // A resize can end a scroll while the tree is being laid out.
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      SchedulerBinding.instance.addPostFrameCallback((_) => _onReaderMoved());
    } else {
      setState(_load);
    }
  }

  void _load() {
    final provider = MushafProvider.instance;
    if (provider.getCachedPage(widget.number) case final page?) {
      return _show(page);
    }
    _isLoading = true;
    provider.getPage(widget.number).then((page) {
      _isLoading = false;
      if (!mounted || page == null || page.isDisposed) return;
      setState(() => _show(page));
    });
  }

  void _show(QvpPage page) {
    _page?.removeListener(_onLookChanged);
    _page = page..addListener(_onLookChanged);
    widget.onReady(page);
    _drawAhead();
  }

  // ── Drawing ahead ──

  /// True when the next swipe can bring this page in, and none is running.
  bool get _isNext =>
      _distance == 1 &&
      widget.live.window.value.atRest &&
      !(Scrollable.maybeOf(context)?.position.isScrollingNotifier.value ??
          false);

  /// The frame that last drew a picture ahead.
  static Duration? _lastAhead;

  /// Draws the picture of a page next to the reader, who is still. Drawn when a
  /// swipe brings the page in, it would hold up that swipe.
  void _drawAhead() {
    if (!_keepsPicture || _distance != 1) return;
    if (!widget.live.window.value.atRest) return;
    SchedulerBinding.instance
      ..addPostFrameCallback((frame) {
        if (!mounted || !_isNext) return;
        // One page in a frame, so that no frame waits for two.
        if (_lastAhead == frame) return _drawAhead();
        _lastAhead = frame;
        _picture.drawAhead();
      })
      ..ensureVisualUpdate();
  }

  /// New ink on a page nobody sees can wait until the app is quiet again.
  void _onLookChanged() {
    if (!_keepsPicture) return;
    _inkTimer?.cancel();
    _inkTimer = _distance == 1
        ? Timer(const Duration(milliseconds: 300), _drawAhead)
        : null;
  }

  // ── Hints and taps ──

  /// What hints about the page itself point at.
  late final Map<FeatureHint, HintSpot> _hintSpots = {
    FeatureHint.playAyah: _hintSpot(UiRadius.pill, (page) {
      final marks = page.ayahMarksView();
      if (marks.isEmpty) return null;
      final mark = marks[marks.length ~/ 2];
      return Rect.fromCircle(center: Offset(mark.cx, mark.cy), radius: mark.r);
    }),
    FeatureHint.playWord: _hintSpot(
      UiRadius.xs,
      (page) => page.wordRect(page.words.length ~/ 2),
    ),
    FeatureHint.yellowWord: _hintSpot(UiRadius.xs, (page) {
      final word = page.words.indexWhere(_isYellow);
      return word < 0 ? null : page.wordRect(word);
    }),
  };

  HintSpot _hintSpot(double radius, Rect? Function(QvpPage page) find) =>
      HintSpot(
        () => mounted && _distance == 0 ? context : null,
        radius: radius,
        part: () {
          final page = _page;
          if (page == null || page.isDisposed || page.currentLayout == null) {
            return null;
          }
          final rect = find(page);
          if (rect == null) return null;
          final corner = Offset(_view.offsetX, _view.offsetY) + _origin;
          return (rect.topLeft * _view.scale + corner) &
              (rect.size * _view.scale);
        },
      );

  bool _isYellow(QvpWordInfo w) =>
      widget.controller.isWordYellow(w.ayah, w.word - 1, surah: w.surah);

  /// Runs what was tapped, after giving ayah numbers and yellow words their
  /// larger touch area.
  void _onTap(QvpPage page, QvpHit hit) {
    TapTarget target(int index, double x0, double x1, {bool? isYellow}) =>
        TapTarget(
          index: index,
          isNumber: isYellow == null,
          left: x0 * _view.scale + _view.offsetX,
          right: x1 * _view.scale + _view.offsetX,
          isEased: isYellow ?? true,
        );
    final line = [
      for (final m in page.ayahMarksView())
        if (m.line == hit.line) target(m.decoration, m.cx - m.r, m.cx + m.r),
      for (final w in page.words)
        if (w.lineIndex == hit.line)
          if (page.wordRect(w.index) case final rect)
            target(w.index, rect.left, rect.right, isYellow: _isYellow(w)),
    ];
    final bool isNumber = hit.word < 0;
    final int index = isNumber ? hit.decoration : hit.word;
    final found = line
        .where((t) => t.isNumber == isNumber && t.index == index)
        .firstOrNull;
    final tapped = found == null ? null : TapZones.resolve(_tapX, found, line);

    if (tapped?.isNumber ?? isNumber) {
      final number = page.decorations[tapped?.index ?? index];
      if (number.surah > 0 && number.ayah > 0) {
        widget.onAyahTap(number.surah, number.ayah);
      }
    } else {
      widget.onWordTap(page.words[tapped?.index ?? index]);
    }
  }

  // ── Drawing ──

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final colors = AppState.instance.colors;
    final page = _page;
    if (page == null || page.isDisposed) return ColoredBox(color: colors.bg);

    final live = widget.live;
    final layers = Stack(
      children: [
        _layer(MushafUnderlay(page, _view, live, colors)),
        Listener(
          // The page reports what was tapped, but not where.
          onPointerUp: (e) => _tapX = e.localPosition.dx,
          child: MushafPicture(
            page: page,
            view: _view,
            controller: _picture,
            isKept: _keepsPicture,
            child: QvpPageView(
              page: page,
              controller: _view,
              panZoomEnabled: false,
              selectionEnabled: false,
              layout: MushafProvider.mushafLayout,
              hitMaxDistance: 28.0,
              paper: null,
              paperShadow: false,
              defaultInk: colors.text,
              onSwipe: null, // the pager turns the pages
              onWordTap: (_, hit) => _onTap(page, hit),
              onDecorationTap: (_, hit) => _onTap(page, hit),
            ),
          ),
        ),
        _layer(MushafOverlay(page, _view, live, colors)),
        _layer(MushafSpinner(page, _view, live, colors)),
      ],
    );

    return Stack(
      clipBehavior: Clip.hardEdge,
      children: [
        Positioned.fill(
          child: widget.number <= 2 ? _enlarged(page, layers) : layers,
        ),
        _gutter(isLeft: true),
        _gutter(isLeft: false),
      ],
    );
  }

  static Widget _layer(MushafLayer painter) => Positioned.fill(
    child: IgnorePointer(
      child: RepaintBoundary(child: CustomPaint(painter: painter)),
    ),
  );

  /// The soft shadow of the fold along an edge of the paper.
  static Widget _gutter({required bool isLeft}) => Positioned(
    top: 0,
    bottom: 0,
    left: isLeft ? 0 : null,
    right: isLeft ? null : 0,
    width: 14,
    child: IgnorePointer(
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: isLeft ? Alignment.centerLeft : Alignment.centerRight,
            end: isLeft ? Alignment.centerRight : Alignment.centerLeft,
            colors: [
              Colors.black.withValues(alpha: 0.07),
              Colors.black.withValues(alpha: 0.02),
              Colors.transparent,
            ],
          ),
        ),
      ),
    ),
  );

  /// The print sets pages 1 and 2 as a small block in the middle of the page.
  /// This lays them out larger than the screen, so that their text is as wide as
  /// on every other page and only the empty margins are cut off.
  Widget _enlarged(QvpPage page, Widget layers) => LayoutBuilder(
    builder: (context, constraints) {
      final rect = _openingPageRect(page, constraints.biggest);
      _origin = rect.topLeft;
      return Stack(
        children: [Positioned.fromRect(rect: rect, child: layers)],
      );
    },
  );

  static Rect _openingPageRect(QvpPage page, Size view) {
    /// The share of the page width that the text of a full page takes.
    const double fullTextWidth = 0.96;

    /// Where the title and the text are, as shares of the laid-out page height.
    const double textTop = 0.189, textBottom = 0.801;
    const double verticalMargin = 12;
    final double side = MushafProvider.mushafLayout.padSide;

    final double left = page.words.map((w) => w.x0).reduce(math.min);
    final double right = page.words.map((w) => w.x1).reduce(math.max);
    final double scale = math.min(
      (view.width - side * 2) * fullTextWidth / (right - left),
      (view.height - verticalMargin * 2) /
          (page.height * (textBottom - textTop)),
    );
    final double width = page.width * scale + side * 2;
    final double height = math.max(view.height, page.height * scale + 1);
    return Rect.fromLTWH(
      (view.width / 2 - side - (left + right) / 2 * scale).roundToDouble(),
      ((view.height - (textTop + textBottom) * height) / 2).roundToDouble(),
      width,
      height,
    );
  }
}
