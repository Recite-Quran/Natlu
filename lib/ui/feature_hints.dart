import 'dart:async';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../audio/quran_download_service.dart';
import '../core/app_state.dart';
import '../l10n/l10n.dart';
import 'design/ui_style.dart';
import 'onboarding_screen.dart';
import 'widgets/dialogs/dialog_base.dart';

/// Where a hint belongs. The first four float over the page; the last two sit
/// inside the sheet they explain.
enum HintPlace {
  reading,
  reciting,
  meeting,
  yellowWord,
  surahSheet,
  meetingSheet,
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
  readingView(Icons.auto_stories_rounded, HintPlace.reading),
  download(Icons.headphones_rounded, HintPlace.reading),
  autoScroll(Icons.keyboard_double_arrow_down_rounded, HintPlace.reading),
  hideVerses(Icons.visibility_off_rounded, HintPlace.reciting),
  tajweed(Icons.record_voice_over_rounded, HintPlace.reciting),
  yellowWord(Icons.lightbulb_outline_rounded, HintPlace.yellowWord),
  invite(Icons.ios_share_rounded, HintPlace.meeting),
  searchBySpeaking(Icons.mic_rounded, HintPlace.surahSheet),
  startOrJoin(Icons.videocam_rounded, HintPlace.meetingSheet),
  inRoom(Icons.ios_share_rounded, HintPlace.meetingSheet);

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
    yellowWord => l10n.hintYellowWordTitle,
    invite => l10n.hintInviteTitle,
    searchBySpeaking => l10n.voiceSearch,
    startOrJoin => l10n.hintStartOrJoinTitle,
    inRoom => l10n.hintInRoomTitle,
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
    yellowWord => l10n.hintYellowWordBody,
    invite => l10n.hintInviteBody,
    searchBySpeaking => l10n.hintSearchBySpeakingBody,
    startOrJoin => l10n.hintStartOrJoinBody,
    inRoom => l10n.hintInRoomBody,
  };
}

/// Teaches one feature at a time, always the next one in [FeatureHint] order
/// that the reader has not learned: used [learnedAfter] times, or seen
/// [maxShows] times.
///
/// Hints never run on a clock. One is offered when something begins or ends:
/// the app opens, a recitation starts or stops, a meeting is joined. A feature
/// can also [suggest] the one that goes with it.
class FeatureHints extends ValueNotifier<FeatureHint?> {
  FeatureHints._() : super(null);
  static final FeatureHints instance = FeatureHints._();

  static const int maxShows = 3;
  static const int learnedAfter = 2;
  static const Duration _onScreen = Duration(seconds: 10);
  static const String _key = 'feature_hints';

  /// How to open a feature straight from its hint or from the guide.
  Map<FeatureHint, VoidCallback> actions = const {};

  /// The hint waiting for the reader to be back on the page.
  final ValueNotifier<FeatureHint?> suggested = ValueNotifier(null);

