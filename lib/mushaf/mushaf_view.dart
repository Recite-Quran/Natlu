import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:qvp_flutter/qvp_flutter.dart';
import '../core/app_state.dart';
import '../core/highlighting_controller.dart';
import '../core/platform_utils.dart';
import '../maglis/maglis.dart';
import '../ui/widgets/dialogs/dialog_service.dart';
import 'mushaf_overlays.dart';
import 'mushaf_page.dart';
import 'mushaf_provider.dart';

export 'mushaf_provider.dart';

/// The Mushaf: a pager over its 604 pages that follows the recitation.
///
/// It turns every change of the [controller] and the settings into the values of
/// [MushafLive] and the ink of the words ([_dress]). Only what changed is drawn.
class MushafView extends StatefulWidget {
  final HighlightingController controller;
  final bool isRecording;
  final ValueListenable<bool>? isRecordingListenable;

  const MushafView({
    super.key,
    required this.controller,
    required this.isRecording,
    this.isRecordingListenable,
  });

  /// How large a page is shown in [view], the part of the screen left for it.
  ///
  /// The whole page is in view and stays still, except on a phone or a tablet
  /// that lies on its side: there it takes the whole width, and the pager scrolls.
  static Size pageSize(Size view, Orientation orientation) {
    if (orientation == Orientation.landscape &&
        PlatformCapabilities.isHandheld) {
      // No page has lines that touch each other once it is 1.57 times as high as
      // it is wide.
      return Size(view.width, view.width * 1.6);
    }
    // A wide screen shows a page, not a poster.
    return view.width <= 650
        ? view
        : Size(math.min(view.width, view.height * 0.72), view.height);
  }

  @override
  State<MushafView> createState() => _MushafViewState();
}

