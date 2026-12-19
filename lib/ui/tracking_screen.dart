import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:quran_tarteel/quran_tarteel.dart';

import '../core/highlighting_controller.dart';
import '../audio/quran_timing_service.dart';
import '../audio/quran_audio_service.dart';
import '../audio/quran_download_service.dart';
import '../core/platform_utils.dart';
import 'design/ui_style.dart';
import 'widgets/dialogs/dialog_service.dart';
import 'widgets/first_run_hints.dart';
import '../core/app_state.dart';
import 'meeting_screen.dart';
import 'widgets/mic_bar.dart';
import '../mushaf/mushaf_view.dart';
import '../verse_list/verse_list_view.dart';
import '../maglis/maglis_controller.dart';

/// Main interactive screen for real-time recitation tracking and reading.
/// Supports high-performance vector Mushaf and dedicated Verse List modes.
class TrackingScreen extends StatefulWidget {
  final HighlightingController controller;
  final QuranRepository repository;
  final bool isRecording;
  final bool isVoiceSearching;
  final String voiceSearchText;
  final ValueListenable<String>? voiceSearchTextNotifier;
  final VoidCallback onToggleRecord;
  final VoidCallback onVoiceSearchToggle;
  final bool isLoadingEngine;
  final ValueListenable<bool>? isVoiceSearchLoading;
  final ValueListenable<VoiceSearchResult?>? voiceSearchResultNotifier;
  final void Function(int surah, int ayah)? onSelectVoiceCandidate;
  final ValueChanged<bool>? onVoiceSearchHoldChanged;
  final VoidCallback onClearBuffer;
  final VoidCallback? onTempToggleEngine; // TEMP: Remove after testing

  const TrackingScreen({
    super.key,
    required this.controller,
    required this.repository,
    required this.isRecording,
    required this.isVoiceSearching,
    this.voiceSearchText = '',
    this.voiceSearchTextNotifier,
    this.voiceSearchResultNotifier,
    this.onSelectVoiceCandidate,
    this.onVoiceSearchHoldChanged,
    required this.onToggleRecord,
    required this.onVoiceSearchToggle,
    this.isLoadingEngine = false,
    this.isVoiceSearchLoading,
    required this.onClearBuffer,
    this.onTempToggleEngine, // TEMP: Remove after testing
  });

  @override
  State<TrackingScreen> createState() => _TrackingScreenState();
}

