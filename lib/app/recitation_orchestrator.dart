import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_displaymode/flutter_displaymode.dart';
import 'package:in_app_update/in_app_update.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:quran_tarteel/quran_tarteel.dart';

import '../audio/quran_audio_service.dart';
import '../core/app_audio_processor.dart';
import '../core/app_state.dart';
import '../core/highlighting_controller.dart';
import '../core/maglis_link_service.dart';
import '../core/mistake_log.dart';
import '../core/platform_utils.dart';
import '../engine/recitation_engine.dart';
import '../l10n/l10n.dart';
import '../maglis/maglis.dart';
import '../mushaf/mushaf_view.dart';
import '../mushaf/web/mushaf_web_storage.dart'
    if (dart.library.js_interop) '../mushaf/web/mushaf_web_storage_web.dart';
import '../ui/feature_hints.dart';
import '../ui/onboarding_screen.dart';
import '../ui/design/ui_style.dart';
import '../ui/splash_screen.dart';
import '../ui/tracking_screen.dart';
import '../ui/widgets/dialogs/dialog_service.dart';
import '../verse_list/verse_row.dart';
import 'hands_free_mode.dart';
import 'maglis_broadcaster.dart';
import 'teacher_link.dart';

/// The conductor — owns the ASR engine, audio processor, and controller.
/// Manages the full lifecycle of a recording session.
class RecitationOrchestrator extends StatefulWidget {
  /// Stands in for the real engines.
  @visibleForTesting
  final RecitationEngine Function(TrackerConfig config, bool isTajweed)?
      engineFactory;

  const RecitationOrchestrator({super.key, this.engineFactory});

  @override
  State<RecitationOrchestrator> createState() => _RecitationOrchestratorState();
}

