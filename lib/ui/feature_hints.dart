import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:quran_tarteel/quran_tarteel.dart' show MatchingStrictness;
import 'package:shared_preferences/shared_preferences.dart';

import '../audio/quran_audio_service.dart';
import '../audio/quran_download_service.dart';
import '../core/app_state.dart';
import '../core/mistake_log.dart';
import '../l10n/l10n.dart';
import 'design/ui_style.dart';
import 'hint_pointer.dart';
import 'onboarding_screen.dart';
import 'widgets/dialogs/dialog_base.dart';

export 'hint_pointer.dart' show HintGlow, HintPointerHost;

/// Where a hint belongs. Those of a sheet sit inside it; the others float over
/// the page.
enum HintPlace {
  reading,
  reciting,

  /// In a meeting, before anyone else has joined.
  meetingAlone,

  /// In a meeting with others.
  meeting,
  yellowWord,
  surahSheet,
  meetingSheet,
  settingsSheet,

  /// Only explained on the "How to use" page.
  guide,
}

/// Every feature worth discovering, described once, in the order a new reader
/// needs them. The floating hints, the tips inside sheets and the "How to use"
/// page all read from this list.
enum FeatureHint {
  recite(Icons.mic_rounded, HintPlace.reading),
  playAyah(Icons.volume_up_rounded, HintPlace.reading),
  playWord(Icons.touch_app_rounded, HintPlace.reading),
  voiceSearch(Icons.manage_search_rounded, HintPlace.reading),
  meeting(Icons.videocam_rounded, HintPlace.reading),
  readingView(Icons.auto_stories_rounded, HintPlace.guide),
  download(Icons.headphones_rounded, HintPlace.reading),
  autoScroll(Icons.keyboard_double_arrow_down_rounded, HintPlace.guide),
  hideVerses(Icons.visibility_off_rounded, HintPlace.reciting),
  tajweed(Icons.record_voice_over_rounded, HintPlace.reciting),
  teacher(Icons.school_rounded, HintPlace.reciting),
  wordStrictness(Icons.spellcheck_rounded, HintPlace.reciting),
  yellowWord(Icons.lightbulb_outline_rounded, HintPlace.yellowWord),
  mistakes(Icons.rule_rounded, HintPlace.reciting),
  invite(Icons.ios_share_rounded, HintPlace.meetingAlone),
  takeTurn(Icons.groups_rounded, HintPlace.meeting),
  searchBySpeaking(Icons.mic_rounded, HintPlace.surahSheet),
  startOrJoin(Icons.videocam_rounded, HintPlace.meetingSheet),
  inRoom(Icons.ios_share_rounded, HintPlace.meetingSheet),
  tajweedColors(Icons.format_color_text_rounded, HintPlace.settingsSheet);

  final IconData icon;
  final HintPlace place;

  const FeatureHint(this.icon, this.place);

  String title(AppLocalizations l10n) => switch (this) {
    recite => l10n.hintReciteTitle,
    playAyah => l10n.hintPlayAyahTitle,
    playWord => l10n.hintPlayWordTitle,
    voiceSearch => l10n.hintVoiceSearchTitle,
    meeting => l10n.hintMeetingTitle,
    readingView => l10n.hintReadingViewTitle,
    download => l10n.hintDownloadTitle,
    autoScroll => l10n.hintAutoScrollTitle,
    hideVerses => l10n.hintHideVersesTitle,
    tajweed => l10n.hintTajweedTitle,
    teacher => l10n.hintTeacherTitle,
    wordStrictness => l10n.hintStrictnessTitle,
    yellowWord => l10n.hintYellowWordTitle,
    mistakes => l10n.hintMistakesTitle,
    invite => l10n.hintInviteTitle,
    takeTurn => l10n.meetingGuideReciteTitle,
    searchBySpeaking => l10n.voiceSearch,
    startOrJoin => l10n.hintStartOrJoinTitle,
    inRoom => l10n.hintInRoomTitle,
    tajweedColors => l10n.hintTajweedColorsTitle,
  };

