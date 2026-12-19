import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../core/app_state.dart';
import '../../design/ui_style.dart';
import 'dialog_base.dart';

// ══════════════════════════════════════════════════════════════════════════════
// 1. APP GUIDE & WELCOME TOUR
// ══════════════════════════════════════════════════════════════════════════════

class _GuideStep {
  final IconData icon;
  final String titleAr;
  final String titleEn;
  final String bodyAr;
  final String bodyEn;

  const _GuideStep({
    required this.icon,
    required this.titleAr,
    required this.titleEn,
    required this.bodyAr,
    required this.bodyEn,
  });
}

/// First-run welcome tour: a few friendly pages that explain reading,
/// reciting, memorizing and the Quran Meeting.
class AppGuideDialog extends StatefulWidget {
  const AppGuideDialog({super.key});

  /// Displays the welcome tour and persists that the user has seen it.
  static Future<void> show(BuildContext context) async {
    await showDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierColor: DialogTokens.barrierColor,
      builder: (_) => const AppGuideDialog(),
    );
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('has_seen_app_guide_v1', true);
    await prefs.setBool('has_seen_v1_2_maglis_whats_new', true);
  }

  @override
  State<AppGuideDialog> createState() => _AppGuideDialogState();
}

class _AppGuideDialogState extends State<AppGuideDialog> {
  final PageController _pageCtrl = PageController();
  int _index = 0;

  static const List<_GuideStep> _steps = [
    _GuideStep(
      icon: Icons.auto_stories_rounded,
      titleAr: 'اقرأ المصحف كما تحب',
      titleEn: 'Read your way',
      bodyAr:
          'تنقل بين صفحات المصحف أو قائمة الآيات، واختر أي سورة من الفهرس، وأكمل من حيث توقفت.',
      bodyEn:
          'Scroll the Mushaf or switch to the verse list. Pick any surah and continue right where you left off.',
    ),
    _GuideStep(
      icon: Icons.mic_rounded,
      titleAr: 'اتلُ وتلقَّ التصحيح',
      titleEn: 'Recite with live feedback',
      bodyAr:
          'اضغط زر الميكروفون وابدأ التلاوة: الكلمات الصحيحة تصبح خضراء، والأخطاء حمراء، والملاحظات التجويدية صفراء — اضغط عليها لمعرفة السبب.',
      bodyEn:
          'Tap the mic and recite: correct words turn green, mistakes red, and Tajweed notes yellow — tap a note to see why.',
    ),
    _GuideStep(
      icon: Icons.visibility_off_rounded,
      titleAr: 'احفظ واستمع',
      titleEn: 'Memorize & listen',
      bodyAr:
          'اضغط أيقونة العين لإخفاء الكلمات، وتظهر كلما تلوتها بشكل صحيح. اضغط رقم الآية أو أي كلمة لسماع النطق الصحيح.',
      bodyEn:
          'Tap the eye to hide words — they reveal as you recite them correctly. Tap an ayah number or any word to hear it.',
    ),
    _GuideStep(
      icon: Icons.videocam_rounded,
      titleAr: 'اجتمع بمعلمك أو طلابك',
      titleEn: 'Meet your teacher',
      bodyAr:
          'ابدأ أو انضم إلى اجتماع القرآن برمز من 5 أرقام: صوت مباشر، مصحف متزامن، وحتى 4 أفراد.',
      bodyEn:
          'Start or join a Quran meeting with a 5-digit code: live voice, synced Mushaf, and up to 4 people.',
    ),
  ];

  @override
  void dispose() {
    _pageCtrl.dispose();
    super.dispose();
  }

  bool get _isLast => _index == _steps.length - 1;

