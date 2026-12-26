import 'package:flutter/foundation.dart';
import 'package:quran_tarteel/quran_tarteel.dart'
    show ReciterError, WordEvaluationVerdict;
import '../engine/recitation_engine.dart';
import 'highlight_packet.dart';
import 'quran_coordinate.dart';

export 'highlight_packet.dart';

/// High-performance flat O(1) bit-packed key store for Quran word verdicts
/// directly backed by `quran_tarteel`'s [WordEvaluationVerdict] and
/// Tajweed [ReciterError]s.
/// Serves as the single source of truth for all producers (Local ASR, Remote Maglis, and Audio Playback).
class HighlightStore {
  final Map<int, WordEvaluationVerdict> _verdicts = {};
  final Map<int, List<ReciterError>> _errors = {};
  final Map<int, int> _ayahHighlightCounts = {};

  // ── Direct WordEvaluationVerdict Writes ──

  bool setWordVerdict(
    int surah,
    int ayah,
    int wordIndex,
    WordEvaluationVerdict? verdict, [
    List<ReciterError>? errors,
  ]) {
    if (surah <= 0 || ayah <= 0 || wordIndex < 0) return false;
    final key = QuranCoordinate.packWordKey(surah, ayah, wordIndex);
    final ayahKey = QuranCoordinate.packAyahKey(surah, ayah);
    final prevVerdict = _verdicts[key];
    final bool hadAny = prevVerdict != null;
    final bool hasNew = verdict != null;

    bool changed = prevVerdict != verdict;

    if (!hadAny && hasNew) {
      _ayahHighlightCounts[ayahKey] = (_ayahHighlightCounts[ayahKey] ?? 0) + 1;
    } else if (hadAny && !hasNew) {
      final nextCount = (_ayahHighlightCounts[ayahKey] ?? 1) - 1;
      if (nextCount <= 0) {
        _ayahHighlightCounts.remove(ayahKey);
      } else {
        _ayahHighlightCounts[ayahKey] = nextCount;
      }
    }

    if (verdict == null) {
      _verdicts.remove(key);
    } else {
      _verdicts[key] = verdict;
    }

    if (verdict == WordEvaluationVerdict.tajweedWarning) {
      if (errors != null && errors.isNotEmpty) {
        _errors[key] = errors;
        changed = true;
      }
      // Keep previously stored Tajweed error details when verdict remains
      // tajweedWarning and errors is null/empty.
    } else if (_errors.remove(key) != null) {
      changed = true;
    }
    return changed;
  }

  // ── Reads ──

  WordEvaluationVerdict? wordVerdict(int surah, int ayah, int wordIndex) {
    if (surah <= 0 || ayah <= 0 || wordIndex < 0) return null;
    return _verdicts[QuranCoordinate.packWordKey(surah, ayah, wordIndex)];
  }

  bool isYellow(int surah, int ayah, int wordIndex) =>
      wordVerdict(surah, ayah, wordIndex) ==
      WordEvaluationVerdict.tajweedWarning;

  bool isRead(int surah, int ayah, int wordIndex) =>
      wordVerdict(surah, ayah, wordIndex) != null;

  List<ReciterError>? errorsFor(int surah, int ayah, int wordIndex) {
    if (!isYellow(surah, ayah, wordIndex)) return null;
    return _errors[QuranCoordinate.packWordKey(surah, ayah, wordIndex)];
  }

  bool hasAyahHighlights(int surah, int ayah) =>
      (_ayahHighlightCounts[QuranCoordinate.packAyahKey(surah, ayah)] ?? 0) > 0;

  WordJudged? judgedWord(int key) {
    final verdict = _verdicts[key];
    if (verdict == null) return null;
    final (surah, ayah, word) = QuranCoordinate.unpackWordKey(key);
    return WordJudged(
      surah: surah,
      ayah: ayah,
      wordInAyah: word,
      verdict: verdict,
      tajweedErrors: _errors[key],
    );
  }

