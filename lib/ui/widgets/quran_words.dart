import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/app_state.dart';
import '../../verse_list/verse_row.dart';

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
    return Text.rich(
      TextSpan(
        children: [
          for (final (i, word) in words.indexed)
            TextSpan(
              text: i == words.length - 1 ? word : '$word ',
              style: TextStyle(color: widget.colorOf?.call(i)),
            ),
        ],
      ),
      textDirection: TextDirection.rtl,
      textAlign: widget.align,
      maxLines: widget.maxLines,
      overflow: widget.maxLines == null ? null : TextOverflow.ellipsis,
      style: TextStyle(
        fontFamily: QuranTypography.quranWordsFont,
        fontSize: widget.size,
        height: 1.6,
        color: widget.color,
      ),
    );
  }
}
