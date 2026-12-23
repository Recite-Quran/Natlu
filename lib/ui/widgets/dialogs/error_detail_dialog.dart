import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:qvp_flutter/qvp_flutter.dart';
import 'package:quran_tarteel/quran_tarteel.dart';
import '../../../mushaf/mushaf_provider.dart';
import '../../../audio/quran_audio_service.dart';
import '../../../core/app_state.dart';
import '../../../l10n/l10n.dart';
import '../../../verse_list/verse_row.dart';
import '../../design/ui_style.dart';
import '../quran_words.dart';
import 'dialog_base.dart';

class ErrorDetailDialog extends StatelessWidget {
  final String word;
  final List<ReciterError> errors;
  final int? surah;
  final int? ayah;
  final int? wordIndex;

  const ErrorDetailDialog({
    super.key,
    required this.word,
    required this.errors,
    this.surah,
    this.ayah,
    this.wordIndex,
  });

  static void show(
    BuildContext context, {
    required String word,
    required List<ReciterError> errors,
    int? surah,
    int? ayah,
    int? wordIndex,
  }) {
    if (errors.isEmpty) return;
    AppSheets.show<void>(
      context,
      builder: (_) => ErrorDetailDialog(
        word: word,
        errors: errors,
        surah: surah,
        ayah: ayah,
        wordIndex: wordIndex,
      ),
    ).then((_) {
      QuranAudioService.instance.stop();
    });
  }

  bool get _hasPosition => surah != null && ayah != null && wordIndex != null;

