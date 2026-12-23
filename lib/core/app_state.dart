// Global application state singleton.
//
// Manages all user-configurable settings (language, theme, font size,
// blur mode, auto-scroll), persists them via [SharedPreferences], and exposes
// the active [ThemeColors] palette and fine-grained [ValueNotifier]s.

import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:quran_tarteel/quran_tarteel.dart'
    show
        MatchingStrictness,
        ReanchorPolicy,
        RecitationSpeed,
        TajweedConfig,
        TajweedError,
        TajweedErrorCause,
        TajweedErrorCode,
        TrackerConfig,
        WordEvaluationVerdict;
import 'package:shared_preferences/shared_preferences.dart';

import '../l10n/app_language.dart';
export '../l10n/app_language.dart';
export 'quran_coordinate.dart';

// Application Mode: Word Checker vs Tajweed
enum AppMode { wordChecker, tajweed }

// Available color themes: White, Sepia (warm reading paper) and Black.
enum AppTheme { white, sepia, black }

// Failure reasons for audio streaming & API fetch.
enum AudioFailureReason {
  networkOffline,
  serverUnavailable,
  rateLimited,
  unknown,
}

/// Real-time SDK model download and preparation progress tracker.
class ModelDownloadProgress {
  final bool isDownloading;
  final double? progress;
  final int loadedBytes;
  final int totalBytes;

  const ModelDownloadProgress({
    this.isDownloading = false,
    this.progress,
    this.loadedBytes = 0,
    this.totalBytes = 0,
  });

  double get loadedMB => loadedBytes / (1024 * 1024);
  double get totalMB => totalBytes / (1024 * 1024);
  int get percent =>
      progress != null ? (progress! * 100).clamp(0, 100).toInt() : 0;
}

/// Filters raw SDK `onProgress(done, total)` callbacks so cached `prefetch`
/// completions (`done >= total` without an active transfer) and post-download
/// model initialization never surface a false `100%` downloading state.
class ModelDownloadProgressTracker {
  final void Function(ModelDownloadProgress progress) _emit;
  bool _hasActiveTransfer = false;

  ModelDownloadProgressTracker({
    void Function(ModelDownloadProgress progress)? onUpdate,
  }) : _emit =
           onUpdate ??
           ((progress) =>
               AppState.instance.modelDownloadNotifier.value = progress);

  void onProgress(int done, int total) {
    if (total > 0 && done >= total) {
      if (_hasActiveTransfer) {
        _hasActiveTransfer = false;
        _emit(const ModelDownloadProgress());
      }
      return;
    }
    if (done <= 0) return;
    _hasActiveTransfer = true;
    _emit(
      ModelDownloadProgress(
        isDownloading: true,
        progress: total > 0 ? (done / total).clamp(0.0, 1.0) : null,
        loadedBytes: done,
        totalBytes: total,
      ),
    );
  }
}

/// Data payload for modern floating slide-up banners across the app.
class AppBannerInfo {
  final String id;
  final L10nText message;
  final IconData icon;
  final Color Function(ThemeColors c, bool isDark)? customColor;
  final bool isWarning;
  final Duration? customDuration;

  const AppBannerInfo({
    required this.id,
    required this.message,
    required this.icon,
    this.customColor,
    this.isWarning = false,
    this.customDuration,
  });
}

class AppState extends ChangeNotifier {
  AppState._() {
    _lang = AppLanguage.ofDevice;
    languageNotifier = ValueNotifier<AppLanguage>(_lang);
    themeNotifier = ValueNotifier<AppTheme>(_theme);
  }

  /// Singleton instance — accessed everywhere as `AppState.instance`.
  static final AppState instance = AppState._();

  /// Dedicated ValueNotifiers for fine-grained reactivity without rebuilding the entire app tree.
  late final ValueNotifier<AppLanguage> languageNotifier;
  late final ValueNotifier<AppTheme> themeNotifier;
  late final Listenable themeAndLanguageListenable = Listenable.merge([
    themeNotifier,
    languageNotifier,
  ]);
  final ValueNotifier<AppMode> modeNotifier = ValueNotifier<AppMode>(
    AppMode.tajweed,
  );
  final ValueNotifier<AppBannerInfo?> bannerNotifier =
      ValueNotifier<AppBannerInfo?>(null);
  final ValueNotifier<bool> isUsingFallbackNotifier = ValueNotifier<bool>(
    false,
  );

  bool get isUsingFallback => isUsingFallbackNotifier.value;

  void setUsingFallback(bool usingFallback) {
    if (isUsingFallbackNotifier.value == usingFallback) return;
    isUsingFallbackNotifier.value = usingFallback;
    notifyListeners();
  }

  /// Quran Lab SDK model download/load progress notifier.
  final ValueNotifier<ModelDownloadProgress> modelDownloadNotifier =
      ValueNotifier<ModelDownloadProgress>(const ModelDownloadProgress());