class _TrackingScreenState extends State<TrackingScreen>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  static const MethodChannel _lifecycleChannel =
      MethodChannel('com.recitequran.app/audio_lifecycle');

  final ValueNotifier<String> _voiceSearchNotifier = ValueNotifier('');
  final GlobalKey<VerseListViewState> _verseListKey =
      GlobalKey<VerseListViewState>();
  final ValueNotifier<bool> _isAutoScrolling = ValueNotifier<bool>(false);
  late final ValueNotifier<int> _surahNotifier;
  late final ValueNotifier<bool> _isRecordingNotifier;
  late Widget _mushafView;

  AppBannerInfo? _lastBanner;
  int? _lastAyah;
  int? _lastSurah;
  late final Listenable _screenThemeLanguageListenable;
  late final Listenable _bottomBarListenable;

  @override
  void initState() {
    super.initState();
    final app = AppState.instance;
    _surahNotifier = ValueNotifier<int>(_effectiveSurah);
    _isRecordingNotifier = ValueNotifier<bool>(widget.isRecording);
    _mushafView = _buildMushafView();
    _screenThemeLanguageListenable = Listenable.merge([
      app.themeNotifier,
      app.languageNotifier,
      app.mushafModeNotifier,
    ]);
    _bottomBarListenable = Listenable.merge([
      app.themeNotifier,
      app.languageNotifier,
      app.blurModeNotifier,
      app.modeNotifier,
      _surahNotifier,
      MaglisController.instance.sessionListenable,
    ]);
    if (!PlatformCapabilities.isWeb) {
      WidgetsBinding.instance.addObserver(this);
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    }
    widget.controller.addListener(_onControllerUpdate);
    widget.controller.activeAyah.addListener(_onActiveAyahChanged);
    AppState.instance.mushafModeNotifier.addListener(_onMushafModeChanged);
    AppState.instance.currentMushafPage.addListener(_onMushafPageChanged);

    // Warm up Surah timings and Ayah 1 audio in memory/disk in the background for zero-latency instant play
    unawaited(QuranTimingService.instance
        .ensureSurahLoaded(widget.controller.targetSurah));
    if (!PlatformCapabilities.isWeb) {
      unawaited(QuranAudioService.ensureAyahDownloaded(
          widget.controller.targetSurah, 1));
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (PlatformCapabilities.isWeb) return;

    final bool isDesktop = PlatformCapabilities.isDesktop;

    if (state == AppLifecycleState.detached) {
      if (AppState.instance.isMushafMode) {
        AppState.instance.saveMushafPage(
          AppState.instance.currentMushafPage.value,
        );
      }
      QuranAudioService.instance.stop();
      if (widget.isRecording) widget.onToggleRecord();
      if (widget.isVoiceSearching) widget.onVoiceSearchToggle();
      return;
    }

    if ((state == AppLifecycleState.paused ||
            state == AppLifecycleState.inactive ||
            state == AppLifecycleState.hidden) &&
        AppState.instance.isMushafMode) {
      AppState.instance.saveMushafPage(
        AppState.instance.currentMushafPage.value,
      );
    }

    if (!isDesktop) {
      if (state == AppLifecycleState.resumed) {
        // Re-assert immersive sticky fullscreen mode whenever app regains focus or is resumed
        SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
      } else if (state == AppLifecycleState.paused ||
          state == AppLifecycleState.inactive ||
          state == AppLifecycleState.hidden) {
        if (widget.isRecording || QuranAudioService.instance.isSingleWordMode) {
          QuranAudioService.instance.stop();
        } else if (state == AppLifecycleState.paused) {
          // TODO(playstore-fgs): While FOREGROUND_SERVICE_MEDIA_PLAYBACK is disabled,
          // allow audio on screen-off/lock (like v1.2.0+22) and stop if user minimized app.
          if (defaultTargetPlatform == TargetPlatform.android) {
            unawaited(_checkAndStopAudioIfMinimized());
          } else if (defaultTargetPlatform != TargetPlatform.iOS) {
            QuranAudioService.instance.stop();
          }
        }
        // Microphone recording and voice search are suspended.
        if (widget.isRecording) {
          widget.onToggleRecord();
        }
        if (widget.isVoiceSearching) {
          widget.onVoiceSearchToggle();
        }
      }
    }
  }

  Future<void> _checkAndStopAudioIfMinimized() async {
    try {
      final isOffOrLocked =
          await _lifecycleChannel.invokeMethod<bool>('isScreenOffOrLocked') ??
              false;
      if (!isOffOrLocked) {
        await QuranAudioService.instance.stop();
      }
    } catch (_) {
      await QuranAudioService.instance.stop();
    }
  }

  @override
  void dispose() {
    QuranAudioService.instance.stop();
    if (!PlatformCapabilities.isWeb) {
      WidgetsBinding.instance.removeObserver(this);
    }
    widget.controller.removeListener(_onControllerUpdate);
    widget.controller.activeAyah.removeListener(_onActiveAyahChanged);
    AppState.instance.mushafModeNotifier.removeListener(_onMushafModeChanged);
    AppState.instance.currentMushafPage.removeListener(_onMushafPageChanged);
    _voiceSearchNotifier.dispose();
    _isAutoScrolling.dispose();
    _isRecordingNotifier.dispose();
    _surahNotifier.dispose();
    super.dispose();
  }

  Widget _buildMushafView() {
    return MushafView(
      key: const ValueKey('mushaf_view_main'),
      controller: widget.controller,
      isRecording: widget.isRecording,
      isRecordingListenable: _isRecordingNotifier,
      // The built-in badge moves down on recording (and cannot know about a
      // Maglis session), so it is disabled here and replaced by our own
      // always-steady badge that stays put during a meeting session.
      showBottomPageNumber: false,
    );
  }

  @override
  void didUpdateWidget(TrackingScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.controller != oldWidget.controller) {
      oldWidget.controller.removeListener(_onControllerUpdate);
      oldWidget.controller.activeAyah.removeListener(_onActiveAyahChanged);
      widget.controller.addListener(_onControllerUpdate);
      widget.controller.activeAyah.addListener(_onActiveAyahChanged);
      _surahNotifier.value = widget.controller.targetSurah;
      _mushafView = _buildMushafView();
    }
    if (widget.isRecording != oldWidget.isRecording) {
      _isRecordingNotifier.value = widget.isRecording;
    }
    if (widget.isRecording && !oldWidget.isRecording) {
      AppState.instance.dismissBanner();
      final int targetAyah = widget.controller.activeAyah.value ?? 1;
      _lastAyah = targetAyah;
    }

    if (widget.isVoiceSearching && !oldWidget.isVoiceSearching) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          DialogService.showVoiceSearch(
            context,
            onStop: widget.onVoiceSearchToggle,
            isLoading: widget.isVoiceSearchLoading,
            asrTextNotifier:
                widget.voiceSearchTextNotifier ?? _voiceSearchNotifier,
            searchResultNotifier: widget.voiceSearchResultNotifier,
            onSelectCandidate: widget.onSelectVoiceCandidate,
            onHoldChanged: widget.onVoiceSearchHoldChanged,
          );
        }
      });
    } else if (!widget.isVoiceSearching && oldWidget.isVoiceSearching) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && Navigator.of(context).canPop()) {
          Navigator.of(context).popUntil((route) => route.isFirst);
        }
      });
    }
  }

  void _onControllerUpdate() {
    final newSurah = widget.controller.targetSurah;
    if (newSurah == _lastSurah) return;
    _lastSurah = newSurah;
    _lastAyah = null;
    _surahNotifier.value = newSurah;
  }

  void _onActiveAyahChanged() {
    if (QuranAudioService.instance.isSingleWordMode) return;

    final active = widget.controller.activeAyah.value;
    if (active != null && active != _lastAyah) {
      _lastAyah = active;
      AppState.instance.saveLastPosition(widget.controller.targetSurah, active);
    }
  }

  void _onMushafModeChanged() {
    _isAutoScrolling.value = false;
    final bool isMushaf = AppState.instance.isMushafMode;
    if (isMushaf) {
      final int currentSurah = widget.controller.targetSurah;
      final int currentAyah =
          widget.controller.activeAyah.value ?? AppState.instance.lastAyah;
      final mappedPage =
          MushafProvider.instance.getPageForAyah(currentSurah, currentAyah) ??
              MushafProvider.instance.getPageForAyah(currentSurah, 1);
      if (mappedPage != null) {
        AppState.instance.saveMushafPage(mappedPage);
      }
    } else {
      final int targetSurah = _effectiveSurah;
      if (widget.controller.targetSurah != targetSurah) {
        widget.controller.setCoordinate(
          targetSurah,
          null,
          preserveOtherSurahStates: true,
          clearTargetSurah: false,
        );
      }
    }
    _surahNotifier.value = _effectiveSurah;
  }

  void _onMushafPageChanged() {
    if (AppState.instance.isMushafMode) {
      final newSurah = _effectiveSurah;
      if (_surahNotifier.value != newSurah) {
        _surahNotifier.value = newSurah;
      }
    }
  }

  int get _effectiveSurah {
    if (AppState.instance.isMushafMode) {
      final page = AppState.instance.currentMushafPage.value;
      final activeAyah = widget.controller.activeAyah.value;
      final activeSurah = widget.controller.targetSurah;
      if (activeAyah != null &&
          MushafProvider.instance.isAyahOnPage(
            pageNumber: page,
            surah: activeSurah,
            ayah: activeAyah,
          )) {
        return activeSurah;
      }
      final dominant = MushafProvider.instance.getDominantSurahOnPage(page);
      if (dominant != null) {
        return dominant;
      }
      final first = MushafProvider.instance.getFirstAyahOnPage(page);
      if (first != null) {
        return first.$1;
      }
    }
    return widget.controller.targetSurah;
  }

  void _showSurahPicker() {
    DialogService.showSurahPicker(
      context,
      current: _effectiveSurah,
      isRecording: widget.isRecording,
      isVoiceSearching: widget.isVoiceSearching,
      showLayoutToggle: !MaglisController.instance.inSession,
      onToggleRecord: widget.onToggleRecord,
      onVoiceSearchToggle: widget.onVoiceSearchToggle,
      onPick: (n, {ayah}) async {
          QuranAudioService.instance.stop();
          if (widget.isRecording) {
            widget.onToggleRecord();
          }
          if (Navigator.of(context).canPop()) {
            Navigator.pop(context);
          }
          if (!mounted) return;

          final targetAyah = ayah ?? 1;
          widget.controller.setCoordinate(
            n,
            targetAyah,
            preserveOtherSurahStates: true,
            clearTargetSurah: false,
          );
          MushafProvider.instance.syncPositionAndPage(n, targetAyah);
          unawaited(QuranTimingService.instance.ensureSurahLoaded(n));
          unawaited(QuranAudioService.ensureAyahDownloaded(n, 1));

          _lastAyah = targetAyah;
        },
    );
  }

  void _showSettingsDialog() {
    DialogService.showSettings(context);
  }

  void _showSpeedSelectionDialog() {
    DialogService.showSpeedSelection(
      context,
      onSpeedSelected: () => AppState.instance.setHasChosenAutoScrollSpeed(true),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bottom = MediaQuery.paddingOf(context).bottom;
    final safeLeft = MediaQuery.paddingOf(context).left;
    final double pageLabelLeft = safeLeft + 16.0;
    final app = AppState.instance;

    return ListenableBuilder(
      listenable: _screenThemeLanguageListenable,
      builder: (context, child) {
        final c = app.colors;

        return Directionality(
          textDirection: app.isArabic ? TextDirection.rtl : TextDirection.ltr,
          child: Scaffold(
            resizeToAvoidBottomInset: false,
            backgroundColor: c.bg,
            body: ValueListenableBuilder<bool>(
              valueListenable: _isAutoScrolling,
              child: Positioned.fill(child: _buildVerseContent(c, app)),
              builder: (context, isAutoScrolling, verseContentChild) {
                return Stack(
                  fit: StackFit.expand,
                  children: [
                    // Main Verse Content (Mushaf View or Verse List View - preserved across auto-scroll toggles)
                    if (verseContentChild != null) verseContentChild,

                    // Bottom Action Bar (Unified Glassmorphic Command Dock)
                    // Disappears during auto-scroll for zero-distraction teleprompter reading!
                    AnimatedPositioned(
                      duration: UiMotion.slow,
                      curve: Curves.easeOutCubic,
                      bottom: (!app.isMushafMode && isAutoScrolling) ? -90.0 : 0,
                      left: 0,
                      right: 0,
                      child: AnimatedOpacity(
                        duration: UiMotion.normal,
                        opacity: (!app.isMushafMode && isAutoScrolling) ? 0.0 : 1.0,
                        child: IgnorePointer(
                          ignoring: !app.isMushafMode && isAutoScrolling,
                          child: AnimatedBuilder(
                            animation: _bottomBarListenable,
                            builder: (context, _) {
                              final effectiveSurah = _effectiveSurah;
                              final surahName =
                                  _getSurahName(effectiveSurah, app.isArabic);
                              final maglis = MaglisController.instance;
                              final int peerCount = maglis.participantCount;

                              return BottomActionBar(
                                key: const ValueKey('unified_dock_bar'),
                                isRecording: widget.isRecording,
                                isLoadingEngine: widget.isLoadingEngine,
                                c: c,
                                onMic: () {
                                  app.dismissBanner();
                                  if (widget.isVoiceSearching) {
                                    widget.onVoiceSearchToggle();
                                  } else {
                                    widget.onToggleRecord();
                                  }
                                },
                                isBlur: app.isBlurMode,
                                onToggleBlur: () {
                                  app.toggleBlurMode();
                                  if (app.isBlurMode) {
                                    app.showBlurBanner(true);
                                  } else {
                                    app.dismissBanner();
                                  }
                                },
                                isTajweed: app.currentMode == AppMode.tajweed,
                                onToggleTajweed: () {
                                  DialogService.showTajweedSettings(context);
                                },
                                surahName: surahName,
                                onSurahTap: _showSurahPicker,
                                onSettingsTap: () {
                                  _showSettingsDialog();
                                },
                                onReturnToMeeting: () async {
                                  if (!mounted) return;
                                  await MeetingScreen.open(context);
                                },
                                isInMaglis: maglis.inSession,
                                maglisRoomCode: maglis.roomCode,
                                maglisPeerCount: peerCount,
                                isRemoteReciting: maglis.isRemoteReciting,
                                onMaglisTap: () async {

                                  app.recordMaglisTap();

                                  await MeetingScreen.open(context);

                                },
                                onMaglisExitTap: () async {
                                  if (widget.isRecording) {
                                    widget.onToggleRecord();
                                  }
                                  app.exitMaglisSession();
                                  await maglis.leaveSession();
                                  app.showBanner(AppBannerInfo(
                                    id: 'maglis_left',
                                    messageAr: 'تمت مغادرة المجلس بنجاح',
                                    messageEn: 'Left Maglis session',
                                    icon: Icons.exit_to_app_rounded,
                                  ));
                                },
                              );
                            },
                          ),
                        ),
                      ),
                    ),

                    // Auto-Scroll / Pause button in Verse List mode (occupies the exact spot as Page Number in Mushaf layout)
                    if (!app.isMushafMode && !widget.isRecording && !widget.isVoiceSearching)
                      AnimatedPositioned(
                        duration: UiMotion.slow,
                        curve: Curves.easeOutCubic,
                        left: pageLabelLeft - 13.0,
                        bottom: isAutoScrolling ? (bottom + 18.0 - 13.0) : (bottom + 60.0 - 13.0),
                        child: _AutoScrollFloatingButton(
                          isAutoScrolling: isAutoScrolling,
                          c: c,
                          app: app,
                          onTap: () {
                            _verseListKey.currentState?.toggleAutoScroll();
                          },
                          onLongPress: _showSpeedSelectionDialog,
                        ),
                      ),

                    // Steady Mushaf page-number badge. Replaces the built-in
                    // one so it never moves while recording inside a meeting
                    // (Maglis) session, while keeping the normal reading
                    // drop-down animation in solo recitation.
                    if (app.isMushafMode)
                      Positioned.fill(
                        child: _MushafPageBadge(
                          isRecordingListenable: _isRecordingNotifier,
                        ),
                      ),

                    // Modern Floating Slide-Up Banner (Scoped listener prevents full screen rebuilds)
                    ValueListenableBuilder<AppBannerInfo?>(
                      valueListenable: app.bannerNotifier,
                      builder: (context, activeBanner, _) =>
                          _buildModernBottomBanner(c, app, bottom, activeBanner),
                    ),

                    // Floating Download Progress Pill (appears when download dialog is minimized)
                    _buildMinimizedDownloadPill(c, app, bottom),

                    // One-time first-run orientation: a dock legend, then a
                    // single line about the Mushaf. Shown once, ever.
                    if (!widget.isRecording)
                      Positioned(
                        left: 16,
                        right: 16,
                        bottom: bottom + 70,
                        child: const FirstRunHints(),
                      ),

                    // TEMP: Engine toggle pill for testing (remove later)
                    if (widget.onTempToggleEngine != null)
                      Positioned(
                        top: MediaQuery.paddingOf(context).top + 8,
                        right: 12,
                        child: ValueListenableBuilder<bool>(
                          valueListenable: app.isUsingFallbackNotifier,
                          builder: (context, isFallback, _) => GestureDetector(
                            onTap: widget.onTempToggleEngine,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 5,
                              ),
                              decoration: BoxDecoration(
                                color: (isFallback ? Colors.orange : Colors.green)
                                    .withValues(alpha: 0.85),
                                borderRadius: BorderRadius.circular(UiRadius.md),
                              ),
                              child: Text(
                                isFallback ? 'Fallback' : 'Primary',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 11,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                );
              },
            ),
          ),
        );
      },
    );
  }

  /// Floating pill shown when Quran audio download is minimized.
  Widget _buildMinimizedDownloadPill(
      ThemeColors c, AppState app, double bottom) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        QuranDownloadService.instance.isDownloading,
        QuranDownloadService.instance.isMinimized,
        QuranDownloadService.instance.progress,
      ]),
      builder: (context, _) {
        final isDownloading = QuranDownloadService.instance.isDownloading.value;
        final isMinimized = QuranDownloadService.instance.isMinimized.value;
        if (!isDownloading || !isMinimized) {
          return const SizedBox.shrink();
        }

        final progress = QuranDownloadService.instance.progress.value;
        final percent = (progress * 100).toInt();
        final isAr = app.isArabic;
        final isDark = app.isDarkMode;

        return Positioned(
          bottom: bottom + 12,
          left: 16,
          right: 16,
          child: Center(
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                borderRadius: BorderRadius.circular(UiRadius.sheet),
                onTap: () => AudioDownloadDialog.show(context),
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  decoration: BoxDecoration(
                    color: isDark ? const Color(0xFF1E293B) : Colors.white,
                    borderRadius: BorderRadius.circular(UiRadius.sheet),
                    border: Border.all(
                      color: c.primary.withValues(alpha: isDark ? 0.40 : 0.25),
                      width: 1.2,
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black
                            .withValues(alpha: isDark ? 0.35 : 0.12),
                        blurRadius: 12,
                        offset: const Offset(0, 4),
                      ),
                    ],
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2.2,
                          value: progress.clamp(0.0, 1.0),
                          valueColor: AlwaysStoppedAnimation<Color>(c.primary),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Text(
                        isAr
                            ? 'جاري تحميل التلاوة: ${QuranTypography.toArabicDigits(percent)}٪'
                            : 'Downloading Audio: $percent%',
                        style: TextStyle(
                          fontFamily: UiFont.body,
                          color: c.text,
                          fontSize: 13,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Icon(Icons.open_in_full_rounded,
                          size: 14, color: c.muted),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  String _getSurahName(int surahNum, bool isArabic) {
    if (isArabic) {
      return QuranMetadata.getSurahNameArabic(surahNum);
    }
    return QuranMetadata.getSurahNameEnglish(surahNum);
  }

  // ──────────────────────────────────────────────────────────────────────────
  // Modern Floating Slide-Up Banner (Slides UP from bottom toolbar for all notices)
  // ──────────────────────────────────────────────────────────────────────────
  Widget _buildModernBottomBanner(
      ThemeColors c, AppState app, double bottom, AppBannerInfo? activeBanner) {
    final bool isDark = app.isDarkMode;
    final bool isAr = app.isArabic;
    final bool isVisible = activeBanner != null;

    if (activeBanner != null) {
      _lastBanner = activeBanner;
    }
    final banner = activeBanner ?? _lastBanner;
    if (banner == null) {
      return const SizedBox.shrink();
    }

    final Color accentColor;
    if (banner.customColor != null) {
      accentColor = banner.customColor!(c, isDark);
    } else if (banner.isWarning) {
      accentColor = isDark ? const Color(0xFFF59E0B) : const Color(0xFFD97706);
    } else {
      accentColor = c.primary;
    }

    final Color iconColor =
        (banner.isWarning && isDark) ? const Color(0xFFFBBF24) : accentColor;
    final String message = isAr ? banner.messageAr : banner.messageEn;

    return AnimatedPositioned(
      duration: UiMotion.slow,
      curve: Curves.easeOutCubic,
      bottom: isVisible ? (bottom + 78) : (bottom + 16),
      left: 16,
      right: 16,
      child: IgnorePointer(
        ignoring: !isVisible,
        child: AnimatedOpacity(
          duration: UiMotion.normal,
          opacity: isVisible ? 1.0 : 0.0,
          child: RepaintBoundary(
            child: Center(
              child: GestureDetector(
                onTap: () {
                  app.dismissBanner();
                },
                child: Container(
                  constraints: const BoxConstraints(maxWidth: 460),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  decoration: BoxDecoration(
                    color: isDark ? c.surfaceHigh : c.surface,
                    borderRadius: BorderRadius.circular(UiRadius.lg),
                    border: Border.all(
                      color: accentColor.withValues(alpha: isDark ? 0.38 : 0.30),
                      width: 1.1,
                    ),
                    boxShadow: [
                      BoxShadow(
                        color:
                            Colors.black.withValues(alpha: isDark ? 0.35 : 0.08),
                        blurRadius: 14,
                        offset: const Offset(0, -3),
                      ),
                    ],
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 28,
                        height: 28,
                        decoration: BoxDecoration(
                          color:
                              accentColor.withValues(alpha: isDark ? 0.20 : 0.12),
                          borderRadius: BorderRadius.circular(UiRadius.xs),
                          border: Border.all(
                            color: accentColor.withValues(
                                alpha: isDark ? 0.42 : 0.32),
                            width: 0.8,
                          ),
                        ),
                        alignment: Alignment.center,
                        child: Icon(
                          banner.icon,
                          color: iconColor,
                          size: 16,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Flexible(
                        child: Text(
                          message,
                          style: TextStyle(
                            color: c.text,
                            height: 1.35,
                            fontWeight: FontWeight.w600,
                            fontSize: 12.5,
                          ),
                          textAlign: isAr ? TextAlign.right : TextAlign.left,
                          textDirection:
                              isAr ? TextDirection.rtl : TextDirection.ltr,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildVerseContent(ThemeColors c, AppState app) {
    if (app.isMushafMode) {
      return _mushafView;
    }

    return RepaintBoundary(
      key: const ValueKey('verse_list_boundary'),
      child: VerseListView(
        key: _verseListKey,
        controller: widget.controller,
        repository: widget.repository,
        isRecording: widget.isRecording,
        onToggleRecord: widget.onToggleRecord,
        onFinalizeEngine: widget.onClearBuffer,
        onAutoScrollChanged: (scrolling) {
          _isAutoScrolling.value = scrolling;
        },
      ),
    );
  }
}

/// Floating tactical button occupying the exact spot where the Mushaf page number sits.
/// - In idle state: displays speed label (e.g. 1.0x) with scroll chevron; tap starts scroll, hold sets speed.
/// - During auto-scroll: transforms smoothly into a Pause button; tap stops auto-scroll.
class _AutoScrollFloatingButton extends StatefulWidget {
  final bool isAutoScrolling;
  final ThemeColors c;
  final AppState app;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  const _AutoScrollFloatingButton({
    required this.isAutoScrolling,
    required this.c,
    required this.app,
    required this.onTap,
    required this.onLongPress,
  });

  @override
  State<_AutoScrollFloatingButton> createState() =>
      _AutoScrollFloatingButtonState();
}

class _AutoScrollFloatingButtonState extends State<_AutoScrollFloatingButton> {
  bool _isDown = false;

  @override
  Widget build(BuildContext context) {
    final isDark = widget.app.isDarkMode;
    final isScroll = widget.isAutoScrolling;

    // Matches the styling and color semantics of the mic bar buttons (like community/maglis button)
    final Color bgColor = isScroll
        ? const Color(0xFF10B981).withValues(alpha: isDark ? 0.22 : 0.15)
        : (isDark ? const Color(0xFF1B2430) : const Color(0xFFF1F5F9));

    final Color borderColor = isScroll
        ? const Color(0xFF10B981).withValues(alpha: isDark ? 0.75 : 0.60)
        : (isDark
            ? Colors.white.withValues(alpha: 0.10)
            : Colors.black.withValues(alpha: 0.08));

    final Color iconColor = isScroll
        ? (isDark ? const Color(0xFF10B981) : const Color(0xFF059699))
        : (isDark ? const Color(0xFFE2E8F0) : const Color(0xFF1E293B));

    return GestureDetector(
      onTapDown: (_) => setState(() => _isDown = true),
      onTapUp: (_) => setState(() => _isDown = false),
      onTapCancel: () => setState(() => _isDown = false),
      onTap: () {
        widget.onTap();
      },
      onLongPress: () {
        widget.onLongPress();
      },
      behavior: HitTestBehavior.opaque,
      child: Container(
        width: 56,
        height: 56,
        color: Colors.transparent,
        alignment: Alignment.center,
        child: AnimatedScale(
          scale: _isDown ? 0.90 : 1.0,
          duration: UiMotion.instant,
          curve: Curves.easeOutCubic,
          child: AnimatedContainer(
            duration: UiMotion.fast,
            curve: Curves.easeOutCubic,
            width: 30,
            height: 30,
            decoration: BoxDecoration(
              color: bgColor,
              borderRadius: BorderRadius.circular(UiRadius.xs),
              border: Border.all(
                color: borderColor,
                width: isScroll ? 1.2 : 1.0,
              ),
            ),
            alignment: Alignment.center,
            child: Icon(
              isScroll
                  ? Icons.pause_rounded
                  : Icons.keyboard_double_arrow_down_rounded,
              size: 16.5,
              color: iconColor,
            ),
          ),
        ),
      ),
    );
  }
}

/// Steady page-number badge for the Mushaf.
///
/// Mirrors the built-in badge's look and its gentle drop while solo-recording,
/// but stays perfectly still during a Maglis (meeting) session so pressing
/// record never nudges the page number.
class _MushafPageBadge extends StatelessWidget {
  final ValueListenable<bool> isRecordingListenable;

  const _MushafPageBadge({required this.isRecordingListenable});

  @override
  Widget build(BuildContext context) {
    final app = AppState.instance;
    final c = app.colors;
    // Same safe-area + viewport math as MushafView so the badge lands at the
    // exact spot the built-in one occupied — including wide/tablet screens
    // where the Mushaf page is narrower than the window.
    final padding = MediaQuery.paddingOf(context);
    final viewPadding = MediaQuery.viewPaddingOf(context);
    final double safeTop = math.max(padding.top, viewPadding.top);
    final double safeBottom = math.max(padding.bottom, viewPadding.bottom);
    final double safeLeft = math.max(padding.left, viewPadding.left);
    final double topPadding = safeTop > 0 ? safeTop + 4.0 : 8.0;
    final double bottomPadding = safeBottom + 74.0;
    final bool reduceMotion =
        MediaQuery.maybeDisableAnimationsOf(context) ?? false;

    final Widget label = ValueListenableBuilder<int>(
      valueListenable: app.currentMushafPage,
      builder: (context, currentPage, _) {
        final int page = currentPage > 0 ? currentPage : 1;
        return Text(
          QuranTypography.toArabicDigits(page),
          textDirection: TextDirection.rtl,
          textScaler: TextScaler.noScaling,
          style: TextStyle(
            fontFamily: UiFont.body,
            fontSize: 10.5,
            fontWeight: FontWeight.w600,
            color: c.textSecondary,
            height: 1.0,
          ),
        );
      },
    );

    final Widget badge = ListenableBuilder(
      listenable: Listenable.merge([
        isRecordingListenable,
        MaglisController.instance.sessionListenable,
      ]),
      child: label,
      builder: (context, child) {
        final bool recording = isRecordingListenable.value;
        final bool inMaglis = MaglisController.instance.inSession;
        // Solo recitation: drop below the dock. During a meeting session the
        // page number stays perfectly put while recording toggles.
        final bool drop = recording && !inMaglis;
        return TweenAnimationBuilder<double>(
          tween: Tween<double>(end: drop ? 33.0 : 0.0),
          duration:
              reduceMotion ? Duration.zero : UiMotion.slow,
          curve: Curves.easeInOutCubic,
          builder: (context, dy, child) =>
              Transform.translate(offset: Offset(0, dy), child: child),
          child: child,
        );
      },
    );

    return IgnorePointer(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final double usableHeight =
              math.max(0.0, constraints.maxHeight - topPadding - bottomPadding);
          final bool isWideScreen = constraints.maxWidth > 650;
          final double pageContainerWidth = isWideScreen
              ? math.min(constraints.maxWidth, usableHeight * 0.72)
              : constraints.maxWidth;
          final double pageLabelLeft =
              isWideScreen && constraints.maxWidth > pageContainerWidth
                  ? ((constraints.maxWidth - pageContainerWidth) / 2 + 16.0)
                  : (safeLeft + 16.0);
          return Stack(
            children: [
              Positioned(
                left: pageLabelLeft,
                bottom: safeBottom + 60.0,
                child: badge,
              ),
            ],
          );
        },
      ),
    );
  }
}
