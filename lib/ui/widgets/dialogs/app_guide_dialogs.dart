import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../core/app_state.dart';
import '../../design/ui_style.dart';
import 'dialog_base.dart';

// ══════════════════════════════════════════════════════════════════════════════
// 1. VISUAL APP GUIDE (On-demand from Settings — kid-friendly, zero text walls)
// ══════════════════════════════════════════════════════════════════════════════

class AppGuideDialog extends StatefulWidget {
  const AppGuideDialog({super.key});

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
  static const int _stepCount = 3;

  @override
  void dispose() {
    _pageCtrl.dispose();
    super.dispose();
  }

  bool get _isLast => _index == _stepCount - 1;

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
    final ThemeColors c = app.colors;
    final bool isDark = app.isDarkMode;
    final bool isAr = app.isArabic;
    final Color neutralCard = isDark
        ? Colors.white.withValues(alpha: 0.06)
        : c.text.withValues(alpha: 0.045);

    return AppDialog(
      maxWidth: 400,
      padding: EdgeInsets.zero,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 14, 12, 4),
            child: Row(
              children: [
                Text(
                  isAr ? 'كيف تستخدم التطبيق' : 'Quick guide',
                  style: UiType.title(c.text, isAr: isAr, size: 16),
                ),
                const Spacer(),
                IconButton(
                  onPressed: () => Navigator.of(context).pop(),
                  icon: Icon(Icons.close_rounded, size: 20, color: c.muted),
                  visualDensity: VisualDensity.compact,
                ),
              ],
            ),
          ),
          SizedBox(
            height: 235,
            child: PageView(
              controller: _pageCtrl,
              onPageChanged: (i) => setState(() => _index = i),
              children: [
                // Step 1: Recite & live word colors (visual demo, no paragraph)
                _GuideVisualSlide(
                  c: c,
                  title: isAr ? 'اقرأ وشاهد التصحيح فوراً' : 'Recite & see live feedback',
                  subtitle: isAr
                      ? 'اضغط الميكروفون وابدأ القراءة'
                      : 'Tap the mic and start reading',
                  preview: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 14,
                    ),
                    decoration: BoxDecoration(
                      color: neutralCard,
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Wrap(
                      alignment: WrapAlignment.center,
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        _WordStateDemo(
                          color: c.green,
                          label: isAr ? 'صحيح' : 'Correct',
                          isDark: isDark,
                        ),
                        _WordStateDemo(
                          color: c.error,
                          label: isAr ? 'خطأ' : 'Mistake',
                          isDark: isDark,
                        ),
                        _WordStateDemo(
                          color: c.warning,
                          label: isAr ? 'تجويد' : 'Tajweed',
                          isDark: isDark,
                        ),
                      ],
                    ),
                  ),
                ),

                // Step 2: Memorize & Listen
                _GuideVisualSlide(
                  c: c,
                  title: isAr ? 'احفظ واستمع بلمسة' : 'Memorize & listen',
                  subtitle: isAr
                      ? 'أخفِ الكلمات للتسميع، أو المس أي كلمة لسماعها'
                      : 'Hide words to test memory, or tap any word to hear it',
                  preview: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 14,
                    ),
                    decoration: BoxDecoration(
                      color: neutralCard,
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                      children: [
                        _MiniFeatureTile(
                          icon: Icons.visibility_off_rounded,
                          label: isAr ? 'إخفاء للحفظ' : 'Hide words',
                          c: c,
                          isDark: isDark,
                        ),
                        _MiniFeatureTile(
                          icon: Icons.volume_up_rounded,
                          label: isAr ? 'المس للاستماع' : 'Tap to hear',
                          c: c,
                          isDark: isDark,
                        ),
                      ],
                    ),
                  ),
                ),

                // Step 3: Live Quran Meeting
                _GuideVisualSlide(
                  c: c,
                  title: isAr ? 'اجتمع بمعلمك مباشرة' : 'Recite with your teacher',
                  subtitle: isAr
                      ? 'صوت مباشر ومصحف متزامن برمز من ٥ أرقام'
                      : 'Live voice and synced Mushaf with a 5-digit code',
                  preview: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 14,
                    ),
                    decoration: BoxDecoration(
                      color: neutralCard,
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Container(
                          width: 34,
                          height: 34,
                          decoration: BoxDecoration(
                            color: c.primary,
                            borderRadius: BorderRadius.circular(9),
                          ),
                          alignment: Alignment.center,
                          child: MeetingLogoIcon(size: 19, color: c.onPrimary),
                        ),
                        const SizedBox(width: 12),
                        Directionality(
                          textDirection: TextDirection.ltr,
                          child: Text(
                            isAr ? '٤٩٨٨٢' : '49882',
                            style: UiType.display(
                              c.text,
                              size: 20,
                              weight: FontWeight.w800,
                              letterSpacing: 2.0,
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Icon(
                          Icons.people_outline_rounded,
                          size: 18,
                          color: c.textSecondary,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          isAr ? '٤' : '4',
                          style: UiType.display(
                            c.textSecondary,
                            size: 14,
                            weight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 4, 18, 16),
            child: Row(
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: List.generate(_stepCount, (i) {
                    final bool active = i == _index;
                    return AnimatedContainer(
                      duration: UiMotion.fast,
                      margin: const EdgeInsets.symmetric(horizontal: 3),
                      width: active ? 18 : 6,
                      height: 6,
                      decoration: BoxDecoration(
                        color: active
                            ? c.primary
                            : c.muted.withValues(alpha: 0.30),
                        borderRadius: BorderRadius.circular(UiRadius.pill),
                      ),
                    );
                  }),
                ),
                const Spacer(),
                FilledButton(
                  style: FilledButton.styleFrom(
                    backgroundColor: c.primary,
                    foregroundColor: c.onPrimary,
                    elevation: 0,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 10,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(11),
                    ),
                  ),
                  onPressed: _next,
                  child: Text(
                    _isLast
                        ? (isAr ? 'فهمت' : 'Got it')
                        : (isAr ? 'التالي' : 'Next'),
                    style: UiType.display(
                      c.onPrimary,
                      size: 13.5,
                      weight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _GuideVisualSlide extends StatelessWidget {
  final ThemeColors c;
  final String title;
  final String subtitle;
  final Widget preview;

  const _GuideVisualSlide({
    required this.c,
    required this.title,
    required this.subtitle,
    required this.preview,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 8),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          preview,
          const SizedBox(height: 18),
          Text(
            title,
            textAlign: TextAlign.center,
            style: UiType.display(c.text, size: 16.5, weight: FontWeight.w700),
          ),
          const SizedBox(height: 6),
          Text(
            subtitle,
            textAlign: TextAlign.center,
            style: UiType.body(c.textSecondary, size: 13, height: 1.45),
          ),
        ],
      ),
    );
  }
}

class _WordStateDemo extends StatelessWidget {
  final Color color;
  final String label;
  final bool isDark;

  const _WordStateDemo({
    required this.color,
    required this.label,
    required this.isDark,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
      decoration: BoxDecoration(
        color: color.withValues(alpha: isDark ? 0.22 : 0.14),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 6),
          Text(
            label,
            style: UiType.display(color, size: 13, weight: FontWeight.w700),
          ),
        ],
      ),
    );
  }
}

class _MiniFeatureTile extends StatelessWidget {
  final IconData icon;
  final String label;
  final ThemeColors c;
  final bool isDark;

  const _MiniFeatureTile({
    required this.icon,
    required this.label,
    required this.c,
    required this.isDark,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 42,
          height: 42,
          decoration: BoxDecoration(
            color: c.primary.withValues(alpha: isDark ? 0.20 : 0.12),
            borderRadius: BorderRadius.circular(12),
          ),
          alignment: Alignment.center,
          child: Icon(icon, size: 21, color: c.primary),
        ),
        const SizedBox(height: 7),
        Text(
          label,
          style: UiType.display(c.text, size: 12, weight: FontWeight.w600),
        ),
      ],
    );
  }
}