class _MushafViewState extends State<MushafView>
    with SingleTickerProviderStateMixin {
  final MushafProvider _provider = MushafProvider.instance;
  final AppState _app = AppState.instance;
  late final MushafLive _live = MushafLive(this);

  /// Null until the pages can be read.
  PageController? _pager;

  /// Set while the pager turns to a page by itself.
  Object? _autoTurn;

  /// On a phone or a tablet lying on its side a page is taller than the screen,
  /// and this moves it. Elsewhere the page fits and never moves.
  final ScrollController _lying = ScrollController();
  bool get _isTall => _lying.hasClients && _lying.position.maxScrollExtent > 1;

  /// The height at the bottom of the screen that the bottom bar covers.
  double _barHeight = 0;
  Timer? _saveTimer;
  int _lastWheelMs = 0;

  /// The coordinate the pager last followed.
  (int surah, int? ayah)? _followed;

  /// The settings that change what the pages show.
  late final Listenable _settings = Listenable.merge([
    _app.blurModeNotifier,
    _app.modeNotifier,
    _app.tajweedColorsNotifier,
    _app.hasClickedTajweedNotifier,
    MaglisController.instance.sessionListenable,
  ]);

  int get _page => _live.page.value;

  bool get _isRecording =>
      widget.isRecordingListenable?.value ?? widget.isRecording;

  @override
  void initState() {
    super.initState();
    _listenTo(widget, true);
    _settings.addListener(_sync);
    _app.themeNotifier.addListener(_onThemeChanged);
    _app.currentMushafPage.addListener(_onPageRequested);
    AppModalRouteObserver.instance.activeModalsNotifier.addListener(
      _onProgress,
    );
    MaglisController.instance.onSyncMushafUI = _onMaglisPage;
    if (_provider.isReady) {
      _open();
    } else {
      _provider.loadData().then((_) {
        if (!mounted) return;
        if (!_provider.isReady) _app.showAppFilesErrorBanner();
        setState(_open);
      });
    }
  }

  @override
  void didUpdateWidget(MushafView oldWidget) {
    super.didUpdateWidget(oldWidget);
    _listenTo(oldWidget, false);
    _listenTo(widget, true);
    if (oldWidget.controller != widget.controller) _onProgress();
    _sync();
  }

  void _listenTo(MushafView view, bool listen) {
    for (final (source, onChange) in [
      (view.controller, _onProgress),
      (view.isRecordingListenable, _sync),
    ]) {
      listen ? source?.addListener(onChange) : source?.removeListener(onChange);
    }
  }

  @override
  void dispose() {
    _listenTo(widget, false);
    _settings.removeListener(_sync);
    _app.themeNotifier.removeListener(_onThemeChanged);
    _app.currentMushafPage.removeListener(_onPageRequested);
    AppModalRouteObserver.instance.activeModalsNotifier.removeListener(
      _onProgress,
    );
    if (MaglisController.instance.onSyncMushafUI == _onMaglisPage) {
      MaglisController.instance.onSyncMushafUI = null;
    }
    _saveTimer?.cancel();
    _pager?.dispose();
    _lying.dispose();
    _live.dispose();
    super.dispose();
  }

  // ── Recitation ──

  void _onProgress() {
    if (!mounted || !_provider.isReady) return;
    final coordinate = widget.controller.recitationCoordinate;
    final bool moved = coordinate != _followed;
    // Nothing is drawn behind a sheet for a single word; it is when it closes.
    if (!moved && AppModalRouteObserver.instance.isModalOpen) return;
    _followed = coordinate;
    // The one rule that turns pages for a recitation: a new ayah brings its page.
    // Turning a page by hand never moves the ayah, so the newest event wins.
    final (surah, ayah) = coordinate;
    if (moved &&
        ayah != null &&
        !_provider.isAyahOnPage(pageNumber: _page, surah: surah, ayah: ayah)) {
      final page = _provider.getPageForAyah(surah, ayah);
      if (page != null) _goToPage(page);
    }
    _sync();
    if (!moved && _autoTurn == null && _live.window.value.atRest) {
      _dropAyahLeftBehind();
    }
  }

  /// An ayah is selected only on the page that shows it: once the reader has
  /// turned to another page, none is. Audio and another reciter keep theirs.
  void _dropAyahLeftBehind() {
    final ctrl = widget.controller;
    if (ctrl.isAudioActive || ctrl.isRemoteReciting) return;
    final (surah, ayah) = ctrl.recitationCoordinate;
    final shown = _provider.surahShownOnPage(_page, surah);
    if (shown == null) return;
    final bool isHere = ayah == null
        ? shown == surah
        : _provider.isAyahOnPage(pageNumber: _page, surah: surah, ayah: ayah);
    if (!isHere) ctrl.clearSelection(surah: shown);
  }

  void _onThemeChanged() {
    _sync();
    setState(() {});
  }

  /// Brings the pages up to date. What did not change costs next to nothing.
  void _sync() {
    if (!mounted) return;
    final ctrl = widget.controller;
    _live.cursor.value = switch (ctrl.activeAyahCoordinate) {
      (final surah, final ayah) => (
        surah: surah,
        ayah: ayah,
        word: ctrl.getLeadWordIndex(
          surah: surah,
          ayah: ayah,
          isRecording: _isRecording,
        ),
      ),
      null => null,
    };
    _showLine();

    final audio = ctrl.isAudioActive
        ? (
            surah: ctrl.audioSurah!,
            ayah: ctrl.audioAyah!,
            loading: ctrl.isAudioBuffering,
          )
        : null;
    _live.audio.value = audio;
    final bool spins =
        audio != null &&
        audio.loading &&
        _provider.isAyahOnPage(
          pageNumber: _page,
          surah: audio.surah,
          ayah: audio.ayah,
        );
    if (spins != _live.spin.isAnimating) {
      spins ? _live.spin.repeat() : _live.spin.stop();
    }

    // Pages further away are dressed when they are shown.
    _provider.cachedPages.forEach((number, page) {
      if ((number - _page).abs() <= 2) _dress(page);
    });
    _placeBadges();
  }

  /// What [_showLine] brought into view last.
  Object? _lineShown;

  /// Keeps the word being recited in view while the page is taller than the
  /// screen, and starts every other page from its top.
  void _showLine() {
    if (!mounted) return;
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      SchedulerBinding.instance.addPostFrameCallback((_) => _showLine());
      return;
    }
    if (!_isTall) return;
    final cursor = _live.cursor.value;
    if (_lineShown == (_page, cursor)) return;
    final bool isNewPage =
        _lineShown is! (int, Object?) || (_lineShown! as (int, Object?)).$1 != _page;
    final page = _provider.getCachedPage(_page);
    final layout = page?.currentLayout;
    double? line;
    if (page != null && layout != null && cursor != null) {
      final words = page.words.where(
        (w) => w.surah == cursor.surah && w.ayah == cursor.ayah,
      );
      final word =
          words.where((w) => w.word - 1 == cursor.word).firstOrNull ??
          words.firstOrNull;
      if (word != null) {
        line = page.wordRect(word.index).center.dy / layout.contentH;
      }
    }
    if (line == null && !isNewPage) return;
    _lineShown = (_page, cursor);
    final position = _lying.position;
    // The page also lies under the bottom bar, where no line can be read.
    final double view = position.viewportDimension - _barHeight;
    final double y = (line ?? 0) * (view + position.maxScrollExtent);
    final double seen = y - position.pixels;
    if (line != null && seen > view * 0.2 && seen < view * 0.8) return;
    unawaited(
      _lying.animateTo(
        (y - view * 0.3).clamp(0.0, position.maxScrollExtent),
        duration: const Duration(milliseconds: 280),
        curve: Curves.easeOutCubic,
      ),
    );
  }

  void _onPageReady(QvpPage page) {
    _dress(page);
    if (page.page == _page) _placeBadges();
  }

  /// The ink each word of a page wears, and what it was chosen for. The first is
  /// shared, because a page outlives the view that dressed it.
  static final Expando<List<Color?>> _inks = Expando();
  final Expando<Object> _looks = Expando();

  /// Gives every word of [page] its ink: green, yellow or red once it is recited,
  /// and none at all while hifz mode hides it.
  void _dress(QvpPage page) {
    if (page.isDisposed) return;
    _provider.syncTajweed(page);
    final ctrl = widget.controller;
    final colors = _app.colors;
    final bool hides = _app.isBlurEffective(isRecording: _isRecording);
    final bool tajweedColors = _app.isTajweedColorsOn;
    final look = (
      ctrl,
      ctrl.verdictRevision,
      hides,
      kIsWeb && tajweedColors,
      colors,
    );
    if (_looks[page] == look) return;
    _looks[page] = look;

    final inks = [
      for (final w in page.words)
        QuranHighlightPalette.inkForVerdict(
              ctrl.wordVerdict(w.surah, w.ayah, w.word - 1),
              colors,
            ) ??
            (hides ? Colors.transparent : null),
    ];
    // In a browser qvp_flutter (0.14 too) forgets to take a new word out of the
    // plain text once about 30 words have an ink, and draws it a second time over
    // the first, which looks thicker. So there every word gets an ink, or none.
    // The plain one is a shade off, or it would not count as an ink. Skip this
    // when tajweed colours are on, or QvpLayer.theme would cover QvpLayer.base.
    if (kIsWeb && !tajweedColors && inks.any((ink) => ink != null)) {
      final plain = Color(colors.text.toARGB32() ^ 1);
      for (int i = 0; i < inks.length; i++) {
        inks[i] ??= plain;
      }
    }
    if (listEquals(_inks[page], inks)) return;
    _inks[page] = inks;
    final wordsOf = <Color, List<int>>{};
    for (final (word, ink) in inks.indexed) {
      if (ink != null) (wordsOf[ink] ??= []).add(word);
    }
    page.batch(() {
      page.clearLayer(QvpLayer.theme);
      wordsOf.forEach(
        (ink, words) =>
            page.styleTarget(T.words(words), ink, layer: QvpLayer.theme),
      );
    });
  }

  /// Puts "Tap here" under the first yellow word of each ayah, until the reader
  /// has learned to tap them.
  void _placeBadges() {
    final page = _provider.getCachedPage(_page);
    final bool isShown =
        page != null &&
        !_app.hasClickedTajweedWord &&
        _app.currentMode == AppMode.tajweed;
    final ayahs = <(int, int)>{};
    final words = [
      if (isShown)
        for (final w in page.words)
          if (widget.controller.isWordYellow(
                w.ayah,
                w.word - 1,
                surah: w.surah,
              ) &&
              ayahs.add((w.surah, w.ayah)))
            w.index,
    ];
    if (!listEquals(_live.badges.value, words)) _live.badges.value = words;
  }

  void _onWordTap(QvpWordInfo word) => QuranInteractionService.handleWordTap(
    context: context,
    surah: word.surah,
    ayah: word.ayah,
    wordIndex: word.word - 1,
    wordText: word.text,
    controller: widget.controller,
    isRecording: _isRecording,
  );

  void _onAyahTap(int surah, int ayah) =>
      QuranInteractionService.toggleAyahAudio(
        surah: surah,
        ayah: ayah,
        controller: widget.controller,
        isRecording: _isRecording,
      );

  // ── Paging ──

  void _open() {
    final page = _provider.resolveInitialPage();
    _pager = PageController(initialPage: page - 1);
    _live.page.value = page;
    _live.window.value = (first: page, last: page, atRest: true);
    _sync();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _app.currentMushafPage.value = _page;
      // The surah opened last may not be the one this page shows.
      if (widget.controller.activeAyah.value == null) _dropAyahLeftBehind();
      _provider.preloadAdjacentPages(_page, settled: true);
    });
  }

  void _onPageRequested() {
    final page = _app.currentMushafPage.value;
    if (QuranMetadata.isValidPage(page)) _goToPage(page);
  }

  void _onMaglisPage(int page, int surah, int ayah) {
    if (mounted && QuranMetadata.isValidPage(page)) _goToPage(page);
  }

  void _goToPage(int target) {
    final page = QuranMetadata.clampPage(target);
    if (page == _page) return;
    _saveTimer?.cancel();
    _setPage(page);
    final pager = _pager;
    if (pager == null || !pager.hasClients) return _settle();

    final turn = _autoTurn = Object();
    void onTurned() {
      if (!mounted || !identical(_autoTurn, turn)) return;
      _autoTurn = null;
      _settle();
    }

    final double from = pager.page ?? pager.initialPage.toDouble();
    if ((from - (page - 1)).abs().round() <= 2) {
      pager
          .animateToPage(
            page - 1,
            duration: const Duration(milliseconds: 280),
            curve: Curves.easeOutCubic,
          )
          .whenComplete(onTurned);
    } else {
      pager.jumpToPage(page - 1);
      onTurned();
    }
  }

  void _setPage(int page) {
    _live.page.value = page;
    _app.currentMushafPage.value = page;
    _provider.preloadAdjacentPages(page, settled: false);
    _sync();
  }

  void _settle() {
    final page = _page;
    _dropAyahLeftBehind();
    _provider.preloadAdjacentPages(page, settled: true);
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 400), () {
      if (page == _page) _app.saveMushafPage(page);
    });
  }

  bool _onScroll(ScrollNotification notification) {
    // A finger on the page takes over from a turn of its own.
    if (notification case ScrollStartNotification(dragDetails: _?)) {
      _autoTurn = null;
    }
    final bool atRest = notification is ScrollEndNotification;
    if (!atRest && notification is! ScrollUpdateNotification) return false;
    final position = (notification.metrics as PageMetrics).page;
    if (position == null) return false;
    _live.window.value = (
      first: position.floor() + 1,
      last: position.ceil() + 1,
      atRest: atRest,
    );
    if (_autoTurn == null) {
      final int page = position.round() + 1;
      if (page != _page) _setPage(page);
      if (atRest) _settle();
    }
    return false;
  }

  void _onPointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent) return;
    // The wheel moves a page that is taller than the screen.
    if (_isTall && event.scrollDelta.dy != 0) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - _lastWheelMs < 240) return;
    final Offset by = event.scrollDelta;
    final double delta = by.dy.abs() > by.dx.abs() ? by.dy : -by.dx;
    if (delta.abs() <= 12) return;
    _lastWheelMs = now;
    _goToPage(_page + delta.sign.toInt());
  }

  @override
  Widget build(BuildContext context) {
    final pager = _pager;
    if (pager == null) {
      return ColoredBox(color: _app.colors.bg, child: const SizedBox.expand());
    }
    final padding = MediaQuery.paddingOf(context);
    final viewPadding = MediaQuery.viewPaddingOf(context);
    final double safeTop = math.max(padding.top, viewPadding.top);
    final double safeBottom = math.max(padding.bottom, viewPadding.bottom);
    final double top = safeTop > 0 ? safeTop + 4 : 8;
    final double bottom = _barHeight = safeBottom + 74;

    return Directionality(
      textDirection: TextDirection.rtl,
      child: CallbackShortcuts(
        // The book opens from the right, so left is forward.
        bindings: {
          const SingleActivator(
            LogicalKeyboardKey.arrowLeft,
            includeRepeats: false,
          ): () =>
              _goToPage(_page + 1),
          const SingleActivator(
            LogicalKeyboardKey.arrowRight,
            includeRepeats: false,
          ): () =>
              _goToPage(_page - 1),
        },
        child: Focus(
          autofocus: true,
          child: Listener(
            onPointerSignal: _onPointerSignal,
            child: Padding(
              padding: EdgeInsets.only(
                left: math.max(padding.left, viewPadding.left),
                top: top,
                right: math.max(padding.right, viewPadding.right),
              ),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final Size view = constraints
                      .deflate(EdgeInsets.only(bottom: bottom))
                      .biggest;
                  final Size page = MushafView.pageSize(
                    view,
                    MediaQuery.orientationOf(context),
                  );
                  final bool isTall = page.height > view.height;
                  isTall ? _showLine() : _lineShown = null;
                  return SingleChildScrollView(
                    controller: _lying,
                    padding: EdgeInsets.only(bottom: bottom),
                    physics: isTall
                        ? const ClampingScrollPhysics()
                        : const NeverScrollableScrollPhysics(),
                    child: Center(
                      child: SizedBox.fromSize(
                        size: page,
                        child: NotificationListener<ScrollNotification>(
                          onNotification: _onScroll,
                          child: PageView.builder(
                            controller: pager,
                            itemCount: QuranMetadata.maxPage,
                            padEnds: false,
                            // Builds the next page while this one is at rest.
                            allowImplicitScrolling: true,
                            physics: const ClampingScrollPhysics(),
                            itemBuilder: (context, index) => MushafPage(
                              number: index + 1,
                              live: _live,
                              controller: widget.controller,
                              onReady: _onPageReady,
                              onWordTap: _onWordTap,
                              onAyahTap: _onAyahTap,
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}
