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

  /// How small the text may get to show the whole verse in [maxLines]. It keeps
  /// its [size] wherever that fits.
  final double? minSize;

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
    this.minSize,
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

  /// A screen reader would only read out the font's own character codes.
  @override
  Widget build(BuildContext context) => ExcludeSemantics(child: _text(context));

  Widget _text(BuildContext context) {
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
        final double width = constraints.maxWidth;
        final key = (
          (widget.surah, widget.ayah, widget.start, words.length),
          (widget.size, widget.minSize, focus),
          (width, scaler),
        );
        if (_fitted?.$1 != key) {
          final (size, from, to) = _fit(words, focus, width, scaler, inherited);
          _fitted = (key, size, from, to);
        }
        final (_, size, from, to) = _fitted!;
        return Text.rich(
          _span(words, size: size, from: from, to: to),
          textDirection: TextDirection.rtl,
          textAlign: widget.align,
          textScaler: scaler,
          maxLines: widget.maxLines,
        );
      },
    );
  }

  /// The last fit and what it was for: measuring takes several layouts.
  (Object, double size, int from, int to)? _fitted;

  TextSpan _span(List<String> words, {double? size, int from = 0, int? to}) {
    final int end = to ?? words.length;
    return TextSpan(
      style: TextStyle(
        fontFamily: QuranTypography.quranWordsFont,
        fontSize: size ?? widget.size,
        height: 1.6,
        color: widget.color,
      ),
      children: [
        if (from > 0) const TextSpan(text: '… ', style: _ellipsis),
        ..._pieces(words, from, end),
        if (end < words.length) const TextSpan(text: ' …', style: _ellipsis),
      ],
    );
  }

  /// One piece for all the words in a row that have the same color.
  Iterable<TextSpan> _pieces(List<String> words, int from, int end) sync* {
    for (int start = from, next; start < end; start = next) {
      final Color? color = widget.colorOf?.call(start);
      next = start + 1;
      while (next < end && widget.colorOf?.call(next) == color) {
        next++;
      }
      final String text = words.getRange(start, next).join(' ');
      yield TextSpan(
        text: next == end ? text : '$text ',
        style: color == null ? null : TextStyle(color: color),
      );
    }
  }

  /// The Mushaf font has no ellipsis.
  static const TextStyle _ellipsis = TextStyle(
    fontFamily: UiFont.display,
    fontFamilyFallback: UiFont.fallback,
  );

  /// The size, and the words to start from and to end before.
  (double, int, int) _fit(
    List<String> words,
    (int, int) focus,
    double width,
    TextScaler scaler,
    TextStyle inherited,
  ) {
    bool isWhole(double size, int from, int to) {
      final text = _span(words, size: size, from: from, to: to);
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

    final double minSize = widget.minSize ?? widget.size;
    for (double size = widget.size; size >= minSize; size -= 0.5) {
      if (isWhole(size, 0, words.length)) return (size, 0, words.length);
    }

    int endFrom(int from) {
      int low = from + 1;
      int high = words.length;
      while (low < high) {
        final int middle = (low + high + 1) ~/ 2;
        if (isWhole(minSize, from, middle)) {
          low = middle;
        } else {
          high = middle - 1;
        }
      }
      return low;
    }

    final (first, last) = focus;
    final int end = endFrom(0);
    if (end > last) return (minSize, 0, end);
    // Two words before them, or fewer where the line is too short for that.
    for (int from = (first - 2).clamp(0, first); from < first; from++) {
      final int end = endFrom(from);
      if (end > first) return (minSize, from, end);
    }
    return (minSize, first, endFrom(first));
  }
}
