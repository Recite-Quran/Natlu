import 'package:flutter/foundation.dart';
import 'package:quran_tarteel/quran_tarteel.dart'
    show
        AutoReanchorEvent,
        ReciterError,
        WordEvaluationVerdict,
        WordPlacementEvent,
        WordVerdictEvent;
import 'quran_coordinate.dart';

/// Producer driving active highlighting and cursor progress.
enum HighlightSource { none, asr, audio, maglis }

/// Word-level highlight verdict used by packet-based producers (Audio & Maglis).
enum HighlightVerdict {
  none(0),
  green(1),
  yellow(2),
  red(3);

  final int code;
  const HighlightVerdict(this.code);

  static HighlightVerdict fromCode(int code) {
    return switch (code) {
      1 => HighlightVerdict.green,
      2 => HighlightVerdict.yellow,
      3 => HighlightVerdict.red,
      _ => HighlightVerdict.none,
    };
  }

  WordEvaluationVerdict? toEvaluationVerdict() {
    return switch (this) {
      HighlightVerdict.green => WordEvaluationVerdict.correct,
      HighlightVerdict.yellow => WordEvaluationVerdict.tajweedWarning,
      HighlightVerdict.red => WordEvaluationVerdict.skipped,
      HighlightVerdict.none => null,
    };
  }
}

/// Single word verdict update inside a [HighlightPacket].
class HighlightWordUpdate {
  final int wordIndex;
  final HighlightVerdict verdict;
  final List<ReciterError>? errors;

  const HighlightWordUpdate({
    required this.wordIndex,
    required this.verdict,
    this.errors,
  });
}

/// Unified highlight packet ingested from Audio Playback and Maglis.
class HighlightPacket {
  final HighlightSource source;
  final int? surah;
  final int? ayah;
  final int? cursorSurah;
  final int? cursorAyah;
  final int? leadWord;
  final bool clearLeadWord;
  final List<HighlightWordUpdate> words;
  final Map<String, int>? cumulative;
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
    this.cumulative,
    this.markAyahCompleted = false,
    this.isActive,
    this.isAudioPlaying,
    this.isAudioBuffering,
    this.isAudioPaused,
    this.updateCoordinate = true,
  });
}

/// High-performance flat O(1) bit-packed key store for Quran word verdicts
/// directly backed by `quran_tarteel`'s [WordEvaluationVerdict] and
/// Tajweed [ReciterError]s.
/// Serves as the single source of truth for all producers (Local ASR, Remote Maglis, and Audio Playback).
class HighlightStore {
  final Map<int, WordEvaluationVerdict> _verdicts = {};
  final Map<int, List<ReciterError>> _errors = {};
  final Map<int, Set<int>> _completedAyahs = {};
  final Map<int, int> _ayahHighlightCounts = {};