  void showSdkErrorBanner(TajweedError error) {
    final (IconData icon, L10nText message) = switch (error.code) {
      TajweedErrorCode.needsConnection ||
      TajweedErrorCode.networkNotPermitted => (
        Icons.wifi_off_rounded,
        error.cause?.needs == TajweedErrorCause.needsLease
            ? (l) => l.errorNeedsVerification
            : (l) => l.errorNeedsModel,
      ),
      TajweedErrorCode.downloadFailed ||
      TajweedErrorCode.modelUnavailable ||
      TajweedErrorCode.checksumMismatch ||
      TajweedErrorCode.modelInvalid ||
      TajweedErrorCode.signatureInvalid ||
      TajweedErrorCode.modelMissing ||
      TajweedErrorCode.modelIncompatible => (
        Icons.cloud_off_rounded,
        (l) => l.errorModelDownload,
      ),
      TajweedErrorCode.microphoneDenied ||
      TajweedErrorCode.microphoneUnavailable ||
      TajweedErrorCode.interrupted => (
        Icons.mic_off_rounded,
        (l) => l.errorMicUnavailable,
      ),
      TajweedErrorCode.sharingUnavailable => (
        Icons.cloud_off_rounded,
        (l) => l.errorSharing,
      ),
      TajweedErrorCode.storageFull || TajweedErrorCode.storageFailed => (
        Icons.storage_rounded,
        (l) => l.errorStorage,
      ),
      TajweedErrorCode.invalidKey || TajweedErrorCode.serverRejected => (
        Icons.vpn_key_off_rounded,
        (l) => l.errorDeviceNotVerified,
      ),
      TajweedErrorCode.sdkTooOld => (
        Icons.system_update_rounded,
        (l) => l.errorUpdateApp,
      ),
      TajweedErrorCode.runtimeUnsupported => (
        Icons.devices_other_rounded,
        (l) => l.errorUnsupported,
      ),
      _ => (Icons.error_outline_rounded, (l) => l.errorEngineStart),
    };

    showBanner(
      AppBannerInfo(
        id: 'sdk_error_${error.code}',
        message: message,
        icon: icon,
        isWarning: true,
        customDuration: const Duration(milliseconds: 4200),
      ),
    );
  }

  void showEngineSetupErrorBanner() {
    showBanner(
      AppBannerInfo(
        id: 'engine_setup_error',
        message: (l) => l.errorRecitationStart,
        icon: Icons.error_outline_rounded,
        isWarning: true,
        customDuration: const Duration(milliseconds: 3600),
      ),
    );
  }

  void showAppFilesErrorBanner() {
    showBanner(
      AppBannerInfo(
        id: 'app_files_error',
        message: (l) => l.errorAppFiles,
        icon: Icons.error_outline_rounded,
        isWarning: true,
        customDuration: const Duration(milliseconds: 5000),
      ),
    );
  }

  void showMicErrorBanner() {
    showBanner(
      AppBannerInfo(
        id: 'mic_capture_error',
        message: (l) => l.errorMicStart,
        icon: Icons.mic_off_rounded,
        isWarning: true,
        customDuration: const Duration(milliseconds: 3600),
      ),
    );
  }

  void resetModelDownload() {
    modelDownloadNotifier.value = const ModelDownloadProgress();
  }

  SharedPreferences? _prefs;

  Future<SharedPreferences> _getPrefs() async {
    return _prefs ??= await SharedPreferences.getInstance();
  }

  // ── Language ───────────────────────────────────────────────────────────────

  late AppLanguage _lang;
  AppLanguage get lang => _lang;

  /// The reader picked a language, so the device's no longer decides.
  bool _hasChosenLanguage = false;

  void setLanguage(AppLanguage language) async {
    _hasChosenLanguage = true;
    _showLanguage(language);
    final prefs = await _getPrefs();
    await prefs.setString('lang', language.name);
  }

  /// The language of the device changed while the app is open.
  void onDeviceLanguageChanged() {
    if (!_hasChosenLanguage) _showLanguage(AppLanguage.ofDevice);
  }

  void _showLanguage(AppLanguage language) {
    if (_lang == language) return;
    _lang = language;
    languageNotifier.value = _lang;
    notifyListeners();
  }

  // ── Mode ───────────────────────────────────────────────────────────────────

  AppMode currentMode = AppMode.tajweed;
  int tajweedClickCount = 0;
  bool get hasClickedTajweedWord => tajweedClickCount >= 10;
  final ValueNotifier<bool> hasClickedTajweedNotifier = ValueNotifier(false);

  void setMode(AppMode mode) async {
    if (currentMode != mode) {
      currentMode = mode;
      modeNotifier.value = mode;
      notifyListeners();
      try {
        final prefs = await _getPrefs();
        await prefs.setString('app_mode', mode.name);
      } catch (_) {}
    }
  }

  Future<void> markTajweedWordClicked() async {
    if (tajweedClickCount < 10) {
      tajweedClickCount++;
      if (tajweedClickCount >= 10) {
        hasClickedTajweedNotifier.value = true;
      }
      notifyListeners();
      final prefs = await _getPrefs();
      await prefs.setInt('tajweed_click_count', tajweedClickCount);
    }
  }