  String body(AppLocalizations l10n) => switch (this) {
    recite => l10n.hintReciteBody,
    playAyah => l10n.hintPlayAyahBody,
    playWord => l10n.hintPlayWordBody,
    voiceSearch => l10n.hintVoiceSearchBody,
    meeting => l10n.hintMeetingBody,
    readingView => l10n.hintReadingViewBody,
    download => l10n.hintDownloadBody,
    autoScroll => l10n.hintAutoScrollBody,
    hideVerses => l10n.hintHideVersesBody,
    tajweed => l10n.hintTajweedBody,
    teacher => l10n.hintTeacherBody,
    wordStrictness => l10n.hintStrictnessBody,
    yellowWord => l10n.hintYellowWordBody,
    mistakes => l10n.hintMistakesBody,
    invite => l10n.hintInviteBody,
    takeTurn => l10n.meetingGuideReciteBody,
    searchBySpeaking => l10n.hintSearchBySpeakingBody,
    // What a meeting is; the buttons below it already say how to begin.
    startOrJoin => l10n.introMeetingBody,
    inRoom => l10n.hintInRoomBody,
    tajweedColors => l10n.hintTajweedColorsBody,
  };
}

/// Teaches one feature at a time, always the next one in [FeatureHint] order
/// that the reader still needs. Only using its button or closing it removes a
/// hint, for good; being seen, or making room for another one, never does.
class FeatureHints extends HintPointer {
  FeatureHints._();
  static final FeatureHints instance = FeatureHints._();

  /// A new name shows every hint again, to readers of earlier versions too.
  static const String _key = 'hints_done';

  /// How to open a feature straight from its hint or from the guide.
  Map<FeatureHint, VoidCallback> actions = const {};

  /// The hint waiting for the reader to be back on the page.
  final ValueNotifier<FeatureHint?> suggested = ValueNotifier(null);

  /// The hints that are gone, and whether that is because they were used.
  final Map<FeatureHint, bool> _done = {};
  bool _loaded = false;

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    if (_loaded) return;
    _loaded = true;
    for (final entry in prefs.getStringList(_key) ?? const <String>[]) {
      final [name, how] = entry.split(':');
      final hint = FeatureHint.values.asNameMap()[name];
      if (hint != null) _done[hint] = how == 'used';
    }
  }

  Future<void> _finish(FeatureHint hint, {required bool used}) async {
    if (value == hint) dismiss();
    await ensureLoaded();
    if (isLearned(hint) || _done[hint] == used) return;
    _done[hint] = used;
    await _save();
  }

  Future<void> _save() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_key, [
      for (final MapEntry(:key, :value) in _done.entries)
        '${key.name}:${value ? 'used' : 'closed'}',
    ]);
  }

  bool isNeeded(FeatureHint hint) => !_done.containsKey(hint);

  bool isLearned(FeatureHint hint) => _done[hint] ?? false;

  Future<void> ensureLoaded() async {
    if (!_loaded) await _load();
  }

  /// Shows the next hint to learn at [place]. Returns whether there was one.
  Future<bool> offer(HintPlace place) async {
    await ensureLoaded();
    for (final hint in FeatureHint.values) {
      if (hint.place != place) continue;
      if (kIsWeb && hint == FeatureHint.download) continue;
      // There is nothing to see before something went wrong.
      if (hint == FeatureHint.mistakes && MistakeLog.instance.isEmpty) continue;
      // Strict checking only exists on the primary engine, and needs no hint once on.
      if (hint == FeatureHint.wordStrictness &&
          (AppState.instance.isUsingFallback ||
              AppState.instance.matchingStrictness ==
                  MatchingStrictness.strict)) {
        continue;
      }
      if (isNeeded(hint)) return show(hint);
    }
    return false;
  }

  Future<bool> show(FeatureHint hint) async {
    await ensureLoaded();
    // A yellow word is on the page right now, so its hint takes over.
    if (value != null && hint != FeatureHint.yellowWord) return false;
    if (!isNeeded(hint)) return false;
    value = hint;
    return true;
  }

  /// Asks for [hint] once the reader is back on the page.
  void suggest(FeatureHint hint) => suggested.value = hint;

  /// The reader closed [hint], so it does not come back.
  Future<void> close(FeatureHint hint) => _finish(hint, used: false);

  /// The reader used the feature, so its hint is not needed any more.
  Future<void> used(FeatureHint hint) => _finish(hint, used: true);

  Future<void> reset() async {
    dismiss();
    await ensureLoaded();
    _done.clear();
    await _save();
  }
}

