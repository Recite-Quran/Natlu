import '../engine/recitation_engine.dart' show WordJudged;

/// Producer driving active highlighting and cursor progress.
enum HighlightSource { none, asr, audio, maglis }

/// Unified highlight packet ingested from Audio Playback and Maglis.
class HighlightPacket {
  final HighlightSource source;
  final int? surah;
  final int? ayah;
  final int? cursorSurah;
  final int? cursorAyah;
  final int? leadWord;
  final bool clearLeadWord;
  final List<WordJudged> words;

  /// Highlights to remove before applying [words].
  final List<WordJudged> clearedWords;
  final bool markAyahCompleted;
  final bool? isActive;
  final bool? isAudioPlaying;
  final bool? isAudioBuffering;
  final bool? isAudioPaused;
  final bool updateCoordinate;

  const HighlightPacket({
    required this.source,
    this.surah,
    this.ayah,
    this.cursorSurah,
    this.cursorAyah,
    this.leadWord,
    this.clearLeadWord = false,
    this.words = const [],
    this.clearedWords = const [],
    this.markAyahCompleted = false,
    this.isActive,
    this.isAudioPlaying,
    this.isAudioBuffering,
    this.isAudioPaused,
    this.updateCoordinate = true,
  });
}
