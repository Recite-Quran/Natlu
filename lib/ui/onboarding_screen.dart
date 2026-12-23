import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/app_state.dart';
import '../l10n/l10n.dart';
import '../verse_list/verse_row.dart';
import 'design/ui_style.dart';
import 'widgets/dialogs/app_picker_dialogs.dart' show LanguageDialog, themeName;
import 'widgets/dialogs/dialog_base.dart';
import 'widgets/mic_bar.dart';
import 'widgets/quran_words.dart';

/// First-run introduction: language and theme, then what the app does, shown on
/// the real bottom bar. Everything else is taught in place by the feature hints.
class OnboardingScreen extends StatefulWidget {
  const OnboardingScreen({super.key});

  static const String doneKey = 'onboarding_done';

  static Future<void> showIfNeeded(BuildContext context) async {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool(doneKey) ?? false) return;
    // The first picture is a verse; have it ready instead of popping in.
    try {
      await VerseRow.ensureWordsLoaded();
    } catch (_) {}
    if (!context.mounted) return;
    await show(context);
    await prefs.setBool(doneKey, true);
  }

  static Future<void> show(BuildContext context) =>
      Navigator.of(context, rootNavigator: true).push(
        MaterialPageRoute<void>(
          fullscreenDialog: true,
          builder: (_) => const OnboardingScreen(),
        ),
      );

  @override
  State<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends State<OnboardingScreen> {
  static const int _count = 5;
  final PageController _pages = PageController();
  int _index = 0;

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  void _next() => _index == _count - 1
      ? Navigator.of(context).pop()
      : _pages.nextPage(duration: UiMotion.slow, curve: UiMotion.curve);

  List<_Slide> _slides(AppLocalizations l10n) => [
    _Slide(
      art: const _WelcomeArt(),
      title: context.l10n.appName,
      body: context.l10n.introWelcomeBody,
      extra: const _Choices(),
    ),
    _Slide(
      art: const _ReciteArt(),
      title: context.l10n.hintReciteTitle,
      body: context.l10n.introReciteBody,
    ),
    _Slide(
      art: const _HideArt(),
      title: context.l10n.hintHideVersesTitle,
      body: context.l10n.introHideBody,
    ),
    _Slide(
      art: const _ListenArt(),
      title: context.l10n.introListenTitle,
      body: context.l10n.introListenBody,
    ),
    _Slide(
      art: const _MeetingArt(),
      title: context.l10n.hintMeetingTitle,
      body: context.l10n.introMeetingBody,
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final app = AppState.instance;
    return ListenableBuilder(
      listenable: app.themeAndLanguageListenable,
      builder: (context, _) {
        final c = app.colors;
        final l10n = context.l10n;
        final bool isLast = _index == _count - 1;
        return Directionality(
          textDirection: app.lang.direction,
          child: Scaffold(
            backgroundColor: c.bg,
            body: Column(
              children: [
                Expanded(
                  child: Stack(
                    children: [
                      PageView(
                        controller: _pages,
                        onPageChanged: (i) => setState(() => _index = i),
                        children: _slides(l10n),
                      ),
                      PositionedDirectional(
                        top: 0,
                        end: 8,
                        child: SafeArea(
                          child: TextButton(
                            onPressed: () => Navigator.of(context).pop(),
                            child: Text(
                              context.l10n.introSkip,
                              style: UiType.display(
                                c.textSecondary,
                                size: 15,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                SafeArea(
                  top: false,
                  child: Center(
                    heightFactor: 1,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 520),
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(28, 8, 28, 20),
                        child: Row(
                          children: [
                            for (int i = 0; i < _count; i++)
                              AnimatedContainer(
                                duration: UiMotion.fast,
                                margin: const EdgeInsetsDirectional.only(
                                  end: 6,
                                ),
                                width: i == _index ? 24 : 8,
                                height: 8,
                                decoration: BoxDecoration(
                                  color: i == _index
                                      ? c.primary
                                      : c.muted.withValues(alpha: 0.3),
                                  borderRadius: BorderRadius.circular(
                                    UiRadius.pill,
                                  ),
                                ),
                              ),
                            const Spacer(),
                            AppButton(
                              label: isLast
                                  ? context.l10n.introStart
                                  : context.l10n.next,
                              onPressed: _next,
                            ),
                          ],
                        ),
                      ),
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

/// A rotated phone shows picture and text side by side.
bool _isWide(Size screen) => screen.width > screen.height * 1.15;

/// A picture on a calm backdrop, and what it shows below.
class _Slide extends StatelessWidget {
  final Widget art;
  final String title;
  final String body;
  final Widget? extra;

  const _Slide({
    required this.art,
    required this.title,
    required this.body,
    this.extra,
  });

  @override
  Widget build(BuildContext context) {
    final app = AppState.instance;
    final c = app.colors;
    final bool isWide = _isWide(MediaQuery.sizeOf(context));
    const corner = Radius.circular(UiRadius.sheet);
    final picture = UiBackdrop(
      borderRadius: isWide
          ? const BorderRadiusDirectional.horizontal(
              end: corner,
            ).resolve(Directionality.of(context))
          : const BorderRadius.vertical(bottom: corner),
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 48, 24, 24),
          child: Center(
            child: FittedBox(fit: BoxFit.scaleDown, child: art),
          ),
        ),
      ),
    );
    final text = Align(
      alignment: AlignmentDirectional.centerStart,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(28, 20, 28, 12),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                title,
                style: UiType.hero(c.text).copyWith(fontSize: 26),
              ),
              const SizedBox(height: 10),
              Text(
                body,
                style: UiType.body(c.textSecondary, size: 16, height: 1.7),
              ),
              if (extra != null) ...[const SizedBox(height: 20), extra!],
            ],
          ),
        ),
      ),
    );

    return Flex(
      direction: isWide ? Axis.horizontal : Axis.vertical,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(flex: extra == null ? 6 : 5, child: picture),
        Expanded(flex: 5, child: text),
      ],
    );
  }
}

/// "Read in the name of your Lord who created."
class _WelcomeArt extends StatelessWidget {
  const _WelcomeArt();

  @override
  Widget build(BuildContext context) => Column(
    children: [
      QuranWords(
        96,
        1,
        count: 1,
        size: 92,
        color: AppState.instance.colors.primary,
        align: TextAlign.center,
      ),
      QuranWords(
        96,
        1,
        start: 1,
        count: 4,
        size: 38,
        color: AppState.instance.colors.text,
        align: TextAlign.center,
      ),
    ],
  );
}

class _Choices extends StatelessWidget {
  const _Choices();

  @override
  Widget build(BuildContext context) {
    final app = AppState.instance;
    final c = app.colors;
    return Column(
      children: [
        Material(
          color: UiFill.quiet(c, app.isDarkMode),
          borderRadius: BorderRadius.circular(UiRadius.sm),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: () => LanguageDialog.show(context),
            child: Container(
              height: 46,
              padding: const EdgeInsets.symmetric(horizontal: 14),
              child: Row(
                children: [
                  Icon(Icons.language_rounded, size: 20, color: c.primary),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      app.lang.nativeName,
                      style: UiType.body(c.text, size: 15),
                    ),
                  ),
                  const UiChevron(),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: 10),
        AppSegmentedPillSelector(
          height: 46,
          labels: [
            for (final theme in AppTheme.values) themeName(context.l10n, theme),
          ],
          selected: app.theme.index,
          c: app.colors,
          onSelected: (i) => app.setTheme(AppTheme.values[i]),
        ),
      ],
    );
  }
}

/// The reading screen: a page of Al-Ikhlas above the real bottom bar.
class _Phone extends StatelessWidget {
  final Color? Function(int word)? colorOf;
  final Widget? top;
  final bool isRecording;
  final bool isBlur;
  final bool isInMaglis;

  const _Phone({
    this.colorOf,
    this.top,
    this.isRecording = false,
    this.isBlur = false,
    this.isInMaglis = false,
  });

  static void _none() {}

  @override
  Widget build(BuildContext context) {
    final app = AppState.instance;
    final c = app.colors;
    return ExcludeSemantics(
      child: IgnorePointer(
        child: Container(
          width: 372,
          decoration: BoxDecoration(
            color: c.surface,
            borderRadius: BorderRadius.circular(UiRadius.sheet),
            boxShadow: UiShadow.floating(app.isDarkMode),
          ),
          padding: const EdgeInsets.fromLTRB(4, 22, 4, 10),
          child: Column(
            children: [
              if (top != null) ...[top!, const SizedBox(height: 8)],
              // Verses 1 and 2 share the word count of [colorOf].
              QuranWords(112, 1, size: 34, color: c.text, colorOf: colorOf),
              QuranWords(
                112,
                2,
                size: 34,
                color: c.text,
                colorOf: (i) => colorOf?.call(i + 4),
              ),
              const SizedBox(height: 18),
              BottomActionBar(
                isRecording: isRecording,
                c: c,
                onMic: _none,
                isBlur: isBlur,
                onToggleBlur: _none,
                isTajweed: true,
                onToggleTajweed: _none,
                surahName: context.l10n.surahName(112),
                onSurahTap: _none,
                onSettingsTap: _none,
                isInMaglis: isInMaglis,
                maglisPeerCount: 3,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Plays [steps] moments of a demo, then stops.
class _Demo extends StatelessWidget {
  final int steps;
  final Widget Function(int step) builder;

  const _Demo({required this.steps, required this.builder});

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
    tween: Tween(begin: 0, end: steps.toDouble()),
    duration: Duration(milliseconds: 650 * steps),
    builder: (context, t, _) => builder(t.floor()),
  );
}

/// The mic is tapped, the bar folds as it does in the app, the words turn green
/// as they are recited, and one of them gets a tajweed note.
class _ReciteArt extends StatelessWidget {
  const _ReciteArt();

  @override
  Widget build(BuildContext context) {
    final c = AppState.instance.colors;
    return _Demo(
      steps: 9,
      builder: (step) => _Phone(
        isRecording: step > 0,
        colorOf: (i) => i >= step - 1
            ? null
            : i == 3
            ? c.warning
            : c.green,
      ),
    );
  }
}

/// The verses are hidden, then each word returns as it is recited.
class _HideArt extends StatelessWidget {
  const _HideArt();

  @override
  Widget build(BuildContext context) => _Demo(
    steps: 9,
    builder: (step) => _Phone(
      isRecording: true,
      isBlur: step > 0,
      colorOf: (i) => step == 0 || i < step - 2 ? null : Colors.transparent,
    ),
  );
}

class _ListenArt extends StatelessWidget {
  const _ListenArt();

  @override
  Widget build(BuildContext context) {
    final c = AppState.instance.colors;
    return _Phone(
      top: Icon(Icons.volume_up_rounded, color: c.primary, size: 30),
      colorOf: (i) => i < 4 ? c.primary : null,
    );
  }
}

class _MeetingArt extends StatelessWidget {
  const _MeetingArt();

  @override
  Widget build(BuildContext context) => _Phone(
    isInMaglis: true,
    top: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final color in const [
          Color(0xFF335C86),
          Color(0xFF0B7285),
          Color(0xFFB26A00),
        ])
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 5),
            child: CircleAvatar(
              radius: 21,
              backgroundColor: color,
              child: const Icon(
                Icons.person_rounded,
                color: Colors.white,
                size: 26,
              ),
            ),
          ),
      ],
    ),
  );
}
