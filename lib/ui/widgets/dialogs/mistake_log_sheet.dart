import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:quran_tarteel/quran_tarteel.dart'
    show SkipReason, WordEvaluationVerdict;
import 'package:super_sliver_list/super_sliver_list.dart';

import '../../../core/app_state.dart';
import '../../../core/mistake_log.dart';
import '../../../engine/recitation_engine.dart' show WordJudged;
import '../../../l10n/l10n.dart';
import '../../design/ui_style.dart';
import '../../feature_hints.dart';
import '../quran_words.dart';
import 'dialog_base.dart';
import 'error_detail_dialog.dart';

/// The words that went wrong, each in its ayah. An ayah opens to say what was
/// wrong and to recite it again.
class MistakeLogSheet extends StatefulWidget {
  /// Where the reader is. The list opens there.
  final (int surah, int ayah) current;
  final void Function(int surah, int ayah) onRecite;

  const MistakeLogSheet({
    super.key,
    required this.current,
    required this.onRecite,
  });

  static Future<void> show(
    BuildContext context, {
    required (int surah, int ayah) current,
    required void Function(int surah, int ayah) onRecite,
  }) => AppSheets.show<void>(
    context,
    builder: (_) => MistakeLogSheet(current: current, onRecite: onRecite),
  );

  @override
  State<MistakeLogSheet> createState() => _MistakeLogSheetState();
}

class _MistakeLogSheetState extends State<MistakeLogSheet> {
  /// The only kind to list; null for all.
  WordEvaluationVerdict? _kind;

  void _clear() {
    // Not before the sheet is gone: it would empty on its way.
    unawaited(
      ModalRoute.of(
        context,
      )!.completed.then((_) => MistakeLog.instance.clear()),
    );
    Navigator.of(context).pop();
  }

  void _recite(int surah, int ayah) {
    Navigator.of(context).pop();
    widget.onRecite(surah, ayah);
  }

  @override
  Widget build(BuildContext context) {
    final log = MistakeLog.instance;
    return AppBottomSheet(
      maxHeightFactor: 0.9,
      headerBuilder: (context, c, isDark) => AppSheetHeader(
        title: context.l10n.dockMistakes,
        action: ValueListenableBuilder(
          valueListenable: log.count,
          builder: (context, count, clear) =>
              count == 0 ? const SizedBox.shrink() : clear!,
          child: Padding(
            padding: const EdgeInsetsDirectional.only(end: 8),
            child: TextButton(
              onPressed: _clear,
              child: Text(
                context.l10n.clear,
                style: UiType.button(c.textSecondary, size: 14),
              ),
            ),
          ),
        ),
      ),
      // The list follows the log while it is open.
      builder: (context, c, isDark) => ListenableBuilder(
        listenable: log,
        builder: (context, _) => _buildList(log),
      ),
    );
  }

  Widget _buildList(MistakeLog log) {
    if (log.isEmpty) return const _NoMistakes();
    final all = log.byAyah();
    final counts = {
      // Wrong words before tajweed.
      for (final kind in WordEvaluationVerdict.values.reversed)
        if (log.countOf(kind) case final int count when count > 0) kind: count,
    };
    // The last one of a kind may have been corrected meanwhile.
    final kind = counts.containsKey(_kind) ? _kind : null;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (counts.length > 1)
          _KindBar(
            counts: counts,
            selected: kind,
            onSelected: (tapped) =>
                setState(() => _kind = tapped == kind ? null : tapped),
          ),
        Flexible(
          // One height from the start for a long list, whatever is open.
          fit: all.length > 3 ? FlexFit.tight : FlexFit.loose,
          child: _AyahList(
            key: ValueKey(kind),
            ayahs: kind == null ? all : log.byAyah(kind),
            current: widget.current,
            onRecite: _recite,
          ),
        ),
      ],
    );
  }
}

/// The colors these words have on the page.
Color _inkOf(WordEvaluationVerdict kind, ThemeColors c) =>
    QuranHighlightPalette.inkForVerdict(kind, c)!;

