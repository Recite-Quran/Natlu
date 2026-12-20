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

  Color _btnBg(bool isDark, {bool isActive = false}) => isActive
      ? c.primary.withValues(alpha: isDark ? 0.24 : 0.16)
      : c.surfaceHigh;

  Color _btnBorder(bool isDark, {bool isActive = false}) => isActive
      ? c.primary.withValues(alpha: isDark ? 0.75 : 0.60)
      : c.border;

  Color _btnFg(bool isDark, {bool isActive = false}) =>
      isActive ? c.primary : c.text;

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

            const double protrusion = 4.5;
            final double recHeight = dockHeight + (protrusion * 2.0);
            final double micWidth = isNarrow ? 58.0 : 64.0;

            final double stdBtnWidth = isNarrow ? 38.0 : 42.0;
            final double gap = isNarrow ? 5.0 : 6.0;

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
            final double maglisWidth = recordingWidth + gap + stdBtnWidth;

            final double targetWidth = switch (mode) {
              MicBarMode.recording => recordingWidth,
              MicBarMode.maglis => maglisWidth,
              MicBarMode.normal => normalWidth,
            };

            final double miniCloseW = isNarrow ? 32.0 : 36.0;
            final double miniDockWidth =
                (hPad * 2.0) + (borderW * 2.0) + stdBtnWidth + gap + miniCloseW;

            final double normalRightMargin =
                math.max(10.0, (maxW - normalWidth) / 2.0);
            final double maxSafeMaglisRight = math.max(
              8.0,
              maxW - maglisWidth - miniDockWidth - 16.0,
            );
            final double rightMargin = mode == MicBarMode.maglis
                ? math.min(normalRightMargin, maxSafeMaglisRight)
                : normalRightMargin;

            final double minNormalActionWidth =
                (stdBtnWidth * 2.0) + (gap * 2.0) + 68.0;

            final Color pillBg = c.surface;
            final Color pillBorder = isRecording
                ? c.red.withValues(alpha: isDark ? 0.55 : 0.45)
                : c.border;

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
                                        ? c.red.withValues(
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
                                    SizedBox(width: gap),
                                    Expanded(
                                      child: AnimatedSwitcher(
                                        duration: UiMotion.fast,
                                        switchInCurve: Curves.easeOutCubic,
                                        switchOutCurve: Curves.easeInCubic,
                                        layoutBuilder: (
                                          currentChild,
                                          previousChildren,
                                        ) {
                                          return Stack(
                                            clipBehavior: Clip.hardEdge,
                                            alignment: Alignment.centerRight,
                                            children: [
                                              ...previousChildren.map(
                                                (w) => IgnorePointer(child: w),
                                              ),
                                              if (currentChild != null)
                                                currentChild,
                                            ],
                                          );
                                        },
                                        child: switch (mode) {
                                          // CASE 1: SOLO RECORDING
                                          MicBarMode.recording =>
                                            SingleChildScrollView(
                                              key: const ValueKey(
                                                  'mode_recording'),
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
                                                          : Icons
                                                              .visibility_rounded,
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

                                          // CASE 2: MAGLIS SESSION (shrunk like recording + small Surah selector)
                                          MicBarMode.maglis =>
                                            SingleChildScrollView(
                                              key: const ValueKey('mode_maglis'),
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
                                                          : Icons
                                                              .visibility_rounded,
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
                                                  SizedBox(width: gap),
                                                  _buildActionButton(
                                                    child: _EmptyMushafIcon(
                                                      size: 18.0,
                                                      color: _btnFg(isDark),
                                                    ),
                                                    tooltip: isAr
                                                        ? 'اختيار السورة'
                                                        : 'Select Surah',
                                                    isActive: false,
                                                    isDark: isDark,
                                                    width: stdBtnWidth,
                                                    height: btnHeight,
                                                    dockHeight: dockHeight,
                                                    onTap: onSurahTap,
                                                  ),
                                                ],
                                              ),
                                            ),

                                          // CASE 3: NORMAL READING
                                          MicBarMode.normal => Directionality(
                                              textDirection: TextDirection.ltr,
                                              child: _NonOverflowingActionRow(
                                                key: const ValueKey(
                                                    'mode_normal'),
                                                minWidth: minNormalActionWidth,
                                                child: Row(
                                                  children: [
                                                    _buildActionButton(
                                                      child: Icon(
                                                        Icons.settings_rounded,
                                                        size: isNarrow
                                                            ? 18.0
                                                            : 19.0,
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
                                                      child: MeetingLogoIcon(
                                                        size: isNarrow
                                                            ? 19.0
                                                            : 20.0,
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
                                                        HapticFeedback
                                                            .selectionClick();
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
                        left: 0.0,
                        bottom: protrusion,
                        child: _buildMinimizedMeetingDock(
                          dockHeight: dockHeight,
                          dockRadius: dockRadius,
                          borderW: borderW,
                          hPad: hPad,
                          btnHeight: btnHeight,
                          meetingBtnW: stdBtnWidth,
                          closeBtnW: miniCloseW,
                          gap: gap,
                          isAr: isAr,
                          isDark: isDark,
                          onReturn: onReturnToMeeting ?? () {},
                          onEndCall: onMaglisExitTap ?? () {},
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
    final List<Color> gradient = isRecording
        ? [c.red, Color.lerp(c.red, Colors.black, 0.20)!]
        : [c.primary, Color.lerp(c.primary, Colors.black, 0.22)!];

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
                    final double? progressVal =
                        hasProgress ? dl.progress : null;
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

  Widget _buildMinimizedMeetingDock({
    required double dockHeight,
    required double dockRadius,
    required double borderW,
    required double hPad,
    required double btnHeight,
    required double meetingBtnW,
    required double closeBtnW,
    required double gap,
    required bool isAr,
    required bool isDark,
    required VoidCallback onReturn,
    required VoidCallback onEndCall,
  }) {
    final int memberCount = maglisPeerCount > 0 ? maglisPeerCount : 1;
    final Color closeFg =
        c.error.computeLuminance() > 0.45 ? Colors.black : Colors.white;

    return Directionality(
      textDirection: TextDirection.ltr,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Container(
            height: dockHeight,
            padding: EdgeInsets.symmetric(horizontal: hPad),
            decoration: BoxDecoration(
              color: c.surface,
              borderRadius: BorderRadius.circular(dockRadius),
              border: Border.all(color: c.border, width: borderW),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: isDark ? 0.40 : 0.08),
                  blurRadius: 14,
                  offset: const Offset(0, 4),
                ),
              ],
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Tooltip(
                  message: isAr ? 'العودة إلى الاجتماع' : 'Back to meeting',
                  waitDuration: const Duration(milliseconds: 350),
                  child: _TapScale(
                    onTap: onReturn,
                    child: Container(
                      width: meetingBtnW,
                      height: btnHeight,
                      decoration: BoxDecoration(
                        color: c.primary.withValues(
                          alpha: isDark ? 0.20 : 0.12,
                        ),
                        borderRadius: BorderRadius.circular(UiRadius.xs),
                        border: Border.all(
                          color: c.primary.withValues(
                            alpha: isDark ? 0.50 : 0.35,
                          ),
                          width: 1.0,
                        ),
                      ),
                      alignment: Alignment.center,
                      child: Padding(
                        padding: const EdgeInsets.only(left: 4, top: 3),
                        child: MeetingLogoIcon(
                          size: 18,
                          color: c.primary,
                        ),
                      ),
                    ),
                  ),
                ),
                SizedBox(width: gap),
                Tooltip(
                  message: isAr ? 'إنهاء الاجتماع' : 'End meeting',
                  waitDuration: const Duration(milliseconds: 350),
                  child: _TapScale(
                    onTap: () {
                      HapticFeedback.mediumImpact();
                      onEndCall();
                    },
                    child: Container(
                      width: closeBtnW,
                      height: btnHeight,
                      decoration: BoxDecoration(
                        color: c.error,
                        borderRadius: BorderRadius.circular(UiRadius.xs),
                      ),
                      alignment: Alignment.center,
                      child: Icon(
                        Icons.call_end_rounded,
                        size: 17,
                        color: closeFg,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          Positioned(
            top: 1,
            left: 2,
            child: _AnimatedMemberCountBadge(
              count: memberCount,
              isAr: isAr,
              isActivePulse: isRemoteReciting,
              c: c,
            ),
          ),
        ],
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
                  color: c.textSecondary,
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

/// Animated corner badge on the Maximize Meeting button showing the live
/// member count. Pops with a spring scale + expanding ring wave and slides the
/// digit whenever a member joins or leaves.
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

class _AnimatedMemberCountBadge extends StatefulWidget {
  final int count;
  final bool isAr;
  final bool isActivePulse;
  final ThemeColors c;

  const _AnimatedMemberCountBadge({
    required this.count,
    required this.isAr,
    required this.isActivePulse,
    required this.c,
  });

  @override
  State<_AnimatedMemberCountBadge> createState() =>
      _AnimatedMemberCountBadgeState();
}

class _AnimatedMemberCountBadgeState extends State<_AnimatedMemberCountBadge>
    with SingleTickerProviderStateMixin {
  late final AnimationController _joinCtrl;
  late final Animation<double> _settleScale;
  int _lastCount = 1;

  @override
  void initState() {
    super.initState();
    _lastCount = widget.count;
    _joinCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 280),
    );
    _settleScale = TweenSequence<double>([
      TweenSequenceItem(
        tween: Tween(begin: 1.0, end: 1.12)
            .chain(CurveTween(curve: Curves.easeOutCubic)),
        weight: 45,
      ),
      TweenSequenceItem(
        tween: Tween(begin: 1.12, end: 1.0)
            .chain(CurveTween(curve: Curves.easeInOutCubic)),
        weight: 55,
      ),
    ]).animate(_joinCtrl);
  }

  @override
  void didUpdateWidget(covariant _AnimatedMemberCountBadge oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.count != _lastCount) {
      final int prev = _lastCount;
      final int next = widget.count;
      _lastCount = next;

      HapticFeedback.lightImpact();

      final reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
      if (!reduceMotion) {
        _joinCtrl.forward(from: 0.0);
      }

      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final bool joined = next > prev;
        final String arCount = QuranTypography.toArabicDigits(next);
        AppState.instance.showBanner(AppBannerInfo(
          id: 'maglis_peer_${joined ? 'join' : 'leave'}_$next',
          messageAr: joined
              ? 'انضم مشارك للغرفة ($arCount/٤)'
              : 'غادر مشارك الغرفة ($arCount/٤)',
          messageEn: joined
              ? 'Someone joined ($next/4)'
              : 'Someone left ($next/4)',
          icon: Icons.people_outline_rounded,
          customDuration: const Duration(milliseconds: 2400),
        ));
      });
    }
  }

  @override
  void dispose() {
    _joinCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.c;
    final String label = widget.isAr
        ? QuranTypography.toArabicDigits(widget.count)
        : '${widget.count}';

    return ScaleTransition(
      scale: _settleScale,
      child: Container(
        constraints: const BoxConstraints(minWidth: 16, minHeight: 16),
        padding: const EdgeInsets.symmetric(horizontal: 3),
        decoration: BoxDecoration(
          color: widget.isActivePulse ? c.green : c.primary,
          shape: BoxShape.circle,
          border: Border.all(color: c.surface, width: 1.5),
        ),
        alignment: Alignment.center,
        child: AnimatedSwitcher(
          duration: const Duration(milliseconds: 180),
          transitionBuilder: (child, anim) => SlideTransition(
            position: Tween<Offset>(
              begin: const Offset(0, 0.35),
              end: Offset.zero,
            ).animate(anim),
            child: FadeTransition(opacity: anim, child: child),
          ),
          child: Text(
            label,
            key: ValueKey(label),
            style: TextStyle(
              fontFamily: UiFont.display,
              fontSize: 9.5,
              fontWeight: FontWeight.w800,
              height: 1.0,
              color: c.onPrimary,
            ),
          ),
        ),
      ),
    );
  }
}
