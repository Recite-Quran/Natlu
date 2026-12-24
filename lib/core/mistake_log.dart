import 'dart:collection';

import 'package:flutter/foundation.dart';
import 'package:quran_tarteel/quran_tarteel.dart' show WordEvaluationVerdict;

import '../engine/recitation_engine.dart' show WordJudged;
import 'app_state.dart';

/// What a mistake is about, in the three colors of the page.
enum MistakeKind { word, tajweed, corrected }

/// A word that went wrong, listed once however often it did.
class Mistake {
  /// How it went wrong the last time.
  final WordJudged word;
  final int times;

  /// Whether it was recited correctly since.
  final bool isCorrected;

  const Mistake(this.word, {this.times = 1, this.isCorrected = false});

  MistakeKind get kind => isCorrected
      ? MistakeKind.corrected
      : word.verdict == WordEvaluationVerdict.tajweedWarning
      ? MistakeKind.tajweed
      : MistakeKind.word;
}

/// What went wrong in this take, recited alone, in the order of the Mushaf.
///
/// The colors on the page cannot tell: reciting again removes them, and in a
/// meeting they are also those of others. The log is never saved. The next take
/// starts a new one.
class MistakeLog extends ChangeNotifier {
  MistakeLog._();
  static final MistakeLog instance = MistakeLog._();

  final SplayTreeMap<int, Mistake> _words = SplayTreeMap();

  bool get isEmpty => _words.isEmpty;

  /// How many words are still to be corrected.
  int get openCount => _words.values.where((m) => !m.isCorrected).length;

  int countOf(MistakeKind kind) =>
      _words.values.where((m) => m.kind == kind).length;

  /// The mistakes of each ayah that has any, or any of [kind].
  List<List<Mistake>> byAyah([MistakeKind? kind]) {
    final ayahs = <(int, int), List<Mistake>>{};
    for (final mistake in _words.values) {
      if (kind != null && mistake.kind != kind) continue;
      final WordJudged(:surah, :ayah) = mistake.word;
      (ayahs[(surah, ayah)] ??= []).add(mistake);
    }
    return ayahs.values.toList(growable: false);
  }

  void add(WordJudged word) {
    final int key = QuranCoordinate.packWordKey(
      word.surah,
      word.ayah,
      word.wordInAyah,
    );
    final old = _words[key];
    final bool isOpen = old != null && !old.isCorrected;
    if (word.verdict == WordEvaluationVerdict.correct) {
      if (!isOpen) return;
      // Without tajweed only the word itself was checked.
      if (old.word.verdict == WordEvaluationVerdict.tajweedWarning &&
          AppState.instance.currentMode != AppMode.tajweed) {
        return;
      }
      _words[key] = Mistake(old.word, times: old.times, isCorrected: true);
    } else {
      final bool isCounted = word.isUpdate && isOpen;
      _words[key] = Mistake(
        word,
        times: (old?.times ?? 0) + (isCounted ? 0 : 1),
      );
    }
    notifyListeners();
  }

  void clear() {
    if (_words.isEmpty) return;
    _words.clear();
    notifyListeners();
  }
}