/// Whether the bottom bar shows a name under each button. The names fold away
/// for good once the reader has tapped the bar [_until] times.
class DockLabels extends ValueNotifier<bool> {
  /// How much taller the bar is with labels; what sits on it moves up by this.
  static const double lift = 10;

  DockLabels._() : super(false) {
    unawaited(_load());
  }
  static final DockLabels instance = DockLabels._();

  static const int _until = 150;
  static const String _key = 'dock_label_taps';
  int _taps = 0;

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    _taps = prefs.getInt(_key) ?? 0;
    value = _taps < _until;
  }

  void tapped() {
    if (!value) return;
    _taps++;
    value = _taps < _until;
    unawaited(_save());
  }

  Future<void> reset() async {
    _taps = 0;
    value = true;
    await _save();
  }

  Future<void> _save() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_key, _taps);
  }
}

/// Floating hint that points at the button it is about. It lies over the whole
/// page and waits until nothing covers it. When it is done, the next one comes.
class FeatureHintCard extends StatefulWidget {
  /// Null while something else has the reader's attention.
  final HintPlace? place;

  /// Where the hint rests when what it is about is not on the screen.
  final double restBottom;

  const FeatureHintCard({super.key, required this.place, this.restBottom = 0});

  @override
  State<FeatureHintCard> createState() => _FeatureHintCardState();
}

class _FeatureHintCardState extends State<FeatureHintCard> {
  static const Duration _calm = Duration(seconds: 2);

  final FeatureHints _hints = FeatureHints.instance;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _hints.suggested.addListener(_onSuggested);
    _hints.addListener(_onHint);
    _wait();
  }

  @override
  void didUpdateWidget(FeatureHintCard old) {
    super.didUpdateWidget(old);
    if (old.place == widget.place) return;
    // Notifying during build is not allowed, so the old hint leaves next frame.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _hints.dismiss();
    });
    _wait();
  }

  @override
  void dispose() {
    _hints.suggested.removeListener(_onSuggested);
    _hints.removeListener(_onHint);
    _timer?.cancel();
    super.dispose();
  }

  void _onSuggested() {
    if (_hints.suggested.value != null) _wait();
  }

  void _onHint() {
    if (_hints.value == null) _wait();
  }

  void _wait() {
    _timer?.cancel();
    _timer = Timer(_calm, _show);
  }

  void _show() {
    final app = AppState.instance;
    final download = QuranDownloadService.instance;
    final audio = QuranAudioService.instance;
    final bool isBusy =
        app.isBannerVisible ||
        audio.isPlaying ||
        audio.isBuffering ||
        (download.isDownloading.value && download.isMinimized.value) ||
        !(ModalRoute.of(context)?.isCurrent ?? true);
    final place = widget.place;
    if (isBusy || place == null) return _wait();
    final suggested = _hints.suggested.value;
    _hints.suggested.value = null;
    if (suggested != null && suggested.place == place) {
      unawaited(_hints.show(suggested));
    } else {
      unawaited(_hints.offer(place));
    }
  }

  @override
  Widget build(BuildContext context) => HintPointerLayer(
    width: 420,
    room: 190,
    restBottom: widget.restBottom,
    builder: (_, hint) => _HintBubble(hint),
  );
}

class _HintBubble extends StatelessWidget {
  final FeatureHint hint;

  const _HintBubble(this.hint);

  @override
  Widget build(BuildContext context) {
    final app = AppState.instance;
    final c = app.colors;
    final bool isDark = app.isDarkMode;
    final hints = FeatureHints.instance;
    final action = hints.actions[hint];
    final Color ink = UiGradient.noteInk(c, isDark);

    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(14, 14, 6, 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          IgnorePointer(
            child: Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: ink.withValues(alpha: 0.16),
                borderRadius: BorderRadius.circular(UiRadius.sm),
              ),
              child: Icon(hint.icon, size: 22, color: ink),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                IgnorePointer(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        hint.title(context.l10n),
                        style: UiType.display(ink, size: 15.5),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        hint.body(context.l10n),
                        style: UiType.body(
                          ink.withValues(alpha: 0.9),
                          size: 13.5,
                          height: 1.45,
                        ),
                      ),
                    ],
                  ),
                ),
                if (action != null) ...[
                  const SizedBox(height: 10),
                  TextButton(
                    style: TextButton.styleFrom(
                      backgroundColor: isDark ? c.primary : Colors.white,
                      foregroundColor: isDark ? c.onPrimary : c.primary,
                      minimumSize: const Size(72, 38),
                      padding: const EdgeInsets.symmetric(horizontal: 18),
                      shape: UiRadius.buttonShape,
                    ),
                    onPressed: () {
                      unawaited(hints.used(hint));
                      action();
                    },
                    child: Text(
                      context.l10n.hintTry,
                      style: UiType.button(
                        isDark ? c.onPrimary : c.primary,
                        size: 14,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          IconButton(
            tooltip: context.l10n.close,
            onPressed: () => unawaited(hints.close(hint)),
            icon: Icon(
              Icons.close_rounded,
              size: 20,
              color: ink.withValues(alpha: 0.8),
            ),
          ),
        ],
      ),
    );
  }
}