  // ── Theme ──────────────────────────────────────────────────────────────────

  AppTheme _theme = AppTheme.white;
  AppTheme get theme => _theme;
  bool get isDarkMode => _theme == AppTheme.black;

  void setTheme(AppTheme t) async {
    _theme = t;
    themeNotifier.value = _theme;
    notifyListeners();
    final prefs = await _getPrefs();
    await prefs.setString('theme', _theme.name);
  }

  // ── Blur Mode ──────────────────────────────────────────────────────────────

  bool isBlurMode = false;

  /// Dedicated notifier for blur mode changes (allows scoped listening without global ChangeNotifier).
  final ValueNotifier<bool> blurModeNotifier = ValueNotifier<bool>(false);

  /// Hook to check if a remote Maglis session is active without circular imports.
  static bool Function()? isMaglisSessionActive;

  /// Whether blur (memorization concealing) should actively conceal unrecited words.
  /// Strictly active inside an active recitation session (local recording or remote Maglis session).
  bool isBlurEffective({bool isRecording = false}) {
    final bool sessionActive =
        isRecording || (isMaglisSessionActive?.call() ?? false);
    return isBlurMode && sessionActive;
  }

  void toggleBlurMode() async {
    isBlurMode = !isBlurMode;
    blurModeNotifier.value = isBlurMode;
    notifyListeners();
    final prefs = await _getPrefs();
    await prefs.setBool('blurMode', isBlurMode);
  }

  // ── Mushaf Layout ──────────────────────────────────────────────────────────
  bool isMushafMode = true;
  final ValueNotifier<bool> mushafModeNotifier = ValueNotifier<bool>(true);
  final ValueNotifier<int> currentMushafPage = ValueNotifier<int>(1);
  bool wasInVerseListBeforeMaglis = false;

  void enterMaglisSession([int? mappedPage]) {
    if (!isMushafMode) {
      wasInVerseListBeforeMaglis = true;
      if (mappedPage != null && QuranMetadata.isValidPage(mappedPage)) {
        saveMushafPage(mappedPage);
      }
      setMushafMode(true);
    }
  }

  void exitMaglisSession() {
    if (wasInVerseListBeforeMaglis) {
      wasInVerseListBeforeMaglis = false;
      setMushafMode(false);
    }
  }

  void setMushafMode(bool value) async {
    if (isMushafMode != value) {
      isMushafMode = value;
      mushafModeNotifier.value = isMushafMode;
      notifyListeners();
      final prefs = await _getPrefs();
      await prefs.setBool('mushafMode', isMushafMode);
    }
  }

  // ── Auto Scroll ──
  static const List<double> autoScrollMultipliers = [
    0.25,
    0.5,
    1.0,
    1.5,
    3.0,
    4.5,
    6.0,
  ];
  static const List<String> speedLabels = [
    '0.25x',
    '0.5x',
    '1.0x',
    '1.5x',
    '2.0x',
    '2.5x',
    '3.0x',
  ];

  int autoScrollSpeed = 2; // 2 = 1.0x (index in new array)
  final ValueNotifier<int> autoScrollSpeedNotifier = ValueNotifier<int>(2);
  bool hasChosenAutoScrollSpeed = false;

  void setAutoScrollSpeed(int speed) async {
    autoScrollSpeed = speed;
    autoScrollSpeedNotifier.value = speed;
    notifyListeners();
    final prefs = await _getPrefs();
    await prefs.setInt('autoScrollSpeed', autoScrollSpeed);
  }

  void setHasChosenAutoScrollSpeed(bool chosen) async {
    hasChosenAutoScrollSpeed = chosen;
    final prefs = await _getPrefs();
    await prefs.setBool('has_chosen_speed', chosen);
  }

  // ── Font Size ──
  final ValueNotifier<double> fontSizeNotifier = ValueNotifier<double>(28.0);
  double get fontSize => fontSizeNotifier.value;
  set fontSize(double size) => fontSizeNotifier.value = size;

  Timer? _fontSizeDebounceTimer;

  void setFontSize(double size, {bool persistImmediately = false}) {
    if (fontSizeNotifier.value != size) {
      fontSizeNotifier.value = size;
      notifyListeners();
    }
    if (persistImmediately) {
      _fontSizeDebounceTimer?.cancel();
      _saveFontSize(size);
    } else {
      _fontSizeDebounceTimer?.cancel();
      _fontSizeDebounceTimer = Timer(const Duration(milliseconds: 300), () {
        _saveFontSize(size);
      });
    }
  }

  Future<void> _saveFontSize(double size) async {
    try {
      final prefs = await _getPrefs();
      await prefs.setDouble('fontSize', size);
    } catch (_) {}
  }

  int? _lastSavedMushafPage;

  Future<void> saveMushafPage(int page) async {
    if (!QuranMetadata.isValidPage(page)) return;
    currentMushafPage.value = page;
    if (_lastSavedMushafPage == page) return;
    _lastSavedMushafPage = page;
    try {
      final prefs = await _getPrefs();
      await prefs.setInt('last_mushaf_page', page);
    } catch (_) {}
  }

