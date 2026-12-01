/// بسم الله الرحمن الرحيم
///
/// ReciteQuran — Real-time Quran recitation tracking app.
///
/// Architecture:
///   main.dart → _Orchestrator (manages engine + audio + controller)
///            → TrackingScreen (UI)
///
/// The _Orchestrator initializes:
///   1. Microphone permissions
///   2. Fallback-resilient ASR engine (`FallbackRecitationEngine`)
///   3. Quran reference metadata (`words_phonemes.json`)
///   4. HighlightingController (bridges ASR → UI)
///
/// Recording flow:
///   AudioProcessor captures mic → feeds chunks to Controller →
///   Controller sends to FallbackRecitationEngine → gets transcription →
///   matches words against expected Quran text → updates highlighting
library;

import 'dart:async';
import 'package:audio_session/audio_session.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:in_app_update/in_app_update.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:flutter_displaymode/flutter_displaymode.dart';
import 'package:quran_tarteel/quran_tarteel.dart';

import 'engine/recitation_engine.dart';
import 'core/app_state.dart';
import 'core/highlighting_controller.dart';
import 'ui/tracking_screen.dart';
import 'mushaf/mushaf_view.dart';
import 'maglis/maglis_controller.dart';
import 'maglis/maglis_core.dart';
import 'core/maglis_link_service.dart';
import 'core/app_audio_processor.dart';
import 'core/platform_utils.dart';
import 'mushaf/web/mushaf_web_storage.dart'
    if (dart.library.js_interop) 'mushaf/web/mushaf_web_storage_web.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:just_audio_media_kit/just_audio_media_kit.dart';
import 'audio/quran_audio_handler.dart';
import 'audio/quran_audio_service.dart';
import 'audio/quran_download_service.dart';
import 'ui/widgets/dialogs/dialog_service.dart';

void main() async {
  runZonedGuarded(
    () async {
      WidgetsFlutterBinding.ensureInitialized();

      // Initialize Windows audio backend as in reference app (alquranalkareem / quran_library)
      if (PlatformCapabilities.usesMediaKitAudio) {
        try {
          JustAudioMediaKit.bufferSize = 2 * 1024 * 1024;
          JustAudioMediaKit.ensureInitialized(windows: true);
        } catch (_) {}
      }

      // Initialize audio session for standard media/recitation playback (STREAM_MUSIC)
      if (PlatformCapabilities.isMobile) {
        try {
          final session = await AudioSession.instance;
          await session.configure(
            const AudioSessionConfiguration(
              avAudioSessionCategory: AVAudioSessionCategory.playback,
              avAudioSessionCategoryOptions:
                  AVAudioSessionCategoryOptions.duckOthers,
              avAudioSessionMode: AVAudioSessionMode.spokenAudio,
              androidAudioAttributes: AndroidAudioAttributes(
                contentType: AndroidAudioContentType.music,
                usage: AndroidAudioUsage.media,
              ),
              androidAudioFocusGainType: AndroidAudioFocusGainType.gain,
            ),
          );
        } catch (e) {
          if (kDebugMode) {
            debugPrint('[AudioSession] Failed to configure AudioSession: $e');
          }
        }
        unawaited(QuranAudioHandler.ensureInitialized());
      }

      unawaited(QuranDownloadService.instance.init());

      if (kReleaseMode) {
        debugPrint = (String? message, {int? wrapWidth}) {
          if (message != null) print(message);
        };
      }

      if (!PlatformCapabilities.isWeb) {
        // Transparent system bars for immersive experience
        SystemChrome.setSystemUIOverlayStyle(
          const SystemUiOverlayStyle(
            statusBarColor: Colors.transparent,
            systemNavigationBarColor: Colors.transparent,
          ),
        );
        SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
      }

      await AppState.instance.load();
      runApp(const QuranApp());
    },
    (error, stack) {
      if (kDebugMode) {
        debugPrint('[Error] Uncaught Error: $error');
      }
    },
    zoneSpecification: ZoneSpecification(
      print: (Zone self, ZoneDelegate parent, Zone zone, String line) {
        if (!kReleaseMode || kIsWeb) {
          parent.print(zone, line);
        }
      },
    ),
  );
}

/// Root widget — rebuilds MaterialApp when theme/language changes.
class QuranApp extends StatelessWidget {
  static final GlobalKey<NavigatorState> navigatorKey =
      GlobalKey<NavigatorState>();

  const QuranApp({super.key});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: AppState.instance.themeNotifier,
      builder: (context, child) {
        final ThemeColors c = AppState.instance.colors;
        final isDark = AppState.instance.isDarkMode;
        return MaterialApp(
          navigatorKey: QuranApp.navigatorKey,
          debugShowCheckedModeBanner: false,
          navigatorObservers: [AppModalRouteObserver.instance],
          title: 'Recite Quran - اتلو القران',
          theme: ThemeData(
            useMaterial3: true,
            brightness: isDark ? Brightness.dark : Brightness.light,
            scaffoldBackgroundColor: c.bg,
            colorScheme: ColorScheme(
              brightness: isDark ? Brightness.dark : Brightness.light,
              primary: c.primary,
              onPrimary: c.onPrimary,
              secondary: c.secondary,
              onSecondary: Colors.white,
              error: c.error,
              onError: Colors.white,
              surface: c.surface,
              onSurface: c.text,
              surfaceContainerHighest: c.surfaceHigh,
              outline: c.border,
            ),
            cardTheme: CardThemeData(
              color: c.surface,
              elevation: 0,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(20),
                side: BorderSide(color: c.border, width: 1),
              ),
            ),
            dialogTheme: DialogThemeData(
              backgroundColor: c.surface,
              elevation: 0,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(24),
                side: BorderSide(color: c.border, width: 1),
              ),
            ),
            fontFamily: 'cairo',
          ),
          builder: (context, child) {
            Widget appWidget = child ?? const SizedBox.shrink();
            if (kIsWeb) {
              final media = MediaQuery.of(context);
              final isWide = media.size.width > 480;
              final constrainedWidth = isWide ? 480.0 : media.size.width;

              appWidget = Scaffold(
                backgroundColor: isDark
                    ? Colors.black
                    : const Color(0xFFE5E7EB),
                body: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 480),
                    child: Container(
                      clipBehavior: Clip.antiAlias,
                      decoration: BoxDecoration(
                        color: c.bg,
                        boxShadow: isWide
                            ? [
                                BoxShadow(
                                  color: Colors.black.withValues(alpha: 0.18),
                                  blurRadius: 25,
                                  spreadRadius: 5,
                                ),
                              ]
                            : null,
                      ),
                      child: MediaQuery(
                        data: media.copyWith(
                          size: Size(constrainedWidth, media.size.height),
                        ),
                        child: appWidget,
                      ),
                    ),
                  ),
                ),
              );
            }
            return appWidget;
          },
          home: const _Orchestrator(),
        );
      },
    );
  }
}