  @override
  Widget build(BuildContext context) {
    return AppBottomSheet(
      maxHeightFactor: 0.82,
      headerBuilder: (context, c, isDark) =>
          AppSheetHeader(title: context.l10n.notesTitle),
      builder: (context, c, isDark) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // The word and its sound stay in view while the notes scroll.
          Padding(
            padding: const EdgeInsets.fromLTRB(22, 0, 16, 14),
            child: Row(
              children: [
                Expanded(
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: _buildWordDisplay(c),
                  ),
                ),
                if (_hasPosition) ...[
                  const SizedBox(width: 12),
                  _buildListenButton(c, context.l10n),
                ],
              ],
            ),
          ),
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
              child: Container(
                decoration: BoxDecoration(
                  color: UiFill.card(c, isDark),
                  borderRadius: BorderRadius.circular(UiRadius.card),
                  border: Border.all(color: UiFill.line(c, isDark)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final (i, error) in errors.indexed) ...[
                      if (i > 0) const UiDivider(indent: 16, endIndent: 16),
                      _ErrorNote(error),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildListenButton(ThemeColors c, AppLocalizations l10n) {
    final audio = QuranAudioService.instance;
    return ListenableBuilder(
      listenable: audio.progressListenable,
      builder: (context, _) {
        final bool isPlaying =
            audio.isPlaying &&
            audio.activeSurah == surah &&
            audio.activeAyah == ayah &&
            audio.activeWordIndex == wordIndex;
        return TextButton.icon(
          style: TextButton.styleFrom(
            foregroundColor: c.primary,
            backgroundColor: c.primary.withValues(alpha: 0.12),
            minimumSize: const Size(0, 44),
            padding: const EdgeInsets.symmetric(horizontal: 16),
            shape: UiRadius.buttonShape,
          ),
          icon: Icon(
            isPlaying ? Icons.pause_rounded : Icons.volume_up_rounded,
            size: 20,
            color: c.primary,
          ),
          label: Text(
            isPlaying
                ? l10n.notesPause
                : l10n.notesListen,
            style: UiType.button(c.primary, size: 14),
          ),
          onPressed: () => isPlaying
              ? audio.pause()
              : audio.playWord(
                  surah: surah!,
                  ayah: ayah!,
                  wordIndex: wordIndex!,
                ),
        );
      },
    );
  }

  Widget _buildWordDisplay(ThemeColors c) {
    if (surah != null && ayah != null && wordIndex != null) {
      final pageNum = MushafProvider.instance.getPageForAyah(surah!, ayah!);
      if (pageNum != null) {
        final page = MushafProvider.instance.getCachedPage(pageNum);
        if (page != null && !page.isDisposed) {
          for (final w in page.words) {
            if (w.surah == surah &&
                w.ayah == ayah &&
                (w.word - 1) == wordIndex) {
              return FittedBox(
                fit: BoxFit.scaleDown,
                child: QvpWordWidget(
                  page: page,
                  word: w,
                  color: c.text,
                  height: 44,
                ),
              );
            }
          }
        }
      }
      // The list view has no page to draw from, but it has the Mushaf font.
      if (wordIndex! >= 0 &&
          wordIndex! < VerseRow.getWordsForAyah(surah!, ayah!).length) {
        return FittedBox(
          fit: BoxFit.scaleDown,
          child: QuranWords(
            surah!,
            ayah!,
            start: wordIndex!,
            count: 1,
            size: 32,
            color: c.text,
          ),
        );
      }
    }

    return Text(
      word,
      textDirection: TextDirection.rtl,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontFamily: UiFont.display,
        fontFamilyFallback: UiFont.fallback,
        fontSize: 26,
        color: c.text,
        height: 1.25,
        fontWeight: FontWeight.bold,
      ),
    );
  }
}

/// One correction: what it is, how to fix it, and the proof.
class _ErrorNote extends StatelessWidget {
  final ReciterError e;

  const _ErrorNote(this.e);

  /// Name and advice of this correction.
  (String, String) _describe(AppLocalizations l10n) {
    String title;
    String advice = '';

    if (e.errorType == ErrorCategory.tajweed) {
      final rule = e.expectedRule;
      String ruleName;
      if (rule != null) {
        ruleName = switch (rule.ruleType) {
          TajweedRuleType.maddNormal => l10n.noteMaddNormal,
          TajweedRuleType.maddMonfasel =>
            l10n.noteMaddMonfasel,
          TajweedRuleType.maddMottasel =>
            l10n.noteMaddMottasel,
          TajweedRuleType.maddMottaselPause =>
            l10n.noteMaddMottaselPause,
          TajweedRuleType.maddAared =>
            l10n.noteMaddAared,
          TajweedRuleType.maddLazem => l10n.noteMaddLazem,
          TajweedRuleType.maddLeen => l10n.noteMaddLeen,
          TajweedRuleType.ghunnah => switch (rule is MushaddadGhunnahRule
              ? rule.ghunnaExpected
              : 0) {
            2 => l10n.noteGhunnahMushaddad,
            3 => l10n.noteGhunnahIkhfaa,
            4 => l10n.noteGhunnahIdgham,
            _ => l10n.noteGhunnah,
          },
          TajweedRuleType.shaddah => l10n.noteShaddah,
          TajweedRuleType.qalqalah =>
            rule is QalqalahRule && rule.level == 2
                ? l10n.noteQalqalahMajor
                : l10n.noteQalqalahMinor,
          TajweedRuleType.plainLetter =>
            l10n.notePlainLetter,
        };
      } else {
        ruleName = l10n.noteTajweed;
      }
      title = ruleName;

      if (rule?.ruleType == TajweedRuleType.shaddah) {
        advice = l10n.adviceShaddah;
      } else if (rule?.ruleType == TajweedRuleType.ghunnah) {
        final int ghClass = rule is MushaddadGhunnahRule
            ? rule.ghunnaExpected
            : 2;
        advice = switch (ghClass) {
          3 =>
            l10n.adviceGhunnahIkhfaa,
          4 =>
            l10n.adviceGhunnahIdgham,
          _ =>
            l10n.adviceGhunnah,
        };
      } else if (rule?.ruleType == TajweedRuleType.qalqalah) {
        advice = l10n.adviceQalqalah;
      } else if (rule?.ruleType == TajweedRuleType.plainLetter) {
        advice = l10n.advicePlainLetter;
      } else if (e.durationStatus == TajweedDurationStatus.underheld) {
        advice = l10n.digits(l10n.adviceHoldLonger(rule?.goldenLen ?? 2));
      } else {
        advice = l10n.adviceHoldShorter;
      }
    } else if (e.errorType == ErrorCategory.tashkeel) {
      title = l10n.noteVowelMark;
      advice = l10n.adviceVowelMark;
    } else {
      if (e.speechErrorType == SpeechErrorType.insert) {
        title = l10n.noteExtraLetter;
      } else if (e.speechErrorType == SpeechErrorType.delete) {
        title = l10n.noteMissingLetter;
      } else {
        title = l10n.notePronunciation;
      }
      advice = l10n.advicePronunciation;
    }

    return (title, advice);
  }

  @override
  Widget build(BuildContext context) {
    final c = AppState.instance.colors;
    final l10n = context.l10n;
    final (title, advice) = _describe(l10n);
    final String expected = _cleanPhonetic(e.expectedPh, l10n);
    final String predicted = _cleanPhonetic(e.predictedPh, l10n);
    final bool hasDuration =
        e.expectedDuration != null && e.actualDuration != null;
    final bool isTajweed = hasDuration || e.errorType == ErrorCategory.tajweed;

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  style: UiType.title(c.text, size: 17),
                ),
              ),
              if (isTajweed && expected.isNotEmpty)
                Container(
                  constraints: const BoxConstraints(minWidth: 40),
                  height: 40,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: c.primary.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(UiRadius.xs),
                  ),
                  child: Text(
                    expected,
                    maxLines: 1,
                    textScaler: TextScaler.noScaling,
                    style: UiType.display(c.primary, size: 18),
                  ),
                ),
            ],
          ),
          if (advice.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(advice, style: UiType.body(c.textSecondary, size: 15)),
          ],
          if (hasDuration)
            _DurationBar(
              expected: e.expectedDuration!,
              actual: e.actualDuration!,
              status: e.durationStatus,
            )
          else if (!isTajweed && (expected.isNotEmpty || predicted.isNotEmpty))
            Padding(
              padding: const EdgeInsets.only(top: 14),
              child: Row(
                children: [
                  _reading(l10n.notesYours, predicted, c.red),
                  const SizedBox(width: 10),
                  _reading(l10n.notesCorrect, expected, c.green),
                ],
              ),
            ),
        ],
      ),
    );
  }

  static TextStyle _letters(Color color) => TextStyle(
    fontFamily: UiFont.display,
    fontFamilyFallback: UiFont.fallback,
    fontSize: 28,
    height: 1.4,
    fontWeight: FontWeight.w700,
    color: color,
  );

  Widget _reading(String label, String letters, Color color) => Expanded(
    child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.09),
        borderRadius: BorderRadius.circular(UiRadius.sm),
      ),
      child: Column(
        children: [
          Text(label, style: UiType.caption(color, weight: FontWeight.w600)),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              letters.isEmpty ? '—' : letters,
              textDirection: TextDirection.rtl,
              style: _letters(color),
            ),
          ),
        ],
      ),
    ),
  );

  static final RegExp _repeatedLetterRegex = RegExp(r'([\u0621-\u064A])\1+');
  static final RegExp _repeatedClusterRegex = RegExp(
    r'([\u0621-\u064A][\u064B-\u065F]?)(?:\1)+',
  );

  static String _cleanPhonetic(String input, AppLocalizations l10n) {
    if (input.isEmpty) return input;
    final s = input.trim();

    switch (s) {
      case 'a':
        return l10n.soundFathah;
      case 'i':
        return l10n.soundKasrah;
      case 'u':
        return l10n.soundDammah;
      case 'aa':
        return l10n.soundAlif;
      case 'ii':
        return l10n.soundYaa;
      case 'uu':
        return l10n.soundWaaw;
      case 'ں':
        return l10n.soundGhunnah;
    }

    if (s.length == 2) {
      final c = s[0], v = s[1];
      if (v == 'a') return '$c\u064E';
      if (v == 'i') return '$c\u0650';
      if (v == 'u') return '$c\u064F';
    }

    if (s.length == 3) {
      final c = s[0], m = s.substring(1);
      if (m == 'aa') return '$c\u0627';
      if (m == 'ii') return '$c\u064A';
      if (m == 'uu') return '$c\u0648';
    }

    String cleaned = s
        .replaceAll('aa', '\u0627')
        .replaceAll('ii', '\u064A')
        .replaceAll('uu', '\u0648')
        .replaceAll('a', '\u064E')
        .replaceAll('i', '\u0650')
        .replaceAll('u', '\u064F')
        .replaceAll('\u06e5', 'و')
        .replaceAll('\u06e6', 'ي')
        .replaceAll('\u06ba', 'ن')
        .replaceAll('\u06fe', 'م')
        .replaceAll('\u0687', '')
        .replaceAll('ڇ', '')
        .replaceAll('ۜ', '')
        .replaceAll('۪', '')
        .replaceAll('ؙ', '')
        .replaceAll('ٲ', 'أ')
        .replaceAll('\u0640', '')
        .replaceAll('\u200B', '')
        .replaceAll('\u200C', '')
        .replaceAll('\u200D', '');

    cleaned = cleaned.replaceAllMapped(
      _repeatedLetterRegex,
      (match) => match.group(1)!,
    );

    cleaned = cleaned.replaceAllMapped(
      _repeatedClusterRegex,
      (match) => match.group(1)!,
    );

    return cleaned.trim();
  }
}

