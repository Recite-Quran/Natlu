import 'dart:async';

import 'package:flutter/material.dart';
import 'package:quran_tarteel/quran_tarteel.dart'
    show SkipReason, WordEvaluationVerdict;
import 'package:super_sliver_list/super_sliver_list.dart';

import '../../../core/app_state.dart';
import '../../../core/mistake_log.dart';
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
  MistakeKind? _kind;

  @override
  Widget build(BuildContext context) {
    final log = MistakeLog.instance;
    return AppBottomSheet(
      maxHeightFactor: 0.9,
      extraListenable: log,
      headerBuilder: (context, c, isDark) => AppSheetHeader(
        title: context.l10n.dockMistakes,
        action: log.isEmpty
            ? null
            : Padding(
                padding: const EdgeInsetsDirectional.only(end: 8),
                child: TextButton(
                  onPressed: () {
                    // Not before the sheet is gone: it would empty on its way.
                    unawaited(
                      ModalRoute.of(context)!.completed.then((_) => log.clear()),
                    );
                    Navigator.of(context).pop();
                  },
                  child: Text(
                    context.l10n.clear,
                    style: UiType.button(c.textSecondary, size: 14),
                  ),
                ),
              ),
      ),
      builder: (context, c, isDark) {
        if (log.isEmpty) return const _NoMistakes();
        final counts = {
          for (final kind in MistakeKind.values)
            if (log.countOf(kind) case final int count when count > 0)
              kind: count,
        };
        // The last one of a kind may have been corrected meanwhile.
        final MistakeKind? kind = counts.containsKey(_kind) ? _kind : null;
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
              fit: log.byAyah().length > 3 ? FlexFit.tight : FlexFit.loose,
              child: _AyahList(
                key: ValueKey(kind),
                ayahs: log.byAyah(kind),
                current: widget.current,
                onRecite: (surah, ayah) {
                  Navigator.of(context).pop();
                  widget.onRecite(surah, ayah);
                },
              ),
            ),
          ],
        );
      },
    );
  }
}

/// The colors these words have on the page.
Color _inkOf(MistakeKind kind, ThemeColors c) =>
    QuranHighlightPalette.inkForVerdict(switch (kind) {
      MistakeKind.word => WordEvaluationVerdict.skipped,
      MistakeKind.tajweed => WordEvaluationVerdict.tajweedWarning,
      MistakeKind.corrected => WordEvaluationVerdict.correct,
    }, c)!;

Color _tintOf(Color ink) =>
    ink.withValues(alpha: AppState.instance.isDarkMode ? 0.20 : 0.12);

/// How many there are in each color. A tap lists only those, a second one all.
class _KindBar extends StatelessWidget {
  final Map<MistakeKind, int> counts;
  final MistakeKind? selected;
  final ValueChanged<MistakeKind> onSelected;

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
                        switch (kind) {
                          MistakeKind.word => l10n.mistakeWords,
                          MistakeKind.tajweed => l10n.dockTajweed,
                          MistakeKind.corrected => l10n.mistakeCorrected,
                        },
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
  final Map<int, GlobalKey> _tiles = {};

  /// Takes the ayah that opens to the top of the list.
  late final AnimationController _travel;
  double _travelFrom = 0;

  /// The first and the last ayah on the screen.
  late final ValueNotifier<(int, int)> _shown;

  /// The ayah the list started at: the reader's, or else the last before it.
  late final int _startKey;

