import 'dart:convert';
import 'dart:math' show max;
import 'dart:typed_data';
import 'package:quran_tarteel/quran_tarteel.dart' as rq;
// The grader's own way of splitting a word, so sites always match its errors.
// ignore: implementation_imports
import 'package:quran_tarteel/src/tajweed/tajweed_engine.dart' show TajweedEngine;
import '../core/quran_coordinate.dart';
import '../engine/recitation_engine.dart' show WordJudged;
import 'network/maglis_signal.dart';

enum MaglisPacketType {
  snapshot,
  recitationUpdate,
  floorClaim,
  floorRelease,
  ping,
  leave,
  signal,
}

/// Quran-wide word numbers (0..77432): one integer names surah, ayah and word,
/// so peers derive the page and coordinates locally instead of receiving them.
abstract final class QuranWordId {
  /// Past the last word: a claim that clears nothing.
  static const int none = 77433;

  static late rq.QuranRepository _repo;
  static List<int> _ayahKeys = const [];
  static List<int> _starts = const [];
  static Map<int, int> _startOf = const {};

  static void load(rq.QuranRepository repo) {
    if (_startOf.isNotEmpty) return;
    _repo = repo;
    final keys = <int>[], starts = <int>[];
    int next = 0;
    for (int s = 1; s <= repo.surahCount; s++) {
      for (final verse in repo.getSurah(s)) {
        keys.add(QuranCoordinate.packAyahKey(s, verse.ayah));
        starts.add(next);
        next += verse.wordCount;
      }
    }
    _ayahKeys = keys;
    _starts = starts;
    _startOf = Map.fromIterables(keys, starts);
  }

  static int of(int surah, int ayah, [int word0 = 0]) =>
      _startOf[QuranCoordinate.packAyahKey(surah, ayah)]! + word0;

  static (int surah, int ayah, int word0) at(int id) {
    int lo = 0, hi = _starts.length - 1;
    while (lo < hi) {
      final mid = (lo + hi + 1) >> 1;
      _starts[mid] <= id ? lo = mid : hi = mid - 1;
    }
    final (surah, ayah) = QuranCoordinate.unpackAyahKey(_ayahKeys[lo]);
    return (surah, ayah, id - _starts[lo]);
  }

  /// Every place in a word where a mistake can happen, in a fixed order that
  /// all peers build from the same Quran data: its letters and Tajweed rule.
  static List<(String letters, rq.TajweedRule rule)> sites(
      int id, rq.RecitationSpeed speed) {
    if (id != _sitesOf) _sites.clear();
    _sitesOf = id;
    return _sites[speed] ??= _findSites(id, speed);
  }

  /// Those of the last word, whose mistakes are asked for one by one.
  static final Map<rq.RecitationSpeed, List<(String, rq.TajweedRule)>> _sites =
      {};
  static int _sitesOf = none;

  static List<(String, rq.TajweedRule)> _findSites(
      int id, rq.RecitationSpeed speed) {
    final (surah, ayah, w) = at(id);
    final verse = _repo.getVerse(surah, ayah);
    final engine = TajweedEngine(recitationSpeed: speed);
    return [
      for (final form in [
        rq.ComposedWord(
          phoneme: verse.phonemeWords[w],
          charRuleClasses: verse.wordCharClasses[w],
          rules: verse.wordRules[w],
        ),
        ...verse.wordForms[w],
      ])
        for (final span in engine.buildWordSpans(
          fullPhonemes: form.phoneme,
          wordRefStart: 0,
          wordRefEnd: form.phoneme.length,
          expectedWordRules: form.rules,
          charRuleClasses: form.charRuleClasses,
        )) ...[
          (span.refText, span.rule!),
          // A held letter can also carry a Qalqalah, graded on its own.
          if (span.isQalqalah && span.rule is! rq.QalqalahRule)
            (span.refText, rq.QalqalahRule(span.qalqalahLevel)),
        ],
    ];
  }
}

/// Where the reciter is. [word] is the awaited word, null when none is awaited.
typedef MaglisCursor = ({int surah, int ayah, int? word});

/// Which version of a word's verdict somebody has. The highest one is right,
/// whoever sends it and in whatever order: [take] is the claim it was recited
/// under (0: before the meeting) and [rev] the reciter's packet number.
typedef MaglisMark = ({int take, int rev});

/// One binary DataChannel message. A recited word costs about 6 bytes.
class MaglisPacket {
  static const int _magic = 0xC0;
  static const int _hasSender = 0x08;
  static const int _hasCursor = 0x10;

  /// Takes the free fourth value next to the three verdicts.
  static const int _warningWithErrors = 3;

  final MaglisPacketType type;

  /// The sender's latest [MaglisPacketType.recitationUpdate]. In a claim it
  /// tells which words still on their way belong to the take before.
  final int seq;
  final String senderId;