typedef WhatsNewDialog = AppGuideDialog;

// ══════════════════════════════════════════════════════════════════════════════
// 2. MEETING QUICK GUIDE (On-demand from ? icon — 3 short visual steps)
// ══════════════════════════════════════════════════════════════════════════════

class MaglisExplanationDialog extends StatelessWidget {
  const MaglisExplanationDialog({super.key});

  static const String _kTutorialSeenKey = 'has_seen_meeting_tutorial_v2';

  static Future<void> showIfFirstTime(BuildContext context) async {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool(_kTutorialSeenKey) ?? false) return;
    if (!context.mounted) return;
    await show(context);
  }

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
    await prefs.setBool(_kTutorialSeenKey, true);
  }

  @override
  Widget build(BuildContext context) {
    final app = AppState.instance;
    final ThemeColors c = app.colors;
    final bool isDark = app.isDarkMode;
    final bool isAr = app.isArabic;

    final steps = <(IconData?, bool, String, String)>[
      (
        null,
        true,
        isAr ? '١. ابدأ أو انضم' : '1. Start or join',
        isAr
            ? 'أنشئ اجتماعاً جديداً أو أدخل رمزاً من ٥ أرقام.'
            : 'Start a new meeting or enter a 5-digit code.',
      ),
      (
        Icons.ios_share_rounded,
        false,
        isAr ? '٢. شارك الرمز' : '2. Share the code',
        isAr
            ? 'أرسل الرمز لمعلمك أو أصدقائك (حتى ٤ أفراد).'
            : 'Send the code to your teacher or friends (up to 4).',
      ),
      (
        Icons.keyboard_arrow_down_rounded,
        false,
        isAr ? '٣. أخفِ اللوحة واقرأ' : '3. Hide & recite',
        isAr
            ? 'اضغط إخفاء لمتابعة المصحف والاجتماع مستمر.'
            : 'Tap Hide to read the Mushaf while staying live.',
      ),
    ];

    return AppDialog(
      maxWidth: 380,
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 18),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: c.primary,
                  borderRadius: BorderRadius.circular(9),
                ),
                alignment: Alignment.center,
                child: MeetingLogoIcon(size: 18, color: c.onPrimary),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  isAr ? 'اجتماع القرآن' : 'Quran Meeting',
                  style: UiType.title(c.text, isAr: isAr, size: 17),
                ),
              ),
              IconButton(
                onPressed: () => Navigator.of(context).pop(),
                icon: Icon(Icons.close_rounded, size: 20, color: c.muted),
                visualDensity: VisualDensity.compact,
              ),
            ],
          ),
          const SizedBox(height: 16),
          for (int i = 0; i < steps.length; i++) ...[
            if (i > 0) const SizedBox(height: 12),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 32,
                  height: 32,
                  decoration: BoxDecoration(
                    color: c.primary.withValues(alpha: isDark ? 0.18 : 0.10),
                    borderRadius: BorderRadius.circular(9),
                  ),
                  alignment: Alignment.center,
                  child: steps[i].$2
                      ? MeetingLogoIcon(size: 17, color: c.primary)
                      : Icon(steps[i].$1, size: 17, color: c.primary),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        steps[i].$3,
                        style: UiType.display(
                          c.text,
                          size: 13.5,
                          weight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        steps[i].$4,
                        style: UiType.body(
                          c.textSecondary,
                          size: 12.2,
                          height: 1.4,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ],
          const SizedBox(height: 18),
          SizedBox(
            height: 44,
            child: FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: c.primary,
                foregroundColor: c.onPrimary,
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              onPressed: () => Navigator.of(context).pop(),
              child: Text(
                isAr ? 'فهمت' : 'Got it',
                style: UiType.display(
                  c.onPrimary,
                  size: 14,
                  weight: FontWeight.w700,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