  // ── Last Recitation Position ──────────────────────────────────────────────

  int lastSurah = 1;
  int lastAyah = 1;
  Timer? _savePositionDebounce;

  Future<void> saveLastPosition(int surah, int ayah) async {
    if (!QuranMetadata.isValidAyah(surah, ayah)) return;
    if (lastSurah == surah && lastAyah == ayah) return;
    lastSurah = surah;
    lastAyah = ayah;
    _savePositionDebounce?.cancel();
    _savePositionDebounce = Timer(const Duration(milliseconds: 500), () async {
      try {
        final prefs = await _getPrefs();
        await prefs.setInt('last_surah', surah);
        await prefs.setInt('last_ayah', ayah);
      } catch (_) {}
    });
  }

  // ── Tajweed Configuration (App Default: Tashkeel Only, Custom Rules) ────────
  static const TajweedConfig defaultTajweedConfig = TajweedConfig(
    checkMadd: false,
    checkTashkeel: true,
    checkGhunnah: false,
    checkShaddah: false,
    checkQalqalah: false,
    checkLetterSwap: false,
    checkPlainLetters: false,
  );

  TajweedConfig _tajweedConfig = defaultTajweedConfig;
  TajweedConfig get tajweedConfig => _tajweedConfig;
  final ValueNotifier<TajweedConfig> tajweedConfigNotifier =
      ValueNotifier<TajweedConfig>(defaultTajweedConfig);

  void setTajweedConfig(TajweedConfig config) async {
    if (_tajweedConfig == config) return;
    _tajweedConfig = config;
    tajweedConfigNotifier.value = config;
    notifyListeners();

    try {
      final prefs = await _getPrefs();
      await prefs.setBool('tajweed_has_custom_config', true);
      await prefs.setBool('tajweed_check_madd', config.checkMadd);
      await prefs.setBool('tajweed_check_tashkeel', config.checkTashkeel);
      await prefs.setBool('tajweed_check_ghunnah', config.checkGhunnah);
      await prefs.setBool('tajweed_check_shaddah', config.checkShaddah);
      await prefs.setBool('tajweed_check_qalqalah', config.checkQalqalah);
      await prefs.setBool('tajweed_check_letter_swap', config.checkLetterSwap);
      await prefs.setBool(
        'tajweed_check_plain_letters',
        config.checkPlainLetters,
      );
    } catch (_) {}
  }

  // ── Primary Engine Tracker Configuration ───────────────────────────────────
  // Primary (`quran_tarteel`) uses `general` matching; local lookback targets
  // skipped & tajweed warnings only (default), and global auto-reanchor stays
  // forward-only so green words are never rewound. The offline fallback engine
  // (`LegacyRecitationEngine`) owns its own isolated `recite_quran` config.
  TrackerConfig get trackerConfig => TrackerConfig(
    recitationSpeed: currentMode == AppMode.tajweed
        ? RecitationSpeed.normal
        : RecitationSpeed.fast,
    matchingStrictness: MatchingStrictness.general,
    enableAutoReanchor: true,
    reanchor: const ReanchorPolicy(allowBackward: false),
    tajweed: _tajweedConfig,
    enableDebugLogs: kDebugMode,
  );

  /// Currently active modern banner (replaces old SnackBars and unifies feedback).
  AppBannerInfo? currentBanner;
  Timer? _bannerTimer;

  bool get isBannerVisible => currentBanner != null;

  /// Set of banner IDs already seen by the user to provide adaptive display durations.
  final Set<String> _seenBannerIds = <String>{};

  /// Computes adaptive duration: readable on first impression, fast and non-intrusive on subsequent views.
  Duration _getDynamicBannerDuration(AppBannerInfo banner) {
    if (banner.customDuration != null) return banner.customDuration!;

    final bool isFirstTime = !_seenBannerIds.contains(banner.id);
    if (isFirstTime) {
      _seenBannerIds.add(banner.id);
      unawaited(_saveSeenBanners());
      // First appearance: comfortably readable
      if (banner.id == 'ayah_not_found') {
        return const Duration(milliseconds: 2400);
      }
      return const Duration(milliseconds: 3200);
    } else {
      // Subsequent appearances: fast, snappy confirmation
      if (banner.id == 'ayah_not_found') {
        return const Duration(milliseconds: 1700);
      }
      return const Duration(milliseconds: 1800);
    }
  }

  Future<void> _saveSeenBanners() async {
    try {
      final prefs = await _getPrefs();
      await prefs.setStringList('seen_banner_ids', _seenBannerIds.toList());
    } catch (_) {}
  }

  /// Displays the modern slide-up floating banner.
  void showBanner(AppBannerInfo banner) {
    currentBanner = banner;
    bannerNotifier.value = banner;
    _bannerTimer?.cancel();
    notifyListeners();

    final Duration effectiveDuration = _getDynamicBannerDuration(banner);
    _bannerTimer = Timer(effectiveDuration, () {
      if (currentBanner?.id == banner.id) {
        currentBanner = null;
        bannerNotifier.value = null;
        notifyListeners();
      }
    });
  }