  /// Null in a [MaglisPacketType.recitationUpdate] that only carries [words].
  final MaglisCursor? cursor;
  final List<WordJudged> words;

  /// Snapshot only: who holds the floor.
  final String? activeReciterId;

  /// Snapshot only: every "record pressed" the sender applied, as claim time ->
  /// first cleared word ID, so a peer that missed one can catch up.
  final Map<int, int> clears;

  /// Snapshot only: whose claims those are, as peer ID -> last packet before the
  /// claim -> claim time.
  final Map<String, Map<int, int>> takes;

  /// Snapshot only: the version of each of the [words], by word ID.
  final Map<int, MaglisMark> marks;

  /// Snapshot only: the reciter's packet that [cursor] comes from.
  final int cursorRev;

  /// Claim only: takes the floor back without clearing anything.
  final bool keepsAll;

  /// Ping only: peers the sender has an open DataChannel with.
  final List<String> peers;

  /// Ping only: the sender listens on the reserve relay, for the whole room.
  final bool hasReserve;

  /// Signal only: to be passed on to its target.
  final MaglisSignal? signal;

  /// Claim and release: the origin time, which identifies them.
  final int ts;

  const MaglisPacket({
    required this.type,
    required this.senderId,
    this.seq = 0,
    this.cursor,
    this.words = const [],
    this.activeReciterId,
    this.clears = const {},
    this.takes = const {},
    this.marks = const {},
    this.cursorRev = 0,
    this.keepsAll = false,
    this.peers = const [],
    this.hasReserve = false,
    this.signal,
    this.ts = 0,
  });

  /// Names the sender only when [relayed]: a direct channel already implies it.
  Uint8List pack({bool relayed = false}) {
    final w = _Writer();
    final c = cursor;
    final stamps = [0, ...clears.keys];
    w.bytes.addByte(_magic |
        type.index |
        (relayed ? _hasSender : 0) |
        (c != null ? _hasCursor : 0));
    if (relayed) w.text(senderId);
    w.varint(switch (type) {
      MaglisPacketType.snapshot || MaglisPacketType.recitationUpdate => seq,
      MaglisPacketType.ping => hasReserve ? 1 : 0,
      _ => ts,
    });
    int prev = 0;
    if (c != null) {
      prev = QuranWordId.of(c.surah, c.ayah, c.word ?? 0);
      w.varint(prev * 2 + (c.word != null ? 1 : 0));
    }
    if (type == MaglisPacketType.snapshot) {
      w.text(activeReciterId ?? '');
      w.varint(clears.length);
      clears.forEach((ts, id) => w
        ..varint(ts)
        ..varint(id));
      w.varint(cursorRev);
      w.varint(takes.length);
      takes.forEach((id, claims) {
        w
          ..text(id)
          ..varint(claims.length);
        claims.forEach((seq, ts) => w
          ..varint(seq)
          ..varint(stamps.indexOf(ts)));
      });
    }
    if (type == MaglisPacketType.floorClaim) {
      w.varint(seq * 2 + (keepsAll ? 1 : 0));
    }
    if (type == MaglisPacketType.ping) peers.forEach(w.text);
    if (signal != null) w.text(signal!.pack());
    int take = 0, rev = 0;
    for (final word in words) {
      // Neighbouring words differ by 1, so the zigzag gap fits one byte.
      final id = QuranWordId.of(word.surah, word.ayah, word.wordInAyah);
      final gap = id - prev;
      prev = id;
      final errors = word.tajweedErrors ?? const <rq.ReciterError>[];
      w.varint(_zigzag(gap) * 4 +
          (errors.isEmpty ? word.verdict.index : _warningWithErrors));
      if (type == MaglisPacketType.snapshot) {
        // One byte while the words follow each other in one take.
        final mark = marks[id] ?? (take: 0, rev: 0);
        w.varint(_zigzag(mark.rev - rev) * 2 + (mark.take != take ? 1 : 0));
        if (mark.take != take) w.varint(stamps.indexOf(mark.take));
        (:take, :rev) = mark;
      }
      for (int i = 0; i < errors.length; i++) {
        w.error(id, errors[i], hasMore: i + 1 < errors.length);
      }
    }
    return w.bytes.takeBytes();
  }