/// How long the sound was held, with a mark where it should have ended.
class _DurationBar extends StatelessWidget {
  final double expected;
  final double actual;
  final TajweedDurationStatus? status;

  const _DurationBar({
    required this.expected,
    required this.actual,
    required this.status,
  });

  @override
  Widget build(BuildContext context) {
    final c = AppState.instance.colors;
    final l10n = context.l10n;
    String seconds(double value) =>
        l10n.seconds(l10n.digits(value.toStringAsFixed(2)));
    final bool isShort =
        status == TajweedDurationStatus.underheld ||
        (status == null && actual < expected);
    final bool isLong =
        status == TajweedDurationStatus.overheld ||
        (status == null && actual > expected);
    final Color color = isShort
        ? c.red
        : isLong
        ? c.warning
        : c.green;
    final String verdict = isShort
        ? l10n.notesTooShort
        : isLong
        ? l10n.notesTooLong
        : l10n.notesHeldRight;
    // Room after the longer of the two, so the mark never touches the edge.
    final double full = math.max(math.max(expected, actual), 0.01) * 1.12;

    return Padding(
      padding: const EdgeInsets.only(top: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TweenAnimationBuilder<double>(
            tween: Tween(begin: 0, end: actual / full),
            duration: const Duration(milliseconds: 600),
            curve: Curves.easeOutCubic,
            builder: (context, fill, _) => SizedBox(
              height: 20,
              child: CustomPaint(
                painter: _DurationPainter(
                  fill: fill,
                  mark: expected / full,
                  color: color,
                  goal: c.muted.withValues(alpha: 0.32),
                  track: c.muted.withValues(alpha: 0.13),
                  ink: c.text,
                  isRtl: Directionality.of(context) == TextDirection.rtl,
                ),
              ),
            ),
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: Text(
                  '$verdict · ${seconds(actual)}',
                  style: UiType.display(color, size: 14),
                ),
              ),
              Text(
                l10n.notesTarget(seconds(expected)),
                style: UiType.caption(c.textSecondary),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _DurationPainter extends CustomPainter {
  final double fill;
  final double mark;
  final Color color;
  final Color goal;
  final Color track;
  final Color ink;
  final bool isRtl;

  const _DurationPainter({
    required this.fill,
    required this.mark,
    required this.color,
    required this.goal,
    required this.track,
    required this.ink,
    required this.isRtl,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (isRtl) {
      canvas.translate(size.width, 0);
      canvas.scale(-1, 1);
    }
    const double thick = 8;
    final double top = (size.height - thick) / 2;
    void bar(double share, Color color) => canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(0, top, size.width * share, thick),
        const Radius.circular(thick / 2),
      ),
      Paint()..color = color,
    );
    bar(1, track);
    bar(mark, goal);
    bar(fill, color);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(size.width * mark - 1.5, 0, 3, size.height),
        const Radius.circular(1.5),
      ),
      Paint()..color = ink,
    );
  }

  @override
  bool shouldRepaint(_DurationPainter old) =>
      old.fill != fill || old.mark != mark || old.color != color;
}

class QvpWordWidget extends StatelessWidget {
  final QvpPage page;
  final QvpWordInfo word;
  final Color color;
  final double height;

  const QvpWordWidget({
    super.key,
    required this.page,
    required this.word,
    required this.color,
    this.height = 44,
  });

  @override
  Widget build(BuildContext context) {
    final double wordW = word.x1 - word.x0;
    final double wordH = word.y1 - word.y0;
    if (wordW <= 0 || wordH <= 0) {
      return const SizedBox.shrink();
    }

    final double aspect = wordW / wordH;
    final double targetWidth = height * aspect;

    return SizedBox(
      height: height,
      width: targetWidth,
      child: CustomPaint(
        painter: _QvpWordPainter(page: page, word: word, color: color),
      ),
    );
  }
}

class _QvpWordPainter extends CustomPainter {
  final QvpPage page;
  final QvpWordInfo word;
  final Color color;

  _QvpWordPainter({
    required this.page,
    required this.word,
    required this.color,
  });

  static final Paint _wordPaint = Paint()..isAntiAlias = true;

  @override
  void paint(Canvas canvas, Size size) {
    if (page.isDisposed) return;
    final double wordW = word.x1 - word.x0;
    final double wordH = word.y1 - word.y0;
    if (wordW <= 0 || wordH <= 0) return;

    final double scale = math.min(size.width / wordW, size.height / wordH);
    final double dx = (size.width - wordW * scale) / 2 - word.x0 * scale;
    final double dy = (size.height - wordH * scale) / 2 - word.y0 * scale;

    canvas.save();
    canvas.translate(dx, dy);
    canvas.scale(scale);

    _wordPaint.color = color;

    for (int i = 0; i < word.nPaths; i++) {
      final p = page.path(word.firstPath + i);
      canvas.drawPath(p, _wordPaint);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _QvpWordPainter oldDelegate) =>
      oldDelegate.page != page ||
      oldDelegate.word.index != word.index ||
      oldDelegate.color != color;
}
