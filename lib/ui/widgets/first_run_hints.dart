import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/app_state.dart';
import '../../core/onboarding_coach.dart';
import '../../core/platform_utils.dart';
import '../design/ui_style.dart';

/// Main-screen non-blocking coach-mark host driven by [OnboardingCoach].
///
/// - **Phase 1 (Opening Tour):** Waits until theme picker & startup dialogs have
///   closed (`ModalRoute.of(context)?.isCurrent == true`), then shows 3 short
///   steps covering only the hidden essentials: Recite, Play Ayah/Word, Meeting.
/// - **Phase 2 (Contextual):** Shows single-step non-blocking tips right after
///   the user starts reciting (Tajweed + Hide) or when the first yellow Tajweed
///   word appears.
class FirstRunHints extends StatefulWidget {
  final bool isRecording;

  const FirstRunHints({
    super.key,
    this.isRecording = false,
  });

  @override
  State<FirstRunHints> createState() => _FirstRunHintsState();
}

enum _TipPointer { downRight, downCenter, downLeft, upCenter }

class _CoachStep {
  final IconData? icon;
  final bool useMeetingLogo;
  final Color Function(ThemeColors c)? accentBuilder;
  final String titleAr;
  final String titleEn;
  final String subAr;
  final String subEn;
  final _TipPointer pointer;

  const _CoachStep({
    this.icon,
    this.useMeetingLogo = false,
    this.accentBuilder,
    required this.titleAr,
    required this.titleEn,
    required this.subAr,
    required this.subEn,
    required this.pointer,
  });
}

class _FirstRunHintsState extends State<FirstRunHints> {
  static const List<_CoachStep> _openingSteps = [
    _CoachStep(
      icon: Icons.mic_rounded,
      titleAr: 'اضغط الميكروفون وابدأ التلاوة',
      titleEn: 'Tap the mic & start reciting',
      subAr: 'المصحف يتبعك كلمة بكلمة ويصحح أخطاءك',
      subEn: 'The Mushaf follows every word live',
      pointer: _TipPointer.downRight,
    ),
    _CoachStep(
      icon: Icons.volume_up_rounded,
      titleAr: 'الاستماع للآية أو الكلمة',
      titleEn: 'Play an ayah or single word',
      subAr: 'المس رقم الآية لسماعها كاملة، أو حدد الآية ثم المس أي كلمة لسماعها',
      subEn: 'Tap an ayah number to play it, or select an ayah then tap any word',
      pointer: _TipPointer.upCenter,
    ),
    _CoachStep(
      useMeetingLogo: true,
      titleAr: 'اجتماع مباشر مع معلمك',
      titleEn: 'Live meeting with your teacher',
      subAr: 'أنشئ غرفة برمز من ٥ أرقام وادعُ حتى ٤ أفراد',
      subEn: 'Create a 5-digit room and invite up to 4 people',
      pointer: _TipPointer.downLeft,
    ),
  ];

  static const _CoachStep _recordingToolsStep = _CoachStep(
    icon: Icons.tune_rounded,
    titleAr: 'أدوات التلاوة والحفظ',
    titleEn: 'Tajweed & memorization tools',
    subAr: 'اضغط التجويد لضبط الأحكام، أو العين لإخفاء الآيات واختبار حفظك',
    subEn: 'Tap Tajweed to toggle rules, or the Eye to hide verses for memory',
    pointer: _TipPointer.downCenter,
  );

  static final _CoachStep _yellowWordStep = _CoachStep(
    icon: Icons.touch_app_rounded,
    accentBuilder: (c) => c.warning,
    titleAr: 'ملاحظة تجويدية',
    titleEn: 'Tajweed note',
    subAr: 'المس الكلمة الصفراء لمعرفة الخطأ والقاعدة',
    subEn: 'Tap the yellow word to see the rule and mistake',
    pointer: _TipPointer.upCenter,
  );

  int _openingIndex = 0;
  Timer? _gateTimer;
  bool _openingGateWaiting = false;
  late final Listenable _listenable = Listenable.merge([
    OnboardingCoach.instance,
    AppState.instance.themeAndLanguageListenable,
  ]);

  @override
  void initState() {
    super.initState();
    AppModalRouteObserver.instance.activeModalsNotifier
        .addListener(_onModalStateChanged);
    _scheduleOpeningGate();
  }