  /// Returns null for anything malformed or from an incompatible app version.
  static MaglisPacket? unpack(Uint8List bytes, {required String from}) {
    try {
      final r = _Reader(bytes);
      final head = r.byte();
      if (head & 0xE0 != _magic) return null;
      final type = MaglisPacketType.values[head & 0x07];
      final sender = head & _hasSender != 0 ? r.text() : from;
      final stamp = r.varint();
      int prev = 0;
      MaglisCursor? cursor;
      if (head & _hasCursor != 0) {
        final raw = r.varint();
        prev = raw ~/ 2;
        final (surah, ayah, word) = QuranWordId.at(prev);
        cursor = (surah: surah, ayah: ayah, word: raw.isOdd ? word : null);
      }
      String? reciter;
      int cursorRev = 0;
      final clears = <int, int>{};
      final takes = <String, Map<int, int>>{};
      final marks = <int, MaglisMark>{};
      if (type == MaglisPacketType.snapshot) {
        final id = r.text();
        if (id.isNotEmpty) reciter = id;
        for (int n = r.varint(); n > 0; n--) {
          final ts = r.varint();
          clears[ts] = r.varint();
        }
        cursorRev = r.varint();
      }
      final stamps = [0, ...clears.keys];
      if (type == MaglisPacketType.snapshot) {
        for (int n = r.varint(); n > 0; n--) {
          final claims = takes[r.text()] = {};
          for (int i = r.varint(); i > 0; i--) {
            final seq = r.varint();
            claims[seq] = stamps[r.varint()];
          }
        }
      }
      final claim = type == MaglisPacketType.floorClaim ? r.varint() : 0;
      final signal = type == MaglisPacketType.signal
          ? MaglisSignal.unpack(r.text())
          : null;
      int take = 0, rev = 0;
      final peers = <String>[];
      final words = <WordJudged>[];
      while (r.hasMore) {
        if (type == MaglisPacketType.ping) {
          peers.add(r.text());
          continue;
        }
        final raw = r.varint();
        prev += _unzigzag(raw ~/ 4);
        if (type == MaglisPacketType.snapshot) {
          final step = r.varint();
          rev += _unzigzag(step ~/ 2);
          if (step.isOdd) take = stamps[r.varint()];
          marks[prev] = (take: take, rev: rev);
        }
        final hasErrors = raw % 4 == _warningWithErrors;
        final (surah, ayah, word) = QuranWordId.at(prev);
        words.add(WordJudged(
          surah: surah,
          ayah: ayah,
          wordInAyah: word,
          verdict: hasErrors
              ? rq.WordEvaluationVerdict.tajweedWarning
              : rq.WordEvaluationVerdict.values[raw % 4],
          tajweedErrors: hasErrors ? r.errors(prev) : null,
        ));
      }
      final isState = type == MaglisPacketType.snapshot ||
          type == MaglisPacketType.recitationUpdate;
      return MaglisPacket(
        type: type,
        senderId: sender,
        seq: isState ? stamp : claim ~/ 2,
        ts: isState || type == MaglisPacketType.ping ? 0 : stamp,
        hasReserve: type == MaglisPacketType.ping && stamp == 1,
        cursor: cursor,
        words: words,
        activeReciterId: reciter,
        clears: clears,
        takes: takes,
        marks: marks,
        cursorRev: cursorRev,
        keepsAll: claim.isOdd,
        peers: peers,
        signal: signal,
      );
    } catch (_) {
      return null;
    }
  }
}

/// Small numbers of either sign stay small: 0, -1, 1, -2 become 0, 1, 2, 3.
int _zigzag(int v) => v < 0 ? -2 * v - 1 : 2 * v;
int _unzigzag(int v) => v.isOdd ? -(v + 1) ~/ 2 : v ~/ 2;

class _Writer {
  final BytesBuilder bytes = BytesBuilder(copy: false);

  /// Uses division, not shifts, so 41-bit timestamps survive on Flutter Web.
  void varint(int value) {
    int v = value;
    while (v >= 0x80) {
      bytes.addByte(v % 128 + 128);
      v ~/= 128;
    }
    bytes.addByte(v);
  }

  void text(String value) {
    final encoded = utf8.encode(value);
    varint(encoded.length);
    bytes.add(encoded);
  }

  /// Centiseconds, shifted by one so 0 means "not measured".
  void seconds(double? value) =>
      varint(value == null ? 0 : max(0, (value * 100).round()) + 1);

  /// Letters as sounds: Arabic and the Latin vowels a, i, u take 1 byte each.
  void sounds(String value) {
    varint(value.length);
    value.codeUnits.map(_swapBlock).forEach(varint);
  }

