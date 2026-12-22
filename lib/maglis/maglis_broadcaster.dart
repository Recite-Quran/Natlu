import 'dart:async';

import 'package:quran_tarteel/quran_tarteel.dart' show QuranRepository;

import '../core/app_state.dart' show QuranCoordinate;
import '../core/highlighting_controller.dart';
import '../engine/recitation_engine.dart' show WordJudged;
import 'maglis_controller.dart';
import 'maglis_core.dart' show MaglisCursor;

/// Sends the local reciter's cursor and newly judged words to the Maglis.
class MaglisBroadcaster {
  final HighlightingController _ctrl;
  final QuranRepository _repo;
  final MaglisController _maglis;
  final Set<int> _judged = {};
  Timer? _timer;

  MaglisBroadcaster(this._ctrl, this._repo, this._maglis) {
    _ctrl.addListener(_schedule);
  }

  /// Applies a verdict locally and queues it for peers if it changed anything.
  /// [isFinishing]: the user pressed Stop and the last words are still coming.
  void judge(WordJudged word, {required bool isFinishing}) {
    final revision = _ctrl.verdictRevision;
    _ctrl.applyWordVerdict(word);
    if (_ctrl.verdictRevision == revision) return;
    if (!isFinishing && !_maglis.isLocalReciting) return;
    _judged.add(
      QuranCoordinate.packWordKey(word.surah, word.ayah, word.wordInAyah),
    );
    _schedule();
  }

  /// Waits one frame, so a word's placement and verdict share a packet while a
  /// newly selected ayah still reaches peers at once.
  void _schedule() {
    if (!_maglis.isLocalReciting && _judged.isEmpty) return;
    if (_timer?.isActive ?? false) return;
    _timer = Timer(const Duration(milliseconds: 16), flush);
  }

  void flush() {
    _timer?.cancel();
    final words = [for (final key in _judged) ?_ctrl.judgedWord(key)];
    _judged.clear();
    final (surah, ayah) = _ctrl.recitationCoordinate;
    MaglisCursor? cursor;
    if (_maglis.isLocalReciting && ayah != null) {
      final word = _ctrl.getLeadWordIndex(
        surah: surah,
        ayah: ayah,
        totalWords: _repo.getVerse(surah, ayah).wordCount,
        isRecording: true,
      );
      cursor = (surah: surah, ayah: ayah, word: word);
    }
    _maglis.broadcastRecitation(cursor, words);
  }

  /// Drops whatever was not sent yet.
  void reset() {
    _timer?.cancel();
    _judged.clear();
  }
}
