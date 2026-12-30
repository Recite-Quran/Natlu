import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:audio_service/audio_service.dart';
import 'package:just_audio/just_audio.dart';
import 'package:path_provider/path_provider.dart';

import '../core/app_state.dart' show AppState;
import '../l10n/l10n.dart';
import 'quran_audio_service.dart';

/// Central AudioHandler connecting `just_audio` to `audio_service` and native
/// media sessions (Android MediaStyle & iOS MPNowPlayingInfoCenter).
///
/// Implements a unified, single-instance background and lockscreen media notification:
/// - Transport controls: Previous, Play/Pause, Next (3 standard media buttons)
/// - Android monochrome white status bar icon (`drawable/ic_notification`)
/// - Artwork: copies the existing `assets/icon/app_icon.png` once to app support
///   storage so both Android and iOS load it natively via `Uri.file(...)`
///   without adding any new asset files or runtime image rendering.
/// - Title = Surah & Ayah, Subtitle/Artist = app title (`l10n.quranTitle`)
/// - Swipe-to-dismiss support on Android: `androidStopForegroundOnPause: true` +
///   [onNotificationDeleted] -> stops audio.
class QuranAudioHandler extends BaseAudioHandler
    with QueueHandler, SeekHandler {
  static QuranAudioHandler? _instance;
  static QuranAudioHandler get instance =>
      _instance ??= QuranAudioHandler._internal();

  static bool _isServiceInitialized = false;
  static Future<void>? _initFuture;
  static Uri? _cachedArtUri;
  String? _lastMediaItemId;

  // Buffers updates that arrive while AudioService.init() is still completing
  // so Android always receives the initial MediaItem and PlaybackState (which
  // promotes the service to foreground and prevents background suspension).
  static ({int surah, int ayah})? _pendingVerse;
  static ({AudioPlayer player, bool isPlaying, bool isBuffering})?
      _pendingState;

  QuranAudioHandler._internal();

  /// Initializes the system AudioService singleton on mobile platforms (Android & iOS).
  /// Safe to call multiple times concurrently; executes only once.
  static Future<void> ensureInitialized() {
    if (_isServiceInitialized) return Future<void>.value();
    if (kIsWeb || (!Platform.isAndroid && !Platform.isIOS)) {
      return Future<void>.value();
    }
    return _initFuture ??= _doInitialize().whenComplete(() {
      _initFuture = null;
    });
  }

  static Future<void> _doInitialize() async {
    try {
      await _cacheAppIconUri();

      await AudioService.init(
        builder: () => instance,
        config: AudioServiceConfig(
          androidNotificationChannelId: 'com.recitequran.app.audio',
          androidNotificationChannelName: appL10n.quranTitle,
          androidNotificationOngoing: false,
          androidStopForegroundOnPause: true,
          androidNotificationIcon: 'drawable/ic_notification',
          notificationColor: const Color(0xFF123640),
          androidShowNotificationBadge: false,
        ),
      );

      _isServiceInitialized = true;

      // Flush any metadata/state emitted while AudioService.init() was running.
      final pendingVerse = _pendingVerse;
      _pendingVerse = null;
      if (pendingVerse != null) {
        instance.updateVerse(
          surah: pendingVerse.surah,
          ayah: pendingVerse.ayah,
        );
      }
      final pendingState = _pendingState;
      _pendingState = null;
      if (pendingState != null) {
        instance.syncPlaybackState(
          player: pendingState.player,
          isPlaying: pendingState.isPlaying,
          isBuffering: pendingState.isBuffering,
        );
      }
    } catch (e, stack) {
      if (kDebugMode) {
        debugPrint('[QuranAudioHandler] Initialization error: $e\n$stack');
      }
    }
  }

  /// Copies the existing `assets/icon/app_icon.png` bytes once into app support
  /// storage so both Android MediaStyle and iOS MPNowPlayingInfoCenter load it
  /// natively via `file://` URI (zero new assets, zero runtime rendering).
  static Future<void> _cacheAppIconUri() async {
    if (_cachedArtUri != null) return;
    try {
      final dir = await getApplicationSupportDirectory();
      final file = File('${dir.path}/app_icon.png');
      if (!await file.exists() || await file.length() == 0) {
        final byteData = await rootBundle.load('assets/icon/app_icon.png');
        await file.writeAsBytes(
          byteData.buffer.asUint8List(
            byteData.offsetInBytes,
            byteData.lengthInBytes,
          ),
          flush: true,
        );
      }
      _cachedArtUri = Uri.file(file.path);
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[QuranAudioHandler] Failed to cache app icon: $e');
      }
    }
  }

  /// Updates the current verse metadata in the system notification.
  void updateVerse({required int surah, required int ayah}) {
    if (!_isServiceInitialized) {
      _pendingVerse = (surah: surah, ayah: ayah);
      return;
    }

    final String itemId = '$surah:$ayah';
    if (_lastMediaItemId == itemId) return;
    _lastMediaItemId = itemId;

    final l10n = appL10n;
    final String verseLabel = l10n.surahAndVerse(l10n.surahName(surah), ayah);

    final item = MediaItem(
      id: itemId,
      album: l10n.quranTitle,
      title: verseLabel,
      artist: l10n.quranTitle,
      displayTitle: verseLabel,
      displaySubtitle: l10n.quranTitle,
      artUri: _cachedArtUri,
    );

    mediaItem.add(item);
  }

  /// Synchronizes `just_audio` player state directly into `audio_service` PlaybackState.
  void syncPlaybackState({
    required AudioPlayer player,
    required bool isPlaying,
    required bool isBuffering,
  }) {
    if (!_isServiceInitialized) {
      _pendingState = (
        player: player,
        isPlaying: isPlaying,
        isBuffering: isBuffering,
      );
      return;
    }

    AudioProcessingState processing;
    if (isBuffering ||
        player.processingState == ProcessingState.loading ||
        player.processingState == ProcessingState.buffering) {
      processing = AudioProcessingState.buffering;
    } else if (player.processingState == ProcessingState.ready) {
      processing = AudioProcessingState.ready;
    } else if (player.processingState == ProcessingState.completed) {
      processing = AudioProcessingState.completed;
    } else {
      processing = AudioProcessingState.idle;
    }

    final currentItem = mediaItem.valueOrNull;
    final playerDuration = player.duration;
    if (currentItem != null &&
        playerDuration != null &&
        playerDuration > Duration.zero &&
        currentItem.duration != playerDuration) {
      mediaItem.add(currentItem.copyWith(duration: playerDuration));
    }

    playbackState.add(
      PlaybackState(
        controls: [
          MediaControl.skipToPrevious,
          if (isPlaying) MediaControl.pause else MediaControl.play,
          MediaControl.skipToNext,
        ],
        systemActions: const {
          MediaAction.play,
          MediaAction.pause,
          MediaAction.playPause,
          MediaAction.skipToPrevious,
          MediaAction.skipToNext,
          MediaAction.stop,
          MediaAction.seek,
        },
        androidCompactActionIndices: const [0, 1, 2],
        processingState: processing,
        playing: isPlaying,
        updatePosition: player.position,
        bufferedPosition: player.bufferedPosition,
        speed: player.speed,
      ),
    );
  }

  /// Resets the notification state when playback stops.
  void resetState() {
    _lastMediaItemId = null;
    _pendingVerse = null;
    _pendingState = null;
    if (!_isServiceInitialized) return;
    playbackState.add(
      PlaybackState(
        controls: const [],
        processingState: AudioProcessingState.idle,
        playing: false,
      ),
    );
  }

  // ── System Media Controls Callbacks (Lock Screen / Notification Drawer) ──

  @override
  Future<void> play() async {
    final audio = QuranAudioService.instance;
    if (audio.isPaused) {
      await audio.resume();
    } else if (!audio.isPlaying && !audio.isBuffering) {
      final s = audio.activeSurah ?? AppState.instance.lastSurah;
      final a = audio.activeAyah ?? AppState.instance.lastAyah;
      await audio.play(surah: s, ayah: a, continuous: true);
    }
  }

  @override
  Future<void> pause() async {
    await QuranAudioService.instance.pause();
  }

  @override
  Future<void> skipToNext() async {
    await QuranAudioService.instance.skipToNextAyah();
  }

  @override
  Future<void> skipToPrevious() async {
    await QuranAudioService.instance.skipToPreviousAyah();
  }

  @override
  Future<void> seek(Duration position) async {
    await QuranAudioService.instance.seek(position);
  }

  @override
  Future<void> stop() async {
    await QuranAudioService.instance.stop();
  }

  /// Triggered on Android when the user swipes away the notification from the drawer.
  /// Fulfills user requirement: "when user swipe it away then it is removed and audio stops".
  @override
  Future<void> onNotificationDeleted() async {
    await stop();
    return super.onNotificationDeleted();
  }

  /// Ensures removing the app from Recents stops playback and clears the notification.
  @override
  Future<void> onTaskRemoved() async {
    await stop();
    return super.onTaskRemoved();
  }
}