  static int _codeOfVerdict(WordEvaluationVerdict? verdict) {
    return switch (verdict) {
      WordEvaluationVerdict.correct => 1,
      WordEvaluationVerdict.tajweedWarning => 2,
      WordEvaluationVerdict.skipped => 3,
      null => 0,
    };
  }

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
      // tajweedWarning and errors is null/empty (e.g. Maglis re-broadcasts
      // and cumulative snapshots where error details are transmitted once).
    } else if (_errors.remove(key) != null) {
      changed = true;
    }
    return changed;
  }

  bool applyVerdict(
    int surah,
    int ayah,
    int wordIndex,
    HighlightVerdict verdict, [
    List<ReciterError>? errors,
  ]) =>
      setWordVerdict(
        surah,
        ayah,
        wordIndex,
        verdict.toEvaluationVerdict(),
        errors,
      );

  bool markAyahCompleted(int surah, int ayah) =>
      (_completedAyahs[surah] ??= {}).add(ayah);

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

  Set<int> completedAyahsFor(int surah) =>
      _completedAyahs[surah] ?? const <int>{};

  bool hasAyahHighlights(int surah, int ayah) =>
      (_ayahHighlightCounts[QuranCoordinate.packAyahKey(surah, ayah)] ?? 0) > 0;

  /// Builds radix-16 snapshot map for network synchronization.
  /// Bounded to [maxEntries] (~5 KB JSON / ~3.5 KB binary) so long multi-Juz
  /// sessions never exceed WebRTC SCTP message limits (16-64 KiB).
  Map<String, int> buildSnapshotMap({
    int? focusSurah,
    int? focusAyah,
    int maxEntries = 400,
  }) {
    if (maxEntries <= 0 || _verdicts.isEmpty) return {};

    // Fast path: most sessions stay under 400 words (~3 Mushaf pages).
    if (_verdicts.length <= maxEntries) {
      final map = <String, int>{};
      for (final e in _verdicts.entries) {
        map[e.key.toRadixString(16)] = _codeOfVerdict(e.value);
      }
      return map;
    }

    final selected = <MapEntry<int, WordEvaluationVerdict>>[];
    final otherEntries = <MapEntry<int, WordEvaluationVerdict>>[];

    if (focusSurah != null && focusSurah > 0) {
      final focusEntries = <MapEntry<int, WordEvaluationVerdict>>[];
      for (final e in _verdicts.entries) {
        final (s, _, _) = QuranCoordinate.unpackWordKey(e.key);
        if (s == focusSurah) {
          focusEntries.add(e);
        } else {
          otherEntries.add(e);
        }
      }

      if (focusEntries.length <= maxEntries) {
        selected.addAll(focusEntries);
      } else {
        final int anchorAyah = (focusAyah != null && focusAyah > 0)
            ? focusAyah
            : QuranCoordinate.unpackWordKey(focusEntries.last.key).$2;
        focusEntries.sort((a, b) {
          final (_, aAyah, aWord) = QuranCoordinate.unpackWordKey(a.key);
          final (_, bAyah, bWord) = QuranCoordinate.unpackWordKey(b.key);
          final distA = (aAyah - anchorAyah).abs();
          final distB = (bAyah - anchorAyah).abs();
          if (distA != distB) return distA.compareTo(distB);
          if (aAyah != bAyah) return aAyah.compareTo(bAyah);
          return aWord.compareTo(bWord);
        });
        selected.addAll(focusEntries.take(maxEntries));
      }
    } else {
      otherEntries.addAll(_verdicts.entries);
    }

    // Fill remaining budget (e.g. multi-surah Juz Amma pages) with the most
    // recently evaluated words from other surahs.
    final remaining = maxEntries - selected.length;
    if (remaining > 0 && otherEntries.isNotEmpty) {
      final start = otherEntries.length > remaining
          ? otherEntries.length - remaining
          : 0;
      selected.addAll(otherEntries.sublist(start));
    }

    final map = <String, int>{};
    for (final e in selected) {
      map[e.key.toRadixString(16)] = _codeOfVerdict(e.value);
    }
    return map;
  }

  // ── Clearing ──

  void clearAll() {
    _verdicts.clear();
    _errors.clear();
    _completedAyahs.clear();
    _ayahHighlightCounts.clear();
  }

  void clearSurah(int surah) {
    _verdicts.removeWhere(
      (key, _) => QuranCoordinate.unpackWordKey(key).$1 == surah,
    );
    _errors.removeWhere(
      (key, _) => QuranCoordinate.unpackWordKey(key).$1 == surah,
    );
    _completedAyahs.remove(surah);
    _ayahHighlightCounts.removeWhere(
      (key, _) => QuranCoordinate.unpackAyahKey(key).$1 == surah,
    );
  }

  void clearAllExceptSurah(int keepSurah) {
    _verdicts.removeWhere(
      (key, _) => QuranCoordinate.unpackWordKey(key).$1 != keepSurah,
    );
    _errors.removeWhere(
      (key, _) => QuranCoordinate.unpackWordKey(key).$1 != keepSurah,
    );
    _completedAyahs.removeWhere((s, _) => s != keepSurah);
    _ayahHighlightCounts.removeWhere(
      (key, _) => QuranCoordinate.unpackAyahKey(key).$1 != keepSurah,
    );
  }

  bool clearSurahFromAyah(int surah, int startAyah) {
    final int prevWords = _verdicts.length;
    _completedAyahs[surah]?.removeWhere((ayah) => ayah >= startAyah);
    _completedAyahs.removeWhere((s, _) => s > surah);
    _verdicts.removeWhere((key, _) {
      final (s, a, _) = QuranCoordinate.unpackWordKey(key);
      return s > surah || (s == surah && a >= startAyah);
    });
    _errors.removeWhere((key, _) {
      final (s, a, _) = QuranCoordinate.unpackWordKey(key);
      return s > surah || (s == surah && a >= startAyah);
    });
    _ayahHighlightCounts.removeWhere((key, _) {
      final (s, a) = QuranCoordinate.unpackAyahKey(key);
      return s > surah || (s == surah && a >= startAyah);
    });
    return _verdicts.length != prevWords;
  }

  /// Clears verdicts, errors, completed-ayah flags, and highlight counts from
  /// `(surah, startAyah, startWordInAyah)` forward (inclusive).
  bool clearSurahFromWord(int surah, int startAyah, int startWordInAyah) {
    if (startWordInAyah <= 0) return clearSurahFromAyah(surah, startAyah);
    final int prevWords = _verdicts.length;
    final int prevErrors = _errors.length;
    final int prevCompleted = _completedAyahs[surah]?.length ?? 0;
    _completedAyahs[surah]?.removeWhere((ayah) => ayah >= startAyah);
    _completedAyahs.removeWhere((s, _) => s > surah);
    _verdicts.removeWhere((key, _) {
      final (s, a, w) = QuranCoordinate.unpackWordKey(key);
      final bool remove = s > surah ||
          (s == surah && a > startAyah) ||
          (s == surah && a == startAyah && w >= startWordInAyah);
      if (remove && s == surah && a == startAyah) {
        final ayahKey = QuranCoordinate.packAyahKey(s, a);
        final nextCount = (_ayahHighlightCounts[ayahKey] ?? 1) - 1;
        if (nextCount <= 0) {
          _ayahHighlightCounts.remove(ayahKey);
        } else {
          _ayahHighlightCounts[ayahKey] = nextCount;
        }
      }
      return remove;
    });
    _errors.removeWhere((key, _) {
      final (s, a, w) = QuranCoordinate.unpackWordKey(key);
      return s > surah ||
          (s == surah && a > startAyah) ||
          (s == surah && a == startAyah && w >= startWordInAyah);
    });
    _ayahHighlightCounts.removeWhere((key, _) {
      final (s, a) = QuranCoordinate.unpackAyahKey(key);
      return s > surah || (s == surah && a > startAyah);
    });
    return _verdicts.length != prevWords ||
        _errors.length != prevErrors ||
        (_completedAyahs[surah]?.length ?? 0) != prevCompleted;
  }
}

