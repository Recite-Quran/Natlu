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
  storageFull,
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
    AppMode.wordChecker,
  );
  final ValueNotifier<AppBannerInfo?> bannerNotifier =
      ValueNotifier<AppBannerInfo?>(null);
  final ValueNotifier<bool> isUsingFallbackNotifier = ValueNotifier<bool>(
    false,
  );

  bool get isUsingFallback => isUsingFallbackNotifier.value;

  /// Asks the engine whether the open model can judge Qalqalah.
  bool Function() canCheckQalqalah = () => true;

  /// TEMPORARY testing aid: use the offline engine even when the primary one
  /// works. Not saved, so a restart always goes back to normal.
  final ValueNotifier<bool> forceFallbackNotifier = ValueNotifier<bool>(false);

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

  /// The engine failed during a take: the next press chooses one again.
  void showRecitationStoppedBanner() {
    showBanner(
      AppBannerInfo(
        id: 'recitation_stopped',
        message: (l) => l.errorRecitationStopped,
        icon: Icons.mic_off_rounded,
        customDuration: const Duration(seconds: 4),
      ),
    );
  }

  /// The take goes on with the offline engine.
  void showModelDownloadFailedBanner() {
    showBanner(
      AppBannerInfo(
        id: 'model_download_failed',
        message: (l) => l.errorModelOffline,
        icon: Icons.cloud_off_rounded,
        isWarning: true,
        customDuration: const Duration(milliseconds: 6000),
      ),
    );
  }

  static const String _weakerListeningId = 'weaker_listening';
  static const String _weakerListeningSkipKey = 'weaker_listening_skip_next';
  bool _skipNextWeakerBanner = false;

  /// The recitation is followed by the weaker engine. Says nothing of engines:
  /// the reader only needs to know what to expect and whom to ask. Comes every
  /// second time, so as not to disturb, and never over another message.
  void showWeakerListeningBanner() {
    if (currentBanner != null) return;
    final isShown = !_skipNextWeakerBanner;
    _skipNextWeakerBanner = isShown;
    unawaited(_saveWeakerBannerSkip(isShown));
    if (!isShown) return;
    showBanner(
      AppBannerInfo(
        id: _weakerListeningId,
        message: (l) => l.weakerListening,
        icon: Icons.hearing_rounded,
        customDuration: const Duration(seconds: 6),
      ),
    );
  }

  Future<void> _saveWeakerBannerSkip(bool value) async {
    try {
      final prefs = await _getPrefs();
      await prefs.setBool(_weakerListeningSkipKey, value);
    } catch (_) {}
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

  /// The microphone did not start, or was taken away while it listened.
  void showMicErrorBanner({bool isLost = false}) {
    showBanner(
      AppBannerInfo(
        id: 'mic_capture_error',
        message: (l) => isLost ? l.errorMicUnavailable : l.errorMicStart,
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

  AppMode currentMode = AppMode.wordChecker;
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

  // ── Tajweed Colors ─────────────────────────────────────────────────────────

  static const String tajweedColorsKey = 'tajweed_colors';

  /// Whether the Mushaf paints the printed Dar al-Maarifa tajweed colours.
  /// Purely visual and separate from recitation checking.
  final ValueNotifier<bool> tajweedColorsNotifier = ValueNotifier<bool>(false);
  bool get isTajweedColorsOn => tajweedColorsNotifier.value;

  Future<void> setTajweedColors(bool on) async {
    if (tajweedColorsNotifier.value == on) return;
    tajweedColorsNotifier.value = on;
    try {
      final prefs = await _getPrefs();
      await prefs.setBool(tajweedColorsKey, on);
    } catch (_) {}
  }

  // ── Teacher ────────────────────────────────────────────────────────────────

  static const String teacherKey = 'teacher_on';

  /// Whether a teacher recites a wrong word right and has it repeated. Without
  /// him it is only marked, and the recitation goes on. He comes with tajweed if
  /// nothing was chosen, and helps in every mode, in a meeting too.
  final ValueNotifier<bool> teacherNotifier = ValueNotifier<bool>(false);
  bool get isTeacherOn => teacherNotifier.value;

  Future<void> setTeacher(bool on) async {
    if (teacherNotifier.value == on) return;
    teacherNotifier.value = on;
    try {
      final prefs = await _getPrefs();
      await prefs.setBool(teacherKey, on);
    } catch (_) {}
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
  /// The same numbers in words.
  static const List<String> speedLabels = [
    '0.25x',
    '0.5x',
    '1.0x',
    '1.5x',
    '3.0x',
    '4.5x',
    '6.0x',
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

  /// The user answered "Later" to the model download, so the offline engine is
  /// the one to have ready at start.
  bool recitesOffline = false;

  Future<void> setRecitesOffline() async {
    if (recitesOffline) return;
    recitesOffline = true;
    final prefs = await _getPrefs();
    await prefs.setBool('recites_offline', true);
  }

  /// After "Later" the next take starts without the question: it comes at every
  /// second press.
  static const int _takesWithoutQuestion = 1;
  int _takesUntilModelQuestion = 0;

  /// Whether to ask for the model download now. Only a take counts, not a
  /// search by voice.
  bool asksForModel({required bool isTake}) {
    if (_takesUntilModelQuestion == 0) return true;
    if (isTake) {
      unawaited(_setTakesUntilModelQuestion(_takesUntilModelQuestion - 1));
    }
    return false;
  }

  /// The user answered "Later".
  void postponeModelQuestion() {
    unawaited(setRecitesOffline());
    unawaited(_setTakesUntilModelQuestion(_takesWithoutQuestion));
  }

  Future<void> _setTakesUntilModelQuestion(int takes) async {
    _takesUntilModelQuestion = takes;
    final prefs = await _getPrefs();
    await prefs.setInt('takes_until_model_question', takes);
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
  bool get hasSavedMushafPage => _lastSavedMushafPage != null;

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

  /// Where [surah] goes on when none of its ayahs is selected.
  int resumeAyahOf(int surah) => surah == lastSurah ? lastAyah : 1;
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

  // ── Tajweed Configuration (off until the reader chooses a rule) ────────────
  static const TajweedConfig defaultTajweedConfig = TajweedConfig(
    checkMadd: false,
    checkTashkeel: false,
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

  // ── Word Matching (primary engine only) ────────────────────────────────────
  static const String strictMatchingKey = 'strict_matching';

  /// `strict` turns a word red for one wrong letter or vowel mark.
  final ValueNotifier<MatchingStrictness> matchingStrictnessNotifier =
      ValueNotifier<MatchingStrictness>(MatchingStrictness.general);
  MatchingStrictness get matchingStrictness => matchingStrictnessNotifier.value;

  Future<void> setMatchingStrictness(MatchingStrictness strictness) async {
    if (matchingStrictness == strictness) return;
    matchingStrictnessNotifier.value = strictness;
    try {
      final prefs = await _getPrefs();
      await prefs.setBool(
        strictMatchingKey,
        strictness == MatchingStrictness.strict,
      );
    } catch (_) {}
  }

  // ── Primary Engine Tracker Configuration ───────────────────────────────────
  // Primary (`quran_tarteel`) matches words as the user chose; local lookback targets
  // skipped & tajweed warnings only (default), and global auto-reanchor stays
  // forward-only so green words are never rewound. It is there for a forgotten
  // ayah; only a jump into a similar ayah is undone, back to the reader's place.
  // The offline fallback engine (`LegacyRecitationEngine`) owns its own isolated
  // `recite_quran` config.
  TrackerConfig get trackerConfig => TrackerConfig(
    recitationSpeed: currentMode == AppMode.tajweed
        ? RecitationSpeed.normal
        : RecitationSpeed.fast,
    matchingStrictness: matchingStrictness,
    enableAutoReanchor: true,
    reanchor: const ReanchorPolicy(allowBackward: false, maxDistRatio: 0.15),
    // The teacher says at once that something was left out: he knows after 22
    // letters instead of 34, with as many false jumps (7 in 20000 simulated
    // words, and none when an ayah is begun again).
    reanchorStallThreshold: isTeacherOn ? 20 : 30,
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
      AudioFailureReason.storageFull => (
        Icons.storage_rounded,
        (l) => l.errorStorage,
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

  // Every ink below keeps at least 4.5:1 on its own surfaces and on the current
  // verse, and at least 3.7:1 on the current word. Pages are never pure white or
  // pure black, and page, ink and greys share one warm hue: a cold ink on warm
  // paper tires the eye over a long reading.
  //
  // Each hue has one meaning: green is correct, amber a tajweed note, red a
  // skipped word, blue the word being waited for. So the accent is never green
  // and the current verse is only a shade of the page.

  /// Light: matte cream paper, warm graphite ink and a deep lagoon accent.
  static const ThemeColors _whiteColors = ThemeColors(
    bg: Color(0xFFF3F0E9),
    surface: Color(0xFFFBF8F3),
    surfaceHigh: Color(0xFFEBE7DE),
    surfaceVariant: Color(0xFFDFD9CE),
    border: Color(0xFFDAD4C8),
    primary: Color(0xFF29596D),
    onPrimary: Color(0xFFFFFFFF),
    secondary: Color(0xFF29656B),
    gold: Color(0xFF7F6232),
    green: Color(0xFF29633C),
    red: Color(0xFF9A232C),
    muted: Color(0xFF686058),
    wordHighlight: Color(0xFF206C89),
    text: Color(0xFF322D28),
    textSecondary: Color(0xFF554E48),
    ayahBand: Color(0xFF93753B),
    warning: Color(0xFF885C03),
    error: Color(0xFF9A232C),
    info: Color(0xFF2F5A89),
    cyan: Color(0xFF29656B),
    indigo: Color(0xFF514D85),
  );

  /// Sepia: deeper parchment, coffee ink and a leather accent.
  static const ThemeColors _sepiaColors = ThemeColors(
    bg: Color(0xFFEEE4D1),
    surface: Color(0xFFF6EEE0),
    surfaceHigh: Color(0xFFE5DAC5),
    surfaceVariant: Color(0xFFDACCB4),
    border: Color(0xFFD6C8AF),
    primary: Color(0xFF6B462F),
    onPrimary: Color(0xFFFFFFFF),
    secondary: Color(0xFF7A552C),
    gold: Color(0xFF795828),
    green: Color(0xFF2B5B32),
    red: Color(0xFF901F24),
    muted: Color(0xFF67543E),
    wordHighlight: Color(0xFF1C6478),
    text: Color(0xFF3C2D21),
    textSecondary: Color(0xFF564634),
    ayahBand: Color(0xFF956F3A),
    warning: Color(0xFF7F5500),
    error: Color(0xFF901F24),
    info: Color(0xFF2F557D),
    cyan: Color(0xFF7A552C),
    indigo: Color(0xFF514B7C),
  );

  /// Dark: warm charcoal instead of pure black, with parchment-toned text, so
  /// letters do not glow against the page.
  static const ThemeColors _blackColors = ThemeColors(
    bg: Color(0xFF191815),
    surface: Color(0xFF201E1C),
    surfaceHigh: Color(0xFF282522),
    surfaceVariant: Color(0xFF37342F),
    border: Color(0xFF3B3833),
    primary: Color(0xFF80A9B9),
    onPrimary: Color(0xFF10252D),
    secondary: Color(0xFF85B9BF),
    gold: Color(0xFFCBAF7B),
    green: Color(0xFF7ABB8F),
    red: Color(0xFFE58680),
    muted: Color(0xFF9B968E),
    wordHighlight: Color(0xFF74B9D4),
    text: Color(0xFFD3CFC5),
    textSecondary: Color(0xFFB5B0A8),
    ayahBand: Color(0xFFD8CEBA),
    warning: Color(0xFFE4AF57),
    error: Color(0xFFE58680),
    info: Color(0xFF8AB2DC),
    cyan: Color(0xFF85B9BF),
    indigo: Color(0xFFA8A8DC),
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

      _seenBannerIds
        ..clear()
        ..addAll(prefs.getStringList('seen_banner_ids') ?? const []);
      if (prefs.containsKey(_weakerListeningSkipKey)) {
        _skipNextWeakerBanner = prefs.getBool(_weakerListeningSkipKey) ?? false;
        if (_seenBannerIds.remove(_weakerListeningId)) {
          unawaited(_saveSeenBanners());
        }
      } else {
        // One-time migration from overloaded _seenBannerIds entry.
        _skipNextWeakerBanner = _seenBannerIds.remove(_weakerListeningId);
        if (_skipNextWeakerBanner) {
          unawaited(_saveWeakerBannerSkip(true));
          unawaited(_saveSeenBanners());
        }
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
      recitesOffline = prefs.getBool('recites_offline') ?? false;
      _takesUntilModelQuestion =
          prefs.getInt('takes_until_model_question') ?? 0;
      fontSizeNotifier.value = prefs.getDouble('fontSize') ?? 28.0;

      final savedMode = prefs.getString('app_mode');
      final bool isTajweed = savedMode == AppMode.tajweed.name;
      _tajweedConfig = TajweedConfig(
        checkMadd: prefs.getBool('tajweed_check_madd') ?? false,
        // Up to version 1.2, tajweed came with this rule and saved nothing.
        checkTashkeel: prefs.getBool('tajweed_check_tashkeel') ?? isTajweed,
        checkGhunnah: prefs.getBool('tajweed_check_ghunnah') ?? false,
        checkShaddah: prefs.getBool('tajweed_check_shaddah') ?? false,
        checkQalqalah: prefs.getBool('tajweed_check_qalqalah') ?? false,
        checkLetterSwap: prefs.getBool('tajweed_check_letter_swap') ?? false,
        checkPlainLetters:
            prefs.getBool('tajweed_check_plain_letters') ?? false,
      );
      // It was also on without being saved: whoever chose rules keeps it on.
      currentMode =
          isTajweed ||
              (savedMode == null && _tajweedConfig.isAnyCheckEnabled)
          ? AppMode.tajweed
          : AppMode.wordChecker;
      teacherNotifier.value =
          prefs.getBool(teacherKey) ?? (currentMode == AppMode.tajweed);
      tajweedColorsNotifier.value = prefs.getBool(tajweedColorsKey) ?? false;
      tajweedConfigNotifier.value = _tajweedConfig;
      matchingStrictnessNotifier.value =
          prefs.getBool(strictMatchingKey) ?? false
          ? MatchingStrictness.strict
          : MatchingStrictness.general;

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

/// 2026 Design Token Palette used across the application.
///
/// Implements WCAG AA/AAA compliant Obsidian / Slate dark mode architecture,
/// clean spacious light mode, and vibrant 2026 accents (Emerald Glow, Cyan Spark, Electric Indigo).
class ThemeColors {
  final Color bg;
  final Color surface;
  final Color surfaceHigh;
  final Color surfaceVariant;
  final Color border;
  final Color primary;
  final Color onPrimary;
  final Color secondary;
  final Color gold;
  final Color green;
  final Color red;
  final Color muted;
  final Color wordHighlight;
  final Color text;
  final Color textSecondary;
  /// Neutral shade behind the current verse; never the hue of a verdict.
  final Color ayahBand;
  final Color warning;
  final Color error;
  final Color info;
  final Color cyan;
  final Color indigo;

  const ThemeColors({
    required this.bg,
    required this.surface,
    required this.surfaceHigh,
    required this.surfaceVariant,
    required this.border,
    required this.primary,
    required this.onPrimary,
    required this.secondary,
    required this.gold,
    required this.green,
    required this.red,
    required this.muted,
    required this.wordHighlight,
    required this.text,
    required this.textSecondary,
    required this.ayahBand,
    required this.warning,
    required this.error,
    required this.info,
    required this.cyan,
    required this.indigo,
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
      // Green covers most of a recited page, so it is the faintest.
      greenBand: colors.green.withValues(alpha: isDark ? 0.11 : 0.12),
      yellowBand: colors.warning.withValues(alpha: isDark ? 0.17 : 0.20),
      redBand: colors.red.withValues(alpha: isDark ? 0.20 : 0.16),
      leadWordBand: colors.wordHighlight.withValues(alpha: 0.215),
      activeAyahBorder: colors.ayahBand.withValues(alpha: isDark ? 0.18 : 0.30),
      activeAyahBand: colors.ayahBand.withValues(
        alpha: isDark ? 0.065 : 0.115,
      ),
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
