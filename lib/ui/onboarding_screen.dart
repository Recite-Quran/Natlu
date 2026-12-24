import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/app_state.dart';
import '../l10n/l10n.dart';
import '../verse_list/verse_row.dart';
import 'design/ui_style.dart';
import 'feature_hints.dart';
import 'hint_pointer.dart';
import 'widgets/dialogs/app_picker_dialogs.dart' show LanguageDialog, themeName;
import 'widgets/dialogs/dialog_base.dart';
import 'widgets/meeting_guide.dart';
import 'widgets/mic_bar.dart';
import 'widgets/quran_words.dart';

/// First-run introduction: language and theme, then what the app does, shown on
/// the real bottom bar. Everything else is taught in place by the feature hints.
class OnboardingScreen extends StatefulWidget {
  const OnboardingScreen({super.key});

  /// A new name shows it again, to readers of earlier versions too.
  static const String doneKey = 'welcome_done';

  static Future<void> showIfNeeded(BuildContext context) async {
    if (kIsWeb) return; // A website opens on the Quran itself.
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
  static const Duration _colorChange = Duration(milliseconds: 600);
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
      art: const MeetingDemo(),
      title: context.l10n.hintMeetingTitle,
      body: context.l10n.introMeetingBody,
      extra: const MeetingSteps(isBrief: true),
    ),
  ];

  /// The two colours each page's gradient passes through.
  static List<(Color, Color)> _tints(ThemeColors c) => [
    (c.primary, c.secondary),
    (c.green, c.cyan),
    (c.indigo, c.primary),
    (c.cyan, c.info),
    (c.primary, c.indigo),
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
        final (first, second) = _tints(c)[_index];
        return Directionality(
          textDirection: app.lang.direction,
          child: Scaffold(
            backgroundColor: c.bg,
            body: AnimatedContainer(
              duration: _colorChange,
              decoration: BoxDecoration(
                gradient: UiGradient.page(c, app.isDarkMode, first, second),
              ),
              child: Column(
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
                                style: UiType.display(c.text, size: 15),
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
                              const SizedBox(width: 6),
                              Expanded(
                                child: Align(
                                  alignment: AlignmentDirectional.centerEnd,
                                  child: AppButton(
                                    label: isLast
                                        ? context.l10n.introStart
                                        : context.l10n.next,
                                    onPressed: _next,
                                  ),
                                ),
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
          ),
        );
      },
    );
  }
}

/// A rotated phone shows picture and text side by side.
bool _isWide(Size screen) => screen.width > screen.height * 1.15;

/// A picture, and what it shows below.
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
    final c = AppState.instance.colors;
    final bool isWide = _isWide(MediaQuery.sizeOf(context));
    final picture = SafeArea(
      bottom: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 48, 24, 16),
        child: Center(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            // It is a picture: larger text would only break its lines.
            child: MediaQuery.withNoTextScaling(child: art),
          ),
        ),
      ),
    );
    final text = Align(
      // Under the picture, so the heading stays in place from page to page.
      alignment: isWide
          ? AlignmentDirectional.centerStart
          : AlignmentDirectional.topStart,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(28, 16, 28, 12),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(title, style: UiType.hero(c.text).copyWith(fontSize: 28)),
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
        Expanded(flex: 5, child: picture),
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
        color: context.colors.primary,
        align: TextAlign.center,
      ),
      QuranWords(
        96,
        1,
        start: 1,
        count: 4,
        size: 38,
        color: context.colors.text,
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
    final c = context.colors;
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
          c: c,
          onSelected: (i) => app.setTheme(AppTheme.values[i]),
        ),
      ],
    );
  }
}

/// The reading screen: a page of Al-Ikhlas above the real bottom bar. [note]
/// points at the button of [hint].
class _Phone extends StatelessWidget {
  final Color? Function(int word)? colorOf;
  final FeatureHint? hint;
  final String? note;
  final bool isRecording;
  final bool isBlur;

  const _Phone({
    this.colorOf,
    this.hint,
    this.note,
    this.isRecording = false,
    this.isBlur = false,
  });

