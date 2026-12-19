import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../core/platform_utils.dart';
import '../../core/app_state.dart';
import '../design/ui_style.dart';

enum MicBarMode { recording, maglis, normal }

class BottomActionBar extends StatelessWidget {
  final bool isRecording;
  final bool isLoadingEngine;
  final ThemeColors c;
  final VoidCallback onMic;
  final bool isBlur;
  final VoidCallback onToggleBlur;
  final bool isTajweed;
  final VoidCallback onToggleTajweed;
  final String surahName;
  final VoidCallback onSurahTap;
  final VoidCallback onSettingsTap;
  final bool isInMaglis;
  final VoidCallback? onMaglisTap;
  final VoidCallback? onMaglisExitTap;
  final VoidCallback? onReturnToMeeting;
  final String? maglisRoomCode;
  final int maglisPeerCount;
  final bool isRemoteReciting;

  const BottomActionBar({
    super.key,
    required this.isRecording,
    this.isLoadingEngine = false,
    required this.c,
    required this.onMic,
    required this.isBlur,
    required this.onToggleBlur,
    required this.isTajweed,
    required this.onToggleTajweed,
    required this.surahName,
    required this.onSurahTap,
    required this.onSettingsTap,
    this.isInMaglis = false,
    this.onMaglisTap,
    this.onMaglisExitTap,
    this.onReturnToMeeting,
    this.maglisRoomCode,
    this.maglisPeerCount = 0,
    this.isRemoteReciting = false,
  });

  MicBarMode get mode => isInMaglis
      ? MicBarMode.maglis
      : (isRecording ? MicBarMode.recording : MicBarMode.normal);

  static ThemeColors get _c => AppState.instance.colors;

  static Color _btnBg(bool isDark, {bool isActive = false}) => isActive
      ? _c.primary.withValues(alpha: isDark ? 0.24 : 0.16)
      : _c.surfaceHigh;

  static Color _btnBorder(bool isDark, {bool isActive = false}) => isActive
      ? _c.primary.withValues(alpha: isDark ? 0.75 : 0.60)
      : _c.border;
 
 

  static Color _btnFg(bool isDark, {bool isActive = false}) => isActive
      ? _c.primary
      : _c.text;