  void _next() {
    if (_isLast) {
      Navigator.of(context).pop();
    } else {
      _pageCtrl.nextPage(
        duration: UiMotion.slow,
        curve: UiMotion.curve,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = AppState.instance;
    final c = app.colors;
    final isAr = app.isArabic;
    final isDark = app.isDarkMode;
    final List<Color> accents = [c.primary, c.indigo, c.gold, c.secondary];
    final double textScale =
        MediaQuery.textScalerOf(context).scale(1.0).clamp(1.0, 1.6);
    final double stepHeight = 290 + (textScale - 1.0) * 130;

    return Directionality(
      textDirection: isAr ? TextDirection.rtl : TextDirection.ltr,
      child: Dialog(
        backgroundColor: Colors.transparent,
        elevation: 0,
        insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 20),
        child: Container(
          constraints: const BoxConstraints(maxWidth: 404),
          decoration: BoxDecoration(
            color: c.surface,
            borderRadius: BorderRadius.circular(DialogTokens.dialogRadius),
            border: Border.all(
              color: isDark
                  ? Colors.white.withValues(alpha: 0.08)
                  : c.border.withValues(alpha: 0.55),
            ),
            boxShadow: DialogTokens.dialogShadow(isDark),
          ),
          padding: const EdgeInsets.fromLTRB(18, 14, 18, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
                    decoration: BoxDecoration(
                      color: c.primary.withValues(alpha: isDark ? 0.16 : 0.09),
                      borderRadius: BorderRadius.circular(UiRadius.pill),
                    ),
                    child: Text(
                      isAr
                          ? '${QuranTypography.toArabicDigits(_index + 1)} من ${QuranTypography.toArabicDigits(_steps.length)}'
                          : '${_index + 1} of ${_steps.length}',
                      style: UiType.chip(c.primary, size: 11.5),
                    ),
                  ),
                  const Spacer(),
                  IconButton(
                    tooltip: isAr ? 'إغلاق' : 'Close',
                    visualDensity: VisualDensity.compact,
                    style: IconButton.styleFrom(
                      backgroundColor: isDark
                          ? Colors.white.withValues(alpha: 0.07)
                          : c.surfaceHigh,
                      foregroundColor: c.textSecondary,
                      shape: const CircleBorder(),
                      minimumSize: const Size(38, 38),
                      padding: EdgeInsets.zero,
                    ),
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close_rounded, size: 18),
                  ),
                ],
              ),
              SizedBox(
                height: stepHeight,
                child: PageView.builder(
                  controller: _pageCtrl,
                  itemCount: _steps.length,
                  onPageChanged: (i) => setState(() => _index = i),
                  itemBuilder: (context, i) => _buildStep(
                    _steps[i],
                    accents[i % accents.length],
                    c,
                    isAr,
                    isDark,
                  ),
                ),
              ),
              const SizedBox(height: 6),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: List.generate(_steps.length, (i) {
                  final active = i == _index;
                  return AnimatedContainer(
                    duration: UiMotion.normal,
                    curve: UiMotion.curve,
                    margin: const EdgeInsets.symmetric(horizontal: 3),
                    width: active ? 24 : 7,
                    height: 7,
                    decoration: BoxDecoration(
                      color: active
                          ? c.primary
                          : c.muted.withValues(alpha: isDark ? 0.35 : 0.25),
                      borderRadius: BorderRadius.circular(UiRadius.pill),
                    ),
                  );
                }),
              ),
              const SizedBox(height: 18),
              Row(
                children: [
                  if (!_isLast)
                    Expanded(
                      child: TextButton(
                        onPressed: () => Navigator.of(context).pop(),
                        style: TextButton.styleFrom(
                          minimumSize: const Size(0, 50),
                          foregroundColor: c.muted,
                          backgroundColor: isDark
                              ? Colors.white.withValues(alpha: 0.04)
                              : c.surfaceHigh.withValues(alpha: 0.6),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(UiRadius.button),
                          ),
                        ),
                        child: Text(
                          isAr ? 'تخطي' : 'Skip',
                          maxLines: 1,
                          style: UiType.button(c.muted, size: 14),
                        ),
                      ),
                    ),
                  if (!_isLast) const SizedBox(width: 8),
                  Expanded(
                    flex: 2,
                    child: FilledButton(
                      style: FilledButton.styleFrom(
                        backgroundColor: c.primary,
                        foregroundColor: c.onPrimary,
                        elevation: 0,
                        minimumSize: const Size(0, 50),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 18,
                          vertical: 12,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(UiRadius.button),
                        ),
                      ),
                      onPressed: _next,
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              _isLast
                                  ? (isAr ? 'ابدأ الآن' : 'Get started')
                                  : (isAr ? 'التالي' : 'Next'),
                              maxLines: 1,
                              style: UiType.button(c.onPrimary, size: 14.5),
                            ),
                            const SizedBox(width: 6),
                            UiForwardArrow(color: c.onPrimary, size: 17),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildStep(
    _GuideStep step,
    Color accent,
    ThemeColors c,
    bool isAr,
    bool isDark,
  ) {
    return SingleChildScrollView(
      physics: const ClampingScrollPhysics(),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const SizedBox(height: 8),
          Container(
            width: 92,
            height: 92,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: RadialGradient(
                colors: [
                  accent.withValues(alpha: isDark ? 0.26 : 0.15),
                  accent.withValues(alpha: isDark ? 0.08 : 0.05),
                ],
              ),
              border: Border.all(color: accent.withValues(alpha: 0.18)),
            ),
            alignment: Alignment.center,
            child: Container(
              width: 64,
              height: 64,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: accent.withValues(alpha: isDark ? 0.22 : 0.13),
              ),
              alignment: Alignment.center,
              child: Icon(step.icon, size: 31, color: accent),
            ),
          ),
          const SizedBox(height: 20),
          Text(
            isAr ? step.titleAr : step.titleEn,
            textAlign: TextAlign.center,
            style: UiType.title(c.text, isAr: isAr, size: 20.5),
          ),
          const SizedBox(height: 9),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Text(
              isAr ? step.bodyAr : step.bodyEn,
              textAlign: TextAlign.center,
              style: UiType.body(
                c.muted,
                size: 14,
                weight: FontWeight.w500,
                height: 1.65,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Backward compatibility alias
typedef WhatsNewDialog = AppGuideDialog;

// ══════════════════════════════════════════════════════════════════════════════
// 2. MEETING HOW-TO EXPLANATION DIALOG
// ══════════════════════════════════════════════════════════════════════════════

class MaglisExplanationDialog extends StatelessWidget {
  const MaglisExplanationDialog({super.key});

  /// Displays the explanation dialog and persists that the user has seen it.
  static Future<void> show(BuildContext context) async {
    await showDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierColor: DialogTokens.barrierColor,
      builder: (_) => const MaglisExplanationDialog(),
    );
    final prefs = await SharedPreferences.getInstance();
    AppState.instance.hasSeenMaglisExplanation = true;
    await prefs.setBool('has_seen_maglis_explanation', true);
  }

  @override
  Widget build(BuildContext context) {
    final app = AppState.instance;
    final isAr = app.isArabic;
    final c = app.colors;

    final purpose = isAr
        ? 'مكالمة صوتية مباشرة مع مصحف متزامن (حتى 4 أفراد) للتسميع والتصحيح معاً.'
        : 'A live voice call with a synced Mushaf (up to 4 people) to recite and correct together.';

    return AppDialog(
      heroIcon: AppDialogHeroIcon(
        icon: Icons.videocam_rounded,
        color: c.primary,
        iconSize: 28,
        padding: 14,
      ),
      title: isAr ? 'اجتماع القرآن' : 'Quran meeting',
      subtitle: purpose,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _buildStepRow(
            number: '1',
            icon: Icons.pin_rounded,
            isLast: false,
            title: isAr ? 'رمز من 5 أرقام' : '5-digit code',
            body: isAr
                ? 'المضيف يبدأ اجتماعاً جديداً ويشارك الرمز، والضيف يكتب الرمز للانضمام.'
                : 'The host starts a new meeting and shares the code. Guests type the code to join.',
            c: c,
            isAr: isAr,
          ),
          _buildStepRow(
            number: '2',
            icon: Icons.graphic_eq_rounded,
            isLast: false,
            title: isAr ? 'صوت مباشر وتلاوة' : 'Live voice & recitation',
            body: isAr
                ? 'الصوت مسموع للجميع، وعند ضغط الميكروفون تظهر تلاوتك وصفحتك للجميع.'
                : 'Everyone can hear each other. Tap the mic to share your recitation and page with the group.',
            c: c,
            isAr: isAr,
          ),
          _buildStepRow(
            number: '3',
            icon: Icons.groups_rounded,
            isLast: true,
            title: isAr ? 'حتى 4 أفراد' : 'Up to 4 people',
            body: isAr
                ? 'مجموعة صغيرة مناسبة للتسميع والتصحيح بين المعلم والطلاب.'
                : 'A small circle made for reciting and correcting between a teacher and students.',
            c: c,
            isAr: isAr,
          ),
        ],
      ),
      primaryAction: AppDialogActionItem(
        label: isAr ? 'فهمت، لنبدأ' : 'Got it',
        onPressed: () => Navigator.of(context).pop(),
      ),
    );
  }

  Widget _buildStepRow({
    required String number,
    required IconData icon,
    required bool isLast,
    required String title,
    required String body,
    required ThemeColors c,
    required bool isAr,
  }) {
    final isDark = AppState.instance.isDarkMode;
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Column(
            children: [
              Container(
                width: 30,
                height: 30,
                decoration: BoxDecoration(
                  color: c.primary.withValues(alpha: isDark ? 0.22 : 0.13),
                  shape: BoxShape.circle,
                ),
                alignment: Alignment.center,
                child: Text(
                  number,
                  style: UiType.number(c.primary, size: 12, letterSpacing: 0),
                ),
              ),
              if (!isLast)
                Expanded(
                  child: Container(
                    width: 2,
                    margin: const EdgeInsets.symmetric(vertical: 4),
                    decoration: BoxDecoration(
                      color: c.primary.withValues(alpha: isDark ? 0.16 : 0.10),
                      borderRadius: BorderRadius.circular(UiRadius.pill),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Padding(
              padding: EdgeInsets.only(bottom: isLast ? 0 : 14),
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
                decoration: BoxDecoration(
                  color: isDark
                      ? Colors.white.withValues(alpha: 0.045)
                      : c.surfaceHigh.withValues(alpha: 0.75),
                  borderRadius: BorderRadius.circular(UiRadius.md),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(icon, size: 15, color: c.primary),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: UiType.rowTitle(c.text, isAr: isAr)
                                .copyWith(fontSize: 13.5),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      body,
                      style: UiType.caption(
                        c.muted,
                        size: 12.5,
                        height: 1.45,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
