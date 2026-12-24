import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:quran_tarteel/quran_tarteel.dart';
import 'package:super_sliver_list/super_sliver_list.dart';
import '../core/highlighting_controller.dart';
import '../audio/quran_audio_service.dart';
import '../audio/quran_download_service.dart';
import '../audio/quran_timing_service.dart';
import '../core/app_state.dart';
import '../engine/recitation_engine.dart' show ensureQuranRepositoryLoaded;
import '../l10n/l10n.dart';
import '../ui/design/ui_style.dart';
import '../ui/widgets/dialogs/dialog_service.dart';
import '../mushaf/mushaf_provider.dart';
import 'verse_row.dart';

/// Self-contained, high-performance verse row list view with hardware-vsync
/// auto-scrolling, eye-horizon viewport management, and tactile navigation.
class VerseListView extends StatefulWidget {
  final HighlightingController controller;
  final QuranRepository repository;
  final bool isRecording;
  final VoidCallback onToggleRecord;
  final VoidCallback? onFinalizeEngine;
  final ValueChanged<bool>? onAutoScrollChanged;

  const VerseListView({
    super.key,
    required this.controller,
    required this.repository,
    required this.isRecording,
    required this.onToggleRecord,
    this.onFinalizeEngine,
    this.onAutoScrollChanged,
  });

  @override
  State<VerseListView> createState() => VerseListViewState();
}