Color _tintOf(Color ink) =>
    ink.withValues(alpha: AppState.instance.isDarkMode ? 0.20 : 0.12);

/// How many there are in each color. A tap lists only those, a second one all.
class _KindBar extends StatelessWidget {
  final Map<WordEvaluationVerdict, int> counts;
  final WordEvaluationVerdict? selected;
  final ValueChanged<WordEvaluationVerdict> onSelected;

  const _KindBar({
    required this.counts,
    required this.selected,
    required this.onSelected,
  });

  @override
  Widget build(BuildContext context) {
    final app = AppState.instance;
    final c = app.colors;
    final l10n = context.l10n;
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
      child: Row(
        spacing: 6,
        children: [
          for (final MapEntry(key: kind, value: count) in counts.entries)
            Semantics(
              button: true,
              selected: kind == selected,
              child: UiPressable(
                onTap: () => onSelected(kind),
                child: AnimatedContainer(
                  duration: UiMotion.fast,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 11,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: kind == selected
                        ? _tintOf(_inkOf(kind, c))
                        : UiFill.quiet(c, app.isDarkMode),
                    borderRadius: BorderRadius.circular(UiRadius.sm),
                  ),
                  child: Row(
                    spacing: 6,
                    children: [
                      Container(
                        width: 7,
                        height: 7,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: _inkOf(kind, c),
                        ),
                      ),
                      Text(
                        kind == WordEvaluationVerdict.tajweedWarning
                            ? l10n.dockTajweed
                            : l10n.mistakeWords,
                        style: UiType.button(
                          kind == selected ? c.text : c.textSecondary,
                          size: 12.5,
                        ),
                      ),
                      Text(
                        l10n.digits(count),
                        style: UiType.button(c.textSecondary, size: 12.5),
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

/// Opened from "How to use" before anything went wrong.
class _NoMistakes extends StatelessWidget {
  const _NoMistakes();

  @override
  Widget build(BuildContext context) {
    final c = AppState.instance.colors;
    return Padding(
      padding: const EdgeInsets.fromLTRB(32, 12, 32, 36),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          UiIconTile(FeatureHint.mistakes.icon, color: c.primary, size: 52),
          const SizedBox(height: 14),
          Text(
            FeatureHint.mistakes.body(context.l10n),
            textAlign: TextAlign.center,
            style: UiType.body(c.textSecondary, size: 14),
          ),
        ],
      ),
    );
  }
}

class _AyahList extends StatefulWidget {
  final List<List<Mistake>> ayahs;
  final (int surah, int ayah) current;
  final void Function(int surah, int ayah) onRecite;

  const _AyahList({
    super.key,
    required this.ayahs,
    required this.current,
    required this.onRecite,
  });

  @override
  State<_AyahList> createState() => _AyahListState();
}

class _AyahListState extends State<_AyahList>
    with SingleTickerProviderStateMixin {
  final ScrollController _scroll = ScrollController();
  final ListController _list = ListController();
  final GlobalKey _listBox = GlobalKey();

  /// The ayahs as they were built last, so that only what changed is built
  /// again.
  final Map<int, _AyahTile> _tiles = {};

  /// Takes the ayah that opens to the top of the list.
  late final AnimationController _travel;
  double _travelFrom = 0;

  /// Where the last step left the ayah, before the layout that followed.
  double _travelAt = 0;

  /// The first ayah on the screen.
  late final ValueNotifier<int> _shown;

  /// The ayah the list started at: the reader's, or else the last before it.
  late final int _startKey;

  /// The only ayah that is open.
  late final ValueNotifier<int?> _open;

  static int _keyOf(List<Mistake> ayah) =>
      QuranCoordinate.packAyahKey(ayah.first.word.surah, ayah.first.word.ayah);

  @override
  void initState() {
    super.initState();
    _travel = AnimationController(vsync: this, duration: UiMotion.slow)
      ..addListener(_onTravel);
    final (surah, ayah) = widget.current;
    final int current = QuranCoordinate.packAyahKey(surah, ayah);
    final int before = widget.ayahs.lastIndexWhere((a) => _keyOf(a) <= current);
    final int start = before < 0 ? 0 : before;
    _startKey = _keyOf(widget.ayahs[start]);
    _shown = ValueNotifier(start);
    _open = ValueNotifier(_startKey);
    if (start > 0) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _jumpTo(start);
      });
    }
  }

  @override
  void dispose() {
    _travel.dispose();
    _shown.dispose();
    _open.dispose();
    _list.dispose();
    _scroll.dispose();
    super.dispose();
  }

  /// How far the top of the open ayah is below the top of the list; null where
  /// it is too far away to be laid out.
  double? get _distance {
    final tile = _tiles[_open.value]?.place.currentContext?.findRenderObject();
    final list = _listBox.currentContext?.findRenderObject();
    if (tile is! RenderBox || !tile.attached || list == null) return null;
    // A little past its margin, so that nothing of the ayah above still counts.
    return tile.localToGlobal(Offset.zero, ancestor: list).dy + 2;
  }

  /// Returns how far it could scroll.
  double _scrollBy(double distance) {
    final position = _scroll.position;
    final double target = (position.pixels + distance).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    final double step = target - position.pixels;
    if (step.abs() <= 0.5) return 0;
    position.jumpTo(target);
    return step;
  }

  /// The ayah that closes changes the height above this one meanwhile. So each
  /// step starts from where the ayah really is, and expects the next layout to
  /// move it as much as the last one did.
  void _onTravel() {
    final double? distance = _distance;
    if (distance == null) return;
    final double left = 1 - Curves.easeInOutCubic.transform(_travel.value);
    final double shift = distance - _travelAt;
    _travelAt = distance - _scrollBy(distance + shift - _travelFrom * left);
    if (_travel.isCompleted) _settle();
  }

  /// Corrects what the last layout changed.
  void _settle([int tries = 4]) {
    WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        final double? distance = mounted ? _distance : null;
        if (distance == null || _travel.isAnimating) return;
        _scrollBy(distance);
        if (tries > 0) _settle(tries - 1);
      })
      ..ensureVisualUpdate();
  }

  void _jumpTo(int index) {
    _list.jumpToItem(index: index, scrollController: _scroll, alignment: 0);
    _settle();
  }

  void _openAyah(int key) {
    _travel.stop();
    _open.value = key;
    final double? distance = _distance;
    if (distance == null) {
      return _jumpTo(widget.ayahs.indexWhere((a) => _keyOf(a) == key));
    }
    _travelFrom = _travelAt = distance;
    unawaited(_travel.forward(from: 0));
  }

  void _onTap(int key) =>
      _open.value == key ? _open.value = null : _openAyah(key);

  bool _onScroll(Notification notification) {
    // The finger decides.
    if (notification is ScrollStartNotification &&
        notification.dragDetails != null) {
      _travel.stop();
    }
    if (_list.isAttached &&
        (notification is ScrollMetricsNotification ||
            notification is ScrollUpdateNotification)) {
      _shown.value = _list.visibleRange?.$1 ?? _shown.value;
    }
    return false;
  }

  Widget _surahName(int i) => Text(
    context.l10n.surahName(widget.ayahs[i].first.word.surah),
    maxLines: 1,
    overflow: TextOverflow.ellipsis,
    style: UiType.display(AppState.instance.colors.primary, size: 14.5),
  );

  /// The surah on the screen, and the way to the ayah before and after.
  Widget _buildBar(BuildContext context) {
    final c = context.colors;
    final l10n = context.l10n;
    final int count = widget.ayahs.length;
    final int firstShown = _shown.value.clamp(0, count - 1);
    final int open = widget.ayahs.indexWhere((a) => _keyOf(a) == _open.value);
    final int at = open < 0 ? firstShown : open;

    Widget step(IconData icon, String tooltip, int to) => IconButton(
      tooltip: tooltip,
      onPressed: to < 0 || to >= count
          ? null
          : () => _openAyah(_keyOf(widget.ayahs[to])),
      style: IconButton.styleFrom(
        disabledForegroundColor: c.muted.withValues(alpha: 0.4),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      icon: Icon(icon),
    );

    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(22, 0, 14, 2),
      child: Row(
        children: [
          Expanded(child: _surahName(firstShown)),
          if (count > 1) ...[
            Text(
              l10n.digits('${at + 1} / $count'),
              style: UiType.button(c.textSecondary, size: 13),
            ),
            const SizedBox(width: 6),
            step(Icons.keyboard_arrow_up_rounded, l10n.previousSurah, at - 1),
            step(Icons.keyboard_arrow_down_rounded, l10n.nextSurah, at + 1),
          ],
        ],
      ),
    );
  }

  _AyahTile _tileOf(List<Mistake> ayah) {
    final int key = _keyOf(ayah);
    final old = _tiles[key];
    if (old != null && listEquals(old.mistakes, ayah)) return old;
    return _tiles[key] = _AyahTile(
      ayah,
      place: old?.place ?? GlobalKey(),
      id: key,
      open: _open,
      isStart: key == _startKey,
      onTap: _onTap,
      onRecite: widget.onRecite,
    );
  }

  Widget _buildAyah(BuildContext context, int i) {
    final ayahs = widget.ayahs;
    final int key = _keyOf(ayahs[i]);
    return Column(
      key: ValueKey(key),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (i > 0 && ayahs[i - 1].first.word.surah != ayahs[i].first.word.surah)
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 16, 10, 4),
            child: _surahName(i),
          )
        else if (i > 0)
          // The open ayah has its own edge.
          ValueListenableBuilder(
            valueListenable: _open,
            builder: (context, open, line) => Opacity(
              opacity: open == key || open == _keyOf(ayahs[i - 1]) ? 0 : 1,
              child: line,
            ),
            child: const UiDivider(indent: 48, endIndent: 10),
          ),
        _tileOf(ayahs[i]),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final Color sheet = UiFill.sheet(c, AppState.instance.isDarkMode);
    // Drawn over the ayahs: fading the list itself would cost a layer in every
    // frame.
    Widget fade(double height, {required bool isTop}) => Positioned(
      left: 0,
      right: 0,
      top: isTop ? 0 : null,
      bottom: isTop ? null : 0,
      height: height,
      child: IgnorePointer(
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: isTop ? Alignment.topCenter : Alignment.bottomCenter,
              end: isTop ? Alignment.bottomCenter : Alignment.topCenter,
              colors: [sheet, sheet.withValues(alpha: 0)],
            ),
          ),
        ),
      ),
    );

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ListenableBuilder(
          listenable: Listenable.merge([_shown, _open]),
          builder: (context, _) => _buildBar(context),
        ),
        Flexible(
          child: NotificationListener(
            onNotification: _onScroll,
            // Always there while the list is longer than the screen.
            child: RawScrollbar(
              controller: _scroll,
              thumbVisibility: true,
              interactive: true,
              thickness: 4,
              radius: const Radius.circular(UiRadius.pill),
              crossAxisMargin: 4,
              minThumbLength: 44,
              thumbColor: c.primary.withValues(alpha: 0.3),
              child: Stack(
                fit: StackFit.passthrough,
                children: [
                  SuperListView.builder(
                    key: _listBox,
                    controller: _scroll,
                    listController: _list,
                    shrinkWrap: true,
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                    itemCount: widget.ayahs.length,
                    itemBuilder: _buildAyah,
                  ),
                  fade(8, isTop: true),
                  fade(20, isTop: false),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _AyahTile extends StatefulWidget {
  final List<Mistake> mistakes;

  /// Finds the ayah on the screen.
  final GlobalKey place;
  final int id;

  /// The [id] of the ayah that is open.
  final ValueListenable<int?> open;

  /// Whether the list started at this ayah.
  final bool isStart;
  final ValueChanged<int> onTap;
  final void Function(int surah, int ayah) onRecite;

  const _AyahTile(
    this.mistakes, {
    required this.place,
    required this.id,
    required this.open,
    required this.isStart,
    required this.onTap,
    required this.onRecite,
  }) : super(key: place);

  @override
  State<_AyahTile> createState() => _AyahTileState();
}

class _AyahTileState extends State<_AyahTile> {
  late bool _isOpen = widget.open.value == widget.id;

  /// What opens below the ayah: made when it opens, kept until it has closed.
  Widget? _details;

  @override
  void initState() {
    super.initState();
    widget.open.addListener(_onOpen);
  }

  @override
  void dispose() {
    widget.open.removeListener(_onOpen);
    super.dispose();
  }

  void _onOpen() {
    final bool isOpen = widget.open.value == widget.id;
    if (isOpen != _isOpen) setState(() => _isOpen = isOpen);
  }

  /// Words next to each other with the same reason share a row: whoever skips
  /// half an ayah made one mistake, not ten.
  List<List<Mistake>> get _rows {
    final rows = <List<Mistake>>[];
    for (final mistake in widget.mistakes) {
      final last = rows.lastOrNull?.last;
      if (last != null &&
          mistake.word.wordInAyah == last.word.wordInAyah + 1 &&
          mistake.times == last.times &&
          mistake.isLike(last.word)) {
        rows.last.add(mistake);
      } else {
        rows.add([mistake]);
      }
    }
    return rows;
  }

  Widget _buildDetails(ThemeColors c, AppLocalizations l10n) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const UiDivider(indent: 14, endIndent: 14),
      const SizedBox(height: 4),
      for (final row in _rows) _MistakeRow(row),
      Padding(
        padding: const EdgeInsets.fromLTRB(12, 6, 12, 12),
        child: TextButton.icon(
          style: TextButton.styleFrom(
            foregroundColor: c.primary,
            backgroundColor: c.primary.withValues(alpha: 0.12),
            minimumSize: const Size(0, 40),
            shape: UiRadius.buttonShape,
          ),
          onPressed: () {
            final WordJudged(:surah, :ayah) = widget.mistakes.first.word;
            widget.onRecite(surah, ayah);
          },
          icon: Icon(Icons.mic_rounded, size: 17, color: c.primary),
          label: Text(
            l10n.mistakeReciteAgain,
            style: UiType.button(c.primary, size: 13),
          ),
        ),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final bool isDark = AppState.instance.isDarkMode;
    final l10n = context.l10n;
    final mistakes = widget.mistakes;
    final WordJudged(:surah, :ayah) = mistakes.first.word;
    final inks = {
      for (final m in mistakes) m.word.wordInAyah: _inkOf(m.word.verdict, c),
    };
    if (_isOpen) _details = _buildDetails(c, l10n);

    return AnimatedContainer(
      duration: UiMotion.normal,
      margin: EdgeInsets.symmetric(vertical: _isOpen ? 9 : 0),
      // Only the open one is a card. The others rest on the sheet.
      decoration: BoxDecoration(
        color: UiFill.card(c, isDark).withValues(alpha: _isOpen ? null : 0),
        borderRadius: BorderRadius.circular(UiRadius.card),
        border: Border.all(
          color: UiFill.line(c, isDark).withValues(alpha: _isOpen ? null : 0),
        ),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Semantics(
              button: true,
              expanded: _isOpen,
              child: InkWell(
                borderRadius: BorderRadius.circular(UiRadius.card),
                onTap: () => widget.onTap(widget.id),
                child: Padding(
                  padding: const EdgeInsetsDirectional.fromSTEB(9, 8, 7, 8),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _AyahNumber(
                        l10n.digits(ayah),
                        // A wrong word matters more than its tajweed.
                        ink: inks.values.contains(c.red)
                            ? c.red
                            : inks.values.first,
                        isStart: widget.isStart,
                      ),
                      const SizedBox(width: 10),
                      // The other words stay quiet, so that the eye goes to
                      // these.
                      Expanded(
                        child: QuranWords(
                          surah,
                          ayah,
                          size: 15,
                          minSize: 13,
                          maxLines: 4,
                          color: c.textSecondary,
                          colorOf: (word) => inks[word],
                          focus: (
                            mistakes.first.word.wordInAyah,
                            mistakes.last.word.wordInAyah,
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: AnimatedRotation(
                          duration: UiMotion.normal,
                          turns: _isOpen ? 0.5 : 0,
                          child: Icon(
                            Icons.keyboard_arrow_down_rounded,
                            size: 18,
                            color: c.muted,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            TweenAnimationBuilder<double>(
              tween: Tween(end: _isOpen ? 1 : 0),
              duration: UiMotion.normal,
              curve: Curves.easeInOutCubic,
              builder: (context, t, details) => t == 0
                  ? const SizedBox.shrink()
                  : ClipRect(
                      child: Align(
                        alignment: Alignment.topCenter,
                        heightFactor: t,
                        child: details,
                      ),
                    ),
              child: _details,
            ),
          ],
        ),
      ),
    );
  }
}

/// The number of an ayah in the color of what went wrong there; with a ring
/// where the reader is.
class _AyahNumber extends StatelessWidget {
  final String text;
  final Color ink;
  final bool isStart;

  const _AyahNumber(this.text, {required this.ink, required this.isStart});

  @override
  Widget build(BuildContext context) => Container(
    width: 26,
    height: 26,
    alignment: Alignment.center,
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      color: _tintOf(ink),
      border: isStart ? Border.all(color: ink, width: 1.4) : null,
    ),
    child: Text(
      text,
      maxLines: 1,
      textScaler: TextScaler.noScaling,
      style: UiType.number(ink, size: 10.5, letterSpacing: 0),
    ),
  );
}

/// One word, or a few in a row: what was wrong, and how often.
class _MistakeRow extends StatelessWidget {
  final List<Mistake> mistakes;

  const _MistakeRow(this.mistakes);

  String _reason(AppLocalizations l10n) {
    final Mistake(:word, :errors) = mistakes.first;
    if (word.verdict == WordEvaluationVerdict.tajweedWarning) {
      final names = {
        for (final error in errors) ErrorDetailDialog.nameOf(error, l10n),
      };
      return names.isEmpty ? l10n.noteTajweed : names.join(' · ');
    }
    return switch (word.skipReason) {
      SkipReason.skipped => l10n.mistakeSkipped,
      SkipReason.mismatch => l10n.mistakeMisread,
      null => l10n.mistakeUnclear,
    };
  }

  @override
  Widget build(BuildContext context) {
    final app = AppState.instance;
    final c = app.colors;
    final l10n = context.l10n;
    final Mistake(:word, :times, :errors) = mistakes.first;

    return InkWell(
      onTap: errors.isEmpty
          ? null
          : () => ErrorDetailDialog.show(
              context,
              word: '',
              errors: errors,
              surah: word.surah,
              ayah: word.ayah,
              wordIndex: word.wordInAyah,
            ),
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(14, 3, 12, 3),
        child: Row(
          children: [
            Expanded(
              flex: 4,
              child: QuranWords(
                word.surah,
                word.ayah,
                start: word.wordInAyah,
                count: mistakes.length,
                size: 15,
                color: _inkOf(word.verdict, c),
                align: app.lang.isRtl ? TextAlign.right : TextAlign.left,
                maxLines: 2,
                minSize: 13,
                focus: (0, 0),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              flex: 6,
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      _reason(l10n),
                      style: UiType.body(c.text, size: 12.5, height: 1.3),
                    ),
                  ),
                  if (times > 1) ...[
                    const SizedBox(width: 8),
                    Text(
                      l10n.digits('×$times'),
                      style: UiType.button(c.textSecondary, size: 12.5),
                    ),
                  ],
                  if (errors.isNotEmpty) ...[
                    const SizedBox(width: 6),
                    const UiChevron(),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