/// Isolated highlighting controller shared by ASR (direct `quran_tarteel`
/// responses), Audio Playback, and Maglis. Holds no engine, audio player,
/// dialog, or app-state references.
class HighlightingController extends ChangeNotifier {
  final HighlightStore _store = HighlightStore();

  final ValueNotifier<int?> activeAyah = ValueNotifier(null);
  final ValueNotifier<int> globalRevision = ValueNotifier(0);
  int _verdictRevision = 0;

  /// Increments only when word verdicts, tajweed errors, completed ayahs, or
  /// highlight clears change (stays unchanged on pure audio/cursor ticks).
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

  int? _audioSurah;
  int? _audioAyah;
  bool _isAudioPlaying = false;
  bool _isAudioBuffering = false;
  bool _isAudioPaused = false;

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

  // ── Direct quran_tarteel Response Ingestion ──

  void applyWordPlacement(
    WordPlacementEvent event, {
    int ayahWordCount = 0,
    (int surah, int ayah)? nextAyah,
  }) {
    if (event.surah <= 0 || event.ayah <= 0 || event.wordInAyah < 0) return;

    final bool ayahDone =
        ayahWordCount > 0 && event.wordInAyah >= ayahWordCount - 1;
    bool verdictsChanged = false;
    bool changed = false;
    if (ayahDone) {
      if (_store.markAyahCompleted(event.surah, event.ayah)) {
        verdictsChanged = true;
        changed = true;
      }
    }

    if (!isAudioActive && !_isRemoteReciting) {
      final int cursorSurah = ayahDone && nextAyah != null
          ? nextAyah.$1
          : event.surah;
      final int cursorAyah = ayahDone && nextAyah != null
          ? nextAyah.$2
          : event.ayah;
      final int? nextLead = ayahDone
          ? (nextAyah != null ? 0 : null)
          : event.wordInAyah + 1;

      changed = _applyCoordinate(
            surah: cursorSurah,
            ayah: cursorAyah,
            leadWord: nextLead,
            clearLeadWord: ayahDone && nextAyah == null,
            source: HighlightSource.asr,
            updateCoordinate: true,
          ) ||
          changed;
    }

    if (changed) _commit(verdictsChanged: verdictsChanged);
  }