class VerseListViewState extends State<VerseListView>
    with SingleTickerProviderStateMixin {
  final ScrollController _scroll = ScrollController();
  final ListController _listController = ListController();
  final Map<int, GlobalKey> _keys = {};

  List<QuranVerse>? _cachedDisplayVerses;
  int? _lastAyah;
  int? _lastSurah;

  bool _isAutoScrolling = false;
  Ticker? _autoScrollTicker;
  Duration? _lastAutoScrollElapsed;
  double _currentAutoScrollVelocity = 0.0;
  bool _isUserDragging = false;
  DateTime? _lastScrollTime;

  bool get isAutoScrolling => _isAutoScrolling;

  /// The selected ayah, or else the one to open the surah at.
  int get _currentAyah =>
      widget.controller.activeAyah.value ??
      AppState.instance.resumeAyahOf(widget.controller.targetSurah);

  /// Shows the beginning of the surah, without selecting an ayah.
  void showSurahStart() {
    _lastAyah = null;
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  List<QuranVerse> get _displayVerses {
    if (!widget.repository.isLoaded) return const [];
    if (_cachedDisplayVerses == null ||
        _cachedDisplayVerses!.isEmpty ||
        _cachedDisplayVerses!.first.surah != widget.controller.targetSurah) {
      _cachedDisplayVerses =
          widget.repository.getSurah(widget.controller.targetSurah);
    }
    return _cachedDisplayVerses!;
  }

  @override
  void initState() {
    super.initState();
    if (!VerseRow.wordsLoaded || !widget.repository.isLoaded) {
      Future.wait([
        VerseRow.ensureWordsLoaded(),
        ensureQuranRepositoryLoaded(widget.repository),
      ]).then((_) {
        if (!mounted) return;
        setState(() {});
        // Rows only get their real heights now, so align to the ayah again.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          _ensureAyahVisibleSmart(
            _currentAyah,
            isManualTap: true,
          );
        });
      }, onError: (Object _) {
        if (mounted) AppState.instance.showAppFilesErrorBanner();
      });
    }
    _autoScrollTicker = createTicker(_onAutoScrollTick);
    _lastSurah = widget.controller.targetSurah;
    _lastAyah = _currentAyah;

    widget.controller.addListener(_onControllerUpdate);
    widget.controller.activeAyah.addListener(_onActiveAyahChanged);

    // Initial position alignment
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _ensureAyahVisibleSmart(_currentAyah, isManualTap: true);
      }
    });
  }

  @override
  void dispose() {
    if (_isAutoScrolling) {
      widget.onAutoScrollChanged?.call(false);
    }
    _autoScrollTicker?.dispose();
    _scroll.dispose();
    _listController.dispose();
    _keys.clear();
    widget.controller.removeListener(_onControllerUpdate);
    widget.controller.activeAyah.removeListener(_onActiveAyahChanged);
    super.dispose();
  }

  @override
  void didUpdateWidget(VerseListView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isRecording && !oldWidget.isRecording) {
      if (_isAutoScrolling) {
        _autoScrollTicker?.stop();
        _lastAutoScrollElapsed = null;
        _currentAutoScrollVelocity = 0.0;
        _isAutoScrolling = false;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            widget.onAutoScrollChanged?.call(false);
          }
        });
      }
      AppState.instance.dismissBanner();
      final int targetAyah = widget.controller.activeAyah.value ?? 1;
      _lastAyah = targetAyah;
      _ensureAyahVisibleSmart(targetAyah);
    }
  }

  void _onControllerUpdate() {
    if (widget.controller.targetSurah != _lastSurah) {
      void applyUpdate() {
        if (!mounted) return;
        setState(() {
          _lastSurah = widget.controller.targetSurah;
          _cachedDisplayVerses = null;
          _keys.clear();
          _lastAyah = null;
        });

        if (_scroll.hasClients) {
          _scroll.jumpTo(0);
        }
        final active = widget.controller.activeAyah.value;
        if (active != null && active > 1) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) {
              _ensureAyahVisibleSmart(active, isManualTap: true);
            }
          });
        }
      }

      if (SchedulerBinding.instance.schedulerPhase ==
          SchedulerPhase.persistentCallbacks) {
        SchedulerBinding.instance.addPostFrameCallback((_) => applyUpdate());
      } else {
        applyUpdate();
      }
    }
  }

  void _onActiveAyahChanged() {
    if (QuranAudioService.instance.isSingleWordMode) return;

    final active = widget.controller.activeAyah.value;
    if (active != null && active != _lastAyah) {
      _lastAyah = active;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _ensureAyahVisibleSmart(active);
        }
      });
    }
  }

  // ── Safe Viewport Calculation ──────────────────────────────────────────────
  ({double upperSafeY, double lowerSafeY, double screenHeight})
      _getSafeViewportBounds() {
    final Size size = MediaQuery.sizeOf(context);
    final EdgeInsets padding = MediaQuery.paddingOf(context);
    final double screenHeight = size.height;
    final double topPadding = padding.top;
    final double bottomPadding = padding.bottom;
    final bool isFullscreenMode = widget.isRecording || _isAutoScrolling;

    final double topObstruction =
        isFullscreenMode ? (topPadding + 10.0) : (topPadding + 16.0);

    double bottomBarHeight = 68.0;
    if (AppState.instance.isBannerVisible) {
      bottomBarHeight += 58.0;
    }
    final double bottomObstruction = bottomPadding + bottomBarHeight;

    final double upperSafeY = topObstruction + 10.0;
    final double lowerSafeY = (screenHeight - bottomObstruction - 6.0).clamp(
      upperSafeY + 100.0,
      screenHeight,
    );

    return (
      upperSafeY: upperSafeY,
      lowerSafeY: lowerSafeY,
      screenHeight: screenHeight,
    );
  }

  // ── Smart Eye-Horizon Ayah Visibility ──────────────────────────────────────
  void _ensureAyahVisibleSmart(int ayah, {bool isManualTap = false}) {
    if (!_scroll.hasClients || _isAutoScrolling) return;
    if (_isUserDragging && !isManualTap) return;

    final bounds = _getSafeViewportBounds();
    final upperSafeY = bounds.upperSafeY;
    final lowerSafeY = bounds.lowerSafeY;
    final screenHeight = bounds.screenHeight;

    final double targetGazeY = screenHeight > 0
        ? (screenHeight * 0.25).clamp(upperSafeY + 32.0, lowerSafeY - 100.0)
        : upperSafeY + 32.0;

    final renderBox =
        _keys[ayah]?.currentContext?.findRenderObject() as RenderBox?;

    if (renderBox != null && renderBox.hasSize && renderBox.attached) {
      final Offset globalPos = renderBox.localToGlobal(Offset.zero);
      final double ayahTop = globalPos.dy;
      final double ayahHeight = renderBox.size.height;
      final double ayahBottom = ayahTop + ayahHeight;

      if ((isManualTap || QuranAudioService.instance.isSingleWordMode) &&
          ayahBottom >= upperSafeY &&
          ayahTop <= lowerSafeY) {
        return;
      }

      if (ayahTop < upperSafeY) {
        final double delta = ayahTop - targetGazeY;
        _smoothScrollByDelta(delta);
        return;
      }

      if (ayahTop >= upperSafeY && ayahBottom <= lowerSafeY) {
        return;
      }

      if (isManualTap &&
          ayahTop >= upperSafeY &&
          ayahTop <= (lowerSafeY - 24.0)) {
        return;
      }

      final double visibleHeight =
          (lowerSafeY - ayahTop).clamp(0.0, ayahHeight);
      final double visibleRatio =
          ayahHeight > 0 ? (visibleHeight / ayahHeight) : 1.0;

      if (ayahTop >= upperSafeY && visibleRatio >= 0.60) {
        return;
      }

      final double delta = ayahTop - targetGazeY;
      _smoothScrollByDelta(delta);
      return;
    }

    if (ayah > _displayVerses.length) return; // Not loaded yet.

    final double targetAlignment =
        screenHeight > 0 ? (targetGazeY / screenHeight).clamp(0.0, 1.0) : 0.25;

    _lastScrollTime = DateTime.now();
    _listController.animateToItem(
      index: ayah,
      scrollController: _scroll,
      alignment: targetAlignment,
      rect: const Rect.fromLTWH(0, 0, 10, 10),
      duration: (_) => const Duration(milliseconds: 340),
      curve: (_) => Curves.easeOutCubic,
    );
  }

  /// Keeps the ayah at the top, for the next opening and the other view.
  void _savePlace() {
    final int? top = _listController.visibleRange?.$1;
    final int count = _displayVerses.length;
    if (top == null || count == 0 || widget.isRecording) return;
    unawaited(
      AppState.instance.saveLastPosition(
        widget.controller.targetSurah,
        top.clamp(1, count),
      ),
    );
  }

  void _smoothScrollByDelta(double delta) {
    if (!_scroll.hasClients || delta.abs() < 4.0) return;

    final double targetPixels = (_scroll.position.pixels + delta).clamp(
      0.0,
      _scroll.position.maxScrollExtent,
    );

    if ((targetPixels - _scroll.position.pixels).abs() < 4.0) return;

    _lastScrollTime = DateTime.now();
    _scroll.animateTo(
      targetPixels,
      duration: const Duration(milliseconds: 320),
      curve: Curves.easeOutCubic,
    );
  }

  void _maintainWordInEyeView(int ayah, int wordIndex, Rect globalWordRect) {
    if (_isAutoScrolling || _isUserDragging || !_scroll.hasClients) {
      return;
    }

    if (_lastScrollTime != null &&
        DateTime.now().difference(_lastScrollTime!).inMilliseconds < 350) {
      return;
    }

    final int? activeAyah = widget.controller.activeAyah.value;
    if (activeAyah == null || ayah != activeAyah) {
      return;
    }

    final bounds = _getSafeViewportBounds();
    final upperSafeY = bounds.upperSafeY;
    final lowerSafeY = bounds.lowerSafeY;

    if (lowerSafeY <= upperSafeY) return;

    final double wordTop = globalWordRect.top;
    final double wordBottom = globalWordRect.bottom;

    if (wordTop >= upperSafeY && wordBottom <= lowerSafeY) {
      return;
    }

    if (wordBottom > lowerSafeY) {
      final double delta = (wordBottom - lowerSafeY) + 36.0;
      _smoothScrollByDelta(delta);
      return;
    }

    if (wordTop < upperSafeY) {
      final double delta = wordTop - (upperSafeY + 16.0);
      _smoothScrollByDelta(delta);
      return;
    }
  }

  // ── Auto-Scroll Teleprompter Engine ────────────────────────────────────────
  void toggleAutoScroll() {
    if (_isAutoScrolling) {
      stopAutoScrolling();
    } else {
      QuranAudioService.instance.stop();
      if (!AppState.instance.hasChosenAutoScrollSpeed && mounted) {
        DialogService.showSpeedSelection(
          context,
          onSpeedSelected: () {
            AppState.instance.setHasChosenAutoScrollSpeed(true);
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted && !_isAutoScrolling) {
                startAutoScrolling();
              }
            });
          },
        );
        return;
      }

      startAutoScrolling();
    }
  }

  void startAutoScrolling() {
    QuranAudioService.instance.stop();
    widget.controller.clearHighlights();
    widget.onFinalizeEngine?.call();
    setState(() => _isAutoScrolling = true);
    widget.onAutoScrollChanged?.call(true);

    _lastAutoScrollElapsed = null;
    _currentAutoScrollVelocity = 0.0;
    _autoScrollTicker ??= createTicker(_onAutoScrollTick);
    if (!_autoScrollTicker!.isTicking) {
      _autoScrollTicker!.start();
    }
  }

  void stopAutoScrolling() {
    _autoScrollTicker?.stop();
    _lastAutoScrollElapsed = null;
    _currentAutoScrollVelocity = 0.0;
    if (_isAutoScrolling) {
      setState(() => _isAutoScrolling = false);
      widget.onAutoScrollChanged?.call(false);
    }
  }

  void _onAutoScrollTick(Duration elapsed) {
    if (!_isAutoScrolling || !mounted || !_scroll.hasClients) {
      stopAutoScrolling();
      return;
    }

    if (_lastAutoScrollElapsed == null) {
      _lastAutoScrollElapsed = elapsed;
      return;
    }

    final double dt =
        (elapsed - _lastAutoScrollElapsed!).inMicroseconds / 1000000.0;
    _lastAutoScrollElapsed = elapsed;

    if (dt <= 0.0 || dt > 0.1) return;

    final position = _scroll.position;
    final double max = position.maxScrollExtent;
    final double current = position.pixels;

    if (current >= max - 0.5) {
      stopAutoScrolling();
      return;
    }

    final double baseSpeed =
        ((AppState.instance.fontSize / 24.0) * 1.5) * (16.0 / 50.0);
    const speedMultipliers = AppState.autoScrollMultipliers;
    final int speedIndex = AppState.instance.autoScrollSpeed.clamp(
      0,
      speedMultipliers.length - 1,
    );
    final double targetPixelsPerSec =
        baseSpeed * speedMultipliers[speedIndex] * 60.0;

    final double blend = (1.0 - math.exp(-7.5 * dt)).clamp(0.0, 1.0);
    _currentAutoScrollVelocity +=
        (targetPixelsPerSec - _currentAutoScrollVelocity) * blend;

    final double delta = _currentAutoScrollVelocity * dt;
    final double nextOffset = (current + delta).clamp(0.0, max);

    if (nextOffset != current) {
      _scroll.jumpTo(nextOffset);
    }
  }

  // ── Surah Navigation ───────────────────────────────────────────────────────
  void _navigateToSurah(int newSurah) async {
    if (!QuranMetadata.isValidSurah(newSurah)) return;
    unawaited(QuranAudioService.instance.stop());

    if (widget.isRecording) {
      widget.onToggleRecord();
    }
    if (_isAutoScrolling) {
      stopAutoScrolling();
    }
    if (_scroll.hasClients) {
      _scroll.jumpTo(0);
    }

    widget.controller.setCoordinate(newSurah, null);
    MushafProvider.instance.syncPositionAndPage(newSurah, 1);
    unawaited(QuranTimingService.instance.ensureSurahLoaded(newSurah));
    unawaited(AyahAudioFiles.ensure(newSurah, 1));

    if (mounted) {
      setState(() {
        _lastAyah = null;
        _cachedDisplayVerses = null;
        _keys.clear();
      });
    }
  }

  void _scrollToTop() {
    if (_isAutoScrolling) {
      stopAutoScrolling();
    }
    if (_scroll.hasClients) {
      _scroll.animateTo(
        0,
        duration: const Duration(milliseconds: 500),
        curve: Curves.easeOutCubic,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final top = MediaQuery.paddingOf(context).top;
    final displayVerses = _displayVerses;
    final bool isFullscreenMode = widget.isRecording || _isAutoScrolling;
    final topPadding = isFullscreenMode ? top + 10.0 : top + 16.0;
    final double bottomSafeArea = MediaQuery.paddingOf(context).bottom;
    final double bottomClearance =
        bottomSafeArea + (isFullscreenMode ? 72.0 : 96.0);

    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (notification is ScrollStartNotification &&
            notification.dragDetails != null) {
          _isUserDragging = true;
        } else if (notification is ScrollEndNotification) {
          if (_isUserDragging || _isAutoScrolling) _savePlace();
          _isUserDragging = false;
        }
        return false;
      },
      child: CustomScrollView(
        controller: _scroll,
        physics: _isAutoScrolling
            ? const NeverScrollableScrollPhysics()
            : const AlwaysScrollableScrollPhysics(),
          slivers: [
            SuperSliverList(
              listController: _listController,
              delegate: SliverChildBuilderDelegate(
                (_, i) {
                  if (i == 0) {
                    return SizedBox(height: topPadding);
                  }

                  if (i == displayVerses.length + 2) {
                    return SizedBox(height: bottomClearance);
                  }

                  if (i == displayVerses.length + 1) {
                    return SurahEndNavigation(
                      surah: widget.controller.targetSurah,
                      onOpenSurah: _navigateToSurah,
                      onScrollToTop: _scrollToTop,
                    );
                  }

                  final v = displayVerses[i - 1];

                  return RepaintBoundary(
                    key: _keys.putIfAbsent(v.ayah, () => GlobalKey()),
                    child: VerseRow(
                      key: ValueKey('verse_${v.surah}_${v.ayah}'),
                      verse: v,
                      controller: widget.controller,
                      isRecording: widget.isRecording,
                      isAutoScrolling: _isAutoScrolling,
                      onTap: () {
                        _lastAyah = v.ayah;
                        final mapped = MushafProvider.instance
                            .getPageForAyah(v.surah, v.ayah);
                        if (mapped != null) {
                          AppState.instance.saveMushafPage(mapped);
                        }
                        _ensureAyahVisibleSmart(v.ayah, isManualTap: true);
                      },
                      onActiveWordPositioned: _maintainWordInEyeView,
                    ),
                  );
                },
                childCount: displayVerses.length + 3,
              ),
            ),
          ],
        ),
      );
  }
}