  /// Sends which site of the word went wrong, how, and the measured time. The
  /// receiver looks up the letters, the rule, its beats and its target time.
  void error(int wordId, rq.ReciterError e, {required bool hasMore}) {
    int speed = 0, site = -1;
    for (; speed < rq.RecitationSpeed.values.length; speed++) {
      final s = rq.RecitationSpeed.values[speed];
      site = QuranWordId.sites(wordId, s).indexWhere((x) => _describes(x, s, e));
      if (site >= 0) break;
    }
    // Site 0: not in our data (the offline engine spells sounds differently).
    varint((hasMore ? 1 : 0) +
        2 *
            (e.errorType.index +
                3 *
                    (e.speechErrorType.index +
                        3 *
                            ((e.durationStatus?.index ?? -1) +
                                1 +
                                4 * (speed % 3 + 3 * (site + 1))))));
    if (site < 0) {
      final rule = e.expectedRule;
      sounds(e.expectedPh);
      varint(rule?.ruleId ?? 0);
      if (rule != null) varint(_detail(rule));
      seconds(e.expectedDuration);
    }
    if (e.errorType == rq.ErrorCategory.tajweed) {
      seconds(e.actualDuration);
    } else {
      sounds(e.predictedPh); // What was heard is only shown for wrong letters.
    }
  }

  static bool _describes((String, rq.TajweedRule) site, rq.RecitationSpeed speed,
      rq.ReciterError e) {
    final (letters, rule) = site;
    if (letters != e.expectedPh) return false;
    final expected = e.expectedRule;
    if (e.errorType != rq.ErrorCategory.tajweed) return expected == null;
    return expected != null &&
        expected.ruleId == rule.ruleId &&
        _detail(expected) == _detail(rule) &&
        e.expectedDuration == _target(rule, speed, e.actualDuration);
  }
}

/// Swaps the ASCII and Arabic Unicode blocks, except for a, i and u, so the
/// letters both engines use become small numbers. Its own inverse.
int _swapBlock(int unit) =>
    rq.PhoneticSymbols.isVowelChar(unit & ~0x600) ? unit : unit ^ 0x600;

/// What tells two rules with the same ID apart.
int _detail(rq.TajweedRule rule) => switch (rule) {
      rq.MaddRule(:final goldenLen) => goldenLen.toInt(),
      rq.MushaddadGhunnahRule(:final ghunnaExpected) => ghunnaExpected,
      rq.QalqalahRule(:final level) => level,
      _ => 0,
    };

/// A Qalqalah echo is not timed, so it has neither a target nor a measurement.
double? _target(
        rq.TajweedRule rule, rq.RecitationSpeed speed, double? actual) =>
    actual == null ? null : rule.getRequiredDuration(speed);

class _Reader {
  final Uint8List _bytes;
  int _offset = 0;
  _Reader(this._bytes);

  bool get hasMore => _offset < _bytes.length;
  int byte() => _bytes[_offset++];

  int varint() {
    int result = 0, scale = 1, b;
    do {
      b = byte();
      result += (b & 0x7F) * scale;
      scale *= 128;
    } while (b >= 0x80);
    return result;
  }

  String text() {
    final end = varint() + _offset;
    final value = utf8.decode(_bytes.sublist(_offset, end));
    _offset = end;
    return value;
  }

  double? seconds() {
    final v = varint();
    return v == 0 ? null : (v - 1) / 100;
  }

  String sounds() => String.fromCharCodes(
      [for (int n = varint(); n > 0; n--) _swapBlock(varint())]);

  List<rq.ReciterError> errors(int wordId) {
    final errors = <rq.ReciterError>[];
    bool hasMore = true;
    while (hasMore) {
      int head = varint();
      int next(int count) {
        final value = head % count;
        head ~/= count;
        return value;
      }

      hasMore = next(2) == 1;
      final type = rq.ErrorCategory.values[next(3)];
      final speech = rq.SpeechErrorType.values[next(3)];
      final status = next(4);
      final speed = rq.RecitationSpeed.values[next(3)];
      final isTajweed = type == rq.ErrorCategory.tajweed;

      String letters;
      rq.TajweedRule? rule;
      double? target;
      if (head > 0) {
        final site = QuranWordId.sites(wordId, speed)[head - 1];
        letters = site.$1;
        if (isTajweed) rule = site.$2;
      } else {
        letters = sounds();
        final ruleId = varint();
        if (ruleId > 0) {
          final detail = varint();
          rule = rq.TajweedRuleFactory.instantiateFromId(
              ruleId, speed, detail, detail);
          // The reciter's own beat count, never a speed setting's.
          if (rule is rq.MaddRule) {
            rule = rq.MaddRule(
                ruleType: rule.ruleType, ruleId: ruleId, goldenLen: detail);
          }
        }
        target = seconds();
      }
      final actual = isTajweed ? seconds() : null;
      errors.add(rq.ReciterError(
        errorType: type,
        speechErrorType: speech,
        durationStatus:
            status == 0 ? null : rq.TajweedDurationStatus.values[status - 1],
        expectedPh: letters,
        predictedPh: isTajweed ? '' : sounds(),
        expectedRule: rule,
        expectedDuration:
            head > 0 && rule != null ? _target(rule, speed, actual) : target,
        actualDuration: actual,
      ));
    }
    return errors;
  }
}
