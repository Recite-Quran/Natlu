/// بسم الله الرحمن الرحيم
///
/// ReciteQuran — Real-time Quran recitation tracking app.
///
/// Architecture:
///   main.dart → RecitationOrchestrator (manages engine + audio + controller)
///            → TrackingScreen (UI)
library;

import 'dart:async';

import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:just_audio_media_kit/just_audio_media_kit.dart';

import 'app/recitation_orchestrator.dart';
import 'audio/quran_audio_handler.dart';
import 'audio/quran_download_service.dart';
import 'core/app_state.dart';
import 'core/platform_utils.dart';
import 'l10n/l10n.dart';
import 'ui/design/app_theme.dart';

void main() {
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
        debugPrint = (String? message, {int? wrapWidth}) {};
      }

      if (!PlatformCapabilities.isWeb) {
        // Transparent system bars for immersive experience
        SystemChrome.setSystemUIOverlayStyle(
          const SystemUiOverlayStyle(
            statusBarColor: Colors.transparent,
            systemNavigationBarColor: Colors.transparent,
          ),
        );
        unawaited(
          SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky),
        );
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
      listenable: AppState.instance.themeAndLanguageListenable,
      builder: (context, child) {
        final app = AppState.instance;
        final ThemeColors c = app.colors;
        final isDark = app.isDarkMode;
        return MaterialApp(
          navigatorKey: QuranApp.navigatorKey,
          debugShowCheckedModeBanner: false,
          // The one source of truth for reading direction: every route, dialog,
          // tooltip and text menu inherits RTL/LTR from this locale.
          locale: app.lang.locale,
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          navigatorObservers: [AppModalRouteObserver.instance],
          title: 'Recite Quran - اتلو القران',
          themeAnimationDuration: const Duration(milliseconds: 320),
          themeAnimationCurve: Curves.easeOutCubic,
          theme: AppThemeBuilder.themeFor(app.theme, c, isDark),
          builder: (context, child) {
            Widget appWidget = child ?? const SizedBox.shrink();
            if (kIsWeb) {
              final media = MediaQuery.of(context);
              final isWide = media.size.width > 480;
              final constrainedWidth = isWide ? 480.0 : media.size.width;

              appWidget = Scaffold(
                backgroundColor: isDark
                    ? Color.lerp(c.bg, Colors.black, 0.35)!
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
          home: const RecitationOrchestrator(),
        );
      },
    );
  }
}