/// Previous surah, back to top and next surah, at the end of the verse list.
class SurahEndNavigation extends StatelessWidget {
  final int surah;
  final ValueChanged<int> onOpenSurah;
  final VoidCallback onScrollToTop;

  const SurahEndNavigation({
    super.key,
    required this.surah,
    required this.onOpenSurah,
    required this.onScrollToTop,
  });

  @override
  Widget build(BuildContext context) {
    final app = AppState.instance;
    final c = app.colors;
    final bool hasPrev = surah > QuranMetadata.minSurah;
    final bool hasNext = surah < QuranMetadata.maxSurah;
    final l10n = context.l10n;
    final bool isDark = app.isDarkMode;

    final Color cardBg = isDark
        ? c.surfaceHigh.withValues(alpha: 0.75)
        : c.surface;

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 24, 16, 8),
      child: Center(
        child: Container(
          constraints: const BoxConstraints(maxWidth: 320),
          decoration: BoxDecoration(
            color: cardBg,
            borderRadius: BorderRadius.circular(UiRadius.button),
            border: Border.all(
              color: UiFill.line(c, isDark),
            ),
            boxShadow: UiShadow.card(isDark),
          ),
          // Follows the reading direction: the next surah is on the left in
          // Arabic and on the right in English. Chevrons mirror themselves.
          child: Row(
            children: [
              Expanded(
                child: _buildSurahNavButton(
                  icon: Icons.chevron_left_rounded,
                  label: l10n.previousSurah,
                  isEnabled: hasPrev,
                  c: c,
                  onTap: () => onOpenSurah(surah - 1),
                ),
              ),
              _navDivider(isDark),
              Expanded(
                child: _buildSurahNavButton(
                  icon: Icons.arrow_upward_rounded,
                  label: l10n.scrollToTop,
                  isEnabled: true,
                  c: c,
                  onTap: onScrollToTop,
                ),
              ),
              _navDivider(isDark),
              Expanded(
                child: _buildSurahNavButton(
                  icon: Icons.chevron_right_rounded,
                  label: l10n.nextSurah,
                  isEnabled: hasNext,
                  iconFirst: false,
                  c: c,
                  onTap: () => onOpenSurah(surah + 1),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _navDivider(bool isDark) => Container(
        width: 1,
        height: 16,
        color: (isDark ? Colors.white : Colors.black)
            .withValues(alpha: isDark ? 0.14 : 0.08),
      );

  Widget _buildSurahNavButton({
    required IconData icon,
    required String label,
    required bool isEnabled,
    bool iconFirst = true,
    required ThemeColors c,
    required VoidCallback onTap,
  }) {
    final Color color = isEnabled ? c.text : c.muted.withValues(alpha: 0.35);
    final parts = [
      Icon(icon, size: 18, color: isEnabled ? c.textSecondary : color),
      const SizedBox(width: 3),
      Text(label, style: UiType.display(color, size: 13)),
    ];
    final Widget content = SizedBox(
      height: 44,
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Row(children: iconFirst ? parts : parts.reversed.toList()),
      ),
    );
    if (!isEnabled) return content;
    return UiPressable(onTap: onTap, scale: 0.92, child: content);
  }
}
