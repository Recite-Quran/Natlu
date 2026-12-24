import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:quran_tarteel/quran_tarteel.dart' show WordEvaluationVerdict;
import 'package:qvp_flutter/qvp_flutter.dart';
import '../core/app_state.dart';
import '../core/highlighting_controller.dart';
import '../core/platform_utils.dart';
import '../maglis/maglis.dart';
import '../ui/design/ui_style.dart' show UiRadius;
import '../ui/feature_hints.dart';
import '../ui/hint_pointer.dart';
import '../ui/widgets/dialogs/dialog_service.dart';
import 'mushaf_overlays.dart';
import 'mushaf_provider.dart';

export 'mushaf_provider.dart';

/// Vector Mushaf page pager built on [PageView] + [QvpPageView].
///
/// Keeps adjacent pages warm with scoped underlay/overlay listenables so only
/// the active page repaints on live recitation and audio ticks.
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

  @override
  State<MushafView> createState() => _MushafViewState();
}

class _MushafViewState extends State<MushafView>
    with SingleTickerProviderStateMixin {
  bool get _isRecording =>
      widget.isRecordingListenable?.value ?? widget.isRecording;
  int _currentPage = 1;
  QvpPage? _currentPageObject;
  bool _isLoading = true;
  final FocusNode _focusNode = FocusNode();
  Timer? _savePositionDebounce;
  int? _lastProgressSurah;
  int? _lastProgressAyah;
  int? _lastProgressWord;
  int? _lastProgressRev;

  // Interactive PageController driving train-style horizontal page transitions
  late PageController _pageController;
  bool _isProgrammaticScroll = false;
  int _programmaticNavEpoch = 0;
  late final void Function(int page, int surah, int ayah) _syncMushafCallback;

  void _onScrollEnd() {
    MushafProvider.instance.isPageScrolling.value = false;
    if (_isProgrammaticScroll) return;
    _settleOnPage(_currentPage);
  }

  // Audio spinner animation & fine-grained layer repaint triggers
  late final AnimationController _spinnerController;
  final ValueNotifier<int> _underlayRepaintTrigger = ValueNotifier<int>(0);
  final ValueNotifier<int> _overlayRepaintTrigger = ValueNotifier<int>(0);
  late final Listenable _staticPageRepaintListenable;
  late final Listenable _underlayRepaintListenable;
  late final Listenable _overlayRepaintListenable;
  final ValueNotifier<List<int>> _yellowWordsNotifier =
      ValueNotifier<List<int>>(const []);

  ({
    bool onPage,
    int surah,
    int? ayah,
    int? lead,
    int rev,
    int verdictRev,
    bool recording,
  })? _lastUnderlayState;
  ({bool buffering, bool playing, int? surah, int? ayah})?
      _lastAudioOverlayState;

  // Isolated buffering-spinner layer state
  final ValueNotifier<({Offset center, double radius})?> _spinnerMark =
      ValueNotifier(null);
  ({int surah, int ayah, QvpPage page})? _spinnerMarkKey;

  List<int> _lastHiddenWords = const [];
  bool _hasMasks = false;

  // Keyboard navigation: Left = Next page (+1 in RTL), Right = Prev page (-1 in RTL)
  KeyEventResult _controlRLByKeyboard(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;

    if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
      _nextPage();
      return KeyEventResult.handled;
    } else if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
      _prevPage();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  int _lastWheelMs = 0;

  void _onPointerSignal(PointerSignalEvent event) {
    if (event is PointerScrollEvent) {
      final now = DateTime.now().millisecondsSinceEpoch;
      if (now - _lastWheelMs < 240) return;

      final double delta =
          event.scrollDelta.dy.abs() > event.scrollDelta.dx.abs()
              ? event.scrollDelta.dy
              : -event.scrollDelta.dx;

      if (delta.abs() > 12.0) {
        _lastWheelMs = now;
        if (delta > 0) {
          _nextPage();
        } else {
          _prevPage();
        }
      }
    }
  }

  @override
  void initState() {
    super.initState();
    final provider = MushafProvider.instance;
    _currentPage = _findInitialPage();
    _pageController = PageController(initialPage: _currentPage - 1);
    _isLoading = !provider.isReady;

    _spinnerController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1000),
    );

    final app = AppState.instance;
    _staticPageRepaintListenable = Listenable.merge([
      app.themeNotifier,
      app.modeNotifier,
      app.blurModeNotifier,
    ]);
    _underlayRepaintListenable = Listenable.merge([
      _underlayRepaintTrigger,
      app.modeNotifier,
      app.blurModeNotifier,
    ]);
    _overlayRepaintListenable = Listenable.merge([
      _overlayRepaintTrigger,
      app.hasClickedTajweedNotifier,
      _yellowWordsNotifier,
    ]);

    widget.controller.addListener(_onControllerProgress);
    widget.controller.activeAyah.addListener(_onActiveAyahChanged);
    widget.isRecordingListenable?.addListener(_onRecordingChanged);
    app.currentMushafPage.addListener(_onExternalPageChanged);
    app.themeNotifier.addListener(_onVisualSettingsChanged);
    app.blurModeNotifier.addListener(_onVisualSettingsChanged);
    app.modeNotifier.addListener(_onVisualSettingsChanged);
    MaglisController.instance.sessionListenable
        .addListener(_onMaglisSessionChanged);
    AppModalRouteObserver.instance.activeModalsNotifier
        .addListener(_onModalStateChanged);

    _syncMushafCallback = (page, surah, ayah) {
      if (!mounted) return;
      if (QuranMetadata.isValidPage(page) && page != _currentPage) {
        _goToPage(page);
      }
    };
    MaglisController.instance.onSyncMushafUI = _syncMushafCallback;

    if (provider.isReady) {
      _isLoading = false;
      _loadCurrentPage(_currentPage, notify: false);
    } else {
      _initMushafData();
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        AppState.instance.currentMushafPage.value = _currentPage;
        MushafProvider.instance.preloadAdjacentPages(
          _currentPage,
          MushafProvider.instance.lastViewportSize,
        );
      }
    });
  }

  @override
  void didUpdateWidget(MushafView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onControllerProgress);
      oldWidget.controller.activeAyah.removeListener(_onActiveAyahChanged);
      widget.controller.addListener(_onControllerProgress);
      widget.controller.activeAyah.addListener(_onActiveAyahChanged);
      _onControllerProgress();
      _syncAudioOverlayState();
      _checkSpinnerAnimation();
    }
    if (oldWidget.isRecordingListenable != widget.isRecordingListenable) {
      oldWidget.isRecordingListenable?.removeListener(_onRecordingChanged);
      widget.isRecordingListenable?.addListener(_onRecordingChanged);
      _onRecordingChanged();
    } else if (oldWidget.isRecording != widget.isRecording) {
      _onRecordingChanged();
    }
  }

  void _onRecordingChanged() {
    _syncVisuals();
    _notifyUnderlayIfRelevant();
  }

  void _onModalStateChanged() {
    if (!mounted) return;
    if (!AppModalRouteObserver.instance.isModalOpen) {
      final ctrl = widget.controller;
      final (int activeSurah, int? activeAyah) = ctrl.recitationCoordinate;
      if (activeSurah != _lastHandledSurah || activeAyah != _lastHandledAyah) {
        _onActiveAyahChanged();
      }
      if (_needsSyncAfterModal) {
        _needsSyncAfterModal = false;
        _lastProgressRev = ctrl.globalRevision.value;
        _syncVisuals();
        _notifyUnderlayIfRelevant();
        _syncAudioOverlayState();
        _checkSpinnerAnimation();
      }
    }
  }

  int _findInitialPage() => MushafProvider.instance.resolveInitialPage();

  Future<void> _initMushafData() async {
    await MushafProvider.instance.loadData();
    if (mounted) {
      final initialPage = _findInitialPage();
      _currentPage = initialPage;
      AppState.instance.currentMushafPage.value = _currentPage;
      await _loadCurrentPage(_currentPage);
      if (_pageController.hasClients) {
        _pageController.jumpToPage(_currentPage - 1);
      } else {
        _pageController.dispose();
        _pageController = PageController(initialPage: _currentPage - 1);
      }
      setState(() => _isLoading = false);
    }
  }

  void _debouncedSavePosition(int pageNum, [int? surah, int? ayah]) {
    _savePositionDebounce?.cancel();
    _savePositionDebounce = Timer(const Duration(milliseconds: 400), () {
      if (!mounted || pageNum != _currentPage) return;
      AppState.instance.saveMushafPage(pageNum);
      if (surah != null && ayah != null) {
        AppState.instance.saveLastPosition(surah, ayah);
      }
    });
  }

  @override
  void dispose() {
    _clearPageVisuals(_currentPageObject);
    _spinnerController.dispose();
    _spinnerMark.dispose();
    _pageController.dispose();
    _underlayRepaintTrigger.dispose();
    _overlayRepaintTrigger.dispose();
    _yellowWordsNotifier.dispose();
    AppModalRouteObserver.instance.activeModalsNotifier
        .removeListener(_onModalStateChanged);
    _savePositionDebounce?.cancel();
    widget.isRecordingListenable?.removeListener(_onRecordingChanged);
    widget.controller.removeListener(_onControllerProgress);
    widget.controller.activeAyah.removeListener(_onActiveAyahChanged);
    final app = AppState.instance;
    app.currentMushafPage.removeListener(_onExternalPageChanged);
    app.themeNotifier.removeListener(_onVisualSettingsChanged);
    app.blurModeNotifier.removeListener(_onVisualSettingsChanged);
    app.modeNotifier.removeListener(_onVisualSettingsChanged);
    MaglisController.instance.sessionListenable
        .removeListener(_onMaglisSessionChanged);
    if (identical(MaglisController.instance.onSyncMushafUI, _syncMushafCallback)) {
      MaglisController.instance.onSyncMushafUI = null;
    }
    _focusNode.dispose();
    super.dispose();
  }

  void _onMaglisSessionChanged() {
    if (mounted) {
      _syncVisuals();
      _notifyUnderlayIfRelevant();
    }
  }

  void _onControllerProgress() {
    final provider = MushafProvider.instance;
    if (!mounted || !provider.isReady) return;
    if (AppModalRouteObserver.instance.isModalOpen) {
      _needsSyncAfterModal = true;
      return;
    }

    // NOTE: Page-turn sync is unified in _onActiveAyahChanged (_syncPageFollow).
    // Recitation writes the coordinate into the controller (activeAyah +
    // targetSurah), so it is followed by that one rule.

    final ctrl = widget.controller;
    final (int activeSurah, int? activeAyah) = ctrl.recitationCoordinate;

    // Follow coordinate if it changed (e.g. after surah retarget or manual selection)
    if (activeSurah != _lastHandledSurah || activeAyah != _lastHandledAyah) {
      _onActiveAyahChanged();
      return;
    }

    // One lead-word resolver for every source: audio cursor, peer's word, or
    // first unread while recording — decided by source priority inside it.
    final int? activeWord = ctrl.getLeadWordIndex(
      surah: activeSurah,
      ayah: activeAyah ?? 0,
      totalWords: 999,
      isRecording: _isRecording,
    );
    final int rev = ctrl.globalRevision.value;

    if (activeSurah == _lastProgressSurah &&
        activeAyah == _lastProgressAyah &&
        activeWord == _lastProgressWord &&
        rev == _lastProgressRev) {
      return;
    }
    _lastProgressSurah = activeSurah;
    _lastProgressAyah = activeAyah;
    _lastProgressWord = activeWord;
    _lastProgressRev = rev;

    // Visual synchronization (Unhide recited words live AND update yellow words for Tajweed tooltips)
    _syncVisuals();
    _notifyUnderlayIfRelevant(
      surah: activeSurah,
      ayah: activeAyah,
      lead: activeWord,
      rev: rev,
    );

    // Spinner start/stop and active audio overlay badge depend on audio state
    // transitions that don't always move the coordinate (buffering -> playing on same ayah).
    _checkSpinnerAnimation();
    _syncAudioOverlayState();
  }

  void _onExternalPageChanged() {
    if (!mounted) return;
    final targetPage = AppState.instance.currentMushafPage.value;
    if (targetPage > 0 &&
        targetPage != _currentPage &&
        QuranMetadata.isValidPage(targetPage)) {
      _goToPage(targetPage);
    }
  }

  int? _lastHandledAyah;
  int? _lastHandledSurah;

  void _onActiveAyahChanged() {
    if (!mounted) return;

    final (int activeSurah, int? activeAyah) =
        widget.controller.recitationCoordinate;

    // Guard: skip all work if coord hasn't changed.
    // This prevents redundant FFI calls and word loops on every ASR phoneme tick.
    if (_lastHandledAyah == activeAyah && _lastHandledSurah == activeSurah) {
      return;
    }

    _lastHandledAyah = activeAyah;
    _lastHandledSurah = activeSurah;

    // Check spinner and overlay badge only when ayah coord actually changes (not every word tick).
    _checkSpinnerAnimation();
    _syncAudioOverlayState();

    // The one page-sync rule for recitation: whenever activeAyah + targetSurah
    // changes, the mushaf follows it — through ayahs, pages and surahs.
    // A manual page turn never rewrites the coordinate:
    // the newest event wins, each event only applies once, as it is received.
    _syncPageFollow(activeSurah, activeAyah);

    _requestSyncVisuals();
    _notifyUnderlayIfRelevant();
  }

  /// Follows the controller's current coordinate to its page.
  void _syncPageFollow(int surah, int? ayah) {
    final provider = MushafProvider.instance;
    if (surah == 0 || ayah == null || !provider.isReady) return;
    if (provider.isAyahOnPage(
      pageNumber: _currentPage,
      surah: surah,
      ayah: ayah,
    )) {
      return;
    }
    final targetPage = provider.getPageForAyah(surah, ayah);
    if (targetPage == null || targetPage == _currentPage) return;
    _goToPage(targetPage);
  }

  void _notifyUnderlayIfRelevant({
    int? surah,
    int? ayah,
    int? lead,
    int? rev,
  }) {
    final ctrl = widget.controller;
    final int s;
    final int? a;
    if (surah != null) {
      s = surah;
      a = ayah;
    } else {
      (s, a) = ctrl.recitationCoordinate;
    }
    final provider = MushafProvider.instance;
    final bool coordOnPage = s != 0 &&
        a != null &&
        provider.isReady &&
        provider.isAyahOnPage(pageNumber: _currentPage, surah: s, ayah: a);
    final int resolvedRev = rev ?? ctrl.globalRevision.value;
    final int resolvedVerdictRev = ctrl.verdictRevision;
    final int? resolvedLead = coordOnPage
        ? (lead ??
            ctrl.getLeadWordIndex(
              surah: s,
              ayah: a,
              totalWords: 999,
              isRecording: _isRecording,
            ))
        : null;
    final nextState = (
      onPage: coordOnPage,
      surah: coordOnPage ? s : 0,
      ayah: coordOnPage ? a : null,
      lead: resolvedLead,
      rev: resolvedRev,
      verdictRev: resolvedVerdictRev,
      recording: _isRecording,
    );
    final prevState = _lastUnderlayState;
    final bool verdictRevChanged =
        resolvedVerdictRev != prevState?.verdictRev;
    final bool wasOnPage = prevState?.onPage ?? false;
    final bool ayahChanged =
        nextState.surah != prevState?.surah ||
        nextState.ayah != prevState?.ayah;

    if (prevState != nextState &&
        (coordOnPage || wasOnPage || verdictRevChanged)) {
      _lastUnderlayState = nextState;
      if (coordOnPage || wasOnPage) {
        _underlayRepaintTrigger.value++;
      }
      final bool oldHasHighlights = prevState != null &&
          prevState.surah > 0 &&
          prevState.ayah != null &&
          ctrl.hasAyahHighlights(prevState.surah, prevState.ayah!);
      final bool newHasHighlights =
          coordOnPage && ctrl.hasAyahHighlights(s, a);
      // A recited word is redrawn on the colour behind it, which changes when
      // the current word moves onto it or away from it.
      bool isRecited(int? word) =>
          coordOnPage &&
          a != null &&
          word != null &&
          ctrl.wordVerdict(s, a, word) != null;
      final bool cursorMovedOverRecited =
          (nextState.lead != prevState?.lead ||
              nextState.recording != prevState?.recording) &&
          (isRecited(prevState?.lead) || isRecited(nextState.lead));
      if (verdictRevChanged ||
          cursorMovedOverRecited ||
          (ayahChanged && (oldHasHighlights || newHasHighlights))) {
        _overlayRepaintTrigger.value++;
      }
    } else if (!coordOnPage && !wasOnPage && !verdictRevChanged) {
      _lastUnderlayState = nextState;
    }
  }

  void _syncAudioOverlayState() {
    final ctrl = widget.controller;
    final s = ctrl.audioSurah;
    final a = ctrl.audioAyah;
    final provider = MushafProvider.instance;
    final bool onThisPage = s != null &&
        a != null &&
        provider.isReady &&
        provider.isAyahOnPage(
          pageNumber: _currentPage,
          surah: s,
          ayah: a,
        );
    final nextState = (
      buffering: onThisPage && ctrl.isAudioBuffering,
      playing: onThisPage && ctrl.isAudioPlaying,
      surah: onThisPage ? s : null,
      ayah: onThisPage ? a : null,
    );
    if (_lastAudioOverlayState != nextState) {
      _lastAudioOverlayState = nextState;
      _overlayRepaintTrigger.value++;
    }
  }

  void _checkSpinnerAnimation() {
    final isBuffering = widget.controller.isAudioBuffering;
    final surah = widget.controller.audioSurah;
    final ayah = widget.controller.audioAyah;
    final page = _currentPageObject ??
        MushafProvider.instance.getCachedPage(_currentPage);

    if (isBuffering &&
        surah != null &&
        ayah != null &&
        page != null &&
        !page.isDisposed) {
      _updateSpinnerMark(page, surah, ayah);
      if (_spinnerMark.value != null) {
        if (!_spinnerController.isAnimating) {
          _spinnerController.repeat();
        }
        return;
      }
    }

    if (_spinnerController.isAnimating) {
      _spinnerController.stop();
    }
    _spinnerMark.value = null;
    _spinnerMarkKey = null;
  }

  void _updateSpinnerMark(QvpPage page, int surah, int ayah) {
    final key = (surah: surah, ayah: ayah, page: page);
    if (_spinnerMarkKey == key && _spinnerMark.value != null) return;
    _spinnerMarkKey = key;
    _spinnerMark.value = null;
    for (final m in page.ayahMarksView()) {
      if (m.surah == surah && m.ayah == ayah) {
        _spinnerMark.value = (center: Offset(m.cx, m.cy), radius: m.r * 0.80);
        return;
      }
    }
  }

  void _stepPage(int dir) {
    final target = QuranMetadata.clampPage(_currentPage + dir);
    if (target == _currentPage) return;
    _savePositionDebounce?.cancel();
    _goToPage(target);
  }

  void _nextPage() => _stepPage(1);

  void _prevPage() => _stepPage(-1);

  void _goToPage(int page, {bool animated = true}) {
    _savePositionDebounce?.cancel();
    final clamped = QuranMetadata.clampPage(page);
    if (clamped == _currentPage && _currentPageObject != null) return;

    final int navEpoch = ++_programmaticNavEpoch;
    _currentPage = clamped;
    if (AppState.instance.currentMushafPage.value != clamped) {
      AppState.instance.currentMushafPage.value = clamped;
    }
    MushafProvider.instance.preloadAdjacentPages(
      clamped,
      MushafProvider.instance.lastViewportSize,
    );

    if (_pageController.hasClients) {
      final targetIndex = clamped - 1;
      final currentIndex =
          _pageController.page?.round() ?? _pageController.initialPage;
      if (currentIndex != targetIndex) {
        _isProgrammaticScroll = true;
        final distance = (currentIndex - targetIndex).abs();
        if (animated && distance <= 2) {
          _pageController
              .animateToPage(
                targetIndex,
                duration: const Duration(milliseconds: 280),
                curve: Curves.easeOutCubic,
              )
              .whenComplete(() {
                if (mounted && _programmaticNavEpoch == navEpoch) {
                  _isProgrammaticScroll = false;
                  _settleOnPage(clamped);
                }
              });
          return;
        } else {
          _pageController.jumpToPage(targetIndex);
          _isProgrammaticScroll = false;
          _settleOnPage(clamped);
          return;
        }
      }
    }
    _isProgrammaticScroll = false;
    _settleOnPage(clamped);
  }

  void _onPageChangedFromScroll(int index) {
    if (_isProgrammaticScroll) return;
    final targetPage = index + 1;
    if (targetPage == _currentPage) return;
    _currentPage = targetPage;
    if (AppState.instance.currentMushafPage.value != targetPage) {
      AppState.instance.currentMushafPage.value = targetPage;
    }
    MushafProvider.instance.preloadAdjacentPages(
      targetPage,
      MushafProvider.instance.lastViewportSize,
    );
  }

  void _settleOnPage(int pageNumber) {
    if (!mounted) return;
    _loadCurrentPage(pageNumber);
    _debouncedSavePosition(pageNumber);
  }

  Future<void> _loadCurrentPage(
    int pageNumber, {
    QvpPage? oldPage,
    bool notify = true,
  }) async {
    final bool alreadyLoaded =
        MushafProvider.instance.getCachedPage(pageNumber) != null;
    var page = MushafProvider.instance.getCachedPage(pageNumber);
    if (page == null || page.isDisposed) {
      page = await MushafProvider.instance.getPage(pageNumber);
      if (!mounted || pageNumber != _currentPage) return;
    }
    _clearPageVisuals(oldPage ?? _currentPageObject);
    _currentPageObject = page;
    _lastUnderlayState = null;
    _lastAudioOverlayState = null;
    _checkSpinnerAnimation();
    _syncVisuals();
    _notifyUnderlayIfRelevant();
    _syncAudioOverlayState();

    if (notify && mounted && !alreadyLoaded) {
      setState(() {});
    }
  }

  void _clearPageVisuals(QvpPage? page) {
    if (page == null || page.isDisposed) return;
    if (_hasMasks) {
      page.unmask();
      _hasMasks = false;
    }
    _lastHiddenWords = const [];
    _spinnerMark.value = null;
    _spinnerMarkKey = null;
    if (_yellowWordsNotifier.value.isNotEmpty) {
      _yellowWordsNotifier.value = const [];
    }
  }

  // Visual synchronization & recitation highlights
  bool _needsSyncAfterModal = false;

  void _requestSyncVisuals() {
    if (!mounted) return;
    if (AppModalRouteObserver.instance.isModalOpen) {
      _needsSyncAfterModal = true;
      return;
    }
    _syncVisuals();
  }

  void _onVisualSettingsChanged() {
    _syncVisuals();
    _underlayRepaintTrigger.value++;
    _overlayRepaintTrigger.value++;
    if (mounted) {
      setState(() {});
      MushafProvider.instance.preloadAdjacentPages(_currentPage);
    }
  }

  void _syncVisuals() {
    final page = _currentPageObject;
    if (page == null || page.isDisposed || !mounted) return;

    final app = AppState.instance;
    final ctrl = widget.controller;
    final bool isSessionActive = _isRecording;
    final bool isBlurEffective =
        app.isBlurEffective(isRecording: isSessionActive);
    final bool needsTajweedTooltip =
        !app.hasClickedTajweedWord && app.currentMode == AppMode.tajweed;

    if (!isBlurEffective &&
        !needsTajweedTooltip &&
        !_hasMasks &&
        _yellowWordsNotifier.value.isEmpty) {
      return;
    }

    final int wordCount = page.words.length;
    List<int>? yellowWords;
    List<int>? hiddenWords;
    Set<int>? seenAyahsWithYellow;

    for (int i = 0; i < wordCount; i++) {
      final w = page.words[i];
      final verdict = ctrl.wordVerdict(w.surah, w.ayah, w.word - 1);

      if (needsTajweedTooltip &&
          verdict == WordEvaluationVerdict.tajweedWarning) {
        final ayahKey = QuranCoordinate.packAyahKey(w.surah, w.ayah);
        if ((seenAyahsWithYellow ??= <int>{}).add(ayahKey)) {
          (yellowWords ??= <int>[]).add(i);
        }
      } else if (isBlurEffective && verdict == null) {
        (hiddenWords ??= <int>[]).add(i);
      }
    }

    // Hifz Concealing masks (Native vector invisible ink)
    if (hiddenWords != null) {
      if (!listEquals(_lastHiddenWords, hiddenWords) || !_hasMasks) {
        page.mask(T.words(hiddenWords), 'hide');
        _hasMasks = true;
        _lastHiddenWords = hiddenWords;
      }
    } else if (_hasMasks || _lastHiddenWords.isNotEmpty) {
      page.unmask();
      _hasMasks = false;
      _lastHiddenWords = const [];
    }

    // Notify Tajweed tooltips
    final resolvedYellowWords = yellowWords ?? const <int>[];
    if (!listEquals(_yellowWordsNotifier.value, resolvedYellowWords)) {
      _yellowWordsNotifier.value = resolvedYellowWords;
    }
  }

  void _onWordTap(BuildContext context, QvpPage page, int wordIndex) {
    if (wordIndex < 0 || wordIndex >= page.words.length) return;
    int effectiveIndex = wordIndex;
    var w = page.words[effectiveIndex];
    var surah = w.surah;
    var ayah = w.ayah;
    var wordIndex0 = w.word - 1;

    bool isWordYellow(int a, int w0, int s) =>
        widget.controller.isWordYellow(a, w0, surah: s);

    // Proximity snap: if tapped adjacent to a yellow word on the same line, snap to it.
    if (!isWordYellow(ayah, wordIndex0, surah)) {
      if (effectiveIndex > 0 &&
          page.words[effectiveIndex - 1].line == w.line &&
          isWordYellow(
            page.words[effectiveIndex - 1].ayah,
            page.words[effectiveIndex - 1].word - 1,
            page.words[effectiveIndex - 1].surah,
          )) {
        effectiveIndex = effectiveIndex - 1;
        w = page.words[effectiveIndex];
        surah = w.surah;
        ayah = w.ayah;
        wordIndex0 = w.word - 1;
      } else if (effectiveIndex + 1 < page.words.length &&
          page.words[effectiveIndex + 1].line == w.line &&
          isWordYellow(
            page.words[effectiveIndex + 1].ayah,
            page.words[effectiveIndex + 1].word - 1,
            page.words[effectiveIndex + 1].surah,
          )) {
        effectiveIndex = effectiveIndex + 1;
        w = page.words[effectiveIndex];
        surah = w.surah;
        ayah = w.ayah;
        wordIndex0 = w.word - 1;
      }
    }

    QuranInteractionService.handleWordTap(
      context: context,
      surah: surah,
      ayah: ayah,
      wordIndex: wordIndex0,
      wordText: w.text,
      controller: widget.controller,
      isRecording: _isRecording,
      onAyahTap: _notifyUnderlayIfRelevant,
    );
  }

  void _onDecorationTap(QvpDecorationInfo dec) {
    if (dec.surah > 0 && dec.ayah > 0) {
      final isAlreadyActive =
          widget.controller.isAyahAudioPlaying(dec.surah, dec.ayah) ||
              widget.controller.isAyahAudioBuffering(dec.surah, dec.ayah);
      if (!isAlreadyActive) {
        final page = _currentPageObject ??
            MushafProvider.instance.getCachedPage(_currentPage);
        if (page != null && !page.isDisposed) {
          _updateSpinnerMark(page, dec.surah, dec.ayah);
          if (_spinnerMark.value != null && !_spinnerController.isAnimating) {
            _spinnerController.repeat();
          }
        }
      }
      _syncAudioOverlayState();
      QuranInteractionService.toggleAyahAudio(
        surah: dec.surah,
        ayah: dec.ayah,
        controller: widget.controller,
        isRecording: _isRecording,
      );
      _notifyUnderlayIfRelevant(surah: dec.surah, ayah: dec.ayah);
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = AppState.instance;
    final c = app.colors;

    if (_isLoading) {
      return ColoredBox(
        color: c.bg,
        child: const SizedBox.expand(),
      );
    }

    final padding = MediaQuery.paddingOf(context);
    final viewPadding = MediaQuery.viewPaddingOf(context);
    final safeTop = math.max(padding.top, viewPadding.top);
    final safeBottom = math.max(padding.bottom, viewPadding.bottom);

    final double topPadding = safeTop > 0 ? safeTop + 4.0 : 8.0;

    final double bottomPadding = safeBottom + 74.0;

    return Directionality(
      textDirection: TextDirection.rtl,
      child: Focus(
        focusNode: _focusNode,
        autofocus: true,
        onKeyEvent: _controlRLByKeyboard,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final double usableHeight = math.max(
                0.0, constraints.maxHeight - topPadding - bottomPadding);
            final bool isWideScreen = constraints.maxWidth > 650;
            final double pageContainerWidth = isWideScreen
                ? math.min(constraints.maxWidth, usableHeight * 0.72)
                : constraints.maxWidth;

            final viewportSize = Size(
              pageContainerWidth,
              usableHeight,
            );
            if (MushafProvider.instance.lastViewportSize != viewportSize) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted) {
                  MushafProvider.instance.lastViewportSize = viewportSize;
                }
              });
            }

            return Listener(
              onPointerSignal: _onPointerSignal,
              child: Stack(
                children: [
                  Padding(
                    padding:
                        EdgeInsets.only(top: topPadding, bottom: bottomPadding),
                    child: Center(
                      child: SizedBox(
                        width: pageContainerWidth,
                        height: usableHeight,
                        child: NotificationListener<ScrollNotification>(
                          onNotification: (notification) {
                            if (notification is ScrollStartNotification) {
                              if (notification.dragDetails != null) {
                                _isProgrammaticScroll = false;
                                _programmaticNavEpoch++;
                              }
                              MushafProvider.instance.isPageScrolling.value =
                                  true;
                            } else if (notification is ScrollEndNotification) {
                              _onScrollEnd();
                            } else if (notification is UserScrollNotification) {
                              if (notification.direction ==
                                  ScrollDirection.idle) {
                                _onScrollEnd();
                              } else {
                                MushafProvider.instance.isPageScrolling.value =
                                    true;
                              }
                            }
                            return false;
                          },
                          child: PageView.builder(
                            controller: _pageController,
                            itemCount: QuranMetadata.maxPage,
                            padEnds: false,
                            physics: const ClampingScrollPhysics(),
                            onPageChanged: _onPageChangedFromScroll,
                            itemBuilder: (context, index) =>
                                _buildPageItem(context, index + 1),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  /// Builds a single page item inside the horizontal train strip.
  Widget _buildPageItem(BuildContext context, int pageNum) {
    return _MushafPageItem(
      key: ValueKey<int>(pageNum),
      pageNum: pageNum,
      controller: widget.controller,
      isRecording: widget.isRecording,
      isRecordingListenable: widget.isRecordingListenable,
      yellowWordsNotifier: _yellowWordsNotifier,
      staticRepaintListenable: _staticPageRepaintListenable,
      underlayRepaintListenable: _underlayRepaintListenable,
      overlayRepaintListenable: _overlayRepaintListenable,
      onWordTap: _onWordTap,
      onDecorationTap: _onDecorationTap,
      spinnerMark: _spinnerMark,
      spinnerController: _spinnerController,
    );
  }
}

/// Autonomous single-page host within the horizontal PageView.
///
/// Resolves and loads its own [QvpPage] independently from the parent view.
/// When the page decodes off-thread, this widget triggers its own local [setState],
/// eliminating race conditions, dropped rebuilds, and stuck blank white pages.
class _MushafPageItem extends StatefulWidget {
  final int pageNum;
  final HighlightingController controller;
  final bool isRecording;
  final ValueListenable<bool>? isRecordingListenable;
  final ValueListenable<List<int>> yellowWordsNotifier;
  final Listenable staticRepaintListenable;
  final Listenable underlayRepaintListenable;
  final Listenable overlayRepaintListenable;
  final void Function(BuildContext context, QvpPage page, int wordIndex) onWordTap;
  final void Function(QvpDecorationInfo dec) onDecorationTap;
  final ValueListenable<({Offset center, double radius})?> spinnerMark;
  final AnimationController spinnerController;

  const _MushafPageItem({
    super.key,
    required this.pageNum,
    required this.controller,
    required this.isRecording,
    this.isRecordingListenable,
    required this.yellowWordsNotifier,
    required this.staticRepaintListenable,
    required this.underlayRepaintListenable,
    required this.overlayRepaintListenable,
    required this.onWordTap,
    required this.onDecorationTap,
    required this.spinnerMark,
    required this.spinnerController,
  });

  @override
  State<_MushafPageItem> createState() => _MushafPageItemState();
}

class _MushafPageItemState extends State<_MushafPageItem>
    with AutomaticKeepAliveClientMixin {
  QvpPage? _page;
  bool _isLoading = false;
  late final QvpViewController _pageViewCtrl = QvpViewController();
  late bool _isCurrentPage =
      widget.pageNum == AppState.instance.currentMushafPage.value;
  late bool _isNearbyPage =
      (widget.pageNum - AppState.instance.currentMushafPage.value).abs() <= 1;
  late Listenable _underlayListenable;
  late Listenable _overlayListenable;

  @override
  bool get wantKeepAlive {
    final cur = AppState.instance.currentMushafPage.value;
    return (widget.pageNum - cur).abs() <= 2;
  }

  @override
  void initState() {
    super.initState();
    _rebuildMergedListenables();
    AppState.instance.currentMushafPage.addListener(_onPageWindowChanged);
    _hintSpots.forEach(FeatureHints.instance.addSpot);
    _resolvePage();
  }

  /// What hints about the page itself point at.
  late final Map<FeatureHint, HintSpot> _hintSpots = {
    FeatureHint.playAyah: _hintSpot(UiRadius.pill, (page, layout) {
      final marks = page.ayahMarksView();
      if (marks.isEmpty) return null;
      final mark = marks[marks.length ~/ 2];
      return Rect.fromCircle(center: Offset(mark.cx, mark.cy), radius: mark.r);
    }),
    FeatureHint.playWord: _hintSpot(
      UiRadius.xs,
      (page, layout) => _wordRect(page, layout, page.words.length ~/ 2),
    ),
    FeatureHint.yellowWord: _hintSpot(
      UiRadius.xs,
      (page, layout) => _wordRect(
        page,
        layout,
        page.words.indexWhere(
          (w) =>
              widget.controller.isWordYellow(w.ayah, w.word - 1, surah: w.surah),
        ),
      ),
    ),
  };

  HintSpot _hintSpot(
    double radius,
    Rect? Function(QvpPage page, QvpLayout layout) find,
  ) => HintSpot(
    () => mounted && _isCurrentPage ? context : null,
    radius: radius,
    part: () {
      final page = _page;
      if (page == null || page.isDisposed) return null;
      final layout = page.currentLayout;
      final rect = layout == null ? null : find(page, layout);
      if (rect == null) return null;
      final (scale, x, y) = _resolveViewTransform(_pageViewCtrl, layout);
      return (rect.topLeft * scale + Offset(x, y)) & (rect.size * scale);
    },
  );

  static Rect? _wordRect(QvpPage page, QvpLayout layout, int word) {
    if (word < 0 || word >= page.words.length) return null;
    final box = page.wordBoxFast(word, layout: layout);
    return Rect.fromLTRB(box.x0, box.y0, box.x1, box.y1);
  }

  void _rebuildMergedListenables() {
    _underlayListenable = Listenable.merge([
      _isCurrentPage
          ? widget.underlayRepaintListenable
          : widget.staticRepaintListenable,
      _pageViewCtrl,
    ]);
    // Keep verdict/word-color repaints attached on adjacent pages so the last
    // word of the page we just left still paints green after page turn.
    _overlayListenable = Listenable.merge([
      _isNearbyPage
          ? widget.overlayRepaintListenable
          : widget.staticRepaintListenable,
      _pageViewCtrl,
    ]);
  }

  void _onPageWindowChanged() {
    if (!mounted) return;
    updateKeepAlive();
    final cur = AppState.instance.currentMushafPage.value;
    final nowCurrent = widget.pageNum == cur;
    final nowNearby = (widget.pageNum - cur).abs() <= 1;
    if (nowCurrent != _isCurrentPage || nowNearby != _isNearbyPage) {
      _isCurrentPage = nowCurrent;
      _isNearbyPage = nowNearby;
      _rebuildMergedListenables();
      setState(() {});
    }
  }

  @override
  void dispose() {
    AppState.instance.currentMushafPage.removeListener(_onPageWindowChanged);
    _hintSpots.forEach(FeatureHints.instance.removeSpot);
    _pageViewCtrl.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(_MushafPageItem oldWidget) {
    super.didUpdateWidget(oldWidget);
    bool needsRebuildListenables =
        oldWidget.staticRepaintListenable != widget.staticRepaintListenable ||
        oldWidget.underlayRepaintListenable !=
            widget.underlayRepaintListenable ||
        oldWidget.overlayRepaintListenable != widget.overlayRepaintListenable;
    if (oldWidget.pageNum != widget.pageNum) {
      final cur = AppState.instance.currentMushafPage.value;
      _isCurrentPage = widget.pageNum == cur;
      _isNearbyPage = (widget.pageNum - cur).abs() <= 1;
      needsRebuildListenables = true;
      _resolvePage();
      updateKeepAlive();
    } else if (_page != null && _page!.isDisposed) {
      _resolvePage();
    }
    if (needsRebuildListenables) {
      _rebuildMergedListenables();
    }
  }

  void _resolvePage() {
    final cached = MushafProvider.instance.getCachedPage(widget.pageNum);
    if (cached != null && !cached.isDisposed) {
      _page = cached;
      _isLoading = false;
      return;
    }

    _isLoading = true;
    _page = null;
    MushafProvider.instance.getPage(widget.pageNum).then((p) {
      if (!mounted) return;
      if (p != null && !p.isDisposed) {
        setState(() {
          _page = p;
          _isLoading = false;
        });
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    var page = _page;
    if (page == null || page.isDisposed) {
      final cached = MushafProvider.instance.getCachedPage(widget.pageNum);
      if (cached != null && !cached.isDisposed) {
        page = cached;
        _page = cached;
        _isLoading = false;
      }
    }

    final c = AppState.instance.colors;
    if (page == null || page.isDisposed) {
      if (!_isLoading) {
        _resolvePage();
      }
      return ColoredBox(color: c.bg);
    }

    return Stack(
      clipBehavior: Clip.hardEdge,
      children: [
        Positioned.fill(
          child: IgnorePointer(
            child: RepaintBoundary(
              child: CustomPaint(
                painter: _MushafUnderlayPainter(
                  page: page,
                  viewCtrl: _pageViewCtrl,
                  controller: widget.controller,
                  isCurrent: _isCurrentPage,
                  isRecording: widget.isRecording,
                  isRecordingListenable: widget.isRecordingListenable,
                  repaint: _underlayListenable,
                ),
              ),
            ),
          ),
        ),
        QvpPageView(
          page: page,
          controller: _pageViewCtrl,
          panZoomEnabled: false,
          selectionEnabled: false,
          layout: MushafProvider.mushafLayout,
          hitMaxDistance: 28.0,
          paper: null,
          paperShadow: false,
          defaultInk: c.text,
          onSwipe: null, // Critical: let outer PageView drive horizontal motion
          onWordTap: (word, _) => widget.onWordTap(context, page!, word.index),
          onDecorationTap: (dec, _) => widget.onDecorationTap(dec),
        ),
        Positioned.fill(
          child: IgnorePointer(
            child: RepaintBoundary(
              child: CustomPaint(
                painter: _MushafOverlayPainter(
                  page: page,
                  viewCtrl: _pageViewCtrl,
                  controller: widget.controller,
                  isCurrent: _isCurrentPage,
                  isRecording: widget.isRecording,
                  isRecordingListenable: widget.isRecordingListenable,
                  yellowWordsNotifier: widget.yellowWordsNotifier,
                  repaint: _overlayListenable,
                ),
              ),
            ),
          ),
        ),
        if (_isCurrentPage)
          ValueListenableBuilder<({Offset center, double radius})?>(
            valueListenable: widget.spinnerMark,
            builder: (context, spinnerMark, _) => spinnerMark == null
                ? const SizedBox.shrink()
                : Positioned.fill(
                    child: IgnorePointer(
                      child: RepaintBoundary(
                        child: CustomPaint(
                          painter: _BufferingSpinnerPainter(
                            spinner: widget.spinnerController,
                            page: page!,
                            viewCtrl: _pageViewCtrl,
                            center: spinnerMark.center,
                            ringRadius: spinnerMark.radius,
                            color: c.primary,
                          ),
                        ),
                      ),
                    ),
                  ),
          ),
        const _PageGutterShadow(isLeftEdge: true),
        const _PageGutterShadow(isLeftEdge: false),
      ],
    );
  }
}

(double scale, double ox, double oy) _resolveViewTransform(
  QvpViewController ctrl,
  QvpLayout? layout,
) {
  final hasOffset = ctrl.offsetX != 0 || ctrl.offsetY != 0;
  final scale = ctrl.scale != 1.0 || hasOffset
      ? ctrl.scale
      : (layout?.fitScale ?? 1.0);
  final ox = hasOffset ? ctrl.offsetX : (layout?.fitX.roundToDouble() ?? 0.0);
  final oy = hasOffset ? ctrl.offsetY : (layout?.fitY.roundToDouble() ?? 0.0);
  return (scale, ox, oy);
}

/// Isolated buffering-spinner layer: paints ONLY the rotating arc, at the
/// cached mark geometry, in the same layout coordinate space the page's
/// overlay painters use. Repaint is driven by the spinner controller alone,
/// so its ticks cost one tiny arc draw instead of a full page re-record.
class _BufferingSpinnerPainter extends CustomPainter {
  static final Paint _arcPaint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round;

  _BufferingSpinnerPainter({
    required AnimationController spinner,
    required this.page,
    required QvpViewController viewCtrl,
    required this.center,
    required this.ringRadius,
    required this.color,
  }) : _spinner = spinner,
       _viewCtrl = viewCtrl,
       super(repaint: spinner);

  final AnimationController _spinner;
  final QvpPage page;

  /// The page view's live fit transform (`view px = offset + scale · layout
  /// px`). Read at paint time, never cached: a viewport resize re-fits before
  /// the next spinner tick, so the arc stays glued to the ayah mark.
  final QvpViewController _viewCtrl;
  final Offset center;
  final double ringRadius;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (ringRadius <= 0 || page.isDisposed) return;
    final (scale, offsetX, offsetY) =
        _resolveViewTransform(_viewCtrl, page.currentLayout);

    _arcPaint
      ..color = color
      ..strokeWidth = math.max(ringRadius * scale * 0.18, 1.4);
    canvas.drawArc(
      Rect.fromCircle(
        center: Offset(
          offsetX + center.dx * scale,
          offsetY + center.dy * scale,
        ),
        radius: ringRadius * scale * 0.58,
      ),
      _spinner.value * 2 * math.pi,
      2.4,
      false,
      _arcPaint,
    );
  }

  // Repaint comes from the controller listenable; painter identity changes
  // (new center/radius/color) rebuild the widget instead.
  @override
  bool shouldRepaint(_BufferingSpinnerPainter old) =>
      old.page != page ||
      old.center != center ||
      old.ringRadius != ringRadius ||
      old.color != color;
}

/// Subtle vertical gradient shadow along page edges mimicking physical paper depth (book gutter seam).
class _PageGutterShadow extends StatelessWidget {
  final bool isLeftEdge;
  const _PageGutterShadow({required this.isLeftEdge});

  @override
  Widget build(BuildContext context) {
    return Positioned(
      top: 0,
      bottom: 0,
      left: isLeftEdge ? 0 : null,
      right: isLeftEdge ? null : 0,
      width: 14.0,
      child: IgnorePointer(
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: isLeftEdge ? Alignment.centerLeft : Alignment.centerRight,
              end: isLeftEdge ? Alignment.centerRight : Alignment.centerLeft,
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
  }
}

class _MushafUnderlayPainter extends CustomPainter {
  final QvpPage page;
  final QvpViewController viewCtrl;
  final HighlightingController controller;
  final bool isCurrent;
  final bool isRecording;
  final ValueListenable<bool>? isRecordingListenable;

  _MushafUnderlayPainter({
    required this.page,
    required this.viewCtrl,
    required this.controller,
    required this.isCurrent,
    required this.isRecording,
    this.isRecordingListenable,
    required Listenable repaint,
  }) : super(repaint: repaint);

  @override
  void paint(Canvas canvas, Size size) {
    if (page.isDisposed) return;
    final (scale, offsetX, offsetY) =
        _resolveViewTransform(viewCtrl, page.currentLayout);

    canvas.save();
    canvas.translate(offsetX, offsetY);
    canvas.scale(scale);
    try {
      final app = AppState.instance;
      MushafOverlays.paintSurahHeaders(
        canvas,
        page,
        page.currentLayout,
        isDark: app.isDarkMode,
        colors: app.colors,
      );
      MushafOverlays.paintAyahHighlights(
        canvas,
        page,
        page.currentLayout,
        controller: controller,
        app: app,
        isRecording: isRecordingListenable?.value ?? isRecording,
      );
    } finally {
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(_MushafUnderlayPainter oldDelegate) =>
      oldDelegate.page != page ||
      oldDelegate.isCurrent != isCurrent ||
      oldDelegate.isRecording != isRecording ||
      oldDelegate.isRecordingListenable != isRecordingListenable;
}

class _MushafOverlayPainter extends CustomPainter {
  final QvpPage page;
  final QvpViewController viewCtrl;
  final HighlightingController controller;
  final bool isCurrent;
  final bool isRecording;
  final ValueListenable<bool>? isRecordingListenable;
  final ValueListenable<List<int>> yellowWordsNotifier;

  _MushafOverlayPainter({
    required this.page,
    required this.viewCtrl,
    required this.controller,
    required this.isCurrent,
    required this.isRecording,
    this.isRecordingListenable,
    required this.yellowWordsNotifier,
    required Listenable repaint,
  }) : super(repaint: repaint);

  @override
  void paint(Canvas canvas, Size size) {
    if (page.isDisposed) return;
    final (scale, offsetX, offsetY) =
        _resolveViewTransform(viewCtrl, page.currentLayout);

    canvas.save();
    canvas.translate(offsetX, offsetY);
    canvas.scale(scale);
    try {
      final app = AppState.instance;
      final c = app.colors;

      MushafOverlays.paintWordColorHighlights(
        canvas,
        page,
        page.currentLayout,
        controller: controller,
        app: app,
        isRecording: isRecordingListenable?.value ?? isRecording,
      );

      MushafOverlays.paintAyahMarks(
        canvas,
        page,
        page.currentLayout,
        app: app,
        surfaceColor: app.colors.surfaceHigh,
        controller: controller,
      );

      if (isCurrent &&
          !app.hasClickedTajweedWord &&
          app.currentMode == AppMode.tajweed &&
          yellowWordsNotifier.value.isNotEmpty) {
        MushafOverlays.paintTajweedTooltip(
          canvas,
          size,
          page,
          page.currentLayout,
          app: app,
          goldColor: c.gold,
          yellowWords: yellowWordsNotifier.value,
        );
      }
    } finally {
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(_MushafOverlayPainter oldDelegate) =>
      oldDelegate.page != page ||
      oldDelegate.isCurrent != isCurrent ||
      oldDelegate.isRecording != isRecording ||
      oldDelegate.isRecordingListenable != isRecordingListenable;
}