  /// Dismisses any currently visible modern banner.
  void dismissBanner() {
    _bannerTimer?.cancel();
    if (currentBanner != null) {
      currentBanner = null;
      bannerNotifier.value = null;
      notifyListeners();
    }
  }

  /// Dispatches an audio failure event to display the modern serene banner.
  void triggerAudioError([
    AudioFailureReason reason = AudioFailureReason.networkOffline,
  ]) {
    final (IconData icon, L10nText message) = switch (reason) {
      AudioFailureReason.serverUnavailable => (
        Icons.cloud_off_rounded,
        (l) => l.errorAudioServer,
      ),
      AudioFailureReason.rateLimited => (
        Icons.hourglass_top_rounded,
        (l) => l.errorAudioLimit,
      ),
      AudioFailureReason.networkOffline || AudioFailureReason.unknown => (
        Icons.wifi_off_rounded,
        (l) => l.errorAudioOffline,
      ),
    };

    showBanner(
      AppBannerInfo(
        id: 'audio_error',
        message: message,
        icon: icon,
        isWarning: true,
        customDuration: const Duration(milliseconds: 3600),
      ),
    );
  }

  /// Dispatches the modern Ayah Not Found banner (replacing old SnackBar).
  void showAyahNotFoundBanner() {
    showBanner(
      AppBannerInfo(
        id: 'ayah_not_found',
        message: (l) => l.verseNotFound,
        icon: Icons.search_off_rounded,
        isWarning: true,
      ),
    );
  }

  /// Dispatches the modern Settings Reset banner (replacing old SnackBar).
  void showSettingsResetBanner() {
    showBanner(
      AppBannerInfo(
        id: 'settings_reset',
        message: (l) => l.settingsResetDone,
        icon: Icons.check_circle_outline_rounded,
        isWarning: false,
      ),
    );
  }

  /// Dispatches the modern Maglis peer joined banner.
  void showMaglisPeerJoinedBanner() {
    showBanner(
      AppBannerInfo(
        id: 'maglis_peer_joined',
        message: (l) => l.meetingPeerJoined,
        icon: Icons.person_rounded,
        isWarning: false,
      ),
    );
  }

  /// Dispatches the modern Maglis peer left banner.
  void showMaglisPeerLeftBanner() {
    showBanner(
      AppBannerInfo(
        id: 'maglis_peer_left',
        message: (l) => l.meetingPeerLeft,
        icon: Icons.logout_rounded,
        isWarning: false,
      ),
    );
  }

  // ── Colors ─────────────────────────────────────────────────────────────────

  /// Returns the active color palette based on the current theme.
  ThemeColors get colors => colorsOf(_theme);

  /// The palette of any theme, for previews of a theme that is not active.
  static ThemeColors colorsOf(AppTheme theme) => switch (theme) {
    AppTheme.white => _whiteColors,
    AppTheme.sepia => _sepiaColors,
    AppTheme.black => _blackColors,
  };

  // Every text colour below keeps at least 4.5:1 on its own surfaces (amber,
  // which marks whole words, at least 3.7:1). Pages are never pure white or
  // pure black: both tire the eye over a long reading.

  /// Light: matte ivory paper, soft graphite ink and a denim accent. The accent is never
  /// green, because green marks a word that was recited correctly.
  static const ThemeColors _whiteColors = ThemeColors(
    bg: Color(0xFFF5F4F0),
    surface: Color(0xFFFDFCFA),
    surfaceHigh: Color(0xFFEBE9E3),
    surfaceVariant: Color(0xFFDFDCD4),
    glassSurface: Color(0xEEF5F4F0),
    border: Color(0xFFDCD9D0),
    cardBorder: Color(0xFFDCD9D0),
    primary: Color(0xFF335C86),
    onPrimary: Color(0xFFFFFFFF),
    secondary: Color(0xFF0B7285),
    gold: Color(0xFF9A6410),
    green: Color(0xFF1B7A43),
    red: Color(0xFFB83A42),
    muted: Color(0xFF64676A),
    currentWord: Color(0xFF0B7285),
    wordHighlight: Color(0xFF0B7285),
    text: Color(0xFF26292D),
    textSecondary: Color(0xFF4E5358),
    tashkeel: Color(0xFF64676A),
    ayahOutline: Color(0x2E9A6410),
    ambientGlow: Color(0x18335C86),
    success: Color(0xFF1B7A43),
    warning: Color(0xFFA36000),
    error: Color(0xFFB83A42),
    info: Color(0xFF2C62B8),
    cyan: Color(0xFF0B7285),
    indigo: Color(0xFF4A4FA8),
    emerald: Color(0xFF335C86),
    tajweed: TajweedPalette(
      madd: Color(0xFFC92A4E),
      iqlab: Color(0xFFB26A00),
      waqf: Color(0xFF1B7A43),
      tanwin: Color(0xFF7D3FB0),
      harakah: Color(0xFF2C62B8),
      dabt: Color(0xFF0B7285),
    ),
  );