  static void _none() {}

  static TextStyle _noteStyle(Color ink) => UiType.display(ink, size: 13);

  /// The note is as wide as its words.
  double _noteWidth(BuildContext context) {
    final painter = TextPainter(
      text: TextSpan(text: note, style: _noteStyle(Colors.white)),
      textDirection: Directionality.of(context),
      maxLines: 1,
    )..layout();
    final double width = painter.width.ceilToDouble() + 30;
    painter.dispose();
    return width;
  }

  @override
  Widget build(BuildContext context) {
    final app = AppState.instance;
    final c = context.colors;
    return ExcludeSemantics(
      child: IgnorePointer(
        child: Container(
          width: 372,
          decoration: BoxDecoration(
            color: c.surface,
            borderRadius: BorderRadius.circular(UiRadius.sheet),
            boxShadow: UiShadow.floating(app.isDarkMode),
          ),
          child: HintPointerHost(
            hint: hint,
            child: Stack(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(4, 48, 4, 10),
                  child: Column(
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        textDirection: TextDirection.rtl,
                        children: [
                          // Verses 1 and 2 share the word count of [colorOf].
                          QuranWords(
                            112,
                            1,
                            size: 34,
                            color: c.text,
                            colorOf: colorOf,
                          ),
                          const SizedBox(width: 8),
                          HintGlow(
                            hints: const {FeatureHint.playAyah},
                            radius: UiRadius.pill,
                            child: Container(
                              width: 34,
                              height: 34,
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: c.muted.withValues(alpha: 0.5),
                                ),
                              ),
                              child: Text(
                                QuranTypography.toArabicDigits(1),
                                style: UiType.display(
                                  c.textSecondary,
                                  size: 17,
                                  height: 1.2,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                      QuranWords(
                        112,
                        2,
                        size: 34,
                        color: c.text,
                        colorOf: (i) => colorOf?.call(i + 4),
                      ),
                      const SizedBox(height: 52),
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
                      ),
                    ],
                  ),
                ),
                if (note != null)
                  Positioned.fill(
                    child: HintPointerLayer(
                      width: _noteWidth(context),
                      radius: UiRadius.sm,
                      room: 44,
                      builder: (context, _) => Padding(
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        child: Text(
                          note!,
                          maxLines: 1,
                          textAlign: TextAlign.center,
                          style: _noteStyle(
                            UiGradient.noteInk(c, app.isDarkMode),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The mic is tapped, the bar folds as it does in the app, the words turn green
/// as they are recited, and one of them gets a tajweed note.
class _ReciteArt extends StatelessWidget {
  const _ReciteArt();

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return PlayOnce(
      steps: 9,
      builder: (step) => _Phone(
        hint: step == 0 ? FeatureHint.recite : null,
        note: context.l10n.tapHere,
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

/// The eye hides the verses and each word returns as it is recited; then the
/// tajweed button.
class _HideArt extends StatelessWidget {
  const _HideArt();

  @override
  Widget build(BuildContext context) => PlayOnce(
    steps: 13,
    builder: (step) => _Phone(
      hint: step < 9 ? FeatureHint.hideVerses : FeatureHint.tajweed,
      note: step < 9
          ? context.l10n.hintHideVersesTitle
          : context.l10n.hintTajweedTitle,
      isRecording: true,
      isBlur: step > 1,
      colorOf: (i) => step <= 1 || i < step - 3 ? null : Colors.transparent,
    ),
  );
}

/// The verse number plays the verse, the surah name opens the search.
class _ListenArt extends StatelessWidget {
  const _ListenArt();

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return PlayOnce(
      steps: 6,
      builder: (step) => _Phone(
        hint: step < 5 ? FeatureHint.playAyah : FeatureHint.voiceSearch,
        note: step < 5
            ? context.l10n.hintPlayAyahTitle
            : context.l10n.hintVoiceSearchTitle,
        colorOf: (i) => step > 0 && i < 4 ? c.primary : null,
      ),
    );
  }
}
