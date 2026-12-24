import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/app_state.dart';
import '../../verse_list/verse_row.dart';
import '../design/ui_style.dart';

/// Real words of a verse in the Mushaf font, for use outside the reading view.
///
/// The font has its own character codes, so ordinary Arabic text shows as
/// blanks in it. Always go through this widget to draw Quran text in the UI.
class QuranWords extends StatefulWidget {
  final int surah;
  final int ayah;
  final int start;
  final int? count;
  final double size;
  final Color color;

  /// Colour of a single word (index inside the shown range), when it differs
  /// from [color].
  final Color? Function(int word)? colorOf;
  final TextAlign align;
  final int? maxLines;

  /// The words (first and last index inside the shown range) that must be seen
  /// when the verse is longer than [maxLines]: it then starts shortly before
  /// them and ends at a whole word.
  final (int, int)? focus;

  const QuranWords(
    this.surah,
    this.ayah, {
    super.key,
    this.start = 0,
    this.count,
    required this.size,
    required this.color,
    this.colorOf,
    this.align = TextAlign.start,
    this.maxLines,
    this.focus,
  });

  @override
  State<QuranWords> createState() => _QuranWordsState();
}

class _QuranWordsState extends State<QuranWords> {
  @override
  void initState() {
    super.initState();
    if (!VerseRow.wordsLoaded) unawaited(_load());
  }

  Future<void> _load() async {
    try {
      await VerseRow.ensureWordsLoaded();
    } catch (_) {
      return; // The space stays empty; nothing else depends on it.
    }
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final words = VerseRow.getWordsForAyah(
      widget.surah,
      widget.ayah,
    ).skip(widget.start).take(widget.count ?? 999).toList();
    final focus = widget.focus;
    if (focus == null || widget.maxLines == null || words.isEmpty) {
      return Text.rich(
        _span(words),
        textDirection: TextDirection.rtl,
        textAlign: widget.align,
        maxLines: widget.maxLines,
        overflow: widget.maxLines == null ? null : TextOverflow.ellipsis,
      );
    }
    final scaler = MediaQuery.textScalerOf(context);
    // [Text] adds this style, whose letter spacing makes the lines wider.
    final inherited = DefaultTextStyle.of(context).style;
    return LayoutBuilder(
      builder: (context, constraints) {
        final (from, to) = _fit(
          words,
          focus,
          constraints.maxWidth,
          scaler,
          inherited,
        );
        return Text.rich(
          _span(words, from: from, to: to),
          textDirection: TextDirection.rtl,
          textAlign: widget.align,
          textScaler: scaler,
          maxLines: widget.maxLines,
        );
      },
    );
  }

  TextSpan _span(List<String> words, {int from = 0, int? to}) {
    final int end = to ?? words.length;
    return TextSpan(
      style: TextStyle(
        fontFamily: QuranTypography.quranWordsFont,
        fontSize: widget.size,
        height: 1.6,
        color: widget.color,
      ),
      children: [
        if (from > 0) const TextSpan(text: '… ', style: _ellipsis),
        for (int i = from; i < end; i++)
          TextSpan(
            text: i == end - 1 ? words[i] : '${words[i]} ',
            style: TextStyle(color: widget.colorOf?.call(i)),
          ),
        if (end < words.length) const TextSpan(text: ' …', style: _ellipsis),
      ],
    );
  }

  /// The Mushaf font has no ellipsis.
  static const TextStyle _ellipsis = TextStyle(
    fontFamily: UiFont.display,
    fontFamilyFallback: UiFont.fallback,
  );

  /// The words to start from and to end before.
  (int, int) _fit(
    List<String> words,
    (int, int) focus,
    double width,
    TextScaler scaler,
    TextStyle inherited,
  ) {
    bool fits(TextSpan text) {
      final painter = TextPainter(
        text: TextSpan(style: inherited, children: [text]),
        textDirection: TextDirection.rtl,
        textScaler: scaler,
        maxLines: widget.maxLines,
      )..layout(maxWidth: width);
      final bool isWhole = !painter.didExceedMaxLines;
      painter.dispose();
      return isWhole;
    }

    if (fits(_span(words))) return (0, words.length);

    int endFrom(int from) {
      int low = from + 1;
      int high = words.length;
      while (low < high) {
        final int middle = (low + high + 1) ~/ 2;
        if (fits(_span(words, from: from, to: middle))) {
          low = middle;
        } else {
          high = middle - 1;
        }
      }
      return low;
    }

    final (first, last) = focus;
    final int end = endFrom(0);
    if (end > last) return (0, end);
    final int from = (first - 2).clamp(0, words.length - 1);
    return (from, endFrom(from));
  }
}