  @override
  void didUpdateWidget(covariant FirstRunHints oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_openingGateWaiting && oldWidget.isRecording && !widget.isRecording) {
      _tryShowOpeningTour();
    }
  }

  @override
  void dispose() {
    _gateTimer?.cancel();
    AppModalRouteObserver.instance.activeModalsNotifier
        .removeListener(_onModalStateChanged);
    super.dispose();
  }

  void _onModalStateChanged() {
    if (_openingGateWaiting && !AppModalRouteObserver.instance.isModalOpen) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _tryShowOpeningTour();
      });
    }
  }

  /// Waits calmly until startup/theme dialogs close before requesting Phase 1.
  void _scheduleOpeningGate() {
    _gateTimer?.cancel();
    _gateTimer = Timer(const Duration(milliseconds: 700), _tryShowOpeningTour);
  }

  Future<void> _tryShowOpeningTour() async {
    if (!mounted) return;
    final coach = OnboardingCoach.instance;
    await coach.ensureLoaded();
    if (!mounted || coach.isSeen(CoachTipId.openingTour)) {
      _openingGateWaiting = false;
      return;
    }

    // Wait while theme picker or any startup dialog is covering this screen.
    final bool isTopRoute = ModalRoute.of(context)?.isCurrent ?? true;
    if (AppModalRouteObserver.instance.isModalOpen ||
        !isTopRoute ||
        widget.isRecording) {
      _openingGateWaiting = true;
      return;
    }

    _openingGateWaiting = false;
    await coach.requestMainTip(CoachTipId.openingTour);
  }

  void _onOpeningNext() {
    HapticFeedback.selectionClick();
    if (_openingIndex < _openingSteps.length - 1) {
      setState(() => _openingIndex++);
    } else {
      OnboardingCoach.instance.markSeen(CoachTipId.openingTour);
    }
  }

  @override
  Widget build(BuildContext context) {
    final coach = OnboardingCoach.instance;
    return ListenableBuilder(
      listenable: _listenable,
      builder: (context, _) {
        final ThemeColors c = AppState.instance.colors;
        final bool isDark = AppState.instance.isDarkMode;
        final bool isAr = AppState.instance.isArabic;
        final CoachTipId? active = coach.activeMainTip;

        Widget child = const SizedBox.shrink(key: ValueKey('coach_none'));

        if (active == CoachTipId.openingTour && !widget.isRecording) {
          child = _CoachBubbleCard(
            key: ValueKey('opening_$_openingIndex'),
            step: _openingSteps[_openingIndex],
            stepIndex: _openingIndex,
            totalSteps: _openingSteps.length,
            c: c,
            isDark: isDark,
            isAr: isAr,
            onPrimary: _onOpeningNext,
            onDismiss: () => coach.markSeen(CoachTipId.openingTour),
          );
        } else if (active == CoachTipId.recordingTools && widget.isRecording) {
          child = _CoachBubbleCard(
            key: const ValueKey('recording_tools'),
            step: _recordingToolsStep,
            stepIndex: 0,
            totalSteps: 1,
            c: c,
            isDark: isDark,
            isAr: isAr,
            onPrimary: () => coach.markSeen(CoachTipId.recordingTools),
            onDismiss: () => coach.markSeen(CoachTipId.recordingTools),
          );
        } else if (active == CoachTipId.yellowTajweedWord) {
          child = _CoachBubbleCard(
            key: const ValueKey('yellow_word'),
            step: _yellowWordStep,
            stepIndex: 0,
            totalSteps: 1,
            c: c,
            isDark: isDark,
            isAr: isAr,
            onPrimary: () => coach.markSeen(CoachTipId.yellowTajweedWord),
            onDismiss: () => coach.markSeen(CoachTipId.yellowTajweedWord),
          );
        }

        return AnimatedSwitcher(
          duration: UiMotion.normal,
          switchInCurve: Curves.easeOutCubic,
          switchOutCurve: Curves.easeInCubic,
          transitionBuilder: (w, anim) => FadeTransition(
            opacity: anim,
            child: SlideTransition(
              position: Tween<Offset>(
                begin: const Offset(0, 0.12),
                end: Offset.zero,
              ).animate(anim),
              child: w,
            ),
          ),
          child: child,
        );
      },
    );
  }
}