  /// The most recently judged words, bounded so a snapshot always fits one
  /// WebRTC message.
  List<WordJudged> judgedWords({int max = 4000}) => [
        for (final key in _verdicts.keys
            .skip(_verdicts.length > max ? _verdicts.length - max : 0))
          judgedWord(key)!,
      ];

  // ── Clearing ──

  void clearAll() {
    _verdicts.clear();
    _errors.clear();
    _ayahHighlightCounts.clear();
  }

  /// Removes the ayahs [isGone] names. True when a word lost its color.
  bool clearWhere(bool Function(int surah, int ayah) isGone) {
    final int before = _verdicts.length;
    bool isGoneWord(int key, Object _) {
      final (surah, ayah, _) = QuranCoordinate.unpackWordKey(key);
      return isGone(surah, ayah);
    }

    _verdicts.removeWhere(isGoneWord);
    _errors.removeWhere(isGoneWord);
    _ayahHighlightCounts.removeWhere((key, _) {
      final (surah, ayah) = QuranCoordinate.unpackAyahKey(key);
      return isGone(surah, ayah);
    });
    return _verdicts.length != before;
  }

  /// Removes [ayah] and everything after it.
  bool clearFrom(int surah, int ayah) =>
      clearWhere((s, a) => s > surah || (s == surah && a >= ayah));
}

/// Isolated highlighting controller shared by ASR (direct `quran_tarteel`
/// responses), Audio Playback, and Maglis. Holds no engine, audio player,
/// dialog, or app-state references.
class HighlightingController extends ChangeNotifier {
  final HighlightStore _store = HighlightStore();

  final ValueNotifier<int?> activeAyah = ValueNotifier(null);
  final ValueNotifier<int> globalRevision = ValueNotifier(0);
  int _verdictRevision = 0;

  /// Increments only when word verdicts, tajweed errors or highlight clears
  /// change (stays unchanged on pure audio/cursor ticks).
  int get verdictRevision => _verdictRevision;

  /// Optional coordinator callback invoked when a user/UI selects a coordinate.
  void Function(
    int surah,
    int? ayah, {
    bool preserveOtherSurahStates,
    bool clearTargetSurah,
  })? onCoordinateSelected;

  int _targetSurah = 0;
  HighlightSource _activeSource = HighlightSource.none;
  int? _leadWordIndex;
  bool _isRemoteReciting = false;
  bool _isRemoteCursor = false;

  int? _audioSurah;
  int? _audioAyah;
  bool _isAudioPlaying = false;
  bool _isAudioBuffering = false;

  HighlightingController({int initialSurah = 1, int? initialAyah}) {
    _targetSurah = initialSurah;
    activeAyah.value = initialAyah;
  }

  @override
  void dispose() {
    activeAyah.dispose();
    globalRevision.dispose();
    super.dispose();
  }

  // ── Engine Event Ingestion ──

  void applyWordPlacement(
    WordPlaced event, {
    int ayahWordCount = 0,
    (int surah, int ayah)? nextAyah,
  }) {
    if (event.surah <= 0 || event.ayah <= 0 || event.wordInAyah < 0) return;

    final bool ayahDone =
        ayahWordCount > 0 && event.wordInAyah >= ayahWordCount - 1;
    if (isAudioActive || _isRemoteReciting) return;
    final next = ayahDone ? nextAyah : null;
    final changed = _applyCoordinate(
      surah: next?.$1 ?? event.surah,
      ayah: next?.$2 ?? event.ayah,
      leadWord: next != null ? 0 : (ayahDone ? null : event.wordInAyah + 1),
      clearLeadWord: ayahDone && next == null,
      source: HighlightSource.asr,
    );
    if (changed) _commit();
  }

  void applyWordVerdict(WordJudged event) {
    if (event.surah <= 0 || event.ayah <= 0 || event.wordInAyah < 0) return;

    final bool verdictsChanged = _store.setWordVerdict(
      event.surah,
      event.ayah,
      event.wordInAyah,
      event.verdict,
      event.tajweedErrors,
    );
    if (verdictsChanged) _commit(verdictsChanged: true);
  }