  /// Sepia: warm parchment, coffee ink and a leather accent.
  static const ThemeColors _sepiaColors = ThemeColors(
    bg: Color(0xFFF0E7D6),
    surface: Color(0xFFF8F1E4),
    surfaceHigh: Color(0xFFE7DCC8),
    surfaceVariant: Color(0xFFDBCEB6),
    glassSurface: Color(0xEEF0E7D6),
    border: Color(0xFFD8CBB3),
    cardBorder: Color(0xFFD8CBB3),
    primary: Color(0xFF74492B),
    onPrimary: Color(0xFFFFFFFF),
    secondary: Color(0xFF8C5A16),
    gold: Color(0xFF8C5A16),
    green: Color(0xFF356A2C),
    red: Color(0xFFAF3A2C),
    muted: Color(0xFF6B573C),
    currentWord: Color(0xFF1C6A78),
    wordHighlight: Color(0xFF1C6A78),
    text: Color(0xFF3B2D1F),
    textSecondary: Color(0xFF584732),
    tashkeel: Color(0xFF6B573C),
    ayahOutline: Color(0x2E8C5A16),
    ambientGlow: Color(0x1874492B),
    success: Color(0xFF356A2C),
    warning: Color(0xFF9C5606),
    error: Color(0xFFAF3A2C),
    info: Color(0xFF34599C),
    cyan: Color(0xFF1C6A78),
    indigo: Color(0xFF4F4A94),
    emerald: Color(0xFF74492B),
    tajweed: TajweedPalette(
      madd: Color(0xFFAF2F45),
      iqlab: Color(0xFFA85F08),
      waqf: Color(0xFF3A7030),
      tanwin: Color(0xFF753A94),
      harakah: Color(0xFF34599C),
      dabt: Color(0xFF1C6A78),
    ),
  );

  /// Dark: neutral charcoal instead of pure black, with softened white text, so
  /// letters do not glow against the page.
  static const ThemeColors _blackColors = ThemeColors(
    bg: Color(0xFF161819),
    surface: Color(0xFF1C1F21),
    surfaceHigh: Color(0xFF232628),
    surfaceVariant: Color(0xFF303437),
    glassSurface: Color(0xE0161819),
    border: Color(0xFF34383B),
    cardBorder: Color(0xFF34383B),
    primary: Color(0xFFA3BBD6),
    onPrimary: Color(0xFF14263A),
    secondary: Color(0xFF82BCD4),
    gold: Color(0xFFD8B56E),
    green: Color(0xFF74C294),
    red: Color(0xFFE8948C),
    muted: Color(0xFF969B9E),
    currentWord: Color(0xFF82BCD4),
    wordHighlight: Color(0xFF82BCD4),
    text: Color(0xFFD6D8D7),
    textSecondary: Color(0xFFB2B6B8),
    tashkeel: Color(0xFF969B9E),
    ayahOutline: Color(0x35E0B65C),
    ambientGlow: Color(0x25A3BBD6),
    success: Color(0xFF74C294),
    warning: Color(0xFFE3B063),
    error: Color(0xFFE8948C),
    info: Color(0xFF86B4F2),
    cyan: Color(0xFF82BCD4),
    indigo: Color(0xFFA3A8F0),
    emerald: Color(0xFFA3BBD6),
    tajweed: TajweedPalette(
      madd: Color(0xFFF08A9B),
      iqlab: Color(0xFFEDB04E),
      waqf: Color(0xFF62CB8D),
      tanwin: Color(0xFFC79BEB),
      harakah: Color(0xFF86B4F2),
      dabt: Color(0xFF5FCFC4),
    ),
  );

