import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:quran_tarteel/quran_tarteel.dart';

import '../core/highlighting_controller.dart';
import '../core/mistake_log.dart';
import '../audio/quran_timing_service.dart';
import '../audio/quran_audio_service.dart';
import '../audio/quran_download_service.dart';
import '../core/platform_utils.dart';
import 'design/ui_style.dart';
import 'feature_hints.dart';
import 'widgets/app_banner.dart';
import 'widgets/dialogs/dialog_service.dart';
import 'widgets/dialogs/mistake_log_sheet.dart';
import 'widgets/dialogs/voice_search_dialog.dart';
import '../core/app_state.dart';
import '../l10n/l10n.dart';
import 'meeting_screen.dart';
import 'widgets/engine_loading_bar.dart';
import 'widgets/mic_bar.dart';
import '../mushaf/mushaf_view.dart';
import '../verse_list/verse_list_view.dart';
import '../maglis/maglis.dart';

/// Main interactive screen for real-time recitation tracking and reading.
/// Supports high-performance vector Mushaf and dedicated Verse List modes.
class TrackingScreen extends StatefulWidget {
  final HighlightingController controller;
  final QuranRepository repository;
  final bool isRecording;
  final bool isVoiceSearching;
  final VoidCallback onToggleRecord;
  final VoidCallback onVoiceSearchToggle;
  final VoidCallback onVoiceSearchCancel;
  final void Function(int surah, int ayah) onReciteAgain;
  final bool isLoadingEngine;

  final ValueListenable<bool>? isVoiceSearchLoading;
  final ValueListenable<VoiceSearchResult?>? voiceSearchResultNotifier;
  final void Function(int surah, int ayah)? onSelectVoiceCandidate;
  final ValueChanged<bool>? onVoiceSearchHoldChanged;
  final VoidCallback onClearBuffer;

  const TrackingScreen({
    super.key,
    required this.controller,
    required this.repository,
    required this.isRecording,
    required this.isVoiceSearching,
    this.voiceSearchResultNotifier,
    this.onSelectVoiceCandidate,
    this.onVoiceSearchHoldChanged,
    required this.onToggleRecord,
    required this.onVoiceSearchToggle,
    required this.onVoiceSearchCancel,
    required this.onReciteAgain,
    this.isLoadingEngine = false,
    this.isVoiceSearchLoading,
    required this.onClearBuffer,
  });

  @override
  State<TrackingScreen> createState() => _TrackingScreenState();
}