  final Map<FeatureHint, ({int shown, int used})> _history = {};
  bool _loaded = false;
  Timer? _hideTimer;

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    if (_loaded) return;
    _loaded = true;
    for (final entry in prefs.getStringList(_key) ?? const <String>[]) {
      final parts = entry.split(':');
      final hint = FeatureHint.values.asNameMap()[parts.first];
      if (hint == null || parts.length != 3) continue;
      _history[hint] = (
        shown: int.tryParse(parts[1]) ?? 0,
        used: int.tryParse(parts[2]) ?? 0,
      );
    }
  }

  ({int shown, int used}) _of(FeatureHint hint) =>
      _history[hint] ?? (shown: 0, used: 0);

  void _record(FeatureHint hint, {int shown = 0, int used = 0}) {
    final past = _of(hint);
    _history[hint] = (shown: past.shown + shown, used: past.used + used);
    unawaited(_save());
  }

  Future<void> _save() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_key, [
      for (final MapEntry(:key, :value) in _history.entries)
        '${key.name}:${value.shown}:${value.used}',
    ]);
  }

  bool isNeeded(FeatureHint hint) =>
      _of(hint).shown < maxShows && _of(hint).used < learnedAfter;

  bool isLearned(FeatureHint hint) => _of(hint).used > 0;

  Future<void> ensureLoaded() async {
    if (!_loaded) await _load();
  }

  /// Shows the next hint to learn at [place]. Returns whether there was one.
  Future<bool> offer(HintPlace place) async {
    await ensureLoaded();
    for (final hint in FeatureHint.values) {
      // Auto-scroll exists only in the verse list, which suggests it itself.
      if (hint.place != place || hint == FeatureHint.autoScroll) continue;
      if (isNeeded(hint)) return show(hint);
    }
    return false;
  }

  Future<bool> show(FeatureHint hint) async {
    await ensureLoaded();
    // A yellow word is on the page right now, so its hint takes over.
    if (value != null && hint != FeatureHint.yellowWord) return false;
    if (!isNeeded(hint)) return false;
    _record(hint, shown: 1);
    value = hint;
    _hideTimer?.cancel();
    _hideTimer = Timer(_onScreen, dismiss);
    return true;
  }

  /// Asks for [hint] once the reader is back on the page.
  void suggest(FeatureHint hint) => suggested.value = hint;

  /// Counts one appearance of a tip inside a sheet; false when it has been
  /// learned already.
  Future<bool> showInline(FeatureHint hint) async {
    await ensureLoaded();
    if (!isNeeded(hint)) return false;
    _record(hint, shown: 1);
    return true;
  }

  void dismiss() {
    _hideTimer?.cancel();
    value = null;
  }

  /// The reader used the feature, so its hint is needed less from now on.
  Future<void> used(FeatureHint hint) async {
    if (value == hint) dismiss();
    if (!_loaded) await _load();
    if (_of(hint).used < learnedAfter) _record(hint, used: 1);
  }

  Future<void> reset() async {
    dismiss();
    if (!_loaded) await _load();
    _history.clear();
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

/// Floating hint above the dock. It waits until nothing covers the page and
/// leaves by itself.
class FeatureHintCard extends StatefulWidget {
  final HintPlace place;

  const FeatureHintCard({super.key, required this.place});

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
    _timer?.cancel();
    super.dispose();
  }

  void _onSuggested() {
    if (_hints.suggested.value != null) _wait();
  }

  void _wait() {
    _timer?.cancel();
    _timer = Timer(_calm, _show);
  }

  void _show() {
    final app = AppState.instance;
    final download = QuranDownloadService.instance;
    final bool isBusy =
        app.isBannerVisible ||
        (download.isDownloading.value && download.isMinimized.value) ||
        !(ModalRoute.of(context)?.isCurrent ?? true);
    if (isBusy) return _wait();
    final suggested = _hints.suggested.value;
    _hints.suggested.value = null;
    if (suggested != null && suggested.place == widget.place) {
      unawaited(_hints.show(suggested));
    } else {
      unawaited(_hints.offer(widget.place));
    }
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<FeatureHint?>(
      valueListenable: FeatureHints.instance,
      builder: (context, hint, _) => AnimatedSwitcher(
        duration: UiMotion.slow,
        switchInCurve: UiMotion.curve,
        switchOutCurve: Curves.easeIn,
        transitionBuilder: (child, animation) => FadeTransition(
          opacity: animation,
          child: SlideTransition(
            position: Tween(
              begin: const Offset(0, 0.18),
              end: Offset.zero,
            ).animate(animation),
            child: child,
          ),
        ),
        child: hint == null
            ? const SizedBox.shrink()
            : _HintBubble(key: ValueKey(hint), hint: hint),
      ),
    );
  }
}

class _HintBubble extends StatelessWidget {
  final FeatureHint hint;

  const _HintBubble({super.key, required this.hint});

  @override
  Widget build(BuildContext context) {
    final app = AppState.instance;
    final c = app.colors;
    final hints = FeatureHints.instance;
    final action = hints.actions[hint];
    // The opposite of the page, so it reads as a note and not as part of it.
    final Color face = c.text;
    final Color ink = app.isDarkMode ? c.bg : Colors.white;

    return Center(
      child: Container(
        constraints: const BoxConstraints(maxWidth: 420),
        padding: const EdgeInsetsDirectional.fromSTEB(16, 12, 4, 12),
        decoration: BoxDecoration(
          color: face,
          borderRadius: BorderRadius.circular(UiRadius.button),
          boxShadow: UiShadow.floating(app.isDarkMode),
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(hint.title(context.l10n), style: UiType.display(ink, size: 15)),
                  const SizedBox(height: 3),
                  Text(
                    hint.body(context.l10n),
                    style: UiType.body(
                      ink.withValues(alpha: 0.82),
                      size: 13,
                      height: 1.45,
                    ),
                  ),
                ],
              ),
            ),
            if (action != null) ...[
              const SizedBox(width: 12),
              FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: c.primary,
                  foregroundColor: c.onPrimary,
                  minimumSize: const Size(56, 40),
                  padding: const EdgeInsets.symmetric(horizontal: 18),
                  shape: UiRadius.buttonShape,
                ),
                onPressed: () {
                  hints.dismiss();
                  action();
                },
                child: Text(
                  context.l10n.hintTry,
                  style: UiType.button(c.onPrimary, size: 13.5),
                ),
              ),
            ],
            IconButton(
              tooltip: context.l10n.close,
              onPressed: hints.dismiss,
              icon: Icon(
                Icons.close_rounded,
                size: 19,
                color: ink.withValues(alpha: 0.7),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// One-line tip inside a sheet. Like the floating hints, it returns for a few
/// visits instead of appearing once.
class InlineHint extends StatefulWidget {
  final FeatureHint hint;
  final EdgeInsetsGeometry padding;

  const InlineHint(this.hint, {super.key, required this.padding});

  @override
  State<InlineHint> createState() => _InlineHintState();
}

class _InlineHintState extends State<InlineHint> {
  bool _visible = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final show = await FeatureHints.instance.showInline(widget.hint);
    if (mounted && show) setState(() => _visible = true);
  }

  @override
  Widget build(BuildContext context) {
    if (!_visible) return const SizedBox.shrink();
    final c = AppState.instance.colors;
    return Padding(
      padding: widget.padding,
      child: Container(
        padding: const EdgeInsetsDirectional.fromSTEB(12, 6, 4, 6),
        decoration: BoxDecoration(
          color: c.primary.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(UiRadius.md),
        ),
        child: Row(
          children: [
            Icon(Icons.lightbulb_outline_rounded, size: 18, color: c.primary),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                widget.hint.body(context.l10n),
                style: UiType.body(c.textSecondary, size: 13, height: 1.4),
              ),
            ),
            IconButton(
              tooltip: context.l10n.close,
              visualDensity: VisualDensity.compact,
              onPressed: () => setState(() => _visible = false),
              icon: Icon(Icons.close_rounded, size: 16, color: c.muted),
            ),
          ],
        ),
      ),
    );
  }
}