  void applyWordVerdict(WordVerdictEvent event) {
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

  void applyAutoReanchored(AutoReanchorEvent event) {
    if (event.surah <= 0 || event.ayah <= 0) return;
    if (isAudioActive || _isRemoteReciting) return;
    final int startWord = event.wordInAyah >= 0 ? event.wordInAyah : 0;
    final bool isBackward = event.newWordIndex < event.previousWordIndex;
    final bool verdictsChanged = isBackward
        ? _store.clearSurahFromWord(event.surah, event.ayah, startWord)
        : false;
    final bool cursorChanged = _applyCoordinate(
      surah: event.surah,
      ayah: event.ayah,
      leadWord: startWord,
      clearLeadWord: false,
      source: HighlightSource.asr,
      updateCoordinate: true,
    );
    if (verdictsChanged || cursorChanged) {
      _commit(verdictsChanged: verdictsChanged);
    }
  }

  void applyPageAnchor({
    required int surah,
    required int ayah,
    required int wordInAyah,
    bool clearForward = false,
  }) {
    if (surah <= 0 || ayah <= 0) return;
    bool verdictsChanged = false;
    bool changed = false;
    if (clearForward) {
      verdictsChanged = _store.clearSurahFromAyah(surah, ayah);
      changed = verdictsChanged;
    }
    if (!isAudioActive && !_isRemoteReciting) {
      changed = _applyCoordinate(
            surah: surah,
            ayah: ayah,
            leadWord: wordInAyah >= 0 ? wordInAyah : 0,
            clearLeadWord: false,
            source: HighlightSource.asr,
            updateCoordinate: true,
          ) ||
          changed;
    }
    if (changed) _commit(verdictsChanged: verdictsChanged);
  }

  /// Clears highlights from `(surah, ayah)` forward and positions the recording
  /// cursor at word 0 of that ayah.
  void startRecordingAt(int surah, int ayah) {
    if (surah <= 0 || ayah <= 0) return;
    final cleared = _store.clearSurahFromAyah(surah, ayah);
    _audioSurah = null;
    _audioAyah = null;
    _isAudioPlaying = false;
    _isAudioBuffering = false;
    _isAudioPaused = false;
    _isRemoteReciting = false;
    final moved = _applyCoordinate(
      surah: surah,
      ayah: ayah,
      leadWord: 0,
      clearLeadWord: false,
      source: HighlightSource.asr,
      updateCoordinate: true,
    );
    if (cleared || moved) _commit(verdictsChanged: cleared);
  }

  // ── Unified Packet Ingestion (Audio + Maglis) ──

  void applyPacket(HighlightPacket packet) {
    bool changed = false;

    if (packet.source == HighlightSource.audio) {
      if (packet.isAudioPlaying == false &&
          packet.isAudioBuffering == false &&
          packet.isAudioPaused != true &&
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
      if (packet.isAudioPaused != null &&
          _isAudioPaused != packet.isAudioPaused) {
        _isAudioPaused = packet.isAudioPaused!;
        changed = true;
      }

      // Local audio playback must not hijack coordinate while a remote peer is reciting.
      if (!_isRemoteReciting && (_isAudioPlaying || _isAudioBuffering)) {
        changed = _applyCoordinate(
              surah: packet.cursorSurah ?? packet.surah,
              ayah: packet.cursorAyah ?? packet.ayah,
              leadWord: packet.leadWord,
              clearLeadWord: packet.clearLeadWord,
              source: HighlightSource.audio,
              updateCoordinate: packet.updateCoordinate,
            ) ||
            changed;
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

    bool verdictsChanged = false;
    if (_mergeVerdicts(
      surah: packet.surah ?? _targetSurah,
      ayah: packet.ayah ?? (activeAyah.value ?? 0),
      words: packet.words,
      cumulative: packet.cumulative,
    )) {
      verdictsChanged = true;
      changed = true;
    }

    if (packet.markAyahCompleted &&
        packet.surah != null &&
        packet.surah! > 0 &&
        packet.ayah != null &&
        packet.ayah! > 0) {
      if (_store.markAyahCompleted(packet.surah!, packet.ayah!)) {
        verdictsChanged = true;
        changed = true;
      }
    }

    final bool allowCoordinateUpdate = packet.updateCoordinate &&
        !(packet.source == HighlightSource.maglis && packet.isActive == false);
    if (allowCoordinateUpdate) {
      // Ignore ASR updates if audio playback or remote Maglis owns the live session.
      final bool blockedAsr = packet.source == HighlightSource.asr &&
          (isAudioActive || _isRemoteReciting);
      if (!blockedAsr) {
        changed = _applyCoordinate(
              surah: packet.cursorSurah ?? packet.surah,
              ayah: packet.cursorAyah ?? packet.ayah,
              leadWord: packet.leadWord,
              clearLeadWord: packet.clearLeadWord,
              source: packet.source,
              updateCoordinate: true,
            ) ||
            changed;
      }
    }

    if (changed) _commit(verdictsChanged: verdictsChanged);
  }

  bool _mergeVerdicts({
    required int surah,
    required int ayah,
    required List<HighlightWordUpdate> words,
    Map<String, int>? cumulative,
  }) {
    bool changed = false;

    if (cumulative != null && cumulative.isNotEmpty) {
      cumulative.forEach((k, v) {
        if (v < 1 || v > 3) return;
        final verdict = HighlightVerdict.fromCode(v);
        final parsed = int.tryParse(k, radix: 16);
        if (parsed != null) {
          final (s, a, w) = QuranCoordinate.unpackWordKey(parsed);
          if (_store.applyVerdict(s, a, w, verdict)) changed = true;
        } else if (k.contains('_')) {
          final parts = k.split('_');
          if (parts.length == 3) {
            final s = int.tryParse(parts[0]);
            final a = int.tryParse(parts[1]);
            final w = int.tryParse(parts[2]);
            if (s != null && a != null && w != null) {
              if (_store.applyVerdict(s, a, w, verdict)) changed = true;
            }
          }
        }
      });
    }

    if (surah > 0 && ayah > 0) {
      for (final u in words) {
        if (_store.applyVerdict(surah, ayah, u.wordIndex, u.verdict, u.errors)) {
          changed = true;
        }
      }
    }

    return changed;
  }

  bool _applyCoordinate({
    required int? surah,
    required int? ayah,
    required int? leadWord,
    required bool clearLeadWord,
    required HighlightSource source,
    required bool updateCoordinate,
  }) {
    if (!updateCoordinate) return false;
    bool changed = false;

    final bool coordMoved =
        (surah != null && surah > 0 && _targetSurah != surah) ||
        (ayah != null && activeAyah.value != ayah);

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
      _store.clearAllExceptSurah(surah);
    }
    if (clearTargetSurah) {
      _store.clearSurah(surah);
    }
    _audioSurah = null;
    _audioAyah = null;
    _isAudioPlaying = false;
    _isAudioBuffering = false;
    _isAudioPaused = false;
    if (_activeSource == HighlightSource.audio) {
      _activeSource = HighlightSource.none;
    }
    // Commit surah and leadWord before activeAyah so activeAyah listeners see a consistent tuple.
    _targetSurah = surah;
    _leadWordIndex = leadWord;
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

  void setRemoteReciting(bool isReciting) {
    if (_isRemoteReciting == isReciting) return;
    _isRemoteReciting = isReciting;
    if (!isReciting && _activeSource == HighlightSource.maglis) {
      _activeSource = HighlightSource.none;
      _leadWordIndex = null;
    }
    _commit();
  }

  void clearAudio() {
    if (_audioSurah != null ||
        _audioAyah != null ||
        _isAudioPlaying ||
        _isAudioBuffering ||
        _isAudioPaused ||
        _activeSource == HighlightSource.audio) {
      _audioSurah = null;
      _audioAyah = null;
      _isAudioPlaying = false;
      _isAudioBuffering = false;
      _isAudioPaused = false;
      if (_activeSource == HighlightSource.audio) {
        _activeSource = HighlightSource.none;
        _leadWordIndex = null;
      }
      _commit();
    }
  }

  void clearHighlightsForwardFrom(int surah, int startAyah) {
    if (_store.clearSurahFromAyah(surah, startAyah)) {
      _commit(verdictsChanged: true);
    }
  }

  void clearHighlights() {
    _store.clearAll();
    _leadWordIndex = null;
    _targetSurah = 0;
    _activeSource = HighlightSource.none;
    _commit(verdictsChanged: true);
  }

  // ── Queries ──

  Map<String, int> buildSnapshotMap({int maxEntries = 400}) =>
      _store.buildSnapshotMap(
        focusSurah: _targetSurah != 0 ? _targetSurah : null,
        focusAyah: activeAyah.value,
        maxEntries: maxEntries,
      );
  int get targetSurah => _targetSurah != 0 ? _targetSurah : 1;
  int? get leadWord => _leadWordIndex;

  HighlightSource get activeSource {
    if (_isRemoteReciting) return HighlightSource.maglis;
    if (isAudioActive) return HighlightSource.audio;
    if (activeAyah.value != null && _activeSource == HighlightSource.asr) {
      return HighlightSource.asr;
    }
    return HighlightSource.none;
  }

  bool get isRemoteReciting => _isRemoteReciting;

  bool get isAudioActive =>
      (_isAudioPlaying || _isAudioBuffering) &&
      _audioSurah != null &&
      _audioAyah != null;
  bool get isAudioPlaying => _isAudioPlaying;
  bool get isAudioBuffering => _isAudioBuffering;
  bool get isAudioPaused =>
      _isAudioPaused && _audioSurah != null && _audioAyah != null;
  int? get audioSurah => _audioSurah;
  int? get audioAyah => _audioAyah;
  int? get audioWordIndex => isAudioActive ? _leadWordIndex : null;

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

  Set<int> completedAyahsFor(int surah) => _store.completedAyahsFor(surah);
  Set<int> get completedAyahs => _store.completedAyahsFor(targetSurah);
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

  /// Extracts word classification lists (green, yellow, red, wordErrors) for an ayah.
  ({
    List<int> greenWords,
    List<int> yellowWords,
    List<int> redWords,
    Map<int, List<ReciterError>>? wordErrors,
  }) extractAyahWordClassification(int surah, int ayah, int wordCount) {
    final greenWords = <int>[];
    final yellowWords = <int>[];
    final redWords = <int>[];
    Map<int, List<ReciterError>>? wordErrors;
    for (int w0 = 0; w0 < wordCount; w0++) {
      final verdict = _store.wordVerdict(surah, ayah, w0);
      if (verdict == WordEvaluationVerdict.correct) {
        greenWords.add(w0);
      } else if (verdict == WordEvaluationVerdict.tajweedWarning) {
        yellowWords.add(w0);
        final errs = _store.errorsFor(surah, ayah, w0);
        if (errs != null && errs.isNotEmpty) {
          (wordErrors ??= {})[w0] = errs;
        }
      } else if (verdict == WordEvaluationVerdict.skipped) {
        redWords.add(w0);
      }
    }

    return (
      greenWords: greenWords,
      yellowWords: yellowWords,
      redWords: redWords,
      wordErrors: wordErrors,
    );
  }
}