/// Short tip inside a sheet. Like the floating hints, it points at its button and
/// is gone for good once it is closed or its button was used.
class InlineHint extends StatefulWidget {
  final FeatureHint hint;
  final EdgeInsetsGeometry padding;

  /// Opens the full explanation, when there is one.
  final VoidCallback? onMore;

  const InlineHint(this.hint, {super.key, required this.padding, this.onMore});

  @override
  State<InlineHint> createState() => _InlineHintState();
}

class _InlineHintState extends State<InlineHint> with HintFollower {
  final GlobalKey _boxKey = GlobalKey();
  bool _visible = false;
  double? _tip;
  bool _pointsUp = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  void _setVisible(bool visible) {
    setState(() => _visible = visible);
    HintPointerHost.maybeOf(context)?.value = visible ? widget.hint : null;
    if (visible) follow();
  }

  @override
  bool look() {
    if (!_visible) return false;
    final box = HintSpot.rectOf(_boxKey.currentContext);
    final spots = HintPointerHost.maybeOf(context)?.spotsOf(widget.hint);
    final button = HintSpot.rectOf(spots?.firstOrNull?.context());
    if (box == null || button == null) return true;
    final double tip = button.center.dx - box.left;
    if (HintFollower.hasMoved(
      _tip == null ? null : Offset(_tip!, 0),
      Offset(tip, 0),
    )) {
      setState(() {
        _tip = tip;
        _pointsUp = button.top < box.top;
      });
    }
    return true;
  }

  Future<void> _load() async {
    await FeatureHints.instance.ensureLoaded();
    if (mounted && FeatureHints.instance.isNeeded(widget.hint)) {
      _setVisible(true);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_visible) return const SizedBox.shrink();
    final c = AppState.instance.colors;
    return Padding(
      padding: widget.padding,
      child: Container(
        key: _boxKey,
        padding: const EdgeInsetsDirectional.fromSTEB(12, 12, 4, 12),
        decoration: ShapeDecoration(
          gradient: LinearGradient(
            begin: AlignmentDirectional.topStart,
            end: AlignmentDirectional.bottomEnd,
            colors: [
              c.primary.withValues(alpha: 0.14),
              c.cyan.withValues(alpha: 0.07),
            ],
          ),
          shape: HintBeakBorder(
            radius: UiRadius.lg,
            tip: _tip,
            pointsUp: _pointsUp,
          ),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            UiIconTile(widget.hint.icon, color: c.primary, size: 36),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    widget.hint.body(context.l10n),
                    style: UiType.body(c.text, size: 13.5, height: 1.45),
                  ),
                  if (widget.onMore case final onMore?)
                    InkWell(
                      onTap: onMore,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        child: Text(
                          context.l10n.meetingHowItWorks,
                          style: UiType.button(c.primary, size: 13.5),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            IconButton(
              tooltip: context.l10n.close,
              visualDensity: VisualDensity.compact,
              onPressed: () {
                _setVisible(false);
                unawaited(FeatureHints.instance.close(widget.hint));
              },
              icon: Icon(Icons.close_rounded, size: 18, color: c.muted),
            ),
          ],
        ),
      ),
    );
  }
}

/// "How to use": every feature, by what the reader wants to do. What has been
/// used is ticked, and anything with a screen of its own can be opened here.
class FeatureGuideSheet extends StatefulWidget {
  const FeatureGuideSheet({super.key});

  static Future<void> show(BuildContext context) =>
      AppSheets.show<void>(context, builder: (_) => const FeatureGuideSheet());

