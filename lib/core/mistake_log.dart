import 'dart:collection';

import 'package:flutter/foundation.dart';
import 'package:quran_tarteel/quran_tarteel.dart'
    show ReciterError, WordEvaluationVerdict;

import '../engine/recitation_engine.dart' show WordJudged;
import 'app_state.dart';

/// A word that went wrong, listed once however often it did.
class Mistake {
  /// How it went wrong the last time.
  final WordJudged word;
  final int times;

  const Mistake(this.word, this.times);

  List<ReciterError> get errors => word.tajweedErrors ?? const [];

  /// Whether [other] went wrong the same way. With notes on the tajweed it
  /// never counts as the same.
  bool isLike(WordJudged other) =>
      word.verdict == other.verdict &&
      word.skipReason == other.skipReason &&
      errors.isEmpty &&
      (other.tajweedErrors ?? const []).isEmpty;
}

/// What went wrong in this take, recited alone, in the order of the Mushaf. A
/// word leaves it as soon as it is recited correctly.
///
/// The colors on the page cannot tell: reciting again removes them, and in a
/// meeting they are also those of others. The log is never saved. The next take
/// starts a new one.
class MistakeLog extends ChangeNotifier {
  MistakeLog._();
  static final MistakeLog instance = MistakeLog._();

  final SplayTreeMap<int, Mistake> _words = SplayTreeMap();

  /// How many there are, for who does not need to know which.
  final ValueNotifier<int> count = ValueNotifier(0);

  bool get isEmpty => _words.isEmpty;

  int countOf(WordEvaluationVerdict kind) =>
      _words.values.where((m) => m.word.verdict == kind).length;

  /// The mistakes of each ayah that has any, or any of [kind].
  List<List<Mistake>> byAyah([WordEvaluationVerdict? kind]) {
    final ayahs = <(int, int), List<Mistake>>{};
    for (final mistake in _words.values) {
      if (kind != null && mistake.word.verdict != kind) continue;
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
    if (word.verdict == WordEvaluationVerdict.correct) {
      if (old == null) return;
      // Without tajweed only the word itself was checked.
      if (old.word.verdict == WordEvaluationVerdict.tajweedWarning &&
          AppState.instance.currentMode != AppMode.tajweed) {
        return;
      }
      _words.remove(key);
    } else {
      final bool isSameTime = word.isUpdate && old != null;
      if (isSameTime && old.isLike(word)) return;
      _words[key] = Mistake(word, (old?.times ?? 0) + (isSameTime ? 0 : 1));
    }
    _changed();
  }

  void clear() {
    if (_words.isEmpty) return;
    _words.clear();
    _changed();
  }

  void _changed() {
    count.value = _words.length;
    notifyListeners();
  }
}