class _RecitationOrchestratorState extends State<RecitationOrchestrator>
    with WidgetsBindingObserver {
  static void _log(String tag, String message) {
    if (kDebugMode) {
      debugPrint('[$tag] $message');
    }
  }

  static const String _quranLabKeyMobile = String.fromEnvironment(
    'QURANLAB_KEY',
  );
  // Quran Lab serves the published key only to builds signed for the store, so
  // debug and profile builds on a phone carry the app's development key.
  static const String _quranLabKeyDev = kReleaseMode
      ? ''
      : String.fromEnvironment('QURANLAB_KEY_DEV');
  static const String _quranLabKeyDesktop = String.fromEnvironment(
    'QURANLAB_KEY_DESKTOP',
  );
  static const String _quranLabKeyWeb = String.fromEnvironment(
    'QURANLAB_KEY_WEB',
  );
  static const bool _quranLabSample = bool.fromEnvironment('QURANLAB_SAMPLE');

  static String get _quranLabKey {
    if (PlatformCapabilities.isWindows && _quranLabKeyDesktop.isNotEmpty) {
      return _quranLabKeyDesktop;
    }
    if (PlatformCapabilities.isWeb && _quranLabKeyWeb.isNotEmpty) {
      return _quranLabKeyWeb;
    }
    if (PlatformCapabilities.isMobile && _quranLabKeyDev.isNotEmpty) {
      return _quranLabKeyDev;
    }
    return _quranLabKeyMobile;
  }

  final AppAudioProcessor _audio = AppAudioProcessor(
    onAfterStop: () {
      if (MaglisController.instance.inSession &&
          !MaglisController.instance.isLeaving) {
        unawaited(MaglisPlatform.applyPreferredSpeaker());
        unawaited(MaglisPlatform.startBackgroundCallService());
      }
    },
  );

  final QuranRepository _repo = BackgroundQuranRepository();
  late final FallbackRecitationEngine _engine;
  final ValueNotifier<bool> _voiceSearchLoadingNotifier = ValueNotifier(false);
  final ValueNotifier<VoiceSearchResult?> _voiceSearchResultNotifier =
      ValueNotifier(null);
  StreamSubscription<bool>? _voiceSearchLoadingSub;
  StreamSubscription<VoiceSearchResult?>? _voiceSearchResultSub;
  StreamSubscription<EngineEvent>? _recitationEventSub;
  StreamSubscription<PageAnchorEvent>? _pageAnchorSub;
  StreamSubscription<Object>? _engineErrorSub;

  HighlightingController? _ctrl;
  MaglisBroadcaster? _maglisBroadcaster;
  HandsFreeMode? _handsFree;
  TeacherLink? _teacherLink;
  int? _lastAdvancedSurah;
  bool _clearOnFirstPageAnchor = false;

  bool _isInit = true;
  bool _isRecording = false;

  /// The user pressed Stop and nothing else since: the last words of the take
  /// may still be on their way.
  bool _isFinishingTake = false;
  Object? _initError;
  bool _isToggling = false; // Prevents double-tap hardware crashes
  bool _isStartingRecording = false;
  bool _recordCancelRequested = false;
  bool _isEngineLoading =
      false; // Tracks if ASR is compiling/extracting when user presses record
  bool _isVoiceSearching = false;
  bool _isVerseAudioBusy = false;
  bool _isVoiceSearchPaused = false;
  bool _voiceSearchCancelRequested = false;
  String _voiceSearchAsrText = '';
  StreamSubscription? _transcriptionSub;
  final MaglisLifecycle _maglisLifecycle = MaglisLifecycle();

  /// Nobody sees the app: a phone gives it no microphone, and a take that got
  /// ready meanwhile must not begin.
  bool get _isInBackground =>
      PlatformCapabilities.isMobile &&
      switch (WidgetsBinding.instance.lifecycleState) {
        AppLifecycleState.hidden ||
        AppLifecycleState.paused ||
        AppLifecycleState.detached => true,
        _ => false,
      };

  Future<bool> _checkHasInternet() async {
    try {
      final results = await Connectivity().checkConnectivity();
      return results.any((r) => r != ConnectivityResult.none);
    } catch (_) {
      return true;
    }
  }

  @override
  void initState() {
    super.initState();
    MaglisLinkService.instance.init();
    WidgetsBinding.instance.addObserver(this);
    _engine = FallbackRecitationEngine(
      repository: _repo,
      apiKey: _quranLabKey,
      clientOptions: TajweedClientOptions(
        appId: PlatformCapabilities.isWindows ? 'com.recitequran.app' : null,
      ),
      initialConfig: AppState.instance.trackerConfig,
      initialTajweed: AppState.instance.currentMode == AppMode.tajweed,
      ignoreSearchPrefixes: const ['ءaعuuذuبiلaaهiمiنaشaيطaaنiرaجiiم'],
      isOnlineCheck: _checkHasInternet,
      primaryFactory: widget.engineFactory,
      fallbackFactory: widget.engineFactory,
      isCaptureActive: () => _isRecording || _isVoiceSearching || _isToggling,
      onEngineModeChanged: (usingFallback, reason) {
        AppState.instance.setUsingFallback(usingFallback);
        _log(
          'ASR',
          usingFallback
              ? '↪️ Using offline recite_quran fallback (${reason ?? 'Primary not ready'})'
              : '✅ Using Primary TajweedFormer engine',
        );
        if (mounted) setState(() {});
      },
    );
    AppState.instance.setUsingFallback(_engine.isUsingFallback);
    AppState.instance.canCheckQalqalah = () => _engine.canCheckQalqalah;
    _engine.handovers.addListener(_onHandover);
    _engineErrorSub = _engine.onEngineError.listen((err) {
      if (!mounted) return;
      _resetActiveCaptureOnEngineError();
      if (err is TajweedError) {
        AppState.instance.showSdkErrorBanner(err);
      } else {
        AppState.instance.showEngineSetupErrorBanner();
      }
    });
    _voiceSearchLoadingSub = _engine.onSearchLoadingChanged.listen((loading) {
      _voiceSearchLoadingNotifier.value = loading;
    });
    _voiceSearchResultSub = _engine.onSearchResult.listen((res) {
      _voiceSearchResultNotifier.value = res;
    });
    _recitationEventSub = _engine.onRecitationEvent.listen(_onRecitationEvent);
    _pageAnchorSub = _engine.onPageAnchored.listen(_onPageAnchored);
    AppState.instance.tajweedConfigNotifier.addListener(
      _onTajweedConfigChanged,
    );
    AppState.instance.matchingStrictnessNotifier.addListener(
      _onMatchingStrictnessChanged,
    );
    AppState.instance.modeNotifier.addListener(_onAppModeChanged);
    AppState.instance.teacherNotifier.addListener(_onTeacherChanged);
    AppState.instance.forceFallbackNotifier.addListener(_onForceFallback);
    initModelDownloadTracker();
    onPageClosed(() {
      MaglisController.instance.sayGoodbye();
      unawaited(MaglisController.instance.leaveSession());
    });
    QuranAudioService.instance
      ..addListener(_onAudioProgress)
      ..isMicActive = () => _isRecording;
    AppState.isMaglisSessionActive = () => MaglisController.instance.inSession;
    MaglisController.instance.onPeerJoined =
        AppState.instance.showMaglisPeerJoinedBanner;
    MaglisController.instance.onPeerLeft =
        AppState.instance.showMaglisPeerLeftBanner;
    MaglisController.instance.onSessionStarted =
        AppState.instance.enterMaglisSession;
    MaglisController.instance.onFindPage =
        MushafProvider.instance.getPageForAyah;
    MaglisController.instance.onPrepareSession = () async {
      await ensureQuranRepositoryLoaded(_repo);
      QuranWordId.load(_repo);
    };
    MaglisController.instance.onGetJudgedWords =
        () => _ctrl?.judgedWords() ?? const [];

    MaglisController.instance.onRemoteRecitationProgress = (packet) {
      if (mounted) _ctrl?.applyPacket(packet);
    };

    MaglisController.instance.onRemoteFloorClaimed = (surah, ayah) {
      if (mounted && _ctrl != null) {
        _isFinishingTake = false;
        _maglisBroadcaster?.flush();
        _handsFree!.apply(() {
          _ctrl!.setCoordinate(
            surah,
            ayah,
            preserveOtherSurahStates: true,
            clearTargetSurah: false,
          );
          _stopRecordingForRemoteClaim();
        });
      }
    };

    MaglisController.instance.onBeforeSessionDisposed = () async {
      if (!mounted) return;
      if (_isVoiceSearching) await _stopVoiceSearch();
      if (_isRecording) await _abortTake();
    };
    MaglisController.instance.onSessionEnded = () {
      _maglisLifecycle.reset();
      AppState.instance.exitMaglisSession();
      if (_isRecording) unawaited(_abortTake());
    };

    // Global subscription for Voice Search text and Endpoint auto-stopping
    _transcriptionSub = _engine.onTranscript.listen((res) {
      if (_isRecording) _teacherLink?.onTranscript(res);
      if (_isVoiceSearching && !_isVoiceSearchPaused && mounted) {
        _voiceSearchAsrText = res.text;

        // REAL-TIME SEARCH EVALUATION
        unawaited(
          _engine.processRealtimeSearch(res.text).then((target) {
            if (target != null) {
              unawaited(_stopVoiceSearch(precalculatedTarget: target));
            } else if (res.isFinal && _isVoiceSearching) {
              final current = _engine.currentSearchResult;
              if (current == null || current.candidates.isEmpty) {
                _log(
                  'VoiceSearch',
                  'Auto-stopping on VAD endpoint (no matches found)',
                );
                unawaited(_stopVoiceSearch());
              }
            }
          }),
        );
      }
    });

    unawaited(_init());
    // Defer update check so startup UI and SDK warm-up settle cleanly.
    Future.delayed(const Duration(seconds: 15), _checkForUpdates);

    if (PlatformCapabilities.supportsHighRefreshRate) {
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        try {
          await FlutterDisplayMode.setHighRefreshRate();
        } catch (e) {
          _log('DisplayMode', 'Failed to set high refresh rate: $e');
        }
      });
    }
  }

  Future<void> _checkForUpdates() async {
    if (!PlatformCapabilities.isAndroid || !mounted) return;
    // The update covers the whole screen, so it waits for another launch.
    if (_isRecording ||
        _isVoiceSearching ||
        _isEngineLoading ||
        _isVerseAudioBusy ||
        MaglisController.instance.inSession) {
      return;
    }
    try {
      const platform = MethodChannel('com.recitequran.app/playstore');
      final bool hasPlayStore = await platform.invokeMethod(
        'isPlayStoreInstalled',
      );

      if (!hasPlayStore) {
        _log(
          'Update',
          'Play Store missing (LineageOS). Bypassing Play Core API.',
        );
        return;
      }

      final info = await InAppUpdate.checkForUpdate();
      if (info.updateAvailability == UpdateAvailability.updateAvailable) {
        await InAppUpdate.performImmediateUpdate();
      }
    } catch (e) {
      _log('Update', "Play Core update check aborted safely: $e");
    }
  }

  @override
  void didChangeLocales(List<Locale>? locales) =>
      AppState.instance.onDeviceLanguageChanged();

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_isInBackground) {
      if (_isRecording) unawaited(_toggleRecord());
      if (_isVoiceSearching) unawaited(_stopVoiceSearch());
    }
    if (state == AppLifecycleState.detached) {
      unawaited(QuranAudioService.instance.stop());
      _maglisLifecycle.reset();
      unawaited(MaglisController.instance.leaveSession());
      return;
    }

    if (state == AppLifecycleState.resumed) {
      if (!_isRecording && !_isVoiceSearching) _engine.refreshPrimary();
      _maglisLifecycle.onResumed();
    } else if (state == AppLifecycleState.paused &&
        !PlatformCapabilities.isWeb &&
        !PlatformCapabilities.isDesktop) {
      _maglisLifecycle.onPaused();
    }
  }

  void _onTajweedConfigChanged() {
    _engine.updateTajweedConfig(AppState.instance.tajweedConfig);
    _engine.updateConfig(AppState.instance.trackerConfig);
  }

  /// Another engine takes over a running take, which may have to load first.
  void _onHandover() {
    if (mounted) setState(() {});
  }

  void _onForceFallback() =>
      _engine.forceFallback = AppState.instance.forceFallbackNotifier.value;

  void _onMatchingStrictnessChanged() =>
      _engine.updateConfig(AppState.instance.trackerConfig);

  void _onAppModeChanged() {
    final bool isTajweed = AppState.instance.currentMode == AppMode.tajweed;
    _engine.setTajweedMode(isTajweed);
    _engine.updateConfig(AppState.instance.trackerConfig);
  }

  void _onTeacherChanged() {
    _engine.updateConfig(AppState.instance.trackerConfig);
    if (!AppState.instance.isTeacherOn) {
      _teacherLink?.teacher.stop();
    } else if (_isRecording && !_isStartingRecording) {
      _teacherLink!.begin();
    }
  }

  Future<void> _syncEngineWithController({int? surah, bool syncTarget = true}) {
    final int? targetSurah = syncTarget
        ? QuranMetadata.clampSurah(
            surah ??
                (_ctrl != null && _ctrl!.targetSurah != 0
                    ? _ctrl!.targetSurah
                    : AppState.instance.lastSurah),
          )
        : null;
    final int? targetAyah =
        syncTarget && _ctrl != null && _ctrl!.targetSurah == targetSurah
            ? (_ctrl!.activeAyah.value ??
                AppState.instance.resumeAyahOf(targetSurah!))
            : null;
    return _engine.prepareTracker(
      surah: targetSurah,
      ayah: targetAyah,
      config: AppState.instance.trackerConfig,
      isTajweed: AppState.instance.currentMode == AppMode.tajweed,
    );
  }

  void _onRecitationEvent(EngineEvent event) {
    if (!mounted || _ctrl == null) return;
    if (!_isRecording && !_isFinishingTake) return;
    // The last words of a page that was left may keep their colors, but they
    // must not bring its ayah back.
    if (event is! WordJudged && _handsFree!.isWaiting) return;
    final link = _teacherLink!;
    // Said before the teacher interrupted, and he goes back.
    if (link.teacher.isTalking) return;
    // What comes late must not break off a verse the reader has started.
    final bool isHeard = _isRecording && !_isVerseAudioBusy;
    switch (event) {
      case WordPlaced():
        _onWordPlaced(event);
      case WordJudged():
        _onWordVerdict(event);
        if (isHeard) link.onJudged(event);
      case CursorReanchored():
        if (isHeard) link.onJumped(event);
        if (!link.teacher.isTalking) _ctrl!.applyAutoReanchored(event);
    }
  }

  void _onWordPlaced(WordPlaced e) {
    final int wordCount = _repo.isLoaded
        ? _repo.getVerse(e.surah, e.ayah).wordCount
        : 0;
    final bool ayahCompleted = wordCount > 0 && e.wordInAyah >= wordCount - 1;
    final bool isLastAyahInSurah = QuranMetadata.isLastAyahInSurah(
      e.surah,
      e.ayah,
    );
    final (int, int)? nextAyah = ayahCompleted && !isLastAyahInSurah
        ? QuranMetadata.getNextAyah(e.surah, e.ayah)
        : null;

    final int prevSurah = _ctrl!.targetSurah;
    final int? prevAyah = _ctrl!.activeAyah.value;

    _ctrl!.applyWordPlacement(
      e,
      ayahWordCount: wordCount,
      nextAyah: nextAyah,
    );

    final (int curSurah, int? curAyah) = _ctrl!.recitationCoordinate;
    if (curAyah != null &&
        (curSurah != prevSurah || curAyah != prevAyah) &&
        !_ctrl!.isAudioActive &&
        !_ctrl!.isRemoteReciting) {
      unawaited(AppState.instance.saveLastPosition(curSurah, curAyah));
    }
  }

  /// Shows a verdict, to the others in a meeting too. Only a recitation alone
  /// keeps a list of its mistakes.
  void _show(WordJudged e) {
    _maglisBroadcaster!.judge(e, isFinishing: _isFinishingTake);
    final bool isSolo = !MaglisController.instance.inSession;
    if (isSolo) MistakeLog.instance.add(e);
    if (e.verdict == WordEvaluationVerdict.correct) return;
    final hints = FeatureHints.instance;
    // Who is stopped by the teacher wants to know about him first.
    if (AppState.instance.isTeacherOn && hints.isNeeded(FeatureHint.teacher)) {
      hints.suggest(FeatureHint.teacher);
    } else if (isSolo && hints.isNeeded(FeatureHint.mistakes)) {
      hints.suggest(FeatureHint.mistakes);
    }
  }

  void _onWordVerdict(WordJudged e) {
    _show(e);
    if (e.verdict == WordEvaluationVerdict.tajweedWarning &&
        AppState.instance.currentMode == AppMode.tajweed) {
      unawaited(FeatureHints.instance.offer(HintPlace.yellowWord));
    }

    // A surah ends with the verdict on its last word, not with its placement:
    // once the next surah is the target, the engine drops that verdict.
    if (_isRecording &&
        !_handsFree!.isWaiting &&
        e.surah < QuranMetadata.maxSurah &&
        _lastAdvancedSurah != e.surah &&
        QuranMetadata.isLastAyahInSurah(e.surah, e.ayah) &&
        e.wordInAyah >= _repo.getVerse(e.surah, e.ayah).wordCount - 1) {
      _lastAdvancedSurah = e.surah;
      _advanceToNextSurah(e.surah + 1);
    }
  }

  void _onPageAnchored(PageAnchorEvent e) {
    if (!mounted || _ctrl == null || !_isRecording) return;
    if (e.surah <= 0 || e.ayah <= 0) return;
    final bool clearForward = _clearOnFirstPageAnchor;
    _clearOnFirstPageAnchor = false;
    _handsFree!.apply(selects: true, () {
      // We are the reciter from here on: stop following the previous one.
      _ctrl!.setRemoteReciting(false);
      _ctrl!.applyPageAnchor(
        surah: e.surah,
        ayah: e.ayah,
        wordInAyah: e.wordInAyah,
        clearForward: clearForward,
      );
    });
    final int page = MushafProvider.instance.syncPositionAndPage(
          e.surah,
          e.ayah,
          preferredPage: AppState.instance.currentMushafPage.value,
        ) ??
        AppState.instance.currentMushafPage.value;
    // A jump within a take clears nothing: peers just follow the cursor.
    if (MaglisController.instance.inSession &&
        (clearForward || !MaglisController.instance.isLocalReciting)) {
      unawaited(
        MaglisController.instance.claimFloor(
          surah: e.surah,
          ayah: e.ayah,
          activeWord: e.wordInAyah,
        ),
      );
    }
    _log(
      'PAGE_ANCHOR',
      'Anchored on page $page -> ${e.surah}:${e.ayah} word ${e.wordInAyah}'
          '${clearForward ? " (cleared forward)" : ""}',
    );
  }

  void _startTargetTracking({
    required int surah,
    required int ayah,
    required int page,
  }) {
    _clearOnFirstPageAnchor = false;
    _teacherLink!.teacher.restart();
    _engine.cancelPageAnchor();
    _ctrl!.startRecordingAt(surah, ayah);
    MushafProvider.instance.syncPositionAndPage(
      surah,
      ayah,
      preferredPage: AppState.instance.isMushafMode ? page : null,
    );
    _lastAdvancedSurah = null;
    _engine.setTarget(surah: surah, ayah: ayah);
    if (MaglisController.instance.inSession) {
      unawaited(
        MaglisController.instance.claimFloor(
          surah: surah,
          ayah: ayah,
        ),
      );
    }
  }

  void _advanceToNextSurah(int nextSurah) {
    if (!mounted || _ctrl == null || !_isRecording) return;
    if (!QuranMetadata.isValidSurah(nextSurah)) return;
    _listenFrom(nextSurah, 1, 0);
  }

  /// Follows the reciter from this word on, in the take that is running.
  void _listenFrom(int surah, int ayah, int word) {
    _ctrl!.selectCoordinate(
      surah,
      ayah,
      leadWord: word,
      notifyCoordinator: false,
    );
    MushafProvider.instance.syncPositionAndPage(surah, ayah);
    _engine.setTarget(surah: surah, ayah: ayah, wordInAyah: word);
  }

  @override
  void dispose() {
    AppState.instance.tajweedConfigNotifier.removeListener(
      _onTajweedConfigChanged,
    );
    AppState.instance.matchingStrictnessNotifier.removeListener(
      _onMatchingStrictnessChanged,
    );
    AppState.instance.modeNotifier.removeListener(_onAppModeChanged);
    AppState.instance.teacherNotifier.removeListener(_onTeacherChanged);
    _teacherLink?.teacher.stop();
    AppState.instance.forceFallbackNotifier.removeListener(_onForceFallback);
    _handsFree?.dispose();
    MaglisLinkService.instance.dispose();
    _maglisLifecycle.dispose();
    unawaited(MaglisController.instance.leaveSession());
    MaglisController.instance.onRemoteFloorClaimed = null;
    MaglisController.instance.onRemoteRecitationProgress = null;
    MaglisController.instance.onGetJudgedWords = null;
    MaglisController.instance.onPrepareSession = null;
    MaglisController.instance.onBeforeSessionDisposed = null;
    MaglisController.instance.onSessionEnded = null;
    MaglisController.instance.onSessionStarted = null;
    MaglisController.instance.onPeerJoined = null;
    MaglisController.instance.onPeerLeft = null;
    MaglisController.instance.onFindPage = null;
    _maglisBroadcaster?.reset();
    WidgetsBinding.instance.removeObserver(this);
    QuranAudioService.instance
      ..removeListener(_onAudioProgress)
      ..isMicActive = (() => false);
    unawaited(QuranAudioService.instance.stop());
    _voiceSearchLoadingSub?.cancel();
    _voiceSearchResultSub?.cancel();
    _recitationEventSub?.cancel();
    _pageAnchorSub?.cancel();
    _engineErrorSub?.cancel();
    _voiceSearchLoadingNotifier.dispose();
    _voiceSearchResultNotifier.dispose();
    _transcriptionSub?.cancel();
    _engine.handovers.removeListener(_onHandover);
    unawaited(_audio.dispose());
    _ctrl?.dispose();
    _engine.destroy();
    super.dispose();
  }

  /// Sequential initialization pipeline in the background.
  /// Does not block the splash screen for the heavy model extraction.
  Future<void> _init() async {
    try {
      // ASR engine initialization is deferred until cached pre-warm or user action
      // so silent Mushaf reading stays instant without forcing a first-run download.
      unawaited(MushafProvider.instance.loadData());
      final initialSurah = AppState.instance.lastSurah;

      _ctrl = HighlightingController(
        initialSurah: initialSurah,
      );
      _ctrl!.onCoordinateSelected =
          (
            surah,
            ayah, {
            bool preserveOtherSurahStates = false,
            bool clearTargetSurah = true,
          }) {
            _clearOnFirstPageAnchor = false;
            _isFinishingTake = false;
            _teacherLink?.teacher.restart();
            if (ayah == null) return;
            _engine.setTarget(surah: surah, ayah: ayah);
            unawaited(AppState.instance.saveLastPosition(surah, ayah));
          };
      _handsFree = HandsFreeMode(
        controller: _ctrl!,
        engine: _engine,
        page: AppState.instance.currentMushafPage,
        isMushaf: AppState.instance.mushafModeNotifier,
        isRecording: () => _isRecording,
        ayahsOn: MushafProvider.instance.ayahsOnPage,
        onChosen: (surah, ayah) {
          final maglis = MaglisController.instance;
          if (maglis.inSession && !maglis.isLocalReciting) {
            unawaited(maglis.claimFloor(surah: surah, ayah: ayah));
          }
        },
      );
      _teacherLink = TeacherLink(
        _ctrl!,
        _repo,
        _handsFree!,
        isFollowing: () =>
            _isRecording &&
            !_isVerseAudioBusy &&
            !AppModalRouteObserver.instance.isModalOpen,
        onListenFrom: (surah, ayah, word) {
          _lastAdvancedSurah = null;
          _listenFrom(surah, ayah, word);
        },
        onMistake: _show,
      );
      _maglisBroadcaster = MaglisBroadcaster(
        _ctrl!,
        _repo,
        MaglisController.instance,
      );

      // The splash stays until there is something to read. When main() has
      // loaded the page already, there is no splash: nothing may be awaited.
      final isMushaf = AppState.instance.isMushafMode;
      if (!isMushaf || !MushafProvider.instance.isReady) {
        try {
          await (isMushaf
              ? MushafProvider.instance.loadData()
              : Future.wait([
                  VerseRow.ensureWordsLoaded(),
                  ensureQuranRepositoryLoaded(_repo),
                ]));
        } catch (_) {} // The list says so itself.
        if (!mounted) return;
      }
      setState(() => _isInit = false);
      MaglisLinkService.instance.isAppReady = true;

      WidgetsBinding.instance.addPostFrameCallback((_) async {
        if (!mounted) return;
        _startEngine();
        if (MaglisLinkService.instance.hasPendingRoomCode) {
          MaglisLinkService.instance.consumePendingIfAny(context);
          return;
        }

        await OnboardingScreen.showIfNeeded(context);
      });
    } catch (e) {
      _log('INIT', '❌ Error: $e');
      if (mounted) setState(() => _initError = e);
    }
  }

  /// Only once the page is on the screen: the engine keeps a slow phone busy
  /// for seconds, and the splash would last that much longer.
  void _startEngine() {
    final syncFuture = _syncEngineWithController();
    if (kDebugMode && _quranLabSample) {
      unawaited(
        syncFuture.whenComplete(() async {
          if (!mounted) return;
          await _runDebugSampleClip();
        }),
      );
    } else {
      unawaited(syncFuture.catchError((_) {}));
      unawaited(_engine.warmUp(
        recitesOffline: AppState.instance.recitesOffline,
      ));
    }
  }

  /// The user agreed to download the model for the take that is starting.
  bool _wantsModel = false;

  Future<bool> _confirmPrimaryModelDownload() async {
    if (mounted) setState(() => _isEngineLoading = false);
    if (!mounted) return false;
    // A browser has no other engine, so there it is always asked.
    if (!kIsWeb &&
        !AppState.instance.asksForModel(isTake: _isStartingRecording)) {
      return false;
    }
    final accepted = await DialogService.showModelDownload(context);
    if (!accepted) AppState.instance.postponeModelQuestion();
    _wantsModel = accepted;
    // Without the download the offline engine may still be loading.
    if (mounted) setState(() => _isEngineLoading = true);
    return accepted;
  }

  /// Says so when the model the user agreed to did not come. Called once the
  /// microphone is on: its beginning takes any earlier banner away.
  void _tellIfModelIsMissing() {
    if (!_wantsModel || !_engine.isUsingFallback) return;
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => AppState.instance.showModelDownloadFailedBanner(),
    );
  }

  Future<void> _runDebugSampleClip() async {
    if (!kDebugMode || !mounted) return;
    try {
      debugPrint('[QURANLAB_SAMPLE] Running model.sampleClips.first...');
      final result = await _engine.runDebugSampleClipAndDiagnose();
      if (result == null) {
        debugPrint('[QURANLAB_SAMPLE] Skipped (engine returned null).');
        return;
      }
      debugPrint('[QURANLAB_SAMPLE] decoded: ${result.decodedText}');
      debugPrint('[QURANLAB_SAMPLE] diagnose: ${result.diagnosisJson}');
    } catch (e, st) {
      debugPrint('[QURANLAB_SAMPLE] failed: $e\n$st');
    }
  }

  /// Readies the best engine available right now (see
  /// [FallbackRecitationEngine.prepareForCapture]) and syncs its tracker.
  Future<bool> _ensureEngineReady() async {
    if (!_engine.isInitialized && mounted) {
      setState(() => _isEngineLoading = true);
    }
    _wantsModel = false;
    try {
      final ready = await _engine.prepareForCapture(
        confirmModelDownload: _confirmPrimaryModelDownload,
        onDownloadProgress: ModelDownloadProgressTracker().onProgress,
      );
      if (!ready) return false;
      await _syncEngineWithController(syncTarget: false);
      return _engine.isInitialized;
    } catch (e, stack) {
      _log('SDK', '❌ No recitation engine could start: $e\n$stack');
      if (e is TajweedError) {
        AppState.instance.showSdkErrorBanner(e);
      } else if (e is QuranDataException) {
        AppState.instance.showAppFilesErrorBanner();
      } else {
        AppState.instance.showEngineSetupErrorBanner();
      }
      return false;
    } finally {
      AppState.instance.resetModelDownload();
      if (mounted) {
        setState(() => _isEngineLoading = false);
      } else {
        _isEngineLoading = false;
      }
    }
  }

  Future<bool> _ensureMicPermission(PermissionReason reason) async {
    if (!PlatformCapabilities.isMobile) {
      final granted = await _audio.hasPermission();
      if (!granted && mounted) {
        unawaited(DialogService.showPermission(context, reason: reason));
      }
      return granted;
    }
    final status = await Permission.microphone.status;
    if (status.isGranted) return true;

    final request = await Permission.microphone.request();
    if (request.isGranted) return true;

    if (mounted) {
      unawaited(DialogService.showPermission(context, reason: reason));
    }
    return false;
  }

  void _resetActiveCaptureOnEngineError() {
    if (!_isRecording && !_isVoiceSearching) return;
    if (_isVoiceSearching) {
      _isVoiceSearching = _isVoiceSearchPaused = false;
      _voiceSearchCancelRequested = true; // It may still be starting.
      _engine.clearSearch();
    }
    unawaited(_abortTake());
  }

  void _setRecording(bool isRecording) {
    _isRecording = isRecording;
    if (mounted) setState(() {});
  }

  /// Ends the take at once, without waiting for its last words. One that is
  /// still starting notices by itself and stays locked until it has.
  Future<void> _abortTake() {
    _recordCancelRequested = true;
    _clearOnFirstPageAnchor = false;
    _releaseMaglisFloorIfHeld();
    _maglisBroadcaster?.reset();
    _engine.cancelPageAnchor();
    _engine.finalize();
    _setRecording(false);
    _teacherLink?.teacher.stop();
    return _audio.stop().catchError((_) {});
  }

  Future<void> _startAudioRecordingStream() async {
    try {
      await _audio.start(
        inMaglisSession: MaglisController.instance.inSession,
        onSilentCaptureDetected: () {
          if (!mounted || !_isRecording || !MaglisController.instance.inSession) {
            return;
          }
          final bool isEarpiece = PlatformCapabilities.isAndroid &&
              !MaglisPlatform.isSpeakerOn &&
              !MaglisPlatform.hasExternalOutput;
          AppState.instance.showBanner(
            AppBannerInfo(
              id: 'maglis_silent_mic',
              message: (l) =>
                  isEarpiece ? l.meetingMicEarpiece : l.meetingMicSilent,
              icon: Icons.mic_off_rounded,
              isWarning: true,
              customDuration: const Duration(milliseconds: 5000),
            ),
          );
        },
        onLost: _onMicrophoneLost,
        onChunk: (chunk) {
          // Software mute: drop mic frames while verse audio or the teacher is
          // playing or recording is inactive, so the AI model never hears the
          // phone speaker or accepts input!
          if (QuranAudioService.instance.isPlaying ||
              _teacherLink!.teacher.isTalking ||
              !_isRecording) {
            return;
          }
          _engine.transcribe(chunk);
        },
      );
      if (!_isRecording || !mounted) await _audio.stop().catchError((_) {});
    } catch (e) {
      _log('AUDIO', '❌ ERROR: $e');
      if (!_isRecording) return; // The user stopped it meanwhile.
      if (mounted) AppState.instance.showMicErrorBanner();
      await _abortTake();
    }
  }

  /// Another app keeps the microphone, or it is gone: ends what was listening
  /// instead of showing a recitation that nobody hears.
  Future<void> _onMicrophoneLost() async {
    // Android gave the sound to a verse; the microphone returns after it.
    if (PlatformCapabilities.isAndroid && _isVerseAudioBusy) return;
    _teacherLink?.teacher.stop();
    if (_isRecording) {
      await _toggleRecord();
    } else if (_isVoiceSearching) {
      await _stopVoiceSearch();
    } else {
      return;
    }
    if (mounted) AppState.instance.showMicErrorBanner(isLost: true);
  }

  void _onAudioProgress() {
    final audio = QuranAudioService.instance;
    final bool isBusy = audio.isPlaying || audio.isBuffering;
    if (isBusy != _isVerseAudioBusy) {
      _isVerseAudioBusy = isBusy;
      if (isBusy) _teacherLink?.teacher.hush();
      _onVerseAudioBusyChanged();
    }
    _ctrl?.applyPacket(
      HighlightPacket(
        source: HighlightSource.audio,
        surah: audio.activeSurah,
        ayah: audio.activeAyah,
        leadWord: audio.activeWordIndex,
        isAudioPlaying: audio.isPlaying,
        isAudioBuffering: audio.isBuffering,
        // One word played from a dialog selects no ayah.
        updateCoordinate:
            (audio.isPlaying || audio.isBuffering) &&
            !(audio.isSingleWordMode && _ctrl?.activeAyah.value == null),
      ),
    );
  }

  /// Android lets only one of the two have the sound: the microphone closes when
  /// a verse begins to load, and opens again when it ends, also if it never
  /// played. The engine keeps its place meanwhile.
  void _onVerseAudioBusyChanged() {
    // A take that is starting opens the microphone itself.
    if (!_isRecording || _isStartingRecording) return;
    if (!_isVerseAudioBusy) _audio.clearBuffer();
    if (!PlatformCapabilities.isAndroid) return;
    unawaited(
      _isVerseAudioBusy
          ? _audio.stop().catchError((_) {})
          : _startAudioRecordingStream(),
    );
  }

  /// Toggles recording on/off with hardware-safe locking.
  Future<void> _toggleRecord() async {
    if (_isEngineLoading) {
      // Only a download is worth cancelling; anything else is about to start
      // the take this press would ask for.
      if (_engine.isDownloading) {
        _recordCancelRequested = true;
        _wantsModel = false;
        AppState.instance.resetModelDownload();
        unawaited(_engine.cancelPendingDownload());
      }
      return;
    }
    if (_isToggling) {
      if (_isStartingRecording) unawaited(_abortTake());
      return;
    }
    _isToggling = true;

    try {
      if (_isRecording) {
        _lastAdvancedSurah = null;
        _clearOnFirstPageAnchor = false;
        _setRecording(false);
        _isFinishingTake = true;
        unawaited(_engine.finishTake());
        await _audio.stop();
        _teacherLink!.teacher.stop();
        _releaseMaglisFloorIfHeld();
        _engine.refreshPrimary();
      } else {
        _isFinishingTake = false;
        _isStartingRecording = true;
        _recordCancelRequested = false;

        if (!await _ensureMicPermission(PermissionReason.tracking)) {
          return;
        }
        if (_recordCancelRequested || !mounted) return;

        // Ensure engine is ready without forcing a pre-anchor target.
        if (!await _ensureEngineReady()) {
          return;
        }
        if (_recordCancelRequested || !mounted || _isInBackground) {
          _engine.cancelPageAnchor();
          _engine.finalize();
          return;
        }

        unawaited(QuranAudioService.instance.stop());
        _engine.resetBuffer();

        if (_ctrl != null) {
          final app = AppState.instance;
          if (app.isMushafMode && !MushafProvider.instance.isReady) {
            await MushafProvider.instance.loadData();
          }
          if (_recordCancelRequested || !mounted || _ctrl == null) {
            _engine.finalize();
            return;
          }
          final int page = app.currentMushafPage.value;
          final (int surah, int? ayah) = _ctrl!.recitationCoordinate;
          _lastAdvancedSurah = null;

          if (!app.isMushafMode) {
            // The verse list has no page to search: go on where it was left.
            _startTargetTracking(
              surah: surah,
              ayah: ayah ?? app.resumeAyahOf(surah),
              page: page,
            );
          } else if (ayah != null &&
              MushafProvider.instance.isAyahOnPage(
                pageNumber: page,
                surah: surah,
                ayah: ayah,
              )) {
            _startTargetTracking(surah: surah, ayah: ayah, page: page);
          } else {
            _clearOnFirstPageAnchor = true;
            _ctrl!.setRemoteReciting(false);
            _ctrl!.clearSelection(
              surah:
                  MushafProvider.instance.surahShownOnPage(page, surah) ?? surah,
            );
          }
          MistakeLog.instance.clear();
          _setRecording(true);
          _tellIfModelIsMissing();
          _handsFree!.sync();
          await _startAudioRecordingStream();
          if (_isRecording) _teacherLink!.begin();
          if (_recordCancelRequested || !mounted) await _abortTake();
        }
      }
    } catch (e) {
      _log('RECORD', '❌ ERROR: $e');
      await _abortTake();
    } finally {
      _isToggling = false;
      _isStartingRecording = false;
      _recordCancelRequested = false;
    }
  }

  /// Recites [ayah] again from its first word, at once.
  void _reciteAgain(int surah, int ayah) {
    unawaited(QuranAudioService.instance.stop());
    if (_isRecording) {
      _startTargetTracking(
        surah: surah,
        ayah: ayah,
        page: AppState.instance.currentMushafPage.value,
      );
      return;
    }
    _ctrl!.selectCoordinate(surah, ayah);
    MushafProvider.instance.syncPositionAndPage(surah, ayah);
    unawaited(_toggleRecord());
  }

  void _stopRecordingForRemoteClaim() {
    if (!_isRecording) return;
    unawaited(_abortTake());
    AppState.instance.showBanner(
      AppBannerInfo(
        id: 'maglis_reciter_changed',
        message: (l) => l.meetingReciterChanged,
        icon: Icons.record_voice_over_rounded,
        customDuration: const Duration(seconds: 3),
      ),
    );
  }

  /// Hands the floor back after sending everything judged so far.
  void _releaseMaglisFloorIfHeld() {
    if (!MaglisController.instance.isLocalReciting) return;
    _maglisBroadcaster?.flush();
    MaglisController.instance.releaseFloor();
  }

  /// Toggles global voice search across the Quran
  Future<void> _toggleVoiceSearch() async {
    unawaited(QuranAudioService.instance.stop());
    if (_isToggling && !_isVoiceSearching) return;

    if (_isVoiceSearching) {
      await _stopVoiceSearch();
    } else {
      if (_isRecording) {
        await _toggleRecord();
      }
      await _startVoiceSearch();
    }
  }

  Future<void> _startVoiceSearch() async {
    unawaited(QuranAudioService.instance.stop());
    _teacherLink?.teacher.hush();
    if (_isVoiceSearching || _isToggling) return;
    _isToggling = true;
    _isFinishingTake = false;
    _voiceSearchCancelRequested = false;

    try {
      if (!await _ensureMicPermission(PermissionReason.voiceSearch)) {
        return;
      }

      if (!await _ensureEngineReady() || _isInBackground) {
        return;
      }

      // Suspend highlighting tracking while voice search uses the engine buffer.
      _engine.finalize();

      // SHOW UI IMMEDIATELY!
      if (mounted) {
        setState(() {
          _isVoiceSearching = true;
        });
        _tellIfModelIsMissing();
      }
      _voiceSearchAsrText = '';

      await _engine.startSearch();
      if (_voiceSearchCancelRequested || !mounted) {
        _engine.clearSearch();
        if (mounted && _isVoiceSearching) {
          setState(() => _isVoiceSearching = false);
        }
        return;
      }

      _engine.resetBuffer();
      _isVoiceSearchPaused = false;

      try {
        await _audio.start(
          inMaglisSession: MaglisController.instance.inSession,
          onLost: _onMicrophoneLost,
          onChunk: (chunk) {
            if (!_isVoiceSearchPaused && !_voiceSearchCancelRequested) {
              _engine.transcribe(chunk);
            }
          },
        );
      } catch (e) {
        _log('AUDIO', '❌ ERROR in Voice Search: $e');
        _engine.clearSearch();
        if (mounted) {
          setState(() => _isVoiceSearching = false);
          AppState.instance.showMicErrorBanner();
        }
        return;
      }

      if (_voiceSearchCancelRequested || !mounted) {
        await _audio.stop().catchError((_) {});
        _engine.clearSearch();
        if (mounted && _isVoiceSearching) {
          setState(() => _isVoiceSearching = false);
        }
      }
    } catch (e) {
      _log('VOICE_SEARCH', '❌ START ERROR: $e');
      _engine.clearSearch();
      if (mounted) setState(() => _isVoiceSearching = false);
    } finally {
      _isToggling = false;
    }
  }

  /// A search that [isCancelled] ends without looking up what was heard.
  Future<void> _stopVoiceSearch({
    ({int surah, int ayah})? precalculatedTarget,
    bool isCancelled = false,
  }) async {
    if (!_isVoiceSearching) return;
    if (_isToggling) {
      _voiceSearchCancelRequested = true;
      _isVoiceSearchPaused = false;
      if (mounted) {
        setState(() {
          _isVoiceSearching = false;
        });
      }
      return;
    }
    _isToggling = true;
    _isVoiceSearchPaused = false;

    try {
      await _audio.stop();
      _engine.resetBuffer();

      if (mounted) {
        setState(() {
          _isVoiceSearching = false;
        });
      }

      ({int surah, int ayah})? target = precalculatedTarget;
      if (!isCancelled) {
        target ??= await _engine.stopSearch(_voiceSearchAsrText);
      }
      _engine.clearSearch();
      if (target != null && _ctrl != null) {
        _ctrl!.selectCoordinate(target.surah, target.ayah);
        MushafProvider.instance.syncPositionAndPage(target.surah, target.ayah);
      } else {
        // Fallback: resume previous state without clearing highlights.
        _engine.setTarget(
          surah: _ctrl?.targetSurah ?? AppState.instance.lastSurah,
          ayah:
              _ctrl?.activeAyah.value ??
              AppState.instance.resumeAyahOf(
                _ctrl?.targetSurah ?? AppState.instance.lastSurah,
              ),
        );

        if (!isCancelled) AppState.instance.showAyahNotFoundBanner();
      }
      _engine.refreshPrimary();
    } catch (e) {
      _log('VOICE_SEARCH', '❌ STOP ERROR: $e');
    } finally {
      _isToggling = false;
    }
  }

  void _onVoiceSearchHoldChanged(bool isPaused) {
    _isVoiceSearchPaused = isPaused;
    if (!isPaused) {
      _engine.resetBuffer();
      _audio.clearBuffer();
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedSwitcher(
      duration: UiMotion.slow,
      // The splash fades away above the page, which is already complete.
      layoutBuilder: (current, previous) => Stack(
        fit: StackFit.expand,
        children: [?current, ...previous],
      ),
      transitionBuilder: (child, animation) => child is SplashScreen
          ? FadeTransition(opacity: animation, child: child)
          : child,
      child: _isInit
          ? SplashScreen(
              error: _initError == null
                  ? null
                  : context.l10n.splashError('$_initError'),
            )
          : _reader(),
    );
  }

  Widget _reader() {
    return TrackingScreen(
      controller: _ctrl!,
      repository: _repo,
      isRecording: _isRecording,
      isLoadingEngine: _isEngineLoading,
      isChangingEngine: _isRecording && _engine.handovers.value > 0,
      isVoiceSearching: _isVoiceSearching,
      voiceSearchResultNotifier: _voiceSearchResultNotifier,
      onToggleRecord: _toggleRecord,
      onVoiceSearchToggle: _toggleVoiceSearch,
      onVoiceSearchCancel: () => unawaited(_stopVoiceSearch(isCancelled: true)),
      onReciteAgain: _reciteAgain,
      isVoiceSearchLoading: _voiceSearchLoadingNotifier,
      onVoiceSearchHoldChanged: _onVoiceSearchHoldChanged,
      onSelectVoiceCandidate: (surah, ayah) {
        unawaited(_stopVoiceSearch(precalculatedTarget: (surah: surah, ayah: ayah)));
      },
      onClearBuffer: () {
        _engine.resetBuffer();
        _audio.clearBuffer();
      },
    );
  }
}