/// Gold ring around the button a hint is talking about.
class HintGlow extends StatelessWidget {
  final Set<FeatureHint> hints;
  final double radius;
  final Widget child;

  const HintGlow({
    super.key,
    required this.hints,
    required this.radius,
    required this.child,
  });

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<FeatureHint?>(
    valueListenable: FeatureHints.instance,
    child: child,
    builder: (context, shown, child) => Stack(
      fit: StackFit.passthrough,
      children: [
        child!,
        if (hints.contains(shown))
          Positioned.fill(
            child: IgnorePointer(child: _PulseRing(radius: radius)),
          ),
      ],
    ),
  );
}

class _PulseRing extends StatefulWidget {
  final double radius;

  const _PulseRing({required this.radius});

  @override
  State<_PulseRing> createState() => _PulseRingState();
}

class _PulseRingState extends State<_PulseRing>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
    value: 1,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!MediaQuery.disableAnimationsOf(context) && !_pulse.isAnimating) {
      // Five beats draw the eye; after that the ring just stays.
      unawaited(
        _pulse.repeat(reverse: true, count: 10).orCancel.catchError((_) {}),
      );
    }
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(
    opacity: Tween<double>(begin: 0.25, end: 1).animate(_pulse),
    child: DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(widget.radius),
        border: Border.all(color: AppState.instance.colors.gold, width: 2.4),
      ),
    ),
  );
}

/// "How to use": every feature in one list. What has been used is ticked,
/// and anything with a screen of its own can be opened from here.
class FeatureGuideSheet extends StatefulWidget {
  const FeatureGuideSheet({super.key});

  static Future<void> show(BuildContext context) =>
      AppSheets.show<void>(context, builder: (_) => const FeatureGuideSheet());

  @override
  State<FeatureGuideSheet> createState() => _FeatureGuideSheetState();
}

class _FeatureGuideSheetState extends State<FeatureGuideSheet> {
  static final List<FeatureHint> _all = [
    for (final hint in FeatureHint.values)
      if (hint.place != HintPlace.surahSheet &&
          hint.place != HintPlace.meetingSheet)
        hint,
  ];

  @override
  void initState() {
    super.initState();
    unawaited(
      FeatureHints.instance.ensureLoaded().then((_) {
        if (mounted) setState(() {});
      }),
    );
  }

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
          for (final hint in _all)
            _GuideRow(
              hint,
              isLearned: hints.isLearned(hint),
              onOpen: switch (hints.actions[hint]) {
                // These belong to a recitation or a meeting in progress.
                _
                    when hint.place == HintPlace.reciting ||
                        hint.place == HintPlace.meeting =>
                  null,
                final action? => () => _open(action),
                null => null,
              },
            ),
          const SizedBox(height: 8),
          Center(
            child: TextButton.icon(
              onPressed: () => OnboardingScreen.show(context),
              icon: const Icon(Icons.replay_rounded, size: 20),
              label: Text(
                context.l10n.guideShowIntro,
              ),
            ),
          ),
        ],
      );
    },
  );
}

class _GuideRow extends StatelessWidget {
  final FeatureHint hint;
  final bool isLearned;
  final VoidCallback? onOpen;

  const _GuideRow(this.hint, {required this.isLearned, required this.onOpen});

  @override
  Widget build(BuildContext context) {
    final c = AppState.instance.colors;
    return InkWell(
      onTap: onOpen,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              isLearned ? Icons.check_circle_rounded : hint.icon,
              size: 24,
              color: isLearned ? c.primary : c.textSecondary,
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(hint.title(context.l10n), style: UiType.display(c.text, size: 15.5)),
                  const SizedBox(height: 2),
                  Text(
                    hint.body(context.l10n),
                    style: UiType.body(
                      c.textSecondary,
                      size: 13.5,
                      height: 1.5,
                    ),
                  ),
                ],
              ),
            ),
            if (onOpen != null) ...[
              const SizedBox(width: 8),
              const UiChevron(),
            ],
          ],
        ),
      ),
    );
  }
}