class _TrackingScreenState extends State<TrackingScreen>
    with WidgetsBindingObserver {
  static const MethodChannel _lifecycleChannel = MethodChannel(
    'com.recitequran.app/audio_lifecycle',
  );

  final GlobalKey<VerseListViewState> _verseListKey =
      GlobalKey<VerseListViewState>();
  final ValueNotifier<bool> _isAutoScrolling = ValueNotifier<bool>(false);
  late final ValueNotifier<int> _surahNotifier;
  late final ValueNotifier<bool> _isRecordingNotifier;
  late Widget _mushafView;

  AppBannerInfo? _lastBanner;
  int? _lastAyah;
  int? _lastSurah;
  bool _isVoiceSearchDialogOpen = false;
  late final Listenable _screenThemeLanguageListenable;
  late final Listenable _bottomBarListenable;
  late final Listenable _downloadPillListenable;

  @override
  void initState() {
    super.initState();
    FeatureHints.instance.actions = _hintActions;
    final app = AppState.instance;
    _surahNotifier = ValueNotifier<int>(_effectiveSurah);
    _isRecordingNotifier = ValueNotifier<bool>(widget.isRecording);
    _mushafView = _buildMushafView();
    _screenThemeLanguageListenable = Listenable.merge([
      app.themeAndLanguageListenable,
      app.mushafModeNotifier,
    ]);
    _bottomBarListenable = Listenable.merge([
      app.themeAndLanguageListenable,
      app.blurModeNotifier,
      app.modeNotifier,
      _surahNotifier,
      MaglisController.instance.sessionListenable,
    ]);
    _downloadPillListenable = Listenable.merge([
      QuranDownloadService.instance.isDownloading,
      QuranDownloadService.instance.isMinimized,
      QuranDownloadService.instance.progress,
    ]);
    if (!PlatformCapabilities.isWeb) {
      WidgetsBinding.instance.addObserver(this);
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    }
    widget.controller.addListener(_onControllerUpdate);
    widget.controller.activeAyah.addListener(_onActiveAyahChanged);
    AppState.instance.mushafModeNotifier.addListener(_onMushafModeChanged);
    AppState.instance.currentMushafPage.addListener(_onMushafPageChanged);

    unawaited(
      QuranTimingService.instance.ensureSurahLoaded(
        widget.controller.targetSurah,
      ),
    );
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
        SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
      } else if (state == AppLifecycleState.paused ||
          state == AppLifecycleState.hidden) {
        if (widget.isRecording || QuranAudioService.instance.isSingleWordMode) {
          QuranAudioService.instance.stop();
        } else if (state == AppLifecycleState.paused) {
          if (defaultTargetPlatform == TargetPlatform.android) {
            unawaited(_checkAndStopAudioIfMinimized());
          } else if (defaultTargetPlatform != TargetPlatform.iOS) {
            QuranAudioService.instance.stop();
          }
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
    FeatureHints.instance.actions = const {};
    QuranAudioService.instance.stop();
    if (!PlatformCapabilities.isWeb) {
      WidgetsBinding.instance.removeObserver(this);
    }
    widget.controller.removeListener(_onControllerUpdate);
    widget.controller.activeAyah.removeListener(_onActiveAyahChanged);
    AppState.instance.mushafModeNotifier.removeListener(_onMushafModeChanged);
    AppState.instance.currentMushafPage.removeListener(_onMushafPageChanged);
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
      unawaited(FeatureHints.instance.used(FeatureHint.recite));
      if (MaglisController.instance.inSession) {
        unawaited(FeatureHints.instance.used(FeatureHint.takeTurn));
      }
    }

    if (widget.isVoiceSearching && !oldWidget.isVoiceSearching) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _isVoiceSearchDialogOpen || !widget.isVoiceSearching) {
          return;
        }
        _isVoiceSearchDialogOpen = true;
        DialogService.showVoiceSearch(
          context,
          onStop: widget.onVoiceSearchToggle,
          isLoading: widget.isVoiceSearchLoading,
          searchResultNotifier: widget.voiceSearchResultNotifier,
          onSelectCandidate: widget.onSelectVoiceCandidate,
          onHoldChanged: widget.onVoiceSearchHoldChanged,
        ).then((hasChosen) {
          _isVoiceSearchDialogOpen = false;
          // Nobody sees the search any more, so the microphone must not go on.
          if (hasChosen == null && mounted && widget.isVoiceSearching) {
            widget.onVoiceSearchCancel();
          }
        });
      });
    } else if (!widget.isVoiceSearching && oldWidget.isVoiceSearching) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _isVoiceSearchDialogOpen) {
          Navigator.of(context, rootNavigator: true).popUntil(
            (route) => route.settings.name != VoiceSearchDialog.routeName,
          );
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
          widget.controller.activeAyah.value ??
          AppState.instance.resumeAyahOf(currentSurah);
      final mappedPage =
          MushafProvider.instance.getPageForAyah(currentSurah, currentAyah) ??
          MushafProvider.instance.getPageForAyah(currentSurah, 1);
      if (mappedPage != null) {
        AppState.instance.saveMushafPage(mappedPage);
      }
    } else if (widget.controller.activeAyah.value == null) {
      // The list opens at the page that was read.
      final mushaf = MushafProvider.instance;
      final int page = AppState.instance.currentMushafPage.value;
      final int surah = widget.controller.targetSurah;
      final first = mushaf.getFirstAyahOnPage(page);
      if (first != null &&
          !mushaf.isAyahOnPage(
            pageNumber: page,
            surah: surah,
            ayah: AppState.instance.resumeAyahOf(surah),
          )) {
        AppState.instance.saveLastPosition(
          surah,
          first.$1 == surah ? first.$2 : 1,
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
      // With no ayah selected, a surah that was opened stays the current one
      // even where its page begins with the end of another.
      final shown = activeAyah == null
          ? MushafProvider.instance.surahShownOnPage(page, activeSurah)
          : MushafProvider.instance.getDominantSurahOnPage(page);
      if (shown != null) return shown;
    }
    return widget.controller.targetSurah;
  }

  void _showSurahPicker() {
    DialogService.showSurahPicker(
      context,
      current: _effectiveSurah,
      currentAyah: widget.controller.activeAyah.value ?? AppState.instance.lastAyah,
      isRecording: widget.isRecording,
      isVoiceSearching: widget.isVoiceSearching,
      showLayoutToggle: !MaglisController.instance.inSession,
      onToggleRecord: widget.onToggleRecord,
      onVoiceSearchToggle: widget.onVoiceSearchToggle,
      onPick: (n, {ayah}) async {
        unawaited(QuranAudioService.instance.stop());
        if (widget.isRecording) {
          widget.onToggleRecord();
        }
        if (Navigator.of(context).canPop()) {
          Navigator.pop(context);
        }
        if (!mounted) return;

        // Opening a surah selects nothing: that is up to a tap or a recitation.
        widget.controller.setCoordinate(
          n,
          ayah,
          preserveOtherSurahStates: true,
          clearTargetSurah: false,
        );
        MushafProvider.instance.syncPositionAndPage(n, ayah ?? 1);
        if (ayah == null) _verseListKey.currentState?.showSurahStart();
        unawaited(QuranTimingService.instance.ensureSurahLoaded(n));

        _lastAyah = ayah;
      },
    );
  }

  void _openMeeting() {
    unawaited(FeatureHints.instance.used(FeatureHint.meeting));
    unawaited(MeetingScreen.open(context));
  }

  /// [about] is the hint it was opened from: the note itself, or its button.
  void _openTajweed([FeatureHint? about]) {
    final hints = FeatureHints.instance;
    about ??= hints.value;
    unawaited(hints.used(FeatureHint.tajweed));
    if (about == FeatureHint.teacher || about == FeatureHint.wordStrictness) {
      unawaited(hints.used(about!));
    }
    unawaited(DialogService.showTajweedSettings(context, about: about));
  }

  void _openMistakes() {
    unawaited(FeatureHints.instance.used(FeatureHint.mistakes));
    final (surah, ayah) = widget.controller.recitationCoordinate;
    unawaited(
      MistakeLogSheet.show(
        context,
        current: (surah, ayah ?? QuranMetadata.getAyahCount(surah)),
        onRecite: widget.onReciteAgain,
      ),
    );
  }

  void _toggleAutoScroll() {
    unawaited(FeatureHints.instance.used(FeatureHint.autoScroll));
    _verseListKey.currentState?.toggleAutoScroll();
  }

  /// Features a hint can open directly.
  Map<FeatureHint, VoidCallback> get _hintActions => {
    FeatureHint.recite: () => widget.onToggleRecord(),
    FeatureHint.voiceSearch: () => widget.onVoiceSearchToggle(),
    FeatureHint.readingView: _showSurahPicker,
    FeatureHint.meeting: _openMeeting,
    FeatureHint.invite: _openMeeting,
    FeatureHint.download: () => unawaited(AudioDownloadDialog.show(context)),
    // Only the verse list scrolls by itself, so the Mushaf offers that first.
    FeatureHint.autoScroll: () => AppState.instance.isMushafMode
        ? _showSurahPicker()
        : _toggleAutoScroll(),
    FeatureHint.hideVerses: AppState.instance.toggleBlurMode,
    FeatureHint.tajweed: _openTajweed,
    FeatureHint.teacher: () => _openTajweed(FeatureHint.teacher),
    FeatureHint.wordStrictness: () => _openTajweed(FeatureHint.wordStrictness),
    FeatureHint.mistakes: _openMistakes,
  };

  void _showSettingsDialog() {
    DialogService.showSettings(context);
  }

  void _showSpeedSelectionDialog() {
    DialogService.showSpeedSelection(
      context,
      onSpeedSelected: () =>
          AppState.instance.setHasChosenAutoScrollSpeed(true),
    );
  }

  @override
  Widget build(BuildContext context) {
    final padding = MediaQuery.paddingOf(context);
    final bottom = padding.bottom;
    final safeLeft = padding.left;
    final double pageLabelLeft = safeLeft + 16.0;
    final app = AppState.instance;

    return ListenableBuilder(
      listenable: _screenThemeLanguageListenable,
      builder: (context, child) {
        final c = app.colors;

        return Directionality(
          textDirection: app.lang.direction,
          child: Scaffold(
            resizeToAvoidBottomInset: false,
            backgroundColor: c.bg,
            body: ValueListenableBuilder<bool>(
              valueListenable: _isAutoScrolling,
              child: Positioned.fill(child: _buildVerseContent(c, app)),
              builder: (context, isAutoScrolling, verseContentChild) {
                final bool isEngineBusy = widget.isLoadingEngine;
                return Stack(
                  fit: StackFit.expand,
                  children: [
                    ?verseContentChild,

                    // Bottom Action Bar
                    AnimatedPositioned(
                      duration: UiMotion.slow,
                      curve: Curves.easeOutCubic,
                      bottom: (!app.isMushafMode && isAutoScrolling)
                          ? -90.0
                          : 0,
                      left: 0,
                      right: 0,
                      child: AnimatedOpacity(
                        duration: UiMotion.normal,
                        opacity: (!app.isMushafMode && isAutoScrolling)
                            ? 0.0
                            : 1.0,
                        child: IgnorePointer(
                          ignoring: !app.isMushafMode && isAutoScrolling,
                          child: AnimatedBuilder(
                            animation: _bottomBarListenable,
                            builder: (context, _) {
                              final effectiveSurah = _effectiveSurah;
                              final surahName = context.l10n.surahName(
                                effectiveSurah,
                              );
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
                                  unawaited(
                                    FeatureHints.instance.used(
                                      FeatureHint.hideVerses,
                                    ),
                                  );
                                  app.toggleBlurMode();
                                  if (!app.isBlurMode) {
                                    app.dismissBanner();
                                  }
                                },
                                isTajweed: app.currentMode == AppMode.tajweed,
                                onToggleTajweed: _openTajweed,
                                mistakeCount: MistakeLog.instance.count,
                                onMistakesTap: _openMistakes,
                                surahName: surahName,
                                onSurahTap: _showSurahPicker,
                                onSettingsTap: _showSettingsDialog,
                                onReturnToMeeting: _openMeeting,
                                isInMaglis: maglis.inSession,
                                maglisRoomCode: maglis.roomCode,
                                maglisPeerCount: peerCount,
                                isRemoteReciting: maglis.isRemoteReciting,
                                onMaglisTap: _openMeeting,
                                onMaglisExitTap: () async {
                                  if (widget.isRecording) {
                                    widget.onToggleRecord();
                                  }
                                  app.exitMaglisSession();
                                  await maglis.leaveSession();
                                  app.showBanner(
                                    AppBannerInfo(
                                      id: 'maglis_left',
                                      message: (l) => l.meetingYouLeft,
                                      icon: Icons.exit_to_app_rounded,
                                    ),
                                  );
                                },
                              );
                            },
                          ),
                        ),
                      ),
                    ),

                    // Auto-Scroll / Pause button in Verse List mode
                    if (!app.isMushafMode &&
                        !widget.isRecording &&
                        !widget.isVoiceSearching)
                      ValueListenableBuilder<bool>(
                        valueListenable: DockLabels.instance,
                        builder: (context, labels, _) => AnimatedPositioned(
                          duration: UiMotion.slow,
                          curve: Curves.easeOutCubic,
                          left: pageLabelLeft - 9.0,
                          bottom: isAutoScrolling
                              ? (bottom + 18.0 - 9.0)
                              : (bottom +
                                    60.0 -
                                    9.0 +
                                    (labels ? DockLabels.lift : 0)),
                          child: _AutoScrollFloatingButton(
                            isAutoScrolling: isAutoScrolling,
                            c: c,
                            app: app,
                            onTap: _toggleAutoScroll,
                            onLongPress: _showSpeedSelectionDialog,
                          ),
                        ),
                      ),

                    // Steady Mushaf page-number badge
                    if (app.isMushafMode)
                      Positioned.fill(
                        child: _MushafPageBadge(
                          isRecordingListenable: _isRecordingNotifier,
                        ),
                      ),

                    // Modern Floating Slide-Up Banner
                    ValueListenableBuilder<AppBannerInfo?>(
                      valueListenable: app.bannerNotifier,
                      builder: (context, activeBanner, _) =>
                          _buildModernBottomBanner(app, bottom, activeBanner),
                    ),

                    // Floating Download Progress Pill (floats cleanly ABOVE dock)
                    _buildMinimizedDownloadPill(c, app, bottom),

                    if (isEngineBusy)
                      Positioned(
                        bottom:
                            bottom +
                            78 +
                            (DockLabels.instance.value ? DockLabels.lift : 0),
                        left: 16,
                        right: 16,
                        child: const Center(child: EngineLoadingBar()),
                      ),

                    ValueListenableBuilder<bool>(
                      valueListenable: DockLabels.instance,
                      builder: (context, labels, _) => ListenableBuilder(
                        listenable: MaglisController.instance.sessionListenable,
                        builder: (context, _) => FeatureHintCard(
                          // Clear of the page number or the auto-scroll button.
                          restBottom:
                              bottom +
                              (app.isMushafMode ? 78 : 104) +
                              (labels ? DockLabels.lift : 0),
                          place: isEngineBusy
                              ? null
                              : widget.isRecording
                              ? HintPlace.reciting
                              : !MaglisController.instance.inSession
                              ? HintPlace.reading
                              : MaglisController.instance.participantCount > 1
                              ? HintPlace.meeting
                              : HintPlace.meetingAlone,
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
  /// Positioned above [BottomActionBar] so it never overlaps the dock.
  Widget _buildMinimizedDownloadPill(
    ThemeColors c,
    AppState app,
    double bottom,
  ) {
    return Positioned(
      bottom: bottom + 78 + (DockLabels.instance.value ? DockLabels.lift : 0),
      left: 16,
      right: 16,
      child: ListenableBuilder(
        listenable: _downloadPillListenable,
        builder: (context, _) {
          final isDownloading =
              QuranDownloadService.instance.isDownloading.value;
          final isMinimized = QuranDownloadService.instance.isMinimized.value;
          if (!isDownloading || !isMinimized) {
            return const SizedBox.shrink();
          }

          final progress = QuranDownloadService.instance.progress.value;
          final percent = (progress * 100).toInt();
          final isDark = app.isDarkMode;

          return Center(
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                borderRadius: BorderRadius.circular(UiRadius.button),
                onTap: () => AudioDownloadDialog.show(context),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 9,
                  ),
                  decoration: UiFill.note(c, isDark),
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
                      Flexible(
                        child: Text(
                          context.l10n.digits(
                            context.l10n.downloadPill(percent),
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: UiType.display(c.text, size: 13),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Icon(
                        Icons.open_in_full_rounded,
                        size: 14,
                        color: c.muted,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildModernBottomBanner(
    AppState app,
    double bottom,
    AppBannerInfo? activeBanner,
  ) {
    final bool isVisible = activeBanner != null;

    if (activeBanner != null) {
      _lastBanner = activeBanner;
    }
    final banner = activeBanner ?? _lastBanner;
    if (banner == null) {
      return const SizedBox.shrink();
    }

    return AnimatedPositioned(
      duration: UiMotion.slow,
      curve: Curves.easeOutCubic,
      bottom: isVisible
          ? bottom + 78 + (DockLabels.instance.value ? DockLabels.lift : 0)
          : bottom + 16,
      left: 16,
      right: 16,
      child: IgnorePointer(
        ignoring: !isVisible,
        child: AnimatedOpacity(
          duration: UiMotion.normal,
          opacity: isVisible ? 1.0 : 0.0,
          child: RepaintBoundary(
            child: AppBannerCard(banner: banner),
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
      // A phone lying on its side has its camera at one end of the lines.
      child: SafeArea(
        top: false,
        bottom: false,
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
      ),
    );
  }
}

/// Theme-adaptive floating auto-scroll button for Verse List mode.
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
    final c = widget.c;
    final isDark = widget.app.isDarkMode;
    final isScroll = widget.isAutoScrolling;

    final Color bgColor = isScroll
        ? Color.alphaBlend(
            c.primary.withValues(alpha: isDark ? 0.22 : 0.15),
            c.surface,
          )
        : (isDark ? c.surfaceHigh : c.surface);

    final Color borderColor = isScroll
        ? c.primary.withValues(alpha: isDark ? 0.55 : 0.40)
        : UiFill.line(c, isDark);

    final Color iconColor = isScroll ? c.primary : c.textSecondary;

    return GestureDetector(
      onTapDown: (_) => setState(() => _isDown = true),
      onTapUp: (_) => setState(() => _isDown = false),
      onTapCancel: () => setState(() => _isDown = false),
      onTap: widget.onTap,
      onLongPress: widget.onLongPress,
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
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: bgColor,
              borderRadius: BorderRadius.circular(UiRadius.pill),
              boxShadow: UiShadow.card(isDark),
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
              size: 20,
              color: iconColor,
            ),
          ),
        ),
      ),
    );
  }
}

class _MushafPageBadge extends StatefulWidget {
  final ValueListenable<bool> isRecordingListenable;

  const _MushafPageBadge({required this.isRecordingListenable});

  @override
  State<_MushafPageBadge> createState() => _MushafPageBadgeState();
}

class _MushafPageBadgeState extends State<_MushafPageBadge> {
  /// The number stands right on the bottom bar, below the last line of the page.
  static const double _bottom = 58.5;

  /// How much the bar grows when it shows its labels.
  static const double _labelGrowth = 6;

  /// While reciting the bar is short, so the number drops beside it.
  static const double _drop = 31.5;

  late Listenable _badgeListenable;

  @override
  void initState() {
    super.initState();
    _badgeListenable = Listenable.merge([
      widget.isRecordingListenable,
      MaglisController.instance.sessionListenable,
      DockLabels.instance,
    ]);
  }

  @override
  void didUpdateWidget(covariant _MushafPageBadge oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isRecordingListenable != widget.isRecordingListenable) {
      _badgeListenable = Listenable.merge([
        widget.isRecordingListenable,
        MaglisController.instance.sessionListenable,
        DockLabels.instance,
      ]);
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = AppState.instance;
    final c = app.colors;
    final padding = MediaQuery.paddingOf(context);
    final viewPadding = MediaQuery.viewPaddingOf(context);
    final double safeTop = math.max(padding.top, viewPadding.top);
    final double safeBottom = math.max(padding.bottom, viewPadding.bottom);
    final double safeLeft = math.max(padding.left, viewPadding.left);
    final double topPadding = safeTop > 0 ? safeTop + 4.0 : 8.0;
    final double bottomPadding = safeBottom + 74.0;
    final bool reduceMotion =
        MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    final Size screen = MediaQuery.sizeOf(context);
    final double usableHeight = math.max(
      0.0,
      screen.height - topPadding - bottomPadding,
    );
    final Size pageSize = MushafView.pageSize(
      Size(screen.width, usableHeight),
      MediaQuery.orientationOf(context),
    );
    final double pageLabelLeft = screen.width > pageSize.width
        ? ((screen.width - pageSize.width) / 2 + 16.0)
        : (safeLeft + 16.0);

    final Widget number = ValueListenableBuilder<int>(
      valueListenable: app.currentMushafPage,
      builder: (context, currentPage, _) {
        final int page = currentPage > 0 ? currentPage : 1;
        return Text(
          QuranTypography.toArabicDigits(page),
          textDirection: TextDirection.rtl,
          textScaler: TextScaler.noScaling,
          style: TextStyle(
            fontFamily: UiFont.display,
            fontFamilyFallback: UiFont.fallback,
            fontSize: 10.5,
            fontWeight: FontWeight.w600,
            color: c.textSecondary,
            height: 1.0,
          ),
        );
      },
    );

    // The lines of a page that scrolls pass behind the number.
    final Widget label = pageSize.height > usableHeight
        ? DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(UiRadius.pill),
              boxShadow: [BoxShadow(color: c.bg, spreadRadius: 5)],
            ),
            child: number,
          )
        : number;

    final Widget badge = ListenableBuilder(
      listenable: _badgeListenable,
      child: label,
      builder: (context, child) {
        final bool recording = widget.isRecordingListenable.value;
        final bool inMaglis = MaglisController.instance.inSession;
        final bool drop = recording && !inMaglis;
        return TweenAnimationBuilder<double>(
          tween: Tween<double>(
            end: drop
                ? _drop
                : DockLabels.instance.value
                ? -_labelGrowth
                : 0.0,
          ),
          duration: reduceMotion ? Duration.zero : UiMotion.slow,
          curve: Curves.easeInOutCubic,
          builder: (context, dy, child) =>
              Transform.translate(offset: Offset(0, dy), child: child),
          child: child,
        );
      },
    );

    return IgnorePointer(
      child: Stack(
        children: [
          Positioned(
            left: pageLabelLeft,
            bottom: safeBottom + _bottom,
            child: badge,
          ),
        ],
      ),
    );
  }
}