  void applyAutoReanchored(CursorReanchored event) {
    if (event.surah <= 0 || event.ayah <= 0) return;
    if (isAudioActive || _isRemoteReciting) return;
    final changed = _applyCoordinate(
      surah: event.surah,
      ayah: event.ayah,
      leadWord: event.wordInAyah >= 0 ? event.wordInAyah : 0,
      source: HighlightSource.asr,
    );
    if (changed) _commit();
  }

  void applyPageAnchor({
    required int surah,
    required int ayah,
    required int wordInAyah,
    bool clearForward = false,
  }) {
    if (surah <= 0 || ayah <= 0) return;
    final cleared = clearForward && _store.clearFrom(surah, ayah);
    final moved = !isAudioActive &&
        !_isRemoteReciting &&
        _applyCoordinate(
          surah: surah,
          ayah: ayah,
          leadWord: wordInAyah >= 0 ? wordInAyah : 0,
          source: HighlightSource.asr,
        );
    if (cleared || moved) _commit(verdictsChanged: cleared);
  }

  /// Clears highlights from `(surah, ayah)` forward and positions the recording
  /// cursor at word 0 of that ayah.
  void startRecordingAt(int surah, int ayah) {
    if (surah <= 0 || ayah <= 0) return;
    final cleared = _store.clearFrom(surah, ayah);
    _forgetAudio();
    _isRemoteReciting = false;
    final moved = _applyCoordinate(
      surah: surah,
      ayah: ayah,
      leadWord: 0,
      source: HighlightSource.asr,
    );
    if (cleared || moved) _commit(verdictsChanged: cleared);
  }

  // ── Unified Packet Ingestion (Audio + Maglis) ──

  void applyPacket(HighlightPacket packet) {
    bool changed = false;

    if (packet.source == HighlightSource.audio) {
      if (packet.isAudioPlaying == false &&
          packet.isAudioBuffering == false &&
          packet.surah == null &&
          packet.ayah == null) {
        clearAudio();
        return;
      }

      if (_audioSurah != packet.surah) {
        _audioSurah = packet.surah;
        changed = true;
      }
      if (_audioAyah != packet.ayah) {
        _audioAyah = packet.ayah;
        changed = true;
      }
      if (packet.isAudioPlaying != null &&
          _isAudioPlaying != packet.isAudioPlaying) {
        _isAudioPlaying = packet.isAudioPlaying!;
        changed = true;
      }
      if (packet.isAudioBuffering != null &&
          _isAudioBuffering != packet.isAudioBuffering) {
        _isAudioBuffering = packet.isAudioBuffering!;
        changed = true;
      }

      // Local audio playback must not hijack coordinate while a remote peer is reciting.
      if (packet.updateCoordinate &&
          !_isRemoteReciting &&
          (_isAudioPlaying || _isAudioBuffering)) {
        changed = _applyPacketCoordinate(packet) || changed;
      }

      if (changed) _commit();
      return;
    }

    if (packet.source == HighlightSource.maglis) {
      if (packet.isActive == false) {
        if (_isRemoteReciting) {
          _isRemoteReciting = false;
          changed = true;
        }
        if (_activeSource == HighlightSource.maglis) {
          _activeSource = HighlightSource.none;
          _leadWordIndex = null;
          changed = true;
        }
      } else if (packet.isActive == true) {
        if (!_isRemoteReciting) {
          _isRemoteReciting = true;
          changed = true;
        }
      }
    }

    bool verdictsChanged = packet.clearedWords.isNotEmpty;
    for (final w in packet.clearedWords) {
      _store.setWordVerdict(w.surah, w.ayah, w.wordInAyah, null);
    }
    for (final w in packet.words) {
      if (_store.setWordVerdict(
          w.surah, w.ayah, w.wordInAyah, w.verdict, w.tajweedErrors)) {
        verdictsChanged = true;
      }
    }
    changed = changed || verdictsChanged;

    if (packet.updateCoordinate && packet.isActive != false) {
      changed = _applyPacketCoordinate(packet) || changed;
    }

    if (changed) _commit(verdictsChanged: verdictsChanged);
  }