  Future<void> load() async {
    try {
      final prefs = await _getPrefs();

      final chosen = AppLanguage.byCode(prefs.getString('lang'));
      _hasChosenLanguage = chosen != null;
      _lang = chosen ?? AppLanguage.ofDevice;
      if (prefs.containsKey('theme')) {
        final themeStr = prefs.getString('theme');
        try {
          _theme = AppTheme.values.firstWhere((t) => t.name == themeStr);
        } catch (_) {
          _theme =
              (themeStr == 'dark' || themeStr == 'oled' || themeStr == 'black')
              ? AppTheme.black
              : AppTheme.white;
        }
      } else {
        final brightness =
            WidgetsBinding.instance.platformDispatcher.platformBrightness;
        _theme = brightness == Brightness.dark
            ? AppTheme.black
            : AppTheme.white;
      }
      isBlurMode = prefs.getBool('blurMode') ?? false;
      blurModeNotifier.value = isBlurMode;

      tajweedClickCount = prefs.getInt('tajweed_click_count') ?? 0;
      // Migrate old boolean value if present
      if (tajweedClickCount == 0 &&
          (prefs.getBool('has_clicked_tajweed_word') ?? false)) {
        tajweedClickCount = 10;
      }
      hasClickedTajweedNotifier.value = (tajweedClickCount >= 10);

      final seenBanners = prefs.getStringList('seen_banner_ids');
      if (seenBanners != null) {
        _seenBannerIds.addAll(seenBanners);
      }

      lastSurah = QuranMetadata.clampSurah(prefs.getInt('last_surah') ?? 1);
      lastAyah = (prefs.getInt('last_ayah') ?? 1).clamp(
        1,
        QuranMetadata.getAyahCount(lastSurah),
      );
      final savedPage = prefs.getInt('last_mushaf_page');
      if (savedPage != null && QuranMetadata.isValidPage(savedPage)) {
        _lastSavedMushafPage = savedPage;
        currentMushafPage.value = savedPage;
      }

      isMushafMode = prefs.getBool('mushafMode') ?? true;
      mushafModeNotifier.value = isMushafMode;
      autoScrollSpeed = prefs.getInt('autoScrollSpeed') ?? 2;
      autoScrollSpeedNotifier.value = autoScrollSpeed;
      hasChosenAutoScrollSpeed = prefs.getBool('has_chosen_speed') ?? false;
      fontSizeNotifier.value = prefs.getDouble('fontSize') ?? 28.0;

      if (prefs.getBool('tajweed_has_custom_config') == true) {
        _tajweedConfig = TajweedConfig(
          checkMadd: prefs.getBool('tajweed_check_madd') ?? false,
          checkTashkeel: prefs.getBool('tajweed_check_tashkeel') ?? true,
          checkGhunnah: prefs.getBool('tajweed_check_ghunnah') ?? false,
          checkShaddah: prefs.getBool('tajweed_check_shaddah') ?? false,
          checkQalqalah: prefs.getBool('tajweed_check_qalqalah') ?? false,
          checkLetterSwap: prefs.getBool('tajweed_check_letter_swap') ?? false,
          checkPlainLetters:
              prefs.getBool('tajweed_check_plain_letters') ?? false,
        );
      } else {
        _tajweedConfig = defaultTajweedConfig;
      }
      tajweedConfigNotifier.value = _tajweedConfig;

      final savedMode = prefs.getString('app_mode');
      if (savedMode != null) {
        currentMode = AppMode.values.firstWhere(
          (m) => m.name == savedMode,
          orElse: () => AppMode.tajweed,
        );
      } else {
        currentMode = AppMode.tajweed;
      }

      themeNotifier.value = _theme;
      languageNotifier.value = _lang;
      modeNotifier.value = currentMode;

      notifyListeners();
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[AppState] Error loading settings: $e');
      }
    }
  }
}

/// Curated authentic Tajweed color palette for static vector marks.
class TajweedPalette {
  final Color madd;
  final Color iqlab;
  final Color waqf;
  final Color tanwin;
  final Color harakah;
  final Color dabt;

  const TajweedPalette({
    required this.madd,
    required this.iqlab,
    required this.waqf,
    required this.tanwin,
    required this.harakah,
    required this.dabt,
  });
}

/// 2026 Design Token Palette used across the application.
///
/// Implements WCAG AA/AAA compliant Obsidian / Slate dark mode architecture,
/// clean spacious light mode, and vibrant 2026 accents (Emerald Glow, Cyan Spark, Electric Indigo).
class ThemeColors {
  final Color bg;
  final Color surface;
  final Color surfaceHigh;
  final Color surfaceVariant;
  final Color glassSurface;
  final Color border;
  final Color cardBorder;
  final Color primary;
  final Color onPrimary;
  final Color secondary;
  final Color gold;
  final Color green;
  final Color red;
  final Color muted;
  final Color currentWord;
  final Color wordHighlight;
  final Color text;
  final Color textSecondary;
  final Color tashkeel;
  final TajweedPalette tajweed;
  final Color ayahOutline;
  final Color ambientGlow;
  final Color success;
  final Color warning;
  final Color error;
  final Color info;
  final Color cyan;
  final Color indigo;
  final Color emerald;

  const ThemeColors({
    required this.bg,
    required this.surface,
    required this.surfaceHigh,
    required this.surfaceVariant,
    required this.glassSurface,
    required this.border,
    required this.cardBorder,
    required this.primary,
    required this.onPrimary,
    required this.secondary,
    required this.gold,
    required this.green,
    required this.red,
    required this.muted,
    required this.currentWord,
    required this.wordHighlight,
    required this.text,
    required this.textSecondary,
    required this.tashkeel,
    required this.tajweed,
    required this.ayahOutline,
    required this.ambientGlow,
    required this.success,
    required this.warning,
    required this.error,
    required this.info,
    required this.cyan,
    required this.indigo,
    required this.emerald,
  });
}

// ─────────────────────────────────────────────────────────────────────────────
// Quran Highlight Palette & Styling
// ─────────────────────────────────────────────────────────────────────────────

/// Unified Quran Highlight Palette.
/// Centralizes all recitation highlight and cursor shades, borders, and opacities
/// ensuring identical visual fidelity across Mushaf Vector Canvas and Verse List Row viewports.
class QuranHighlightPalette {
  final Color greenBand;
  final Color yellowBand;
  final Color redBand;
  final Color leadWordBand;
  final Color activeAyahBorder;
  final Color activeAyahBand;

