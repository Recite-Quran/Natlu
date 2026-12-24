import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:recite_quran/recite_quran.dart';

/// `recite_quran`'s word matcher, without the mistakes it made of long words.
///
/// It accepts a long word before its last letters are heard, and has to skip
/// them when they come. It failed to when they came in two pieces or followed a
/// long vowel: they passed for a later word, and the words between counted as
/// skipped. Reciting "أولئك هم المفلحون" always lost "هم المفلحون".
///
/// It also works without an isolate of its own, as the package does on the web:
/// matching a piece of text takes far less than a frame.
class WordAligner extends PhonemeAlignmentIsolate {
  final _words = StreamController<WordMatchedEvent>.broadcast();
  late final DictationSequencer _matcher = DictationSequencer(_onEvent);

  /// Length of the text that is being matched.
  int _length = 0;

  /// The letters of the last accepted word that were not heard yet, without
  /// repetitions, and where in the text they should follow.
  String _ending = '';
  int _endingAt = 0;
  bool _afterLongVowel = false;

  @override
  Stream<WordMatchedEvent> get wordStream => _words.stream;

  @override
  Future<void> start() async {}

  @override
  void stop() => _words.close();

  @override
  void send(IsolateCommand command) {
    try {
      switch (command) {
        case SetSurahReferenceCommand():
          _ending = '';
          _matcher.setSurahReference(command);
        case JumpToWordCommand():
          _ending = '';
          _matcher.jumpToWord(command);
        case SyncStreamCommand():
          _length = command.asrText.length;
          if (command.isNewSegment) _ending = '';
          if (_skipEnding(command.asrText)) _matcher.syncStream(command);
        case SetTajweedModeCommand(:final isTajweed):
          _matcher.isTajweed = isTajweed;
        case UpdateTrackerConfigCommand(:final config):
          _matcher.updateConfig(config);
        case StopIsolateCommand():
          break;
      }
    } catch (e, stack) {
      debugPrint('[WordAligner] $e\n$stack');
    }
  }

  void _onEvent(Map<String, dynamic> map) {
    final event = IsolateEvent.fromMap(map);
    if (event is! WordMatchedEvent) return;
    if (!event.isRed) {
      final bounds = _matcher.wordBoundaries, heard = event.cleanAsr;
      _afterLongVowel = _repeated.matchAsPrefix(
              heard, max(0, heard.length - 2)) !=
          null;
      _ending = _endingOf(
        _matcher.fullPhonemes
            .substring(bounds[event.wordId], bounds[event.wordId + 1]),
        heard,
      );
      _endingAt = _length -
          _matcher.currentSegmentAsrText.length +
          _matcher.asrCharAnchor +
          heard.length;
    }
    if (!_words.isClosed) _words.add(event);
  }

  /// Moves past the ending of the last word. False while it is still coming.
  bool _skipEnding(String text) {
    if (_ending.isEmpty || text.length <= _endingAt) return true;
    final ending = _ending;
    final next = text.substring(_endingAt);
    final heard = RegExp('^${ending.split('').map((c) => '$c+').join()}')
        .firstMatch(next);
    if (heard == null && ending.startsWith(_once(next))) return false;
    _ending = '';
    // In one piece the matcher finds it itself, except after a long vowel.
    if (heard != null && _afterLongVowel) {
      _matcher.jumpToWord(
          JumpToWordCommand(globalWordIndex: _matcher.targetWordCursor));
      _matcher.asrCharAnchor = _endingAt + heard.end;
    }
    return true;
  }

  /// What follows in [word] after the last letters that were [heard].
  static String _endingOf(String word, String heard) {
    final all = _once(word), said = _once(heard);
    for (int n = min(4, said.length); n > 1; n--) {
      final at = all.lastIndexOf(said.substring(said.length - n));
      if (at >= 0) return all.substring(at + n);
    }
    return '';
  }

  static final _repeated = RegExp(r'(.)\1+');
  static String _once(String text) =>
      text.replaceAllMapped(_repeated, (m) => m[1]!);
}