  bool _applyPacketCoordinate(HighlightPacket packet) => _applyCoordinate(
        surah: packet.surah,
        ayah: packet.ayah,
        leadWord: packet.leadWord,
        clearLeadWord: packet.clearLeadWord,
        source: packet.source,
      );

  bool _applyCoordinate({
    required int? surah,
    required int? ayah,
    required int? leadWord,
    bool clearLeadWord = false,
    required HighlightSource source,
  }) {
    bool changed = false;

    final bool coordMoved =
        (surah != null && surah > 0 && _targetSurah != surah) ||
        (ayah != null && activeAyah.value != ayah);

    _isRemoteCursor = source == HighlightSource.maglis;
    if (_activeSource != source) {
      _activeSource = source;
      changed = true;
    }
    if (surah != null && surah > 0 && _targetSurah != surah) {
      _targetSurah = surah;
      changed = true;
    }
    if (clearLeadWord) {
      if (_leadWordIndex != null) {
        _leadWordIndex = null;
        changed = true;
      }
    } else if (leadWord != null) {
      if (_leadWordIndex != leadWord) {
        _leadWordIndex = leadWord;
        changed = true;
      }
    } else if (source == HighlightSource.asr &&
        coordMoved &&
        _leadWordIndex != null) {
      _leadWordIndex = null;
      changed = true;
    }
    if (ayah != activeAyah.value && (ayah == null || ayah > 0)) {
      activeAyah.value = ayah;
      changed = true;
    }

    return changed;
  }

  void _commit({bool verdictsChanged = false}) {
    if (verdictsChanged) _verdictRevision++;
    globalRevision.value++;
    notifyListeners();
  }

  // ── Manual Coordinate Selection & Clearing ──

  /// Moves the active coordinate without ever clearing any word colors.
  void selectCoordinate(
    int surah,
    int? ayah, {
    int? leadWord,
    bool notifyCoordinator = true,
  }) {
    setCoordinate(
      surah,
      ayah,
      leadWord: leadWord,
      preserveOtherSurahStates: true,
      clearTargetSurah: false,
      notifyCoordinator: notifyCoordinator,
    );
  }

  /// Atomically sets the target surah and optional active ayah/lead word in
  /// one transaction so listeners never observe a half-switched `(newSurah, oldAyah)`.
  void setCoordinate(
    int surah,
    int? ayah, {
    int? leadWord,
    bool preserveOtherSurahStates = false,
    bool clearTargetSurah = true,
    bool notifyCoordinator = true,
  }) {
    if (surah <= 0 || (ayah != null && ayah <= 0)) return;
    if (!preserveOtherSurahStates) {
      _store.clearWhere((s, _) => s != surah);
    }
    if (clearTargetSurah) {
      _store.clearWhere((s, _) => s == surah);
    }
    _forgetAudio();
    if (_activeSource == HighlightSource.audio) {
      _activeSource = HighlightSource.none;
    }
    // Commit surah and leadWord before activeAyah so activeAyah listeners see a consistent tuple.
    _targetSurah = surah;
    _leadWordIndex = leadWord;
    _isRemoteCursor = false;
    activeAyah.value = ayah;
    if (notifyCoordinator) {
      onCoordinateSelected?.call(
        surah,
        ayah,
        preserveOtherSurahStates: preserveOtherSurahStates,
        clearTargetSurah: clearTargetSurah,
      );
    }
    _commit(verdictsChanged: !preserveOtherSurahStates || clearTargetSurah);
  }

  /// Leaves [surah] open with no ayah selected. Word colors stay.
  void clearSelection({required int surah}) => setCoordinate(
        surah,
        null,
        preserveOtherSurahStates: true,
        clearTargetSurah: false,
        notifyCoordinator: false,
      );

  void setRemoteReciting(bool isReciting) {
    if (_isRemoteReciting == isReciting) return;
    _isRemoteReciting = isReciting;
    if (!isReciting && _activeSource == HighlightSource.maglis) {
      _activeSource = HighlightSource.none;
      _leadWordIndex = null;
    }
    _commit();
  }