/// Reusable non-blocking one-line contextual tip for sheets (Meeting, Surah, etc.).
///
/// Automatically checks [OnboardingCoach] for [tipId], stays out of the way,
/// and smoothly disappears once dismissed or completed.
class ContextualInlineTip extends StatefulWidget {
  final CoachTipId tipId;
  final IconData? icon;
  final String textAr;
  final String textEn;
  final EdgeInsetsGeometry padding;

  const ContextualInlineTip({
    super.key,
    required this.tipId,
    this.icon,
    required this.textAr,
    required this.textEn,
    this.padding = const EdgeInsets.fromLTRB(16, 4, 16, 8),
  });

  @override
  State<ContextualInlineTip> createState() => _ContextualInlineTipState();
}

class _ContextualInlineTipState extends State<ContextualInlineTip> {
  late final Listenable _listenable = Listenable.merge([
    OnboardingCoach.instance,
    AppState.instance.themeAndLanguageListenable,
  ]);

  @override
  void initState() {
    super.initState();
    OnboardingCoach.instance.ensureLoaded();
  }

  @override
  Widget build(BuildContext context) {
    final coach = OnboardingCoach.instance;
    return ListenableBuilder(
      listenable: _listenable,
      builder: (context, _) {
        if (!coach.isLoaded || coach.isSeen(widget.tipId)) {
          return const SizedBox.shrink();
        }
        final ThemeColors c = AppState.instance.colors;
        final bool isDark = AppState.instance.isDarkMode;
        final bool isAr = AppState.instance.isArabic;
        final Color fill = isDark
            ? Colors.white.withValues(alpha: 0.06)
            : c.text.withValues(alpha: 0.045);

        return Padding(
          padding: widget.padding,
          child: Container(
            padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
            decoration: BoxDecoration(
              color: fill,
              borderRadius: BorderRadius.circular(11),
            ),
            child: Row(
              children: [
                if (widget.icon != null) ...[
                  Icon(widget.icon, size: 16, color: c.primary),
                  const SizedBox(width: 8),
                ],
                Expanded(
                  child: Text(
                    isAr ? widget.textAr : widget.textEn,
                    style: UiType.body(
                      c.textSecondary,
                      size: 12,
                      height: 1.35,
                    ),
                  ),
                ),
                InkWell(
                  onTap: () {
                    HapticFeedback.selectionClick();
                    coach.markSeen(widget.tipId);
                  },
                  borderRadius: BorderRadius.circular(16),
                  child: Padding(
                    padding: const EdgeInsets.all(4),
                    child: Icon(
                      Icons.close_rounded,
                      size: 15,
                      color: c.muted,
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _CoachBubbleCard extends StatelessWidget {
  final _CoachStep step;
  final int stepIndex;
  final int totalSteps;
  final ThemeColors c;
  final bool isDark;
  final bool isAr;
  final VoidCallback onPrimary;
  final VoidCallback onDismiss;

  const _CoachBubbleCard({
    super.key,
    required this.step,
    required this.stepIndex,
    required this.totalSteps,
    required this.c,
    required this.isDark,
    required this.isAr,
    required this.onPrimary,
    required this.onDismiss,
  });

  @override
  Widget build(BuildContext context) {
    final bool isMulti = totalSteps > 1;
    final bool isLast = stepIndex == totalSteps - 1;
    final Color accent = step.accentBuilder?.call(c) ?? c.primary;
    final Color surface = isDark ? c.surfaceHigh : c.surface;
    final Color border = isDark
        ? Colors.white.withValues(alpha: 0.12)
        : c.text.withValues(alpha: 0.10);
    final Color iconBg = accent.withValues(alpha: isDark ? 0.18 : 0.11);

    final Alignment pointerAlign = switch (step.pointer) {
      _TipPointer.downRight => const Alignment(0.76, 0),
      _TipPointer.downCenter => Alignment.center,
      _TipPointer.downLeft => const Alignment(-0.34, 0),
      _TipPointer.upCenter => Alignment.center,
    };

    final bool pointsUp = step.pointer == _TipPointer.upCenter;

    final Widget tail = Align(
      alignment: pointerAlign,
      child: CustomPaint(
        size: const Size(16, 8),
        painter: _PointerTailPainter(
          fill: surface,
          border: border,
          pointsUp: pointsUp,
        ),
      ),
    );

    return Align(
      alignment: Alignment.center,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 380),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (pointsUp) tail,
            Container(
              padding: const EdgeInsets.fromLTRB(12, 11, 12, 10),
              decoration: BoxDecoration(
                color: surface,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: border, width: 1.0),
                boxShadow: [
                  BoxShadow(
                    color:
                        Colors.black.withValues(alpha: isDark ? 0.42 : 0.10),
                    blurRadius: 18,
                    offset: const Offset(0, 6),
                  ),
                ],
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Container(
                        width: 36,
                        height: 36,
                        decoration: BoxDecoration(
                          color: iconBg,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        alignment: Alignment.center,
                        child: step.useMeetingLogo
                            ? MeetingLogoIcon(size: 19, color: accent)
                            : Icon(step.icon, size: 19, color: accent),
                      ),
                      const SizedBox(width: 11),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              isAr ? step.titleAr : step.titleEn,
                              style: UiType.display(
                                c.text,
                                size: 13.5,
                                weight: FontWeight.w700,
                                height: 1.25,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              isAr ? step.subAr : step.subEn,
                              style: UiType.body(
                                c.textSecondary,
                                size: 12,
                                height: 1.35,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 4),
                      InkWell(
                        onTap: onDismiss,
                        borderRadius: BorderRadius.circular(20),
                        child: Padding(
                          padding: const EdgeInsets.all(6),
                          child: Icon(
                            Icons.close_rounded,
                            size: 16,
                            color: c.muted,
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (isMulti) ...[
                    const SizedBox(height: 9),
                    Row(
                      children: [
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: List.generate(totalSteps, (i) {
                            final bool active = i == stepIndex;
                            return AnimatedContainer(
                              duration: UiMotion.fast,
                              margin:
                                  const EdgeInsets.symmetric(horizontal: 2.5),
                              width: active ? 16 : 5,
                              height: 5,
                              decoration: BoxDecoration(
                                color: active
                                    ? accent
                                    : c.muted.withValues(alpha: 0.32),
                                borderRadius:
                                    BorderRadius.circular(UiRadius.pill),
                              ),
                            );
                          }),
                        ),
                        const Spacer(),
                        InkWell(
                          onTap: onPrimary,
                          borderRadius: BorderRadius.circular(8),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 4,
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  isLast
                                      ? (isAr ? 'فهمت' : 'Got it')
                                      : (isAr ? 'التالي' : 'Next'),
                                  style: UiType.display(
                                    accent,
                                    size: 12.5,
                                    weight: FontWeight.w700,
                                  ),
                                ),
                                if (!isLast) ...[
                                  const SizedBox(width: 2),
                                  Icon(
                                    isAr
                                        ? Icons.chevron_left_rounded
                                        : Icons.chevron_right_rounded,
                                    size: 16,
                                    color: accent,
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
            if (!pointsUp) tail,
          ],
        ),
      ),
    );
  }
}

class _PointerTailPainter extends CustomPainter {
  static final Paint _fillPaint = Paint()..style = PaintingStyle.fill;
  static final Paint _strokePaint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.0
    ..strokeJoin = StrokeJoin.round;
  static final Path _fillPath = Path();
  static final Path _strokePath = Path();

  final Color fill;
  final Color border;
  final bool pointsUp;

  const _PointerTailPainter({
    required this.fill,
    required this.border,
    required this.pointsUp,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final double w = size.width;
    final double h = size.height;

    _fillPath.reset();
    if (pointsUp) {
      _fillPath
        ..moveTo(0, h + 1)
        ..lineTo(w * 0.5, 0)
        ..lineTo(w, h + 1)
        ..close();
    } else {
      _fillPath
        ..moveTo(0, -1)
        ..lineTo(w * 0.5, h)
        ..lineTo(w, -1)
        ..close();
    }

    _fillPaint.color = fill;
    canvas.drawPath(_fillPath, _fillPaint);

    _strokePath.reset();
    if (pointsUp) {
      _strokePath
        ..moveTo(0.5, h)
        ..lineTo(w * 0.5, 0.5)
        ..lineTo(w - 0.5, h);
    } else {
      _strokePath
        ..moveTo(0.5, 0)
        ..lineTo(w * 0.5, h - 0.5)
        ..lineTo(w - 0.5, 0);
    }

    _strokePaint.color = border;
    canvas.drawPath(_strokePath, _strokePaint);
  }

  @override
  bool shouldRepaint(covariant _PointerTailPainter oldDelegate) =>
      oldDelegate.fill != fill ||
      oldDelegate.border != border ||
      oldDelegate.pointsUp != pointsUp;
}