  const QuranHighlightPalette({
    required this.greenBand,
    required this.yellowBand,
    required this.redBand,
    required this.leadWordBand,
    required this.activeAyahBorder,
    required this.activeAyahBand,
  });

  /// Derives consistent, serene highlight shades from the active app theme.
  factory QuranHighlightPalette.fromTheme({
    required ThemeColors colors,
    required bool isDark,
  }) {
    if (identical(_memoColors, colors) && _memoIsDark == isDark) {
      return _memoPalette!;
    }
    final palette = QuranHighlightPalette(
      greenBand: colors.green.withValues(alpha: isDark ? 0.18 : 0.14),
      yellowBand: colors.warning.withValues(alpha: isDark ? 0.18 : 0.20),
      redBand: colors.red.withValues(alpha: isDark ? 0.18 : 0.14),
      leadWordBand: colors.wordHighlight.withValues(
        alpha: isDark ? 0.20 : 0.18,
      ),
      activeAyahBorder: colors.gold.withValues(alpha: isDark ? 0.45 : 0.35),
      activeAyahBand: isDark
          ? colors.gold.withValues(alpha: 0.14)
          : colors.gold.withValues(alpha: 0.09),
    );
    _memoColors = colors;
    _memoIsDark = isDark;
    return _memoPalette = palette;
  }

  static ThemeColors? _memoColors;
  static bool? _memoIsDark;
  static QuranHighlightPalette? _memoPalette;

  /// Resolves the foreground ink color directly from a [WordEvaluationVerdict].
  static Color? inkForVerdict(
    WordEvaluationVerdict? verdict,
    ThemeColors colors,
  ) => switch (verdict) {
    WordEvaluationVerdict.correct => colors.green,
    WordEvaluationVerdict.tajweedWarning => colors.warning,
    WordEvaluationVerdict.skipped => colors.red,
    null => null,
  };
}

// ─────────────────────────────────────────────────────────────────────────────
// Quran Domain Metadata & Arithmetic
// ─────────────────────────────────────────────────────────────────────────────

/// Canonical Quran Metadata & Navigation arithmetic.
abstract final class QuranMetadata {
  static const int minSurah = 1;
  static const int maxSurah = 114;
  static const int minPage = 1;
  static const int maxPage = 604;

  static bool isValidSurah(int surah) => surah >= minSurah && surah <= maxSurah;
  static bool isValidPage(int page) => page >= minPage && page <= maxPage;
  static int clampSurah(int surah) => surah.clamp(minSurah, maxSurah);
  static int clampPage(int page) => page.clamp(minPage, maxPage);

  static String formatPageKey(int page) =>
      '${page.toString().padLeft(3, '0')}.qvp';

  static const List<int> surahAyahCounts = [
    7,
    286,
    200,
    176,
    120,
    165,
    206,
    75,
    129,
    109,
    123,
    111,
    43,
    52,
    99,
    128,
    111,
    110,
    98,
    135,
    112,
    78,
    118,
    64,
    77,
    227,
    93,
    88,
    69,
    60,
    34,
    30,
    73,
    54,
    45,
    83,
    182,
    88,
    75,
    85,
    54,
    53,
    89,
    59,
    37,
    35,
    38,
    29,
    18,
    45,
    60,
    49,
    62,
    55,
    78,
    96,
    29,
    22,
    24,
    13,
    14,
    11,
    11,
    18,
    12,
    12,
    30,
    52,
    52,
    44,
    28,
    28,
    20,
    56,
    40,
    31,
    50,
    40,
    46,
    42,
    29,
    19,
    36,
    25,
    22,
    17,
    19,
    26,
    30,
    20,
    15,
    21,
    11,
    8,
    8,
    19,
    5,
    8,
    8,
    11,
    11,
    8,
    3,
    9,
    5,
    4,
    7,
    3,
    6,
    3,
    5,
    4,
    5,
    6,
  ];

  static int getAyahCount(int surah) {
    if (surah >= 1 && surah <= 114) return surahAyahCounts[surah - 1];
    return 0;
  }

  static bool isValidAyah(int surah, int ayah) {
    if (!isValidSurah(surah)) return false;
    return ayah >= 1 && ayah <= surahAyahCounts[surah - 1];
  }

  static bool isLastAyahInSurah(int surah, int ayah) {
    if (!isValidSurah(surah)) return false;
    return ayah == surahAyahCounts[surah - 1];
  }

  static (int surah, int ayah)? getNextAyah(int surah, int ayah) {
    if (!isValidSurah(surah)) return null;
    final max = surahAyahCounts[surah - 1];
    if (ayah < max) return (surah, ayah + 1);
    if (surah < 114) return (surah + 1, 1);
    return null;
  }

  static (int surah, int ayah)? getPreviousAyah(int surah, int ayah) {
    if (!isValidSurah(surah)) return null;
    if (ayah > 1) return (surah, ayah - 1);
    if (surah > 1) {
      final prevSurah = surah - 1;
      return (prevSurah, surahAyahCounts[prevSurah - 1]);
    }
    return null;
  }
}