  /// The only ayah that is open.
  late int? _openKey = _startKey;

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
    _shown = ValueNotifier((start, start));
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
    _list.dispose();
    _scroll.dispose();
    super.dispose();
  }

  bool _startsSurah(int i) =>
      i > 0 &&
      widget.ayahs[i - 1].first.word.surah != widget.ayahs[i].first.word.surah;

  /// How far the top of the open ayah is below the top of the list; null where
  /// it is too far away to be laid out.
  double? get _distance {
    final tile = _tiles[_openKey]?.currentContext?.findRenderObject();
    final list = _listBox.currentContext?.findRenderObject();
    if (tile is! RenderBox || !tile.attached || list == null) return null;
    // A little past its margin, so that nothing of the ayah above still counts.
    return tile.localToGlobal(Offset.zero, ancestor: list).dy + 2;
  }

  void _scrollBy(double distance) {
    final position = _scroll.position;
    final double target = (position.pixels + distance).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    if ((target - position.pixels).abs() > 0.5) position.jumpTo(target);
  }

  /// The ayah that closes changes the height above this one meanwhile, so each
  /// step starts from where the ayah really is.
  void _onTravel() {
    final double? distance = _distance;
    if (distance == null) return;
    final double left = 1 - Curves.easeInOutCubic.transform(_travel.value);
    _scrollBy(distance - _travelFrom * left);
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

  void _openAyah(int index) {
    _travel.stop();
    setState(() => _openKey = _keyOf(widget.ayahs[index]));
    final double? distance = _distance;
    if (distance == null) return _jumpTo(index);
    _travelFrom = distance;
    unawaited(_travel.forward(from: 0));
  }

  void _onTap(int index) => _openKey == _keyOf(widget.ayahs[index])
      ? setState(() => _openKey = null)
      : _openAyah(index);

  bool _onScroll(Notification notification) {
    // The finger decides.
    if (notification is ScrollStartNotification &&
        notification.dragDetails != null) {
      _travel.stop();
    }
    if (notification is ScrollMetricsNotification ||
        notification is ScrollUpdateNotification) {
      if (_list.isAttached) _shown.value = _list.visibleRange ?? _shown.value;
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
  Widget _buildBar(BuildContext context, int firstShown) {
    final c = AppState.instance.colors;
    final l10n = context.l10n;
    final int count = widget.ayahs.length;
    final int open = widget.ayahs.indexWhere((a) => _keyOf(a) == _openKey);
    final int at = open < 0 ? firstShown : open;

    Widget step(IconData icon, String tooltip, int to) => IconButton(
      tooltip: tooltip,
      onPressed: to < 0 || to >= count ? null : () => _openAyah(to),
      style: IconButton.styleFrom(
        fixedSize: const Size.square(40),
        minimumSize: const Size.square(40),
        padding: EdgeInsets.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      icon: Icon(
        icon,
        size: 24,
        color: to < 0 || to >= count
            ? c.muted.withValues(alpha: 0.4)
            : c.textSecondary,
      ),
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

  @override
  Widget build(BuildContext context) {
    final c = AppState.instance.colors;
    final ayahs = widget.ayahs;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ValueListenableBuilder(
          valueListenable: _shown,
          builder: (context, shown, _) =>
              _buildBar(context, shown.$1.clamp(0, ayahs.length - 1)),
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
              child: SuperListView.builder(
                key: _listBox,
                controller: _scroll,
                listController: _list,
                shrinkWrap: true,
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                itemCount: ayahs.length,
                itemBuilder: (context, i) {
                  final int key = _keyOf(ayahs[i]);
                  return Column(
                    key: ValueKey(key),
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (_startsSurah(i))
                        Padding(
                          padding: const EdgeInsets.fromLTRB(10, 16, 10, 4),
                          child: _surahName(i),
                        )
                      else if (i > 0)
                        // The open ayah has its own edge.
                        AnimatedOpacity(
                          duration: UiMotion.normal,
                          opacity:
                              key == _openKey || _keyOf(ayahs[i - 1]) == _openKey
                              ? 0
                              : 1,
                          child: const UiDivider(indent: 48, endIndent: 10),
                        ),
                      _AyahTile(
                        key: _tiles[key] ??= GlobalKey(),
                        ayahs[i],
                        isOpen: key == _openKey,
                        isStart: key == _startKey,
                        onTap: () => _onTap(i),
                        onRecite: widget.onRecite,
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _AyahTile extends StatelessWidget {
  final List<Mistake> mistakes;
  final bool isOpen;

  /// Whether the list started at this ayah.
  final bool isStart;
  final VoidCallback onTap;
  final void Function(int surah, int ayah) onRecite;

  const _AyahTile(
    this.mistakes, {
    super.key,
    required this.isOpen,
    required this.isStart,
    required this.onTap,
    required this.onRecite,
  });

  /// Words next to each other with the same reason share a row: whoever skips
  /// half an ayah made one mistake, not ten.
  List<List<Mistake>> get _rows {
    final rows = <List<Mistake>>[];
    for (final mistake in mistakes) {
      final last = rows.lastOrNull?.last;
      if (last != null &&
          mistake.word.wordInAyah == last.word.wordInAyah + 1 &&
          mistake.kind == last.kind &&
          mistake.times == last.times &&
          mistake.word.skipReason == last.word.skipReason &&
          (mistake.word.tajweedErrors ?? const []).isEmpty &&
          (last.word.tajweedErrors ?? const []).isEmpty) {
        rows.last.add(mistake);
      } else {
        rows.add([mistake]);
      }
    }
    return rows;
  }

  @override
  Widget build(BuildContext context) {
    final app = AppState.instance;
    final c = app.colors;
    final l10n = context.l10n;
    final int surah = mistakes.first.word.surah;
    final int ayah = mistakes.first.word.ayah;
    final open = mistakes.where((m) => !m.isCorrected);
    // What is corrected has its color only where there is nothing else to find.
    final inks = {
      for (final m in isOpen || open.isEmpty ? mistakes : open)
        m.word.wordInAyah: _inkOf(m.kind, c),
    };

    return AnimatedContainer(
      duration: UiMotion.normal,
      margin: EdgeInsets.symmetric(vertical: isOpen ? 4 : 0),
      clipBehavior: Clip.antiAlias,
      // Only the open one is a card. The others rest on the sheet.
      decoration: BoxDecoration(
        color: UiFill.card(
          c,
          app.isDarkMode,
        ).withValues(alpha: isOpen ? null : 0),
        borderRadius: BorderRadius.circular(UiRadius.card),
        border: Border.all(
          color: UiFill.line(
            c,
            app.isDarkMode,
          ).withValues(alpha: isOpen ? null : 0),
        ),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Semantics(
              button: true,
              expanded: isOpen,
              child: InkWell(
                onTap: onTap,
                child: Padding(
                  padding: const EdgeInsetsDirectional.fromSTEB(9, 9, 7, 9),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _AyahNumber(
                        l10n.digits(ayah),
                        ink: _inkOf(_kindOf(open), c),
                        isStart: isStart,
                      ),
                      const SizedBox(width: 10),
                      // The other words stay quiet, so that the eye goes to
                      // these.
                      Expanded(
                        child: QuranWords(
                          surah,
                          ayah,
                          size: 18,
                          minSize: 14,
                          maxLines: 4,
                          color: c.textSecondary,
                          colorOf: (word) => inks[word],
                          focus: (
                            (open.firstOrNull ?? mistakes.first)
                                .word
                                .wordInAyah,
                            mistakes.last.word.wordInAyah,
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      Padding(
                        padding: const EdgeInsets.only(top: 5),
                        child: AnimatedRotation(
                          duration: UiMotion.normal,
                          turns: isOpen ? 0.5 : 0,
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
              tween: Tween(end: isOpen ? 1 : 0),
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
              child: Column(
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
                        minimumSize: const Size(0, 44),
                        shape: UiRadius.buttonShape,
                      ),
                      onPressed: () => onRecite(surah, ayah),
                      icon: Icon(
                        Icons.mic_rounded,
                        size: 18,
                        color: c.primary,
                      ),
                      label: Text(
                        l10n.mistakeReciteAgain,
                        style: UiType.button(c.primary, size: 14),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  static MistakeKind _kindOf(Iterable<Mistake> open) => open.isEmpty
      ? MistakeKind.corrected
      : open.any((m) => m.kind == MistakeKind.word)
      ? MistakeKind.word
      : MistakeKind.tajweed;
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
    width: 29,
    height: 29,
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
      style: UiType.number(ink, size: 11.5, letterSpacing: 0),
    ),
  );
}

class _CorrectedMark extends StatelessWidget {
  final ThemeColors c;

  const _CorrectedMark(this.c);

  @override
  Widget build(BuildContext context) => Icon(
    Icons.check_circle_rounded,
    size: 18,
    color: c.green,
    semanticLabel: context.l10n.mistakeCorrected,
  );
}

class _Count extends StatelessWidget {
  final String text;
  final Color ink;

  const _Count(this.text, {required this.ink});

  @override
  Widget build(BuildContext context) => Container(
    constraints: const BoxConstraints(minWidth: 26),
    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
    decoration: BoxDecoration(
      color: _tintOf(ink),
      borderRadius: BorderRadius.circular(UiRadius.pill),
    ),
    child: Text(
      text,
      textAlign: TextAlign.center,
      style: UiType.display(ink, size: 13),
    ),
  );
}

/// One word, or a few in a row: what was wrong, and how often.
class _MistakeRow extends StatelessWidget {
  final List<Mistake> mistakes;

  const _MistakeRow(this.mistakes);

  String _reason(AppLocalizations l10n) {
    final word = mistakes.first.word;
    if (word.verdict == WordEvaluationVerdict.tajweedWarning) {
      final names = {
        for (final error in word.tajweedErrors ?? const [])
          ErrorDetailDialog.nameOf(error, l10n),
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
    final Mistake(:word, :times, :isCorrected, :kind) = mistakes.first;
    final errors = word.tajweedErrors ?? const [];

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
        padding: const EdgeInsetsDirectional.fromSTEB(14, 4, 12, 4),
        child: Row(
          children: [
            Expanded(
              flex: 4,
              child: QuranWords(
                word.surah,
                word.ayah,
                start: word.wordInAyah,
                count: mistakes.length,
                size: 18,
                color: _inkOf(kind, c),
                align: app.lang.isRtl ? TextAlign.right : TextAlign.left,
                maxLines: 2,
                minSize: 14,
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
                      style: UiType.body(
                        isCorrected ? c.textSecondary : c.text,
                        size: 13.5,
                        height: 1.35,
                      ),
                    ),
                  ),
                  if (times > 1) ...[
                    const SizedBox(width: 8),
                    _Count(l10n.digits('×$times'), ink: c.textSecondary),
                  ],
                  if (isCorrected) ...[
                    const SizedBox(width: 8),
                    _CorrectedMark(c),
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