/// The conductor — owns the ASR engine, audio processor, and controller.
/// Manages the full lifecycle of a recording session.
class _Orchestrator extends StatefulWidget {
  const _Orchestrator();
  @override
  State<_Orchestrator> createState() => _OrchestratorState();
}

class _OrchestratorState extends State<_Orchestrator>
    with WidgetsBindingObserver {
  static void _log(String tag, String message) {
    if (kDebugMode) {
      debugPrint('[$tag] $message');
    }
  }

  static bool get _supportsBackgroundPrewarm =>
      PlatformCapabilities.isMobile || PlatformCapabilities.isWindows;

  static const String _quranLabKeyMobile = String.fromEnvironment(
    'QURANLAB_KEY',
  );
  static const String _quranLabKeyDesktop = String.fromEnvironment(
    'QURANLAB_KEY_DESKTOP',
  );
  static const String _quranLabKeyWeb = String.fromEnvironment(
    'QURANLAB_KEY_WEB',
  );

  static String get _quranLabKey {
    if (PlatformCapabilities.isWindows && _quranLabKeyDesktop.isNotEmpty) {
      return _quranLabKeyDesktop;
    }
    if (PlatformCapabilities.isWeb && _quranLabKeyWeb.isNotEmpty) {
      return _quranLabKeyWeb;
    }
    return _quranLabKeyMobile;
  }

  final AppAudioProcessor _audio = AppAudioProcessor(
    onAfterStop: () {
      if (MaglisController.instance.inSession &&
          !MaglisController.instance.isLeaving) {
        MaglisPlatform.setSpeaker(true);
        unawaited(MaglisPlatform.startBackgroundCallService());
      }
    },
  );
  static const String _appVersion = String.fromEnvironment(
    'FLUTTER_BUILD_NAME',
    defaultValue: '1.2.0+24',
  );

  final QuranRepository _repo = QuranRepository();
  final EngineHealthStore _healthStore = EngineHealthStore();
  late final FallbackRecitationEngine _engine;
  final ValueNotifier<bool> _voiceSearchLoadingNotifier = ValueNotifier(false);
  final ValueNotifier<VoiceSearchResult?> _voiceSearchResultNotifier =
      ValueNotifier(null);
  StreamSubscription<bool>? _voiceSearchLoadingSub;
  StreamSubscription<VoiceSearchResult?>? _voiceSearchResultSub;
  StreamSubscription<WordMatchedEvent>? _wordEvalSub;
  StreamSubscription<AutoReanchorEvent>? _reanchorSub;
  StreamSubscription<Object>? _engineErrorSub;
  StreamSubscription<List<ConnectivityResult>>? _connectivitySub;
  bool? _lastOnline;

  HighlightingController? _ctrl;
  int? _lastAdvancedSurah;

  bool _isInit = true;
  bool _isRecording = false;
  String _initStatus = 'Starting…';
  bool _isToggling = false; // Prevents double-tap hardware crashes
  bool _isEngineLoading =
      false; // Tracks if ASR is compiling/extracting when user presses record
  bool _isCancellingEngineDownload = false;
  bool _isVoiceSearching = false;
  bool _isVoiceSearchPaused = false;
  final ValueNotifier<String> _voiceSearchAsrNotifier = ValueNotifier('');
  String get _voiceSearchAsrText => _voiceSearchAsrNotifier.value;
  StreamSubscription? _transcriptionSub;
  bool _isBackgrounded = false;
  bool _maglisPausedAutoMuted = false;
  Timer? _maglisIdleTimer;
  Timer? _enginePrewarmTimer;
  int _prewarmEpoch = 0;
  DateTime? _maglisSoloSince;
  bool _hasAttachedMaglisBroadcast = false;

  void _cancelEnginePrewarm() {
    _prewarmEpoch++;
    _enginePrewarmTimer?.cancel();
    _enginePrewarmTimer = null;
  }

  void _syncMaglisBroadcastListeners() {
    final inSession = MaglisController.instance.inSession;
    if (inSession && !_hasAttachedMaglisBroadcast && _ctrl != null) {
      _hasAttachedMaglisBroadcast = true;
      _ctrl!.addListener(_throttledBroadcastMaglisProgress);
      _ctrl!.globalRevision.addListener(_throttledBroadcastMaglisProgress);
      _ctrl!.activeAyah.addListener(_throttledBroadcastMaglisProgress);
    } else if (!inSession && _hasAttachedMaglisBroadcast) {
      _hasAttachedMaglisBroadcast = false;
      _maglisBroadcastThrottle?.cancel();
      _ctrl?.removeListener(_throttledBroadcastMaglisProgress);
      _ctrl?.globalRevision.removeListener(_throttledBroadcastMaglisProgress);
      _ctrl?.activeAyah.removeListener(_throttledBroadcastMaglisProgress);
    }
  }

  // Endpointing: VAD endpoint with silence threshold

  Future<bool> _checkHasInternet() async {
    try {
      final results = await Connectivity().checkConnectivity();
      final online = results.isNotEmpty && !results.contains(ConnectivityResult.none);
      _lastOnline = online;
      return online;
    } catch (_) {
      return true;
    }
  }

  void _onConnectivityChanged(List<ConnectivityResult> results) {
    final online =
        results.isNotEmpty && !results.contains(ConnectivityResult.none);
    final wasOffline = _lastOnline == false;
    _lastOnline = online;
    if (online &&
        !_isBackgrounded &&
        _engine.isUsingFallback &&
        (wasOffline || _healthStore.canProbeOnConnectivityRestored)) {
      unawaited(
        _engine.tryRecoverPrimaryInBackground(
          fromConnectivityRestored: _healthStore.canProbeOnConnectivityRestored,
          currentAppVersion: _appVersion,
        ),
      );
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
      healthStore: _healthStore,
      isOnlineCheck: _checkHasInternet,
      currentCoordinate: () => (
        surah: _ctrl?.targetSurah ?? AppState.instance.lastSurah,
        ayah: _ctrl?.activeAyah.value ?? AppState.instance.lastAyah,
      ),
      onEngineModeChanged: (usingFallback, reason) {
        AppState.instance.setUsingFallback(usingFallback);
        _log(
          'ASR',
          usingFallback
              ? '↪️ Switched to offline recite_quran fallback ($reason)'
              : '✅ Primary TajweedFormer engine restored',
        );
        if (mounted) setState(() {});
      },
    );
    AppState.instance.setUsingFallback(_engine.isUsingFallback);
    _engineErrorSub = _engine.onEngineError.listen((err) {
      if (!mounted) return;
      _resetActiveCaptureOnEngineError();
      if (err is TajweedError) {
        AppState.instance.showSdkErrorBanner(err);
      } else {
        AppState.instance.showEngineSetupErrorBanner();
      }
    });
    _connectivitySub =
        Connectivity().onConnectivityChanged.listen(_onConnectivityChanged);
    _voiceSearchLoadingSub = _engine.onSearchLoadingChanged.listen((loading) {
      _voiceSearchLoadingNotifier.value = loading;
    });
    _voiceSearchResultSub = _engine.onSearchResult.listen((res) {
      _voiceSearchResultNotifier.value = res;
    });
    _wordEvalSub = _engine.onWordEvaluated.listen(_onAsrWordEvaluated);
    _reanchorSub = _engine.onAutoReanchored.listen(_onAsrAutoReanchored);
    AppState.instance.tajweedConfigNotifier.addListener(_onTajweedConfigChanged);
    AppState.instance.modeNotifier.addListener(_onAppModeChanged);
    initModelDownloadTracker();
    QuranAudioService.instance.onAudioProgress =
        ({
          int? surah,
          int? ayah,
          int? wordIndex,
          required bool isPlaying,
          required bool isBuffering,
          bool? isPaused,
        }) {
          _ctrl?.applyPacket(
            HighlightPacket(
              source: HighlightSource.audio,
              surah: surah,
              ayah: ayah,
              leadWord: wordIndex,
              isAudioPlaying: isPlaying,
              isAudioBuffering: isBuffering,
              isAudioPaused: isPaused,
              updateCoordinate: isPlaying || isBuffering,
            ),
          );
        };
    QuranAudioService.instance.onPlayingChanged = _onVerseAudioPlayingChanged;
    MaglisController.instance.sessionListenable.addListener(
      _onMaglisSessionChangedForIdleTimer,
    );
    MaglisController.instance.sessionListenable.addListener(
      _syncMaglisBroadcastListeners,
    );

    MaglisController.instance.onGetSnapshotCumulativeMap = () {
      return _ctrl?.highlightStore.buildSnapshotMap() ?? {};
    };

    MaglisController.instance.onRemoteRecitationProgress = (packet) {
      if (mounted) _ctrl?.applyPacket(packet);
    };

    MaglisController.instance.onRemoteFloorClaimed = (surah, ayah) {
      if (mounted && _ctrl != null) {
        _ctrl!.setManualAyah(surah, ayah);
        _ctrl!.clearHighlightsForwardFrom(surah, ayah);
        _ctrl!.globalRevision.value++;
        _stopRecordingForRemoteClaim();
      }
    };

    MaglisController.instance.onBeforeSessionDisposed = () async {
      if (!mounted) return;
      if (_isVoiceSearching) {
        await _stopVoiceSearch();
      }
      if (_isRecording) {
        _isRecording = false;
        _isToggling = false;
        _maglisBroadcastThrottle?.cancel();
        await _audio.stop();
        _engine.flushThenReset();
        _engine.setSessionBusy(false);
        if (mounted) {
          setState(() {});
        }
      }
    };
    MaglisController.instance.onSessionEnded = () {
      _maglisPausedAutoMuted = false;
      AppState.instance.exitMaglisSession();
      if (mounted && _isRecording) {
        _stopRecordingForRemoteClaim();
      }
    };

    // Global subscription for Voice Search text and Endpoint auto-stopping
    _transcriptionSub = _engine.onTranscript.listen((res) {
      if (_isVoiceSearching && !_isVoiceSearchPaused && mounted) {
        _voiceSearchAsrNotifier.value = res.text;

        // REAL-TIME SEARCH EVALUATION
        _engine.processRealtimeSearch(res.text).then((target) {
          if (target != null) {
            _stopVoiceSearch(precalculatedTarget: target);
          } else if (res.isFinal && _isVoiceSearching) {
            final current = _engine.currentSearchResult;
            if (current == null || !current.hasCandidates) {
              _log(
                'VoiceSearch',
                'Auto-stopping on VAD endpoint (no matches found)',
              );
              _stopVoiceSearch();
            }
          }
        });
      }
    });

    _init();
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
    if (!PlatformCapabilities.isAndroid) return;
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
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.detached) {
      QuranAudioService.instance.stop();
      _cancelEnginePrewarm();
      _maglisIdleTimer?.cancel();
      _maglisIdleTimer = null;
      _maglisSoloSince = null;
      _maglisPausedAutoMuted = false;
      if (MaglisController.instance.inSession) {
        unawaited(MaglisController.instance.leaveSession());
      }
      return;
    }

    if (state == AppLifecycleState.resumed) {
      _isBackgrounded = false;
      _maglisIdleTimer?.cancel();
      _maglisIdleTimer = null;
      bool leftSoloTimeout = false;
      if (_maglisSoloSince != null) {
        final elapsed = DateTime.now().difference(_maglisSoloSince!);
        if (elapsed >= const Duration(minutes: 10) &&
            MaglisController.instance.inSession &&
            MaglisController.instance.participantCount <= 1) {
          leftSoloTimeout = true;
          _maglisPausedAutoMuted = false;
          unawaited(MaglisController.instance.leaveSession());
        }
        _maglisSoloSince = null;
      }
      if (_supportsBackgroundPrewarm &&
          (!_engine.isInitialized || _engine.isUsingFallback)) {
        _scheduleEnginePrewarm();
      }
      if (!leftSoloTimeout && MaglisController.instance.inSession) {
        if (defaultTargetPlatform == TargetPlatform.android) {
          // Restore communication audio, pre-background mic state, and peer links
          // without killing the Maglis session while foreground service is disabled.
          final shouldUnmute = _maglisPausedAutoMuted;
          _maglisPausedAutoMuted = false;
          unawaited(_restoreMaglisOnResume(unmuteMic: shouldUnmute));
        } else {
          MaglisPlatform.setSpeaker(true);
        }
      } else {
        _maglisPausedAutoMuted = false;
      }
    }

    // On Desktop (Windows, macOS, Linux) and Web, alt-tab, tab switching, and loss of focus
    // must NEVER leave the Maglis session so users can multitask while talking/listening!
    final bool isDesktopOrWeb =
        PlatformCapabilities.isWeb || PlatformCapabilities.isDesktop;

    if (state == AppLifecycleState.paused) {
      _cancelEnginePrewarm();
      if (!isDesktopOrWeb) {
        _isBackgrounded = true;
        if (MaglisController.instance.inSession) {
          if (defaultTargetPlatform == TargetPlatform.android &&
              !MaglisController.instance.isMicMuted) {
            // Mute local mic in background without killing the Maglis session
            // while FOREGROUND_SERVICE_MICROPHONE is temporarily disabled.
            _maglisPausedAutoMuted = true;
            unawaited(MaglisController.instance.setMicMuted(true));
          }
          _onMaglisSessionChangedForIdleTimer();
        }
      }
    }
  }

  Future<void> _restoreMaglisOnResume({required bool unmuteMic}) async {
    if (!MaglisController.instance.inSession) return;
    try {
      await MaglisPlatform.initAudio();
      if (unmuteMic && MaglisController.instance.inSession) {
        await MaglisController.instance.setMicMuted(false);
      }
      if (MaglisController.instance.inSession) {
        await MaglisController.instance.retryConnections();
      }
    } catch (_) {}
  }

  void _onMaglisSessionChangedForIdleTimer() {
    if (!_isBackgrounded) return;
    if (MaglisController.instance.participantCount > 1) {
      // Someone joined while we are in background: cancel idle countdown!
      _maglisIdleTimer?.cancel();
      _maglisIdleTimer = null;
      _maglisSoloSince = null;
    } else if (MaglisController.instance.inSession &&
        _maglisIdleTimer == null) {
      // Alone in room while backgrounded: start fresh 10-minute countdown
      _maglisSoloSince = DateTime.now();
      _maglisIdleTimer = Timer(const Duration(minutes: 10), () {
        if (_isBackgrounded &&
            MaglisController.instance.inSession &&
            MaglisController.instance.participantCount <= 1) {
          unawaited(MaglisController.instance.leaveSession());
        }
      });
    }
  }

  void _onTajweedConfigChanged() {
    _engine.updateTajweedConfig(AppState.instance.tajweedConfig);
    _engine.updateConfig(AppState.instance.trackerConfig);
  }

  void _onAppModeChanged() {
    final bool isTajweed = AppState.instance.currentMode == AppMode.tajweed;
    _engine.setTajweedMode(isTajweed);
    _engine.updateConfig(AppState.instance.trackerConfig);
  }

  Future<void> _syncEngineWithController({int? surah}) {
    final int targetSurah =
        surah ?? (_ctrl?.targetSurah ?? AppState.instance.lastSurah);
    final int targetAyah =
        _ctrl?.activeAyah.value ?? AppState.instance.lastAyah;
    return _engine.prepareTracker(
      surah: targetSurah,
      ayah: targetAyah,
      config: AppState.instance.trackerConfig,
      isTajweed: AppState.instance.currentMode == AppMode.tajweed,
    );
  }

  void _onAsrWordEvaluated(WordMatchedEvent e) {
    if (!mounted || _ctrl == null || e.surah <= 0 || e.ayah <= 0) return;

    final HighlightVerdict verdict = switch (e.verdict) {
      WordEvaluationVerdict.skipped => HighlightVerdict.red,
      WordEvaluationVerdict.tajweedWarning => HighlightVerdict.yellow,
      WordEvaluationVerdict.correct => HighlightVerdict.green,
    };

    final int wordCount =
        _repo.isLoaded ? _repo.getAyahWordCount(e.surah, e.ayah) : 0;
    final bool ayahCompleted =
        wordCount > 0 && e.wordInAyah >= wordCount - 1;

    final int prevSurah = _ctrl!.targetSurah;
    final int? prevAyah = _ctrl!.activeAyah.value;

    _ctrl!.applyPacket(
      HighlightPacket(
        source: HighlightSource.asr,
        surah: e.surah,
        ayah: e.ayah,
        words: [
          HighlightWordUpdate(
            wordIndex: e.wordInAyah,
            verdict: verdict,
            errors: e.tajweedErrors,
          ),
        ],
        markAyahCompleted: ayahCompleted,
        updateCoordinate: true,
      ),
    );

    if ((e.surah != prevSurah || e.ayah != prevAyah) &&
        !_ctrl!.isAudioActive &&
        !_ctrl!.isRemoteReciting) {
      AppState.instance.saveLastPosition(e.surah, e.ayah);
    }

    if (ayahCompleted &&
        _isRecording &&
        QuranMetadata.isLastAyahInSurah(e.surah, e.ayah) &&
        e.surah < QuranMetadata.maxSurah &&
        _lastAdvancedSurah != e.surah) {
      _lastAdvancedSurah = e.surah;
      unawaited(_advanceToNextSurah(e.surah + 1));
    }
  }

  void _onAsrAutoReanchored(AutoReanchorEvent e) {
    if (!mounted || _ctrl == null || e.surah <= 0 || e.ayah <= 0) return;
    _ctrl!.applyPacket(
      HighlightPacket(
        source: HighlightSource.asr,
        cursorSurah: e.surah,
        cursorAyah: e.ayah,
        leadWord: e.wordInAyah,
        updateCoordinate: true,
      ),
    );
  }

  Future<void> _advanceToNextSurah(int nextSurah) async {
    if (!mounted || _ctrl == null || !_isRecording) return;
    if (!QuranMetadata.isValidSurah(nextSurah)) return;

    await _engine.setTargetSurah(
      nextSurah,
      preserveOtherSurahStates: true,
      clearTargetSurah: false,
    );
    _engine.setTargetAyah(nextSurah, 1);

    _ctrl!.setTargetSurah(
      nextSurah,
      preserveOtherSurahStates: true,
      clearTargetSurah: false,
      notifyCoordinator: false,
    );
    _ctrl!.setManualAyah(nextSurah, 1, notifyCoordinator: false);
    MushafProvider.instance.syncPositionAndPage(nextSurah, 1);
  }

  @override
  void dispose() {
    AppState.instance.tajweedConfigNotifier
        .removeListener(_onTajweedConfigChanged);
    AppState.instance.modeNotifier.removeListener(_onAppModeChanged);
    MaglisLinkService.instance.dispose();
    MaglisController.instance.sessionListenable.removeListener(
      _onMaglisSessionChangedForIdleTimer,
    );
    MaglisController.instance.sessionListenable.removeListener(
      _syncMaglisBroadcastListeners,
    );
    _maglisIdleTimer?.cancel();
    _maglisIdleTimer = null;
    _maglisSoloSince = null;
    _cancelEnginePrewarm();
    if (MaglisController.instance.inSession) {
      unawaited(MaglisController.instance.leaveSession());
    }
    MaglisController.instance.onRemoteFloorClaimed = null;
    MaglisController.instance.onRemoteRecitationProgress = null;
    MaglisController.instance.onGetSnapshotCumulativeMap = null;
    MaglisController.instance.onBeforeSessionDisposed = null;
    MaglisController.instance.onSessionEnded = null;
    if (_hasAttachedMaglisBroadcast) {
      _hasAttachedMaglisBroadcast = false;
      _maglisBroadcastThrottle?.cancel();
      _ctrl?.removeListener(_throttledBroadcastMaglisProgress);
      _ctrl?.globalRevision.removeListener(_throttledBroadcastMaglisProgress);
      _ctrl?.activeAyah.removeListener(_throttledBroadcastMaglisProgress);
    }
    if (!PlatformCapabilities.isWeb) {
      WidgetsBinding.instance.removeObserver(this);
    }
    QuranAudioService.instance.onAudioProgress = null;
    QuranAudioService.instance.onPlayingChanged = null;
    QuranAudioService.instance.stop();
    _voiceSearchLoadingSub?.cancel();
    _voiceSearchResultSub?.cancel();
    _wordEvalSub?.cancel();
    _reanchorSub?.cancel();
    _engineErrorSub?.cancel();
    _connectivitySub?.cancel();
    _voiceSearchLoadingNotifier.dispose();
    _voiceSearchResultNotifier.dispose();
    _transcriptionSub?.cancel();
    _audio.dispose();
    _ctrl?.dispose();
    _engine.destroy();
    _voiceSearchAsrNotifier.dispose();
    super.dispose();
  }

  /// Sequential initialization pipeline in the background.
  /// Does not block the splash screen for the heavy model extraction.
  Future<void> _init() async {
    try {
      // ASR engine initialization is deferred until cached pre-warm or user action
      // so silent Mushaf reading stays instant without forcing a first-run download.
      if (mounted) setState(() => _initStatus = 'Loading Quran database…');
      MushafProvider.instance.preloadData();
      final initialSurah = AppState.instance.lastSurah;
      final initialAyah = AppState.instance.lastAyah;

      _ctrl = HighlightingController(
        initialSurah: initialSurah,
        initialAyah: initialAyah,
      );
      _ctrl!.onCoordinateSelected = (
        surah,
        ayah, {
        bool preserveOtherSurahStates = false,
        bool clearTargetSurah = true,
      }) {
        unawaited(
          _engine
              .setTargetSurah(
                surah,
                preserveOtherSurahStates: preserveOtherSurahStates,
                clearTargetSurah: clearTargetSurah,
              )
              .then((_) {
                if (ayah != null) {
                  _engine.setTargetAyah(surah, ayah);
                }
              }),
        );
        AppState.instance.saveLastPosition(surah, ayah ?? 1);
      };
      _syncMaglisBroadcastListeners();
      if (!_repo.isLoaded) {
        unawaited(_repo.loadAsset());
      }
      await _healthStore.load(currentAppVersion: _appVersion);
      if (_engine.isPrimaryConfigured &&
          !_healthStore.isInCooldown &&
          !_healthStore.isDownloadDeferred) {
        unawaited(_syncEngineWithController(surah: initialSurah));
      }

      if (mounted) setState(() => _isInit = false);
      MaglisLinkService.instance.isAppReady = true;

      // Silently pre-warm the SDK model only if it is already cached on device.
      if (_supportsBackgroundPrewarm) {
        _scheduleEnginePrewarm();
      }

      WidgetsBinding.instance.addPostFrameCallback((_) async {
        if (!mounted) return;
        if (MaglisLinkService.instance.hasPendingRoomCode) {
          MaglisLinkService.instance.consumePendingIfAny(context);
          return;
        }

        if (PlatformCapabilities.isWeb)
          return; // Zero intro / popup interruptions on Web
        final prefs = await SharedPreferences.getInstance();
        final hasChosenTheme = prefs.getBool('has_chosen_theme') ?? false;
        if (!hasChosenTheme && mounted) {
          await DialogService.showThemeSelection(
            context,
            onThemeSelected: () {
              prefs.setBool('has_chosen_theme', true);
              Navigator.of(context).pop();
            },
          );
          if (mounted) {
            await Future<void>.delayed(const Duration(milliseconds: 250));
            await _checkAndShowAppGuide();
          }
        } else {
          await _checkAndShowAppGuide();
        }
      });
    } catch (e) {
      _log('INIT', '❌ Error: $e');
      if (mounted) setState(() => _initStatus = 'Error: $e');
    }
  }

  Future<void> _checkAndShowAppGuide() async {
    final prefs = await SharedPreferences.getInstance();
    final hasSeen = prefs.getBool('has_seen_app_guide_v1') ?? false;
    if (!hasSeen && mounted) {
      DialogService.showAppGuide(context);
    }
  }

  /// Silently pre-warms whichever ASR engine should serve the next tap
  /// (Primary when healthy & cached; Fallback when Primary is in cooldown or
  /// offline), and opportunistically probes Primary recovery when on Fallback.
  void _scheduleEnginePrewarm() {
    if (!_supportsBackgroundPrewarm) return;
    if (_engine.isInitialized && !_engine.isUsingFallback) return;
    final int epoch = ++_prewarmEpoch;
    _enginePrewarmTimer?.cancel();
    _enginePrewarmTimer = null;
    unawaited(_waitAndArmEnginePrewarm(epoch));
  }

  Future<void> _waitAndArmEnginePrewarm(int epoch) async {
    if (AppState.instance.isMushafMode && !MushafProvider.instance.isReady) {
      await MushafProvider.instance.loadData();
    }
    if (!mounted || _isBackgrounded || epoch != _prewarmEpoch) {
      return;
    }

    _enginePrewarmTimer = Timer(const Duration(milliseconds: 1500), () {
      _enginePrewarmTimer = null;
      if (!mounted || _isBackgrounded || epoch != _prewarmEpoch) {
        return;
      }
      if (_engine.isUsingFallback) {
        _log('ASR', '🔄 Checking Primary SDK recovery in background...');
        unawaited(
          _engine.tryRecoverPrimaryInBackground(
            currentAppVersion: _appVersion,
          ),
        );
        return;
      }
      if (_engine.isInitialized) return;
      _log('ASR', '⚡ Background pre-warming active ASR engine...');
      unawaited(
        _engine
            .warmUpInBackground(currentAppVersion: _appVersion)
            .then(
              (_) => _syncEngineWithController(
                surah: AppState.instance.lastSurah,
              ),
            )
            .catchError((Object e) {
              _log(
                'ASR',
                '⚠️ Background ASR pre-warm safely handled error: $e',
              );
            }),
      );
    });
  }

  /// Ensures the active ASR engine (Primary or seamless offline Fallback) and
  /// reference metadata are ready before capture.
  Future<bool> _confirmPrimaryModelDownload() async {
    if (mounted) setState(() => _isEngineLoading = false);
    if (!mounted) return false;
    final accepted = await DialogService.showModelDownload(context);
    if (accepted && mounted) {
      setState(() => _isEngineLoading = true);
    }
    return accepted;
  }

  Future<bool> _ensureEngineReady() async {
    _cancelEnginePrewarm();
    bool startedDownloadProgress = false;
    void handleDownloadProgress(int done, int total) {
      if (done <= 0 && total <= 0) return;
      if (!startedDownloadProgress && done > 0) {
        startedDownloadProgress = true;
        AppState.instance.startModelDownload();
      }
      AppState.instance.updateModelDownloadProgress(
        isDownloading: true,
        progress: total > 0 ? (done / total).clamp(0.0, 1.0) : null,
        loadedBytes: done,
        totalBytes: total,
      );
    }

    if (!_engine.isInitialized) {
      if (mounted) {
        setState(() => _isEngineLoading = true);
      }
      try {
        final ready = await _engine.prepareForCapture(
          currentAppVersion: _appVersion,
          confirmModelDownload: _confirmPrimaryModelDownload,
          onDownloadProgress: handleDownloadProgress,
        );
        AppState.instance.resetModelDownload();
        if (!ready) return false;
      } on TajweedError catch (e, stack) {
        _log(
          'SDK',
          '❌ Quran Lab SDK initialization failed (${e.code}): ${e.message} | fix: ${e.fix}\n$stack',
        );
        AppState.instance.resetModelDownload();
        AppState.instance.showSdkErrorBanner(e);
        return false;
      } catch (e, stack) {
        _log('SDK', '❌ Engine initialization failed: $e\n$stack');
        AppState.instance.resetModelDownload();
        AppState.instance.showEngineSetupErrorBanner();
        return false;
      } finally {
        if (mounted) {
          setState(() => _isEngineLoading = false);
        }
        _isCancellingEngineDownload = false;
      }
    } else {
      bool upgraded = false;
      if (!PlatformCapabilities.isWeb && _engine.isUsingFallback) {
        try {
          upgraded = await _engine.offerUncachedPrimaryUpgradeIfEligible(
            currentAppVersion: _appVersion,
            confirmModelDownload: _confirmPrimaryModelDownload,
            onDownloadProgress: handleDownloadProgress,
          );
        } finally {
          AppState.instance.resetModelDownload();
          if (_isEngineLoading && mounted) {
            setState(() => _isEngineLoading = false);
          }
        }
      }
      if (!upgraded && _engine.shouldCheckPrimaryInForeground) {
        unawaited(
          _engine.tryRecoverPrimaryInBackground(
            currentAppVersion: _appVersion,
          ),
        );
      }
    }

    final int targetSurah = (_ctrl?.targetSurah ?? 0) > 0
        ? _ctrl!.targetSurah
        : AppState.instance.lastSurah;
    await _syncEngineWithController(surah: targetSurah);
    return _engine.isInitialized;
  }

  Future<bool> _ensureMicPermission(PermissionReason reason) async {
    if (!PlatformCapabilities.isMobile) {
      final granted = await _audio.hasPermission();
      if (!granted && mounted) {
        DialogService.showPermission(context, reason: reason);
      }
      return granted;
    }
    final status = await Permission.microphone.status;
    if (status.isGranted) return true;

    final request = await Permission.microphone.request();
    if (request.isGranted) return true;

    if (mounted) {
      DialogService.showPermission(context, reason: reason);
    }
    return false;
  }

  void _resetActiveCaptureOnEngineError() {
    final wasRecording = _isRecording;
    final wasVoiceSearching = _isVoiceSearching;
    if (!wasRecording && !wasVoiceSearching && !_engine.isSessionBusy) {
      return;
    }
    _maglisBroadcastThrottle?.cancel();
    _isVoiceSearchPaused = false;
    unawaited(_audio.stop().catchError((_) {}));
    if (wasVoiceSearching) {
      _engine.clearSearch();
    }
    _engine.setSessionBusy(false);
    if (wasRecording && MaglisController.instance.inSession) {
      unawaited(
        MaglisController.instance.releaseFloor(
          page: AppState.instance.currentMushafPage.value,
          surah: _ctrl?.targetSurah ?? AppState.instance.lastSurah,
          ayah: _ctrl?.activeAyah.value ?? AppState.instance.lastAyah,
        ),
      );
      MaglisPlatform.setSpeaker(true);
    }
    if (mounted && (_isRecording || _isVoiceSearching)) {
      setState(() {
        _isRecording = false;
        _isVoiceSearching = false;
      });
    }
  }

  Future<void> _startAudioRecordingStream() async {
    try {
      await _audio.start(
        inMaglisSession: MaglisController.instance.inSession,
        onChunk: (chunk, isFinal) {
          // Software mute: drop mic frames while verse audio is playing or recording is inactive
          // so the AI model never hears the phone speaker or accepts input!
          if (QuranAudioService.instance.isPlaying || !_isRecording) return;
          _engine.transcribe(chunk, isFinal: isFinal);
        },
      );
    } catch (e) {
      _log('AUDIO', '❌ ERROR: $e');
      _engine.setSessionBusy(false);
      if (mounted) {
        setState(() => _isRecording = false);
        AppState.instance.showMicErrorBanner();
      }
    }
  }

  void _onVerseAudioPlayingChanged(bool isAudio) {
    if (_isRecording) {
      if (isAudio) {
        // While verse audio is playing on Android, release the hardware mic
        // so playback doesn't conflict with capture or get invalidated by Android OS.
        if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
          _audio.stop().catchError((_) {});
        }
      } else {
        // Verse audio has stopped:
        _audio.clearBuffer();
        _engine.resetBuffer();
        // On Android, seamlessly re-open the mic stream so recitation works immediately!
        if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
          _startAudioRecordingStream();
        }
      }
    }
  }

  /// Toggles recording on/off with hardware-safe locking.
  Future<void> _toggleRecord() async {
    if (_isEngineLoading) {
      if (_isCancellingEngineDownload) return;
      _isCancellingEngineDownload = true;
      AppState.instance.resetModelDownload();
      unawaited(
        _engine.cancelDownloadAndUseFallback().whenComplete(() {
          _isCancellingEngineDownload = false;
        }),
      );
      return;
    }
    if (_isToggling) return;
    _isToggling = true;

    try {
      if (_isRecording) {
        _lastAdvancedSurah = null;
        _maglisBroadcastThrottle?.cancel();
        await _audio.stop();
        _engine.flushThenReset();
        _engine.setSessionBusy(false);
        if (MaglisController.instance.inSession) {
          _broadcastMaglisProgress();
          unawaited(
            MaglisController.instance.releaseFloor(
              page: AppState.instance.currentMushafPage.value,
              surah: _ctrl?.targetSurah ?? AppState.instance.lastSurah,
              ayah: _ctrl?.activeAyah.value ?? AppState.instance.lastAyah,
            ),
          );
          MaglisPlatform.setSpeaker(true);
        }
        // Screen remains awake continuously
        if (mounted) {
          setState(() {
            _isRecording = false;
          });
        }
      } else {
        if (!await _ensureMicPermission(PermissionReason.tracking)) {
          _isToggling = false;
          return;
        }

        // Ensure engine is ready
        if (!await _ensureEngineReady()) {
          _isToggling = false;
          return;
        }

        QuranAudioService.instance.stop();
        _engine.resetBuffer();

        if (_ctrl != null) {
          final int currentPage = AppState.instance.currentMushafPage.value;
          final int? activeAyah = _ctrl!.activeAyah.value;
          final int activeSurah = _ctrl!.targetSurah != 0
              ? _ctrl!.targetSurah
              : AppState.instance.lastSurah;

          int selectedSurah = QuranMetadata.isValidSurah(activeSurah)
              ? activeSurah
              : 1;
          int selectedAyah = (activeAyah != null && activeAyah > 0)
              ? activeAyah
              : AppState.instance.lastAyah;

          if (AppState.instance.isMushafMode) {
            // In a Maglis session, if another peer was reciting or an active verse was established,
            // maintain that exact verse instead of falling back to the first ayah on the page!
            final maglis = MaglisController.instance;
            if (maglis.inSession &&
                maglis.remoteAyah > 0 &&
                (maglis.isRemoteReciting || activeAyah == null) &&
                MushafProvider.instance.isAyahOnPage(
                  pageNumber: currentPage,
                  surah: maglis.remoteSurah,
                  ayah: maglis.remoteAyah,
                )) {
              selectedSurah = maglis.remoteSurah;
              selectedAyah = maglis.remoteAyah;
            } else if (activeAyah == null ||
                !MushafProvider.instance.isAyahOnPage(
                  pageNumber: currentPage,
                  surah: selectedSurah,
                  ayah: activeAyah,
                )) {
              final firstOnPage = MushafProvider.instance.getFirstAyahOnPage(
                currentPage,
              );
              if (firstOnPage != null) {
                selectedSurah = firstOnPage.$1;
                selectedAyah = firstOnPage.$2;
              } else {
                selectedAyah = 1;
              }
            } else {
              selectedAyah = activeAyah;
            }
          } else {
            // In Verse List mode:
            // Verses are chosen manually in the active surah. Do not reset to first ayah of Mushaf page!
            selectedSurah = QuranMetadata.isValidSurah(_ctrl!.targetSurah)
                ? _ctrl!.targetSurah
                : AppState.instance.lastSurah;
            selectedAyah = (activeAyah != null && activeAyah > 0)
                ? activeAyah
                : (AppState.instance.lastAyah > 0
                      ? AppState.instance.lastAyah
                      : 1);
          }

          if (_ctrl!.targetSurah != selectedSurah) {
            _ctrl!.setTargetSurah(
              selectedSurah,
              preserveOtherSurahStates: true,
              clearTargetSurah: false,
            );
          }
          _ctrl!.setManualAyah(selectedSurah, selectedAyah);
          final mappedPage = MushafProvider.instance.syncPositionAndPage(
            selectedSurah,
            selectedAyah,
          );

          // Only clear highlighting when the reciter presses the record button:
          // The current verse and any verse coming after it clears its coloring/highlighting
          // so it can be recolored by the new record. Verses before are strictly preserved.
          _ctrl!.clearHighlightsForwardFrom(selectedSurah, selectedAyah);
          MaglisController.instance.resetBroadcastCursor();

          _lastProcessedAyah = null;
          _lastProcessedSurah = null;
          _lastAdvancedSurah = null;

          _ctrl!.globalRevision.value++;

          _ctrl!.setRemoteReciting(false);
          _engine.resumeTracking(selectedSurah, selectedAyah);
          if (MaglisController.instance.inSession) {
            unawaited(
              MaglisController.instance.claimFloor(
                page: mappedPage ?? currentPage,
                surah: selectedSurah,
                ayah: selectedAyah,
                activeWord: 0,
              ),
            );
          }
          _engine.setSessionBusy(true);
          if (mounted) setState(() => _isRecording = true);
          _broadcastMaglisProgress();
          await _startAudioRecordingStream();
        }
      }
    } catch (e) {
      _log('RECORD', '❌ ERROR: $e');
      _engine.setSessionBusy(false);
      if (mounted)
        setState(() {
          _isRecording = false;
        });
    } finally {
      _isToggling = false;
    }
  }

  void _stopRecordingForRemoteClaim() {
    if (!_isRecording) return;
    _isRecording = false;
    _isToggling = false;
    _maglisBroadcastThrottle?.cancel();
    _audio.stop();
    _engine.flushThenReset();
    _engine.setSessionBusy(false);
    // Screen remains awake continuously
    if (mounted) {
      setState(() {});
    }
    if (MaglisController.instance.inSession &&
        !MaglisController.instance.isLeaving) {
      MaglisPlatform.setSpeaker(true);
    }
    AppState.instance.showBanner(
      AppBannerInfo(
        id: 'maglis_reciter_changed',
        messageAr: 'انتقلت التلاوة للمشارك الآخر • استمع وتابع معه',
        messageEn: 'Recitation passed to peer • Listen and follow along',
        icon: Icons.record_voice_over_rounded,
        customDuration: const Duration(seconds: 3),
      ),
    );
  }

  Timer? _maglisBroadcastThrottle;
  int? _lastProcessedAyah;
  int? _lastProcessedSurah;

  void _throttledBroadcastMaglisProgress() {
    if (!MaglisController.instance.isLocalReciting || !_isRecording) return;
    final int? currentAyah = _ctrl?.activeAyah.value;
    // When ayah transitions or finishes, broadcast immediately to flush completed words without throttle lag
    if (currentAyah != null && currentAyah != _lastProcessedAyah) {
      _maglisBroadcastThrottle?.cancel();
      _broadcastMaglisProgress();
      return;
    }
    if (_maglisBroadcastThrottle?.isActive ?? false) return;
    _maglisBroadcastThrottle = Timer(const Duration(milliseconds: 35), () {
      _broadcastMaglisProgress();
    });
  }

  void _broadcastMaglisProgress() {
    final maglis = MaglisController.instance;
    if (!maglis.isLocalReciting || !_isRecording || _ctrl == null) return;

    final int targetSurah = _ctrl!.targetSurah;
    final int? activeAyah = _ctrl!.activeAyah.value;
    if (activeAyah == null) return;

    final int currentPage = AppState.instance.currentMushafPage.value;
    final int page =
        MushafProvider.instance.getPageForAyah(targetSurah, activeAyah) ??
        currentPage;

    // If activeAyah just advanced, ensure the previous ayah's final word is flushed preserving exact errors
    if (_lastProcessedAyah != null &&
        (_lastProcessedAyah != activeAyah ||
            _lastProcessedSurah != targetSurah) &&
        _repo.isLoaded) {
      final prevAyah = _lastProcessedAyah!;
      final prevSurah = _lastProcessedSurah!;
      final prevVerse = _repo.getVerse(prevSurah, prevAyah);
      final prevWordCount = prevVerse.wordCount;
      final prevClassification = _ctrl!.extractAyahWordClassification(
        prevSurah,
        prevAyah,
        prevWordCount,
      );

      if (prevClassification.greenWords.isNotEmpty ||
          prevClassification.yellowWords.isNotEmpty ||
          prevClassification.redWords.isNotEmpty) {
        final prevPage =
            MushafProvider.instance.getPageForAyah(prevSurah, prevAyah) ?? page;
        maglis.broadcastRecitation(
          page: prevPage,
          surah: prevSurah,
          ayah: prevAyah,
          activeWord: null,
          greenWords: prevClassification.greenWords,
          yellowWords: prevClassification.yellowWords,
          redWords: prevClassification.redWords,
          errors: prevClassification.wordErrors,
        );
      }
    }
    _lastProcessedAyah = activeAyah;
    _lastProcessedSurah = targetSurah;

    // Scan canonical verse words directly from loaded repository (never depends on GPU page cache)
    final wordCount = _repo.isLoaded
        ? _repo.getVerse(targetSurah, activeAyah).wordCount
        : 0;

    final classification = _ctrl!.extractAyahWordClassification(
      targetSurah,
      activeAyah,
      wordCount,
    );

    final activeWord = _ctrl!.getLeadWordIndex(
      surah: targetSurah,
      ayah: activeAyah,
      totalWords: wordCount,
      isRecording: true,
    );

    maglis.broadcastRecitation(
      page: page,
      surah: targetSurah,
      ayah: activeAyah,
      activeWord: activeWord,
      greenWords: classification.greenWords,
      yellowWords: classification.yellowWords,
      redWords: classification.redWords,
      errors: classification.wordErrors,
    );
  }

  /// Toggles global voice search across the Quran
  Future<void> _toggleVoiceSearch() async {
    QuranAudioService.instance.stop();
    if (_isToggling) return;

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
    QuranAudioService.instance.stop();
    if (_isVoiceSearching || _isToggling) return;
    _isToggling = true;

    try {
      if (!await _ensureMicPermission(PermissionReason.voiceSearch)) {
        _isToggling = false;
        return;
      }

      if (!await _ensureEngineReady()) {
        _isToggling = false;
        return;
      }

      // Suspend highlighting tracking while voice search uses the engine buffer.
      _engine.finalize();

      // SHOW UI IMMEDIATELY!
      _engine.setSessionBusy(true);
      if (mounted) {
        setState(() {
          _isVoiceSearching = true;
        });
      }
      _voiceSearchAsrNotifier.value = '';

      await _engine.startSearch();
      _engine.resetBuffer();

      _isVoiceSearchPaused = false;
      _audio
          .start(
            onChunk: (chunk, isFinal) {
              if (!_isVoiceSearchPaused) {
                _engine.transcribe(chunk, isFinal: isFinal);
              }
            },
          )
          .catchError((e) {
            _log('AUDIO', '❌ ERROR in Voice Search: $e');
            _engine.setSessionBusy(false);
            _engine.clearSearch();
            if (mounted) {
              setState(() => _isVoiceSearching = false);
              AppState.instance.showMicErrorBanner();
            }
          });
    } catch (e) {
      _log('VOICE_SEARCH', '❌ START ERROR: $e');
      _engine.setSessionBusy(false);
      if (mounted) setState(() => _isVoiceSearching = false);
    } finally {
      _isToggling = false;
    }
  }

  Future<void> _stopVoiceSearch({
    ({int surah, int ayah})? precalculatedTarget,
  }) async {
    if (!_isVoiceSearching || _isToggling) return;
    _isToggling = true;
    _isVoiceSearchPaused = false;

    try {
      await _audio.stop();
      _engine.resetBuffer();
      // Screen remains awake continuously

      if (mounted) {
        setState(() {
          _isVoiceSearching = false;
        });
      }

      ({int surah, int ayah})? target = precalculatedTarget;
      if (target == null) {
        target = await _engine.stopSearch(_voiceSearchAsrText);
      }
      _engine.clearSearch();
      if (target != null && _ctrl != null) {
        _ctrl!.setTargetSurah(
          target.surah,
          preserveOtherSurahStates: true,
          clearTargetSurah: false,
        );
        _ctrl!.setManualAyah(target.surah, target.ayah);
        MushafProvider.instance.syncPositionAndPage(target.surah, target.ayah);
      } else {
        // Fallback: resume previous state if no Ayah was found
        _engine.resumeTracking(
          _ctrl?.targetSurah ?? AppState.instance.lastSurah,
          _ctrl?.activeAyah.value ?? AppState.instance.lastAyah,
        );

        AppState.instance.showAyahNotFoundBanner();
      }
    } catch (e) {
      _log('VOICE_SEARCH', '❌ STOP ERROR: $e');
    } finally {
      _engine.setSessionBusy(false);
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

  /// Warm, elegant splash screen with Quran ayah.
  Widget _loadingScreen() {
    final ThemeColors c = AppState.instance.colors;
    if (kIsWeb) {
      return Scaffold(backgroundColor: c.bg, body: const SizedBox.expand());
    }
    return Scaffold(
      backgroundColor: c.bg,
      body: Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Spacer(flex: 3),

            // ── Decorative top line ──
            Container(
              width: 60,
              height: 1.5,
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: [
                    Colors.transparent,
                    c.gold.withValues(alpha: 0.4),
                    Colors.transparent,
                  ],
                ),
              ),
            ),
            const SizedBox(height: 24),

            // ── Quran Ayah ──
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  'وَلَقَدْ يَسَّرْنَا الْقُرْآنَ لِلذِّكْرِ فَهَلْ مِن مُّدَّكِرٍ',
                  style: TextStyle(
                    color: c.text.withValues(alpha: 0.7),
                    fontSize: 24,
                  ),
                  textAlign: TextAlign.center,
                  textDirection: TextDirection.rtl,
                ),
              ),
            ),

            const SizedBox(height: 24),

            // ── Decorative bottom line ──
            Container(
              width: 60,
              height: 1.5,
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: [
                    Colors.transparent,
                    c.gold.withValues(alpha: 0.4),
                    Colors.transparent,
                  ],
                ),
              ),
            ),

            const Spacer(flex: 2),

            // ── Loading indicator ──
            SizedBox(
              width: 22,
              height: 22,
              child: CircularProgressIndicator(
                strokeWidth: 1.5,
                valueColor: AlwaysStoppedAnimation(
                  c.gold.withValues(alpha: 0.5),
                ),
              ),
            ),
            const SizedBox(height: 12),
            Text(
              _initStatus,
              style: TextStyle(
                color: c.muted.withValues(alpha: 0.5),
                fontSize: 12,
              ),
            ),
            const Spacer(flex: 1),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_isInit) return _loadingScreen();
    return TrackingScreen(
      controller: _ctrl!,
      repository: _repo,
      sharing: _engine.sharing,
      isRecording: _isRecording,
      isLoadingEngine: _isEngineLoading,
      isVoiceSearching: _isVoiceSearching,
      voiceSearchText: _voiceSearchAsrText,
      voiceSearchTextNotifier: _voiceSearchAsrNotifier,
      voiceSearchResultNotifier: _voiceSearchResultNotifier,
      onToggleRecord: _toggleRecord,
      onVoiceSearchToggle: _toggleVoiceSearch,
      isVoiceSearchLoading: _voiceSearchLoadingNotifier,
      onVoiceSearchHoldChanged: _onVoiceSearchHoldChanged,
      onSelectVoiceCandidate: (surah, ayah) {
        _stopVoiceSearch(precalculatedTarget: (surah: surah, ayah: ayah));
      },
      onClearBuffer: () {
        _engine.resetBuffer();
        _audio.clearBuffer();
      },
    );
  }
}
