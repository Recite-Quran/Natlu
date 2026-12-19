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
import 'ui/design/ui_style.dart';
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
          themeAnimationDuration: const Duration(milliseconds: 320),
          themeAnimationCurve: Curves.easeOutCubic,
          theme: ThemeData(
            useMaterial3: true,
            brightness: isDark ? Brightness.dark : Brightness.light,
            scaffoldBackgroundColor: c.bg,
            fontFamily: 'almarai',
            hoverColor: c.primary.withValues(alpha: 0.05),
            focusColor: c.primary.withValues(alpha: 0.08),
            splashColor: c.primary.withValues(alpha: 0.10),
            highlightColor: c.primary.withValues(alpha: 0.08),
            textSelectionTheme: TextSelectionThemeData(
              cursorColor: c.primary,
              selectionColor: c.primary.withValues(alpha: 0.25),
              selectionHandleColor: c.primary,
            ),
            colorScheme: ColorScheme(
              brightness: isDark ? Brightness.dark : Brightness.light,
              primary: c.primary,
              onPrimary: c.onPrimary,
              secondary: c.primary,
              onSecondary: c.onPrimary,
              error: c.error,
              onError: Colors.white,
              surface: c.surface,
              onSurface: c.text,
              surfaceContainerHighest: c.surfaceHigh,
              outline: c.border,
              outlineVariant: c.border.withValues(alpha: 0.6),
              onSurfaceVariant: c.textSecondary,
            ),
            appBarTheme: AppBarTheme(
              backgroundColor: c.bg,
              foregroundColor: c.text,
              surfaceTintColor: Colors.transparent,
              elevation: 0,
              scrolledUnderElevation: 0,
              centerTitle: false,
              titleTextStyle: TextStyle(
                fontFamily: 'almarai',
                fontSize: 19,
                fontWeight: FontWeight.w700,
                color: c.text,
              ),
              iconTheme: IconThemeData(color: c.text),
            ),
            cardTheme: CardThemeData(
              color: c.surface,
              elevation: 0,
              margin: EdgeInsets.zero,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(18),
                side: BorderSide(color: c.border, width: 1),
              ),
            ),
            dialogTheme: DialogThemeData(
              backgroundColor: c.surface,
              elevation: 0,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(24),
              ),
            ),
            bottomSheetTheme: BottomSheetThemeData(
              backgroundColor: c.surface,
              modalBackgroundColor: c.surface,
              elevation: 0,
              modalElevation: 0,
              dragHandleColor: c.muted.withValues(alpha: 0.35),
              dragHandleSize: const Size(36, 4),
              shape: const RoundedRectangleBorder(
                borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
              ),
            ),
            dividerTheme: DividerThemeData(
              color: c.border.withValues(alpha: 0.7),
              thickness: 0.8,
              space: 1,
            ),
            inputDecorationTheme: InputDecorationTheme(
              filled: true,
              fillColor: c.surfaceHigh,
              hintStyle: TextStyle(
                fontFamily: 'cairo',
                fontSize: 13.5,
                fontWeight: FontWeight.w500,
                color: c.muted,
              ),
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(14),
                borderSide: BorderSide.none,
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(14),
                borderSide: BorderSide.none,
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(14),
                borderSide: BorderSide(color: c.primary, width: 1.6),
              ),
              prefixIconColor: c.muted,
              suffixIconColor: c.muted,
            ),
            filledButtonTheme: FilledButtonThemeData(
              style: FilledButton.styleFrom(
                backgroundColor: c.primary,
                foregroundColor: c.onPrimary,
                elevation: 0,
                minimumSize: const Size(0, 50),
                padding:
                    const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                textStyle: const TextStyle(
                  fontFamily: 'almarai',
                  fontSize: 14.5,
                  fontWeight: FontWeight.w700,
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                ),
              ),
            ),
            elevatedButtonTheme: ElevatedButtonThemeData(
              style: ElevatedButton.styleFrom(
                backgroundColor: c.primary,
                foregroundColor: c.onPrimary,
                elevation: 0,
                shadowColor: Colors.transparent,
                minimumSize: const Size(0, 50),
                padding:
                    const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                textStyle: const TextStyle(
                  fontFamily: 'almarai',
                  fontSize: 14.5,
                  fontWeight: FontWeight.w700,
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                ),
              ),
            ),
            textButtonTheme: TextButtonThemeData(
              style: TextButton.styleFrom(
                foregroundColor: c.primary,
                minimumSize: const Size(0, 44),
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                textStyle: const TextStyle(
                  fontFamily: 'almarai',
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
            ),
            outlinedButtonTheme: OutlinedButtonThemeData(
              style: OutlinedButton.styleFrom(
                foregroundColor: c.text,
                minimumSize: const Size(0, 50),
                padding:
                    const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
                side: BorderSide(color: c.border, width: 1),
                textStyle: const TextStyle(
                  fontFamily: 'almarai',
                  fontSize: 14.5,
                  fontWeight: FontWeight.w700,
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                ),
              ),
            ),
            iconButtonTheme: IconButtonThemeData(
              style: IconButton.styleFrom(
                foregroundColor: c.textSecondary,
                highlightColor: c.primary.withValues(alpha: 0.10),
              ),
            ),
            chipTheme: ChipThemeData(
              backgroundColor: c.surfaceHigh,
              selectedColor: c.primary.withValues(alpha: 0.16),
              labelStyle: TextStyle(
                fontFamily: 'almarai',
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: c.textSecondary,
              ),
              side: BorderSide.none,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(999),
              ),
              showCheckmark: false,
            ),
            snackBarTheme: SnackBarThemeData(
              behavior: SnackBarBehavior.floating,
              backgroundColor: isDark ? c.surfaceVariant : c.text,
              elevation: 0,
              contentTextStyle: TextStyle(
                fontFamily: 'cairo',
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: isDark ? c.text : Colors.white,
              ),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
              ),
            ),
            progressIndicatorTheme: ProgressIndicatorThemeData(
              color: c.primary,
              linearTrackColor: c.primary.withValues(alpha: 0.14),
              circularTrackColor: c.primary.withValues(alpha: 0.14),
            ),
            switchTheme: SwitchThemeData(
              thumbColor: WidgetStateProperty.resolveWith(
                (states) => states.contains(WidgetState.selected)
                    ? c.onPrimary
                    : c.muted,
              ),
              trackColor: WidgetStateProperty.resolveWith(
                (states) => states.contains(WidgetState.selected)
                    ? c.primary
                    : c.surfaceVariant,
              ),
              trackOutlineColor: WidgetStateProperty.resolveWith(
                (states) => states.contains(WidgetState.selected)
                    ? Colors.transparent
                    : c.border,
              ),
            ),
            sliderTheme: SliderThemeData(
              activeTrackColor: c.primary,
              inactiveTrackColor: c.primary.withValues(alpha: 0.16),
              thumbColor: c.primary,
              overlayColor: c.primary.withValues(alpha: 0.14),
              trackHeight: 4,
            ),
            scrollbarTheme: ScrollbarThemeData(
              thumbColor:
                  WidgetStateProperty.all(c.muted.withValues(alpha: 0.30)),
              radius: const Radius.circular(999),
              thickness: WidgetStateProperty.all(4),
            ),
            listTileTheme: ListTileThemeData(
              iconColor: c.textSecondary,
              textColor: c.text,
              titleTextStyle: TextStyle(
                fontFamily: 'almarai',
                fontSize: 15,
                fontWeight: FontWeight.w700,
                color: c.text,
              ),
              subtitleTextStyle: TextStyle(
                fontFamily: 'cairo',
                fontSize: 12.5,
                fontWeight: FontWeight.w500,
                color: c.muted,
              ),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
              ),
            ),
            pageTransitionsTheme: const PageTransitionsTheme(
              builders: {
                TargetPlatform.android: SoftSlidePageTransitionsBuilder(),
                TargetPlatform.fuchsia: SoftSlidePageTransitionsBuilder(),
                TargetPlatform.linux: SoftSlidePageTransitionsBuilder(),
                TargetPlatform.windows: SoftSlidePageTransitionsBuilder(),
                TargetPlatform.macOS: SoftSlidePageTransitionsBuilder(),
                TargetPlatform.iOS: SoftSlidePageTransitionsBuilder(),
              },
            ),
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
                    : Color.lerp(c.bg, Colors.black, 0.08)!,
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

  static const String _quranLabKeyMobile = String.fromEnvironment(
    'QURANLAB_KEY',
  );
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
  StreamSubscription<PageAnchorEvent>? _pageAnchorSub;
  StreamSubscription<Object>? _engineErrorSub;

  HighlightingController? _ctrl;
  int? _lastAdvancedSurah;
  bool _clearOnFirstPageAnchor = false;

  bool _isInit = true;
  bool _isRecording = false;
  String _initStatus = 'Starting…';
  bool _isToggling = false; // Prevents double-tap hardware crashes
  bool _isStartingRecording = false;
  bool _recordCancelRequested = false;
  bool _isEngineLoading =
      false; // Tracks if ASR is compiling/extracting when user presses record
  bool _isCancellingEngineDownload = false;

  /// Startup warm-up in flight. Record presses join it instead of racing it
  /// with a second client/storage probe; on web every duplicate probe can
  /// re-fetch the hosted SDK loader.
  Future<void>? _engineWarmUp;
  bool _isEngineWarmUpRunning = false;
  bool _isVoiceSearching = false;
  bool _isVoiceSearchPaused = false;
  bool _voiceSearchCancelRequested = false;
  final ValueNotifier<String> _voiceSearchAsrNotifier = ValueNotifier('');
  String get _voiceSearchAsrText => _voiceSearchAsrNotifier.value;
  StreamSubscription? _transcriptionSub;
  bool _isBackgrounded = false;
  bool _maglisPausedAutoMuted = false;
  Timer? _maglisIdleTimer;
  DateTime? _maglisSoloSince;
  bool _hasAttachedMaglisBroadcast = false;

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
        appVersion: _appVersion,
      ),
      initialConfig: AppState.instance.trackerConfig,
      initialTajweed: AppState.instance.currentMode == AppMode.tajweed,
      ignoreSearchPrefixes: const ['ءaعuuذuبiلaaهiمiنaشaيطaaنiرaجiiم'],
      healthStore: _healthStore,
      isOnlineCheck: _checkHasInternet,
      isCaptureActive: () =>
          _isRecording || _isVoiceSearching || _isToggling || _isEngineLoading,
      isMicStreaming: () => _isRecording || _isVoiceSearching,
      currentCoordinate: () => (
        surah: _ctrl?.targetSurah ?? AppState.instance.lastSurah,
        ayah: _ctrl?.activeAyah.value ?? AppState.instance.lastAyah,
      ),
      onCaptureStoppedForFallback: (_) {
        if (!mounted) return;
        _resetActiveCaptureOnEngineError();
      },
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
      if (EngineHealthStore.isBenignLifecycle(err)) {
        return;
      }
      _resetActiveCaptureOnEngineError();
      if (err is TajweedError) {
        if (_isCorruptModelError(err)) {
          unawaited(_engine.removeCachedModels());
        }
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
    _wordEvalSub = _engine.onWordEvaluated.listen(_onAsrWordEvaluated);
    _reanchorSub = _engine.onAutoReanchored.listen(_onAsrAutoReanchored);
    _pageAnchorSub = _engine.onPageAnchored.listen(_onPageAnchored);
    AppState.instance.tajweedConfigNotifier.addListener(
      _onTajweedConfigChanged,
    );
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
      return _ctrl?.buildSnapshotMap() ?? {};
    };

    MaglisController.instance.onRemoteRecitationProgress = (packet) {
      if (mounted) _ctrl?.applyPacket(packet);
    };

    MaglisController.instance.onRemoteFloorClaimed = (surah, ayah) {
      if (mounted && _ctrl != null) {
        _ctrl!.setCoordinate(
          surah,
          ayah,
          preserveOtherSurahStates: true,
          clearTargetSurah: false,
        );
        _ctrl!.clearHighlightsForwardFrom(surah, ayah);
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
        _isStartingRecording = false;
        _recordCancelRequested = true;
        _maglisBroadcastThrottle?.cancel();
        _engine.cancelPageAnchor();
        _engine.finalize();
        await _audio.stop();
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
      if (_engine.isUsingFallback && !_isRecording && !_isVoiceSearching) {
        unawaited(
          _engine.tryRecoverPrimaryInBackground(
            fromConnectivityRestored:
                _engine.healthStore.canProbeOnConnectivityRestored,
            currentAppVersion: _appVersion,
          ),
        );
      }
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
            ? (_ctrl!.activeAyah.value ?? AppState.instance.lastAyah)
            : null;
    return _engine.prepareTracker(
      surah: targetSurah,
      ayah: targetAyah,
      config: AppState.instance.trackerConfig,
      isTajweed: AppState.instance.currentMode == AppMode.tajweed,
    );
  }

  void _onAsrWordEvaluated(WordMatchedEvent e) {
    if (!mounted ||
        _ctrl == null ||
        !_isRecording ||
        e.surah <= 0 ||
        e.ayah <= 0) {
      return;
    }

    final int wordCount = _repo.isLoaded
        ? _repo.getAyahWordCount(e.surah, e.ayah)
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

    _ctrl!.applyWordEvaluated(
      e,
      ayahWordCount: wordCount,
      nextAyah: nextAyah,
    );

    final (int curSurah, int? curAyah) = _ctrl!.recitationCoordinate;
    if (curAyah != null &&
        (curSurah != prevSurah || curAyah != prevAyah) &&
        !_ctrl!.isAudioActive &&
        !_ctrl!.isRemoteReciting) {
      AppState.instance.saveLastPosition(curSurah, curAyah);
    }

    if (ayahCompleted &&
        _isRecording &&
        isLastAyahInSurah &&
        e.surah < QuranMetadata.maxSurah &&
        _lastAdvancedSurah != e.surah) {
      _lastAdvancedSurah = e.surah;
      _advanceToNextSurah(e.surah + 1);
    }
  }

  void _onAsrAutoReanchored(AutoReanchorEvent e) {
    if (!mounted ||
        _ctrl == null ||
        !_isRecording ||
        e.surah <= 0 ||
        e.ayah <= 0) {
      return;
    }
    _ctrl!.applyAutoReanchored(e);
  }

  void _onPageAnchored(PageAnchorEvent e) {
    if (!mounted || _ctrl == null || !_isRecording) return;
    if (e.surah <= 0 || e.ayah <= 0) return;
    final bool clearForward = _clearOnFirstPageAnchor;
    _clearOnFirstPageAnchor = false;
    _ctrl!.applyPageAnchor(
      surah: e.surah,
      ayah: e.ayah,
      wordInAyah: e.wordInAyah,
      clearForward: clearForward,
    );
    final int page = MushafProvider.instance.syncPositionAndPage(
          e.surah,
          e.ayah,
          preferredPage: AppState.instance.currentMushafPage.value,
        ) ??
        AppState.instance.currentMushafPage.value;
    if (MaglisController.instance.inSession) {
      if (clearForward) {
        MaglisController.instance.resetBroadcastCursor();
      }
      unawaited(
        MaglisController.instance.claimFloor(
          page: page,
          surah: e.surah,
          ayah: e.ayah,
          activeWord: e.wordInAyah,
        ),
      );
      _broadcastMaglisProgress();
    }
    _log(
      'PAGE_ANCHOR',
      'Anchored on page $page -> ${e.surah}:${e.ayah} word ${e.wordInAyah}'
          '${clearForward ? " (cleared forward)" : ""}',
    );
  }

  void _armPageAnchor(PageAnchorScope scope, {int? fallbackSurah}) {
    final int? targetSurah =
        MushafProvider.instance.getDominantSurahOnPage(scope.pageNumber) ??
            fallbackSurah;
    if (targetSurah != null && _ctrl != null) {
      _ctrl!.selectCoordinate(targetSurah, null, notifyCoordinator: false);
    }
    _engine.armPageAnchor(scope);
    _log(
      'PAGE_ANCHOR',
      'Armed hands-free page anchor for page ${scope.pageNumber} '
          '(${scope.ayahs.length} ayahs)',
    );
  }

  void _startTargetTracking({
    required int surah,
    required int ayah,
    required int page,
  }) {
    _clearOnFirstPageAnchor = false;
    _engine.cancelPageAnchor();
    _ctrl!.startRecordingAt(surah, ayah);
    final mappedPage = MushafProvider.instance.syncPositionAndPage(
      surah,
      ayah,
      preferredPage: AppState.instance.isMushafMode ? page : null,
    );
    MaglisController.instance.resetBroadcastCursor();
    _lastProcessedAyah = null;
    _lastProcessedSurah = null;
    _lastAdvancedSurah = null;
    _engine.setTarget(surah: surah, ayah: ayah);
    if (MaglisController.instance.inSession) {
      unawaited(
        MaglisController.instance.claimFloor(
          page: mappedPage ?? page,
          surah: surah,
          ayah: ayah,
          activeWord: 0,
        ),
      );
    }
  }

  Future<PageAnchorScope?> _buildPageAnchorScope(int pageNumber) async {
    if (!QuranMetadata.isValidPage(pageNumber)) {
      return null;
    }
    if (!MushafProvider.instance.isReady) {
      await MushafProvider.instance.loadData();
    }
    final coords = <({int surah, int ayah})>[];
    final cached = MushafProvider.instance.getCachedPage(pageNumber);
    final page = (cached != null && !cached.isDisposed && cached.words.isNotEmpty)
        ? cached
        : await MushafProvider.instance.getPage(pageNumber);

    if (page != null && !page.isDisposed && page.words.isNotEmpty) {
      ({int surah, int ayah})? prev;
      for (final w in page.words) {
        if (w.surah <= 0 || w.ayah <= 0) continue;
        final coord = (surah: w.surah, ayah: w.ayah);
        if (coord == prev) continue;
        prev = coord;
        coords.add(coord);
      }
    } else if (MushafProvider.instance.isReady) {
      final range = MushafProvider.instance.atlas.pageRange(pageNumber);
      if (range != null) {
        int s = range.first.$1;
        int a = range.first.$2;
        while (s < range.last.$1 ||
            (s == range.last.$1 && a <= range.last.$2)) {
          coords.add((surah: s, ayah: a));
          final next = QuranMetadata.getNextAyah(s, a);
          if (next == null) break;
          s = next.$1;
          a = next.$2;
        }
      }
    }

    if (coords.isEmpty) return null;
    return PageAnchorScope.fromAyahs(
      pageNumber: pageNumber,
      coords: coords,
    );
  }

  void _advanceToNextSurah(int nextSurah) {
    if (!mounted || _ctrl == null || !_isRecording) return;
    if (!QuranMetadata.isValidSurah(nextSurah)) return;

    _ctrl!.selectCoordinate(
      nextSurah,
      1,
      leadWord: 0,
      notifyCoordinator: false,
    );
    MushafProvider.instance.syncPositionAndPage(nextSurah, 1);
    _engine.setTarget(surah: nextSurah, ayah: 1);
  }

  static bool _isCorruptModelError(TajweedError err) =>
      EngineHealthStore.classify(err) == SdkFailureCategory.corruptLocalModel;

  @override
  void dispose() {
    AppState.instance.tajweedConfigNotifier.removeListener(
      _onTajweedConfigChanged,
    );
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
    _pageAnchorSub?.cancel();
    _engineErrorSub?.cancel();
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
      _ctrl!.onCoordinateSelected =
          (
            surah,
            ayah, {
            bool preserveOtherSurahStates = false,
            bool clearTargetSurah = true,
          }) {
            _clearOnFirstPageAnchor = false;
            _engine.setTarget(surah: surah, ayah: ayah);
            if (ayah != null) {
              AppState.instance.saveLastPosition(surah, ayah);
            }
          };
      _syncMaglisBroadcastListeners();
      unawaited(ensureQuranRepositoryLoaded(_repo));
      await _healthStore.load(currentAppVersion: _appVersion);
      if (_healthStore.lastErrorCode == 'StateError' &&
          _healthStore.isInCooldown) {
        await _healthStore.clearCooldownForProbe();
      }
      final Future<void> syncFuture = (_engine.isPrimaryConfigured &&
              !_healthStore.isInCooldown &&
              !_healthStore.isDownloadDeferred)
          ? _syncEngineWithController(surah: initialSurah)
          : Future<void>.value();
      if (kDebugMode && _quranLabSample) {
        unawaited(
          syncFuture.whenComplete(() async {
            if (!mounted) return;
            await _runDebugSampleClip();
          }),
        );
      } else {
        final warmUp = _warmUpEngine();
        _engineWarmUp = warmUp;
        unawaited(warmUp);
      }

      if (mounted) setState(() => _isInit = false);
      MaglisLinkService.instance.isAppReady = true;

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

  Future<void> _warmUpEngine() async {
    if (!mounted || _engine.isInitialized) return;
    _isEngineWarmUpRunning = true;
    try {
      await _engine.warmUpInBackground(currentAppVersion: _appVersion);
    } catch (_) {
      // Best effort: the record press retries preparation if this failed.
    } finally {
      _isEngineWarmUpRunning = false;
    }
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

  Future<bool> _ensureEngineReady({bool syncTarget = true}) async {
    final progressTracker = ModelDownloadProgressTracker();

    if (!_engine.isInitialized) {
      if (mounted) {
        setState(() => _isEngineLoading = true);
      }
      try {
        // Join the startup warm-up instead of racing it with another client
        // creation + storage probe. On web every duplicate probe can re-fetch
        // the hosted SDK loader and delay the mic.
        final warmUp = _engineWarmUp;
        if (warmUp != null) {
          try {
            await warmUp;
          } catch (_) {}
        }
        final ready = await _engine.prepareForCapture(
          currentAppVersion: _appVersion,
          confirmModelDownload: _confirmPrimaryModelDownload,
          onDownloadProgress: progressTracker.onProgress,
        );
        if (!ready) return false;
      } on TajweedError catch (e, stack) {
        if (e.code == TajweedErrorCode.cancelled) {
          return false;
        }
        if (_isCorruptModelError(e)) {
          unawaited(_engine.removeCachedModels());
        }
        _log(
          'SDK',
          '❌ Quran Lab SDK initialization failed (${e.code}): ${e.message} | fix: ${e.fix}\n$stack',
        );
        AppState.instance.showSdkErrorBanner(e);
        return false;
      } catch (e, stack) {
        _log('SDK', '❌ Engine initialization failed: $e\n$stack');
        AppState.instance.showEngineSetupErrorBanner();
        return false;
      } finally {
        AppState.instance.resetModelDownload();
        if (mounted) {
          setState(() => _isEngineLoading = false);
        }
        _isCancellingEngineDownload = false;
      }
    } else if (!PlatformCapabilities.isWeb && _engine.isUsingFallback) {
      if (mounted) {
        setState(() => _isEngineLoading = true);
      }
      try {
        await _engine.offerUncachedPrimaryUpgradeIfEligible(
          currentAppVersion: _appVersion,
          confirmModelDownload: _confirmPrimaryModelDownload,
          onDownloadProgress: progressTracker.onProgress,
        );
      } catch (e, stack) {
        _log('SDK', '⚠️ Primary upgrade check safely fell back: $e\n$stack');
      } finally {
        AppState.instance.resetModelDownload();
        if (mounted) {
          setState(() => _isEngineLoading = false);
        }
        _isCancellingEngineDownload = false;
      }
    }

    final int? targetSurah = syncTarget
        ? ((_ctrl?.targetSurah ?? 0) > 0
            ? _ctrl!.targetSurah
            : AppState.instance.lastSurah)
        : null;
    await _syncEngineWithController(
      surah: targetSurah,
      syncTarget: syncTarget,
    );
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
    if (!wasRecording && !wasVoiceSearching) {
      return;
    }
    _isStartingRecording = false;
    _recordCancelRequested = true;
    _clearOnFirstPageAnchor = false;
    _maglisBroadcastThrottle?.cancel();
    _isVoiceSearchPaused = false;
    if (mounted) {
      setState(() {
        _isRecording = false;
        _isVoiceSearching = false;
      });
    } else {
      _isRecording = false;
      _isVoiceSearching = false;
    }
    _engine.cancelPageAnchor();
    _engine.finalize();
    unawaited(_audio.stop().catchError((_) {}));
    if (wasVoiceSearching) {
      _engine.clearSearch();
    }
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
      if (!_isRecording || _recordCancelRequested || !mounted) {
        await _audio.stop().catchError((_) {});
        return;
      }
    } catch (e) {
      _log('AUDIO', '❌ ERROR: $e');
      _engine.cancelPageAnchor();
      _engine.finalize();
      if (mounted) {
        setState(() => _isRecording = false);
        if (!_recordCancelRequested) {
          AppState.instance.showMicErrorBanner();
        }
      } else {
        _isRecording = false;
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
        // Verse audio has stopped: keep ASR engine state intact across playback
        // pauses; only clear stale queued mic frames and resume Android mic.
        _audio.clearBuffer();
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
      // A cached startup warm-up is not a cancellable download: let the press
      // that woke it finish instead of switching engines underneath it.
      if (_isEngineWarmUpRunning || _isCancellingEngineDownload) return;
      _recordCancelRequested = true;
      _isCancellingEngineDownload = true;
      AppState.instance.resetModelDownload();
      unawaited(
        _engine.cancelDownloadAndUseFallback().whenComplete(() {
          _isCancellingEngineDownload = false;
          if (mounted) {
            setState(() => _isEngineLoading = false);
          }
        }),
      );
      return;
    }
    if (_isToggling) {
      if (_isStartingRecording || _isRecording) {
        _recordCancelRequested = true;
        _maglisBroadcastThrottle?.cancel();
        _engine.cancelPageAnchor();
        _engine.finalize();
        if (_isRecording) {
          if (mounted) {
            setState(() => _isRecording = false);
          } else {
            _isRecording = false;
          }
          unawaited(_audio.stop().catchError((_) {}));
        }
      }
      return;
    }
    _isToggling = true;

    try {
      if (_isRecording) {
        _lastAdvancedSurah = null;
        _clearOnFirstPageAnchor = false;
        _maglisBroadcastThrottle?.cancel();
        if (mounted) {
          setState(() {
            _isRecording = false;
          });
        } else {
          _isRecording = false;
        }
        _engine.cancelPageAnchor();
        _engine.finalize();
        await _audio.stop();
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
        unawaited(
          _engine.tryRecoverPrimaryAfterCapture(currentAppVersion: _appVersion),
        );
      } else {
        _isStartingRecording = true;
        _recordCancelRequested = false;

        if (!await _ensureMicPermission(PermissionReason.tracking)) {
          return;
        }
        if (_recordCancelRequested || !mounted) return;

        // Ensure engine is ready without forcing a pre-anchor target.
        if (!await _ensureEngineReady(syncTarget: false)) {
          return;
        }
        if (_recordCancelRequested || !mounted) {
          _engine.cancelPageAnchor();
          _engine.finalize();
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

          final int selectedSurah = QuranMetadata.isValidSurah(activeSurah)
              ? activeSurah
              : 1;
          final int selectedAyah = (activeAyah != null && activeAyah > 0)
              ? activeAyah
              : (AppState.instance.lastAyah > 0
                  ? AppState.instance.lastAyah
                  : 1);

          _lastAdvancedSurah = null;

          if (AppState.instance.isMushafMode) {
            final maglis = MaglisController.instance;
            final bool hasRemoteAyahOnPage = maglis.inSession &&
                maglis.remoteAyah > 0 &&
                (maglis.isRemoteReciting || activeAyah == null) &&
                MushafProvider.instance.isAyahOnPage(
                  pageNumber: currentPage,
                  surah: maglis.remoteSurah,
                  ayah: maglis.remoteAyah,
                );
            final bool hasSelectedAyahOnPage = activeAyah != null &&
                MushafProvider.instance.isAyahOnPage(
                  pageNumber: currentPage,
                  surah: selectedSurah,
                  ayah: activeAyah,
                );

            if (hasRemoteAyahOnPage) {
              _startTargetTracking(
                surah: maglis.remoteSurah,
                ayah: maglis.remoteAyah,
                page: currentPage,
              );
            } else if (hasSelectedAyahOnPage) {
              _startTargetTracking(
                surah: selectedSurah,
                ayah: activeAyah,
                page: currentPage,
              );
            } else if (!_engine.isUsingFallback) {
              var targetPage = currentPage;
              var pageScope = await _buildPageAnchorScope(targetPage);
              if (!mounted || _ctrl == null) return;
              final int latestPage = AppState.instance.currentMushafPage.value;
              if (latestPage != targetPage) {
                targetPage = latestPage;
                pageScope = await _buildPageAnchorScope(targetPage);
                if (!mounted || _ctrl == null) return;
              }
              final int? latestAyah = _ctrl!.activeAyah.value;
              final int latestSurah = _ctrl!.targetSurah != 0
                  ? _ctrl!.targetSurah
                  : selectedSurah;
              if (latestAyah != null &&
                  MushafProvider.instance.isAyahOnPage(
                    pageNumber: targetPage,
                    surah: latestSurah,
                    ayah: latestAyah,
                  )) {
                _startTargetTracking(
                  surah: latestSurah,
                  ayah: latestAyah,
                  page: targetPage,
                );
              } else if (pageScope != null && !pageScope.isEmpty) {
                _clearOnFirstPageAnchor = true;
                _ctrl!.setRemoteReciting(false);
                _lastProcessedAyah = null;
                _lastProcessedSurah = null;
                _armPageAnchor(pageScope, fallbackSurah: latestSurah);
              } else {
                _engine.cancelPageAnchor();
              }
            } else {
              final firstOnPage =
                  MushafProvider.instance.getFirstAyahOnPage(currentPage);
              _startTargetTracking(
                surah: firstOnPage?.$1 ?? selectedSurah,
                ayah: firstOnPage?.$2 ?? 1,
                page: currentPage,
              );
            }
          } else {
            _startTargetTracking(
              surah: selectedSurah,
              ayah: selectedAyah,
              page: currentPage,
            );
          }

          if (_recordCancelRequested || !mounted) {
            _engine.cancelPageAnchor();
            _engine.finalize();
            return;
          }
          if (mounted) setState(() => _isRecording = true);
          if (!_engine.isPageAnchorArmed) {
            _broadcastMaglisProgress();
          }
          await _startAudioRecordingStream();
          if (_recordCancelRequested || !_isRecording || !mounted) {
            _engine.cancelPageAnchor();
            _engine.finalize();
            await _audio.stop().catchError((_) {});
            if (mounted && _isRecording) {
              setState(() => _isRecording = false);
            } else {
              _isRecording = false;
            }
            return;
          }
        }
      }
    } catch (e) {
      _log('RECORD', '❌ ERROR: $e');
      _engine.cancelPageAnchor();
      _engine.finalize();
      if (mounted) {
        setState(() {
          _isRecording = false;
        });
      } else {
        _isRecording = false;
      }
    } finally {
      _isToggling = false;
      _isStartingRecording = false;
      _recordCancelRequested = false;
    }
  }

  void _stopRecordingForRemoteClaim() {
    if (!_isRecording) return;
    _isRecording = false;
    _isToggling = false;
    _isStartingRecording = false;
    _recordCancelRequested = true;
    _maglisBroadcastThrottle?.cancel();
    _engine.cancelPageAnchor();
    _engine.finalize();
    unawaited(_audio.stop().catchError((_) {}));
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
    // When ayah or surah transitions, broadcast immediately to flush completed words without throttle lag
    if (currentAyah != null &&
        (currentAyah != _lastProcessedAyah ||
            _ctrl?.targetSurah != _lastProcessedSurah)) {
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
    QuranAudioService.instance.stop();
    if (_isVoiceSearching || _isToggling) return;
    _isToggling = true;
    _voiceSearchCancelRequested = false;

    try {
      if (!await _ensureMicPermission(PermissionReason.voiceSearch)) {
        return;
      }

      if (!await _ensureEngineReady(syncTarget: false)) {
        return;
      }

      // Suspend highlighting tracking while voice search uses the engine buffer.
      _engine.finalize();

      // SHOW UI IMMEDIATELY!
      if (mounted) {
        setState(() {
          _isVoiceSearching = true;
        });
      }
      _voiceSearchAsrNotifier.value = '';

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
          onChunk: (chunk, isFinal) {
            if (!_isVoiceSearchPaused && !_voiceSearchCancelRequested) {
              _engine.transcribe(chunk, isFinal: isFinal);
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

  Future<void> _stopVoiceSearch({
    ({int surah, int ayah})? precalculatedTarget,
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
      // Screen remains awake continuously

      if (mounted) {
        setState(() {
          _isVoiceSearching = false;
        });
      }

      ({int surah, int ayah})? target = precalculatedTarget;
      target ??= await _engine.stopSearch(_voiceSearchAsrText);
      _engine.clearSearch();
      if (target != null && _ctrl != null) {
        _ctrl!.selectCoordinate(target.surah, target.ayah);
        MushafProvider.instance.syncPositionAndPage(target.surah, target.ayah);
      } else {
        // Fallback: resume previous state without clearing highlights.
        _engine.setTarget(
          surah: _ctrl?.targetSurah ?? AppState.instance.lastSurah,
          ayah: _ctrl?.activeAyah.value ?? AppState.instance.lastAyah,
        );

        AppState.instance.showAyahNotFoundBanner();
      }
      unawaited(
        _engine.tryRecoverPrimaryAfterCapture(currentAppVersion: _appVersion),
      );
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

  /// Branded splash screen with the Natlu mark, ayah and loading status.
  Widget _loadingScreen() {
    final ThemeColors c = AppState.instance.colors;
    final bool isAr = AppState.instance.isArabic;
    if (kIsWeb) {
      return Scaffold(backgroundColor: c.bg, body: const SizedBox.expand());
    }
    return Scaffold(
      backgroundColor: c.bg,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 28),
          child: Column(
            children: [
              const Spacer(flex: 3),
              Container(
                width: 76,
                height: 76,
                decoration: BoxDecoration(
                  color: c.primary,
                  borderRadius: BorderRadius.circular(24),
                ),
                alignment: Alignment.center,
                child: Icon(
                  Icons.auto_stories_rounded,
                  color: c.onPrimary,
                  size: 36,
                ),
              ),
              const SizedBox(height: 18),
              Text(
                isAr ? 'نتلو القرآن' : 'Natlu Quran',
                style: UiType.hero(c.text, isAr: isAr).copyWith(fontSize: 24),
              ),
              const SizedBox(height: 6),
              Text(
                isAr ? 'اقرأ · استمع · اجتمع' : 'Read · Listen · Meet',
                style: UiType.caption(c.muted, size: 13),
              ),
              const SizedBox(height: 30),
              Text(
                'وَلَقَدْ يَسَّرْنَا الْقُرْآنَ لِلذِّكْرِ فَهَلْ مِن مُّدَّكِرٍ',
                textAlign: TextAlign.center,
                textDirection: TextDirection.rtl,
                style: TextStyle(
                  color: c.text.withValues(alpha: 0.72),
                  fontSize: 22,
                  height: 1.8,
                ),
              ),
              const Spacer(flex: 3),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                decoration: BoxDecoration(
                  color: c.surfaceHigh,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        valueColor: AlwaysStoppedAnimation(c.primary),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Flexible(
                      child: Text(
                        _initStatus,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                        style: UiType.caption(
                          c.textSecondary,
                          size: 12.5,
                          weight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 28),
            ],
          ),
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

/// Gentle fade + short slide used for all pushed routes, giving the app the
/// calm, native feel of WhatsApp / Google Meet instead of a harsh default.
class SoftSlidePageTransitionsBuilder extends PageTransitionsBuilder {
  const SoftSlidePageTransitionsBuilder();

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    final Animation<double> curved = CurvedAnimation(
      parent: animation,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    );
    return FadeTransition(
      opacity: curved,
      child: SlideTransition(
        position: Tween<Offset>(
          begin: Offset(
            Directionality.of(context) == TextDirection.rtl ? -0.04 : 0.04,
            0,
          ),
          end: Offset.zero,
        ).animate(curved),
        child: child,
      ),
    );
  }
}