  /// Every hint that floats over the page belongs to one of these.
  static List<(String, Color, List<FeatureHint>)> sections(
    AppLocalizations l10n,
    ThemeColors c,
  ) => [
    (
      l10n.dockRecite,
      c.green,
      const [
        FeatureHint.recite,
        FeatureHint.hideVerses,
        FeatureHint.tajweed,
        FeatureHint.teacher,
        FeatureHint.wordStrictness,
        FeatureHint.yellowWord,
        FeatureHint.mistakes,
      ],
    ),
    (
      l10n.introListenTitle,
      c.cyan,
      const [
        FeatureHint.playAyah,
        FeatureHint.playWord,
        if (!kIsWeb) FeatureHint.download,
        FeatureHint.voiceSearch,
        FeatureHint.readingView,
        FeatureHint.autoScroll,
      ],
    ),
    (
      l10n.dockMeetingTooltip,
      c.primary,
      const [FeatureHint.meeting, FeatureHint.invite, FeatureHint.takeTurn],
    ),
  ];

  @override
  State<FeatureGuideSheet> createState() => _FeatureGuideSheetState();
}

class _FeatureGuideSheetState extends State<FeatureGuideSheet> {
  @override
  void initState() {
    super.initState();
    unawaited(
      FeatureHints.instance.ensureLoaded().then((_) {
        if (mounted) setState(() {});
      }),
    );
  }

  static const Set<HintPlace> _needsSession = {
    HintPlace.reciting,
    HintPlace.meetingAlone,
    HintPlace.meeting,
  };

  void _open(VoidCallback action) {
    Navigator.of(context).pop();
    action();
  }

  @override
  Widget build(BuildContext context) => AppBottomSheet(
    maxHeightFactor: 0.8,
    headerBuilder: (context, c, isDark) =>
        AppSheetHeader(title: context.l10n.guideTitle),
    builder: (context, c, isDark) {
      final hints = FeatureHints.instance;
      return ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.only(bottom: 12),
        children: [
          for (final (title, color, all) in FeatureGuideSheet.sections(
            context.l10n,
            c,
          )) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(22, 14, 22, 8),
              child: Text(title, style: UiType.display(color, size: 14)),
            ),
            Container(
              margin: const EdgeInsets.symmetric(horizontal: 16),
              clipBehavior: Clip.antiAlias,
              decoration: BoxDecoration(
                color: UiFill.card(c, isDark),
                borderRadius: BorderRadius.circular(UiRadius.card),
              ),
              child: Material(
                type: MaterialType.transparency,
                child: Column(
                  children: [
                    for (final hint in all) ...[
                      if (hint != all.first)
                        const UiDivider(indent: 68, endIndent: 14),
                      _GuideRow(
                        hint,
                        color: color,
                        isLearned: hints.isLearned(hint),
                        onOpen: switch (hints.actions[hint]) {
                          // These need a recitation or a meeting in progress.
                          _ when _needsSession.contains(hint.place) => null,
                          final action? => () => _open(action),
                          null => null,
                        },
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ],
          const SizedBox(height: 8),
          Center(
            child: TextButton.icon(
              onPressed: () => OnboardingScreen.show(context),
              icon: const Icon(Icons.replay_rounded, size: 20),
              label: Text(context.l10n.guideShowIntro),
            ),
          ),
        ],
      );
    },
  );
}

class _GuideRow extends StatelessWidget {
  final FeatureHint hint;
  final Color color;
  final bool isLearned;
  final VoidCallback? onOpen;

  const _GuideRow(
    this.hint, {
    required this.color,
    required this.isLearned,
    required this.onOpen,
  });

  @override
  Widget build(BuildContext context) {
    final c = AppState.instance.colors;
    return InkWell(
      onTap: onOpen,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(
          children: [
            UiIconTile(hint.icon, color: color),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    hint.title(context.l10n),
                    style: UiType.rowTitle(c.text),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    hint.body(context.l10n),
                    style: UiType.body(
                      c.textSecondary,
                      size: 13.5,
                      height: 1.45,
                    ),
                  ),
                ],
              ),
            ),
            if (isLearned) ...[
              const SizedBox(width: 8),
              Icon(Icons.check_circle_rounded, size: 20, color: c.green),
            ],
            if (onOpen != null) ...[
              const SizedBox(width: 6),
              const UiChevron(),
            ],
          ],
        ),
      ),
    );
  }
}