  void _forgetAudio() {
    _audioSurah = _audioAyah = null;
    _isAudioPlaying = _isAudioBuffering = false;
  }

  void clearAudio() {
    if (_audioSurah != null ||
        _audioAyah != null ||
        _isAudioPlaying ||
        _isAudioBuffering ||
        _activeSource == HighlightSource.audio) {
      _forgetAudio();
      if (_activeSource == HighlightSource.audio) {
        _activeSource = HighlightSource.none;
        _leadWordIndex = null;
      }
      _commit();
    }
  }

  void clearHighlightsForwardFrom(int surah, int startAyah) {
    if (_store.clearFrom(surah, startAyah)) _commit(verdictsChanged: true);
  }

  /// Removes every verdict. The surah and ayah stay chosen.
  void clearHighlights() {
    _store.clearAll();
    _leadWordIndex = null;
    _activeSource = HighlightSource.none;
    _commit(verdictsChanged: true);
  }

  // ── Queries ──

  WordJudged? judgedWord(int wordKey) => _store.judgedWord(wordKey);
  List<WordJudged> judgedWords() => _store.judgedWords();
  int get targetSurah => _targetSurah != 0 ? _targetSurah : 1;
  int? get leadWord => _leadWordIndex;

  bool get isRemoteReciting => _isRemoteReciting;

  bool get isAudioActive =>
      (_isAudioPlaying || _isAudioBuffering) &&
      _audioSurah != null &&
      _audioAyah != null;
  bool get isAudioPlaying => _isAudioPlaying;
  bool get isAudioBuffering => _isAudioBuffering;
  int? get audioSurah => _audioSurah;
  int? get audioAyah => _audioAyah;

  bool isAyahAudioActive(int surah, int ayah) =>
      isAudioActive && _audioSurah == surah && _audioAyah == ayah;
  bool isAyahAudioPlaying(int surah, int ayah) =>
      _isAudioPlaying && _audioSurah == surah && _audioAyah == ayah;
  bool isAyahAudioBuffering(int surah, int ayah) =>
      _isAudioBuffering && _audioSurah == surah && _audioAyah == ayah;

  (int surah, int? ayah) get recitationCoordinate =>
      (targetSurah, activeAyah.value);

  (int surah, int ayah)? get activeAyahCoordinate =>
      (activeAyah.value != null && _targetSurah != 0)
          ? (_targetSurah, activeAyah.value!)
          : null;

  /// The ayah selected on this device, not the one another reciter is at.
  (int surah, int ayah)? get selectedAyah =>
      _isRemoteCursor ? null : activeAyahCoordinate;

  bool isAyahActive(int surah, int ayah) =>
      activeAyah.value == ayah && targetSurah == surah;

  WordEvaluationVerdict? wordVerdict(int surah, int ayah, int wordIndex) =>
      _store.wordVerdict(surah, ayah, wordIndex);

  List<ReciterError>? wordErrors(int surah, int ayah, int wordIndex) =>
      _store.errorsFor(surah, ayah, wordIndex);

  bool isWordYellow(int ayah, int wordIndex, {int? surah}) =>
      _store.isYellow(surah ?? targetSurah, ayah, wordIndex);

  bool isWordRead(int ayah, int wordIndex, {int? surah}) =>
      _store.isRead(surah ?? targetSurah, ayah, wordIndex);

  bool hasAyahHighlights(int surah, int ayah) =>
      _store.hasAyahHighlights(surah, ayah);

  int? getLeadWordIndex({
    required int surah,
    required int ayah,
    int totalWords = 999,
    bool isRecording = false,
  }) {
    if (activeAyah.value != ayah || targetSurah != surah) return null;
    if (_isRemoteReciting || isAudioActive) return _leadWordIndex;
    if (isRecording) {
      if (_leadWordIndex != null) return _leadWordIndex;
      for (int i = 0; i < totalWords; i++) {
        if (!isWordRead(ayah, i, surah: surah)) return i;
      }
    }
    return null;
  }
}