  @override
  Widget build(BuildContext context) {
    final app = AppState.instance;
    final bool isDark = app.isDarkMode;
    final bool isAr = app.isArabic;

    return SafeArea(
      top: false,
      child: RepaintBoundary(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final double maxW = constraints.maxWidth;
            final bool isNarrow = maxW < 360.0;

            final double dockHeight = isNarrow ? 46.0 : 48.0;
            const double dockRadius = 14.0;
            const double hPad = 6.0;
            const double borderW = 1.1;
            const double rightTuck = 4.0;
            final double btnHeight = isNarrow ? 36.0 : 38.0;
            final double returnBtnSize = isNarrow ? 38.0 : 44.0;

            const double protrusion = 4.5;
            final double recHeight = dockHeight + (protrusion * 2.0);
            final double micWidth = isNarrow ? 58.0 : 64.0;

            final double stdBtnWidth = isNarrow ? 38.0 : 42.0;
            final double gap = isNarrow ? 5.0 : 6.0;
            final double maglisGap = isNarrow ? 4.0 : 5.0;

            final double normalWidth =
                math.max(0.0, math.min(maxW - 20.0, 480.0));
            final double recordingWidth = hPad +
                borderW +
                micWidth +
                gap +
                stdBtnWidth +
                gap +
                stdBtnWidth +
                1.0;

            // Reserves room for the external return-to-meeting button on the
            // left of the dock (never overlaps, never hidden on narrow screens).
            final double maglisWidth = math.max(
              0.0,
              maxW - 16.0 - returnBtnSize - 10.0,
            );

            final double targetWidth = switch (mode) {
              MicBarMode.recording => recordingWidth,
              MicBarMode.maglis => maglisWidth,
              MicBarMode.normal => normalWidth,
            };

            final double normalRightMargin =
                math.max(10.0, (maxW - normalWidth) / 2.0);
            final double rightMargin =
                mode == MicBarMode.maglis ? 8.0 : normalRightMargin;

            final double minNormalActionWidth =
                (stdBtnWidth * 2.0) + (gap * 2.0) + 68.0;
            // The maglis row uses Expanded cells (the code box scales down via
            // FittedBox), so it can safely compress this far before the
            // non-overflow guard steps in on extreme split-screen widths.
            const double minMaglisActionWidth = 110.0;

            final Color pillBg =
                _c.surface;
            final Color pillBorder = isRecording
                ? _c.red.withValues(alpha: isDark ? 0.55 : 0.45)
 
                : _c.border;
     
 

            return Padding(
              padding: EdgeInsets.only(
                bottom: 10.0 - protrusion,
                right: rightMargin,
                left: 8.0,
              ),
              child: SizedBox(
                height: recHeight,
                width: double.infinity,
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Positioned(
                      right: 0,
                      bottom: 0,
                      child: SizedBox(
                        width: targetWidth,
                        height: recHeight,
                        child: Stack(
                          clipBehavior: Clip.none,
                          alignment: Alignment.centerRight,
                          children: [
                      // 1. Rectangular-Pill Back Chassis
                      AnimatedContainer(
                        duration: UiMotion.fast,
                        curve: Curves.easeOutCubic,
                        width: targetWidth,
                        height: dockHeight,
                        margin: const EdgeInsets.only(right: rightTuck),
                        padding: const EdgeInsets.only(left: hPad),
                        decoration: BoxDecoration(
                          color: pillBg,
                          borderRadius: BorderRadius.circular(dockRadius),
                          border: Border.all(
                            color: pillBorder,
                            width: borderW,
                          ),
                          boxShadow: [
                            BoxShadow(
                              color: isRecording
                                  ? _c.red.withValues(
                                      alpha: isDark ? 0.22 : 0.14,
                                    )
                                  : Colors.black.withValues(
                                      alpha: isDark ? 0.40 : 0.08,
                                    ),
                              blurRadius: 14,
                              offset: const Offset(0, 4),
                            ),
                          ],
                        ),
                        child: Directionality(
                          textDirection: TextDirection.rtl,
                          child: Row(
                            children: [
                              SizedBox(
                                width: micWidth - rightTuck - borderW,
                              ),
                              SizedBox(
                                width:
                                    mode == MicBarMode.maglis ? maglisGap : gap,
                              ),
                              Expanded(
                                child: AnimatedSwitcher(
                                  duration: UiMotion.fast,
                                  switchInCurve: Curves.easeOutCubic,
                                  switchOutCurve: Curves.easeInCubic,
                                  layoutBuilder:
                                      (currentChild, previousChildren) {
                                    return Stack(
                                      clipBehavior: Clip.hardEdge,
                                      alignment: Alignment.centerRight,
                                      children: [
                                        ...previousChildren.map(
                                          (w) => IgnorePointer(child: w),
                                        ),
                                        if (currentChild != null) currentChild,
                                      ],
                                    );
                                  },
                                  child: switch (mode) {
                                    // CASE 1: SOLO RECORDING
                                    MicBarMode.recording =>
                                      SingleChildScrollView(
                                        key: const ValueKey('mode_recording'),
                                        scrollDirection: Axis.horizontal,
                                        physics:
                                            const NeverScrollableScrollPhysics(),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            _buildActionButton(
                                              child: Icon(
                                                isBlur
                                                    ? Icons
                                                        .visibility_off_rounded
                                                    : Icons.visibility_rounded,
                                                size: 18.5,
                                                color: _btnFg(
                                                  isDark,
                                                  isActive: isBlur,
                                                ),
                                              ),
                                              tooltip: isAr
                                                  ? 'إخفاء الآيات'
                                                  : 'Hide Verses',
                                              isActive: isBlur,
                                              isDark: isDark,
                                              width: stdBtnWidth,
                                              height: btnHeight,
                                              dockHeight: dockHeight,
                                              onTap: onToggleBlur,
                                            ),
                                            SizedBox(width: gap),
                                            _buildActionButton(
                                              child: Icon(
                                                isTajweed
                                                    ? Icons
                                                        .record_voice_over_rounded
                                                    : Icons
                                                        .record_voice_over_outlined,
                                                size: 18.5,
                                                color: _btnFg(
                                                  isDark,
                                                  isActive: isTajweed,
                                                ),
                                              ),
                                              tooltip: isAr
                                                  ? 'أحكام التجويد'
                                                  : 'Tajweed Rules',
                                              isActive: isTajweed,
                                              isDark: isDark,
                                              width: stdBtnWidth,
                                              height: btnHeight,
                                              dockHeight: dockHeight,
                                              onTap: onToggleTajweed,
                                            ),
                                          ],
                                        ),
                                      ),

                                    // CASE 2: MAGLIS SESSION
                                    MicBarMode.maglis =>
                                      _NonOverflowingActionRow(
                                        key: const ValueKey('mode_maglis'),
                                        minWidth: minMaglisActionWidth,
                                        child: Row(
                                          children: [
                                            Expanded(
                                              flex: 10,
                                              child: _buildActionButton(
                                                child: Icon(
                                                  isBlur
                                                      ? Icons
                                                          .visibility_off_rounded
                                                      : Icons
                                                          .visibility_rounded,
                                                  size: 18.0,
                                                  color: _btnFg(
                                                    isDark,
                                                    isActive: isBlur,
                                                  ),
                                                ),
                                                tooltip: isAr
                                                    ? 'إخفاء الآيات'
                                                    : 'Hide Verses',
                                                isActive: isBlur,
                                                isDark: isDark,
                                                height: btnHeight,
                                                dockHeight: dockHeight,
                                                onTap: onToggleBlur,
                                              ),
                                            ),
                                            SizedBox(width: maglisGap),
                                            Expanded(
                                              flex: 10,
                                              child: _buildActionButton(
                                                child: Icon(
                                                  isTajweed
                                                      ? Icons
                                                          .record_voice_over_rounded
                                                      : Icons
                                                          .record_voice_over_outlined,
                                                  size: 18.0,
                                                  color: _btnFg(
                                                    isDark,
                                                    isActive: isTajweed,
                                                  ),
                                                ),
                                                tooltip: isAr
                                                    ? 'أحكام التجويد'
                                                    : 'Tajweed Rules',
                                                isActive: isTajweed,
                                                isDark: isDark,
                                                height: btnHeight,
                                                dockHeight: dockHeight,
                                                onTap: onToggleTajweed,
                                              ),
                                            ),
                                            SizedBox(width: maglisGap),
                                            Expanded(
                                              flex: 10,
                                              child: _buildActionButton(
                                                child: _EmptyMushafIcon(
                                                  size: 18.0,
                                                  color: _btnFg(isDark),
                                                ),
                                                tooltip: isAr
                                                    ? 'اختيار السورة'
                                                    : 'Select Surah',
                                                isActive: false,
                                                isDark: isDark,
                                                height: btnHeight,
                                                dockHeight: dockHeight,
                                                onTap: onSurahTap,
                                              ),
                                            ),
                                            SizedBox(width: maglisGap),
                                            Expanded(
                                              flex: 25,
                                              child: _buildMaglisSessionBox(
                                                height: btnHeight,
                                                dockHeight: dockHeight,
                                                isDark: isDark,
                                                isAr: isAr,
                                                isNarrow: isNarrow,
                                              ),
                                            ),
                                            SizedBox(width: maglisGap),
                                            Expanded(
                                              flex: 11,
                                              child: _buildLeaveButton(
                                                height: btnHeight,
                                                dockHeight: dockHeight,
                                                isAr: isAr,
                                                onTap: onMaglisExitTap ?? () {},
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),

                                    // CASE 3: NORMAL READING
                                    // Minimal dock: settings, meeting, surah,
                                    // record — reading stays the hero. The
                                    // meeting key is styled exactly like the
                                    // settings key so both read as standard
                                    // dock buttons.
                                    MicBarMode.normal =>
                                      Directionality(
                                        textDirection: TextDirection.ltr,
                                        child: _NonOverflowingActionRow(
                                          key: const ValueKey('mode_normal'),
                                          minWidth: minNormalActionWidth,
                                          child: Row(
                                            children: [
                                              _buildActionButton(
                                                child: Icon(
                                                  Icons.settings_rounded,
                                                  size: isNarrow ? 18.0 : 19.0,
                                                  color: _btnFg(isDark),
                                                ),
                                                tooltip: isAr
                                                    ? 'الإعدادات'
                                                    : 'Settings',
                                                isActive: false,
                                                isDark: isDark,
                                                width: stdBtnWidth,
                                                height: btnHeight,
                                                dockHeight: dockHeight,
                                                onTap: onSettingsTap,
                                              ),
                                              SizedBox(width: gap),
                                              _buildActionButton(
                                                child: Icon(
                                                  Icons.videocam_rounded,
                                                  size: isNarrow ? 18.0 : 19.0,
                                                  color: _btnFg(isDark),
                                                ),
                                                tooltip: isAr
                                                    ? 'اجتماع القرآن'
                                                    : 'Quran Meeting',
                                                isActive: false,
                                                isDark: isDark,
                                                width: stdBtnWidth,
                                                height: btnHeight,
                                                dockHeight: dockHeight,
                                                onTap: () {
                                                  HapticFeedback.selectionClick();
                                                  onMaglisTap?.call();
                                                },
                                              ),
                                              SizedBox(width: gap),
                                              Expanded(
                                                child: _buildSurahPill(
                                                  isDark: isDark,
                                                  isAr: isAr,
                                                  isNarrow: isNarrow,
                                                  height: btnHeight,
                                                  dockHeight: dockHeight,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                  },
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),

                      // 2. Protruding Hero Record Key (Flush with right edge)
                      Positioned(
                        top: 0.0,
                        bottom: 0.0,
                        right: 0.0,
                        child: _buildMicButton(
                          width: micWidth,
                          height: recHeight,
                          isDark: isDark,
                        ),
                      ),
                          ],
                        ),
                      ),
                    ),
                    if (mode == MicBarMode.maglis)
                      Positioned(
                        left: 0,
                        bottom: 4.5 + ((dockHeight - returnBtnSize) / 2),
                        child: _buildReturnToMeetingButton(
                          size: returnBtnSize,
                          isAr: isAr,
                          isDark: isDark,
                          onTap: onReturnToMeeting ?? () {},
                        ),
                      ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildMicButton({
    required double width,
    required double height,
    required bool isDark,
  }) {
    final ThemeColors theme = _c;
    // Theme-following record key: idle uses the palette primary, recording uses
    // the palette's red. No hard-coded green that fights sepia / dark themes.
    final List<Color> gradient = isRecording
        ? [theme.red, Color.lerp(theme.red, Colors.black, 0.20)!]
        : [theme.primary, Color.lerp(theme.primary, Colors.black, 0.22)!];

    // The hero key deserves a name too: new readers should not have to guess
    // that the big button starts the recitation.
    final bool ar = AppState.instance.isArabic;
    return Tooltip(
      message: isRecording
          ? (ar ? 'إيقاف التلاوة' : 'Stop reciting')
          : (ar ? 'ابدأ التلاوة' : 'Recite'),
      waitDuration: const Duration(milliseconds: 350),
      child: _TapScale(
      onTap: onMic,
      child: Container(
        width: width,
        height: height,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(UiRadius.md),
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: gradient,
          ),
          border: Border.all(
            color: Colors.white.withValues(alpha: isDark ? 0.40 : 0.65),
            width: 1.3,
          ),
          boxShadow: [
            BoxShadow(
              color: gradient[0].withValues(alpha: isDark ? 0.38 : 0.25),
              blurRadius: 10,
              offset: const Offset(0, 3),
            ),
          ],
        ),
        alignment: Alignment.center,
        child: isLoadingEngine
            ? ValueListenableBuilder<ModelDownloadProgress>(
                valueListenable: AppState.instance.modelDownloadNotifier,
                builder: (context, dl, _) {
                  final bool hasProgress =
                      dl.isDownloading && dl.loadedBytes > 0;
                  final double? progressVal = hasProgress ? dl.progress : null;
                  final String pctText = '${dl.percent}%';
                  final String mbText = dl.totalBytes > 0
                      ? '${dl.loadedMB.toInt()}/${dl.totalMB.toInt()} MB'
                      : '${dl.loadedMB.toInt()} MB';

                  return FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 2.0),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Stack(
                            alignment: Alignment.center,
                            children: [
                              SizedBox(
                                width: 21,
                                height: 21,
                                child: CircularProgressIndicator(
                                  value: progressVal,
                                  strokeWidth: 2.1,
                                  color: Colors.white,
                                  backgroundColor:
                                      Colors.white.withValues(alpha: 0.25),
                                ),
                              ),
                              if (hasProgress && dl.progress != null)
                                Text(
                                  pctText,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 7.5,
                                    fontWeight: FontWeight.w900,
                                    letterSpacing: -0.5,
                                  ),
                                ),
                            ],
                          ),
                          if (hasProgress) ...[
                            const SizedBox(height: 2),
                            Text(
                              mbText,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 8.0,
                                fontWeight: FontWeight.w700,
                                letterSpacing: -0.2,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  );
                },
              )
            : (isRecording
                ? const _AudioWaveform()
                : const Icon(
                    Icons.mic_rounded,
                    color: Colors.white,
                    size: 25.5,
                  )),
      ),
      ),
    );
  }

  Widget _buildActionButton({
    required Widget child,
    required String tooltip,
    required bool isActive,
    required bool isDark,
    double? width,
    required double height,
    required double dockHeight,
    required VoidCallback onTap,
  }) {
    return Tooltip(
      message: tooltip,
      waitDuration: const Duration(milliseconds: 350),
      child: _TapScale(
        onTap: onTap,
        child: SizedBox(
          width: width,
          height: dockHeight,
          child: Center(
            child: Container(
              width: width ?? double.infinity,
              height: height,
              decoration: BoxDecoration(
                color: _btnBg(isDark, isActive: isActive),
                borderRadius: BorderRadius.circular(UiRadius.xs),
                border: Border.all(
                  color: _btnBorder(isDark, isActive: isActive),
                  width: isActive ? 1.2 : 1.0,
                ),
              ),
              alignment: Alignment.center,
              child: child,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildMaglisSessionBox({
    required double height,
    required double dockHeight,
    required bool isDark,
    required bool isAr,
    required bool isNarrow,
  }) {
    final String rawCode = maglisRoomCode ?? '';
    final String displayCode =
        QuranTypography.formatDigits(rawCode, isArabic: isAr);
    final int count = maglisPeerCount > 0 ? maglisPeerCount : 1;
    final String countDisplay =
        QuranTypography.formatDigits(count.toString(), isArabic: isAr);
    final Color fgColor = _btnFg(isDark);

    return Tooltip(
      message:
          isAr ? 'رمز المجلس (اضغط لنسخ الرمز)' : 'Maglis Code (tap to copy)',
      waitDuration: const Duration(milliseconds: 350),
      child: _TapScale(
        onTap: () {
          if (rawCode.isNotEmpty) {
            Clipboard.setData(ClipboardData(text: rawCode));
            AppState.instance.showBanner(
              AppBannerInfo(
                id: 'maglis_code_copied',
                messageAr:
                    'تم نسخ رمز المجلس: \u202A${QuranTypography.formatDigits(rawCode, isArabic: true)}\u202C',
                messageEn: 'Maglis code copied: $rawCode',
                icon: Icons.copy_rounded,
                customDuration: const Duration(seconds: 2),
              ),
            );
          }
        },
        child: SizedBox(
          height: dockHeight,
          child: Center(
            child: Container(
              height: height,
              padding: EdgeInsets.symmetric(horizontal: isNarrow ? 5.0 : 8.0),
              decoration: BoxDecoration(
                color: _btnBg(isDark, isActive: isRemoteReciting),
                borderRadius: BorderRadius.circular(UiRadius.xs),
                border: Border.all(
                  color: _btnBorder(isDark, isActive: isRemoteReciting),
                  width: 1.0,
                ),
              ),
              alignment: Alignment.center,
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Directionality(
                  textDirection: TextDirection.ltr,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        displayCode.isEmpty ? '----' : displayCode,
                        maxLines: 1,
                        style: TextStyle(
                          fontFamily: UiFont.body,
                          color: fgColor,
                          fontWeight: FontWeight.w800,
                          fontSize: isNarrow ? 13.5 : 14.5,
                          letterSpacing: 1.1,
                          height: 1.05,
                        ),
                      ),
                      Container(
                        width: 1.0,
                        height: 14.0,
                        margin: const EdgeInsets.symmetric(horizontal: 6.0),
                        color: isDark
                            ? Colors.white.withValues(alpha: 0.14)
                            : Colors.black.withValues(alpha: 0.12),
                      ),
                      _OneMemberIcon(
                        size: isNarrow ? 13.5 : 14.5,
                        color: fgColor,
                      ),
                      const SizedBox(width: 3.0),
                      Text(
                        countDisplay,
                        maxLines: 1,
                        style: TextStyle(
                          fontFamily: UiFont.body,
                          color: fgColor,
                          fontWeight: FontWeight.w800,
                          fontSize: isNarrow ? 12.5 : 13.5,
                          height: 1.05,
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

  Widget _buildLeaveButton({
    required double height,
    required double dockHeight,
    required bool isAr,
    required VoidCallback onTap,
  }) {
    return Tooltip(
      message: isAr ? 'مغادرة المجلس' : 'Leave Maglis',
      waitDuration: const Duration(milliseconds: 350),
      child: _TapScale(
        onTap: onTap,
        child: SizedBox(
          height: dockHeight,
          child: Center(
            child: Container(
              width: double.infinity,
              height: height,
              decoration: BoxDecoration(
                color: const Color(0xFFF43F5E),
                borderRadius: BorderRadius.circular(UiRadius.xs),
              ),
              alignment: Alignment.center,
              child: const Icon(
                Icons.call_end_rounded,
                size: 18.0,
                color: Colors.white,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildReturnToMeetingButton({
    required double size,
    required bool isAr,
    required bool isDark,
    required VoidCallback onTap,
  }) {
    final ThemeColors c = _c;
    return Tooltip(
      message: isAr ? 'العودة إلى الاجتماع' : 'Back to meeting',
      waitDuration: const Duration(milliseconds: 350),
      child: _TapScale(
        onTap: onTap,
        child: SizedBox(
          width: size,
          height: size,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Container(
                width: size,
                height: size,
                decoration: BoxDecoration(
                  color: c.surface,
                  borderRadius: BorderRadius.circular(UiRadius.sm),
                  border: Border.all(
                    color: c.primary.withValues(alpha: isDark ? 0.55 : 0.45),
                    width: 1.2,
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black
                          .withValues(alpha: isDark ? 0.40 : 0.10),
                      blurRadius: 12,
                      offset: const Offset(0, 4),
                    ),
                  ],
                ),
                alignment: Alignment.center,
                child: Icon(
                  Icons.videocam_rounded,
                  size: size * 0.46,
                  color: c.primary,
                ),
              ),
              Positioned(
                top: -2,
                right: -2,
                child: Container(
                  width: 11,
                  height: 11,
                  decoration: BoxDecoration(
                    color: const Color(0xFF3DDC84),
                    shape: BoxShape.circle,
                    border: Border.all(color: c.surface, width: 2),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSurahPill({
    required bool isDark,
    required bool isAr,
    required bool isNarrow,
    required double height,
    required double dockHeight,
  }) {
    final Color fgColor = _btnFg(isDark);

    return _TapScale(
      onTap: onSurahTap,
      child: SizedBox(
        height: dockHeight,
        child: Center(
          child: Container(
            height: height,
            padding: EdgeInsets.symmetric(horizontal: isNarrow ? 8.0 : 11.0),
            decoration: BoxDecoration(
              color: _btnBg(isDark),
              borderRadius: BorderRadius.circular(UiRadius.xs),
              border: Border.all(color: _btnBorder(isDark), width: 1.0),
            ),
            child: Row(
              children: [
                _EmptyMushafIcon(
                  size: isNarrow ? 16.5 : 17.5,
                  color: fgColor,
                ),
                SizedBox(width: isNarrow ? 5.0 : 7.0),
                Expanded(
                  child: Text(
                    surahName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontFamily: UiFont.body,
                      color: fgColor,
                      fontSize: isNarrow ? 12.5 : (isAr ? 13.5 : 13.0),
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                Icon(
                  Icons.keyboard_arrow_down_rounded,
                  color: isDark
                      ? const Color(0xFF94A3B8)
                      : const Color(0xFF64748B),
                  size: isNarrow ? 15.0 : 16.5,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Prevents RenderFlex Overflow During Collapse / Decollapse Width Transitions
// ─────────────────────────────────────────────────────────────────────────────
class _NonOverflowingActionRow extends StatelessWidget {
  final double minWidth;
  final Widget child;

  const _NonOverflowingActionRow({
    super.key,
    required this.minWidth,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth >= minWidth) {
          return child;
        }
        return ClipRect(
          child: OverflowBox(
            minWidth: minWidth,
            maxWidth: minWidth,
            alignment: Alignment.centerRight,
            child: SizedBox(
              width: minWidth,
              child: child,
            ),
          ),
        );
      },
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Compact 1-Member Vector Icon (Used in Maglis Label Box to save number space)
// ─────────────────────────────────────────────────────────────────────────────
class _OneMemberIcon extends StatelessWidget {
  final double size;
  final Color color;

  const _OneMemberIcon({required this.size, required this.color});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(painter: _OneMemberPainter(color)),
    );
  }
}

class _OneMemberPainter extends CustomPainter {
  final Color color;
  _OneMemberPainter(this.color);

  static final Paint _paint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round
    ..isAntiAlias = true;

  @override
  void paint(Canvas canvas, Size size) {
    final double w = size.width;
    final double h = size.height;
    _paint
      ..color = color
      ..strokeWidth = w * 0.11;

    canvas.drawCircle(Offset(w * 0.50, h * 0.30), w * 0.17, _paint);
    canvas.drawArc(
      Rect.fromCenter(
        center: Offset(w * 0.50, h * 0.78),
        width: w * 0.62,
        height: h * 0.48,
      ),
      math.pi * 1.10,
      math.pi * 0.80,
      false,
      _paint,
    );
  }

  @override
  bool shouldRepaint(covariant _OneMemberPainter old) => old.color != color;
}

// ─────────────────────────────────────────────────────────────────────────────
// Empty Open Mushaf Vector Icon (No inner lines)
// ─────────────────────────────────────────────────────────────────────────────
class _EmptyMushafIcon extends StatelessWidget {
  final double size;
  final Color color;

  const _EmptyMushafIcon({required this.size, required this.color});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(painter: _EmptyMushafPainter(color)),
    );
  }
}

class _EmptyMushafPainter extends CustomPainter {
  final Color color;
  _EmptyMushafPainter(this.color);

  final Paint _paint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round
    ..isAntiAlias = true;

  final Path _path = Path();

  @override
  void paint(Canvas canvas, Size size) {
    final double w = size.width;
    final double h = size.height;
    _paint
      ..color = color
      ..strokeWidth = w * 0.095;

    _path.reset();
    _path
      ..moveTo(w * 0.50, h * 0.25)
      ..quadraticBezierTo(w * 0.31, h * 0.17, w * 0.12, h * 0.23)
      ..lineTo(w * 0.12, h * 0.75)
      ..quadraticBezierTo(w * 0.31, h * 0.69, w * 0.50, h * 0.79)
      ..moveTo(w * 0.50, h * 0.25)
      ..quadraticBezierTo(w * 0.69, h * 0.17, w * 0.88, h * 0.23)
      ..lineTo(w * 0.88, h * 0.75)
      ..quadraticBezierTo(w * 0.69, h * 0.69, w * 0.50, h * 0.79);

    canvas.drawPath(_path, _paint);
    canvas.drawLine(
      Offset(w * 0.50, h * 0.25),
      Offset(w * 0.50, h * 0.80),
      _paint,
    );
  }

  @override
  bool shouldRepaint(covariant _EmptyMushafPainter old) => old.color != color;
}

// ─────────────────────────────────────────────────────────────────────────────
// Smooth 4-Bar Audio Waveform
// ─────────────────────────────────────────────────────────────────────────────
class _AudioWaveform extends StatefulWidget {
  const _AudioWaveform();

  @override
  State<_AudioWaveform> createState() => _AudioWaveformState();
}

class _AudioWaveformState extends State<_AudioWaveform>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;
  bool _isCurrentRoute = true;
  Animation<double>? _secondaryAnimation;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1600),
    );
    if (!AppModalRouteObserver.instance.isModalOpen) {
      _ctrl.repeat();
    }
    AppModalRouteObserver.instance.activeModalsNotifier
        .addListener(_onModalStateChanged);
  }

  void _onModalStateChanged() {
    if (!mounted) return;
    _syncAnimationState();
  }

  void _syncAnimationState() {
    final bool isModalOpen = AppModalRouteObserver.instance.isModalOpen;
    final bool isCovered = !_isCurrentRoute ||
        isModalOpen ||
        (_secondaryAnimation != null && !_secondaryAnimation!.isDismissed);

    if (isCovered) {
      if (_ctrl.isAnimating) _ctrl.stop();
    } else {
      if (!_ctrl.isAnimating) _ctrl.repeat();
    }
  }

  void _onSecondaryStatus(AnimationStatus status) {
    if (!mounted) return;
    _syncAnimationState();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    final isCurrent = route?.isCurrent ?? true;
    _isCurrentRoute = isCurrent;

    final newSecondary = route?.secondaryAnimation;
    if (newSecondary != _secondaryAnimation) {
      _secondaryAnimation?.removeStatusListener(_onSecondaryStatus);
      _secondaryAnimation = newSecondary;
      _secondaryAnimation?.addStatusListener(_onSecondaryStatus);
    }

    _syncAnimationState();
  }

  @override
  void dispose() {
    AppModalRouteObserver.instance.activeModalsNotifier
        .removeListener(_onModalStateChanged);
    _secondaryAnimation?.removeStatusListener(_onSecondaryStatus);
    _secondaryAnimation = null;
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: SizedBox(
        width: 22,
        height: 18,
        child: AnimatedBuilder(
          animation: _ctrl,
          builder: (context, _) =>
              CustomPaint(painter: _WaveformPainter(_ctrl.value)),
        ),
      ),
    );
  }
}

class _WaveformPainter extends CustomPainter {
  final double progress;
  _WaveformPainter(this.progress);

  static final Paint _paint = Paint()..color = Colors.white;

  @override
  void paint(Canvas canvas, Size size) {
    final double t = progress * 2.0 * math.pi;
    const double barW = 2.6;
    const double gap = 2.6;
    double x = (size.width - (4 * barW + 3 * gap)) / 2.0;
    final double cy = size.height / 2.0;

    void drawBar(double h) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(x, cy - h / 2.0, barW, h),
          const Radius.circular(1.3),
        ),
        _paint,
      );
      x += barW + gap;
    }

    drawBar(6.0 + 3.0 * math.sin(t));
    drawBar(10.0 + 4.5 * math.sin(t + 1.4));
    drawBar(9.5 + 4.0 * math.sin(t + 2.8));
    drawBar(6.5 + 3.0 * math.sin(t + 4.2));
  }

  @override
  bool shouldRepaint(covariant _WaveformPainter old) =>
      old.progress != progress;
}

// ─────────────────────────────────────────────────────────────────────────────
// Ultra-Fast Forgiving Touch Handler (Zero GestureArena Delay, Zero setState)
// ─────────────────────────────────────────────────────────────────────────────
class _TapScale extends StatefulWidget {
  final Widget child;
  final VoidCallback onTap;

  const _TapScale({
    required this.child,
    required this.onTap,
  });

  @override
  State<_TapScale> createState() => _TapScaleState();
}

class _TapScaleState extends State<_TapScale> {
  final ValueNotifier<bool> _down = ValueNotifier<bool>(false);
  Offset? _downPos;

  @override
  void dispose() {
    _down.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: (event) {
        _downPos = event.position;
        _down.value = true;
      },
      onPointerUp: (event) {
        final bool wasDown = _down.value;
        _down.value = false;
        if (wasDown && _downPos != null) {
          // 36px forgiving radius so natural thumb roll or light tap never cancels
          if ((event.position - _downPos!).distance <= 36.0) {
            widget.onTap();
          }
        }
        _downPos = null;
      },
      onPointerCancel: (_) {
        _down.value = false;
        _downPos = null;
      },
      child: ValueListenableBuilder<bool>(
        valueListenable: _down,
        builder: (context, isDown, child) {
          return AnimatedScale(
            scale: isDown ? 0.94 : 1.0,
            duration: UiMotion.instant,
            curve: Curves.easeOutCubic,
            child: child,
          );
        },
        child: widget.child,
      ),
    );
  }
}
