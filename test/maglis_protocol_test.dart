import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quran_tarteel/quran_tarteel.dart' as rq;
// ignore: implementation_imports
import 'package:quran_tarteel/src/tajweed/tajweed_engine.dart' show TajweedEngine;
import 'package:the_great_quran/core/maglis_link_service.dart';
import 'package:the_great_quran/engine/recitation_engine.dart' show WordJudged;
import 'package:the_great_quran/maglis/maglis_packet.dart';
import 'package:the_great_quran/maglis/network/maglis_signal.dart';

void main() {
  group('MaglisPacket', () {
    final repo = rq.QuranRepository();
    setUpAll(() async {
      TestWidgetsFlutterBinding.ensureInitialized();
      await repo.loadAsset();
      QuranWordId.load(repo);
    });

    MaglisPacket roundtrip(MaglisPacket p, {bool relayed = false}) =>
        MaglisPacket.unpack(p.pack(relayed: relayed), from: 'channel')!;

    test('every Tajweed rule keeps its identity and the reciter beat count', () {
      for (int ruleId = 1; ruleId <= 11; ruleId++) {
        for (final speed in rq.RecitationSpeed.values) {
          final rule =
              rq.TajweedRuleFactory.instantiateFromId(ruleId, speed, 1, 1);
          final d = roundtrip(MaglisPacket(
            type: MaglisPacketType.recitationUpdate,
            seq: 42,
            senderId: 'a',
            cursor: (surah: 2, ayah: 6, word: 0),
            words: [
              WordJudged(
                surah: 2,
                ayah: 5,
                wordInAyah: 2,
                verdict: rq.WordEvaluationVerdict.tajweedWarning,
                tajweedErrors: [
                  rq.ReciterError(
                    errorType: rq.ErrorCategory.tajweed,
                    speechErrorType: rq.SpeechErrorType.replace,
                    durationStatus: rq.TajweedDurationStatus.underheld,
                    expectedPh: 'aa',
                    predictedPh: '',
                    expectedRule: rule,
                    expectedDuration: 0.6,
                  ),
                ],
              ),
            ],
          ));
          expect(d.seq, 42);
          expect(d.senderId, 'channel');
          expect(d.cursor, (surah: 2, ayah: 6, word: 0));
          final w = d.words.single;
          expect((w.surah, w.ayah, w.wordInAyah), (2, 5, 2));
          final e = w.tajweedErrors!.single;
          expect(e.errorType, rq.ErrorCategory.tajweed);
          expect(e.speechErrorType, rq.SpeechErrorType.replace);
          expect(e.durationStatus, rq.TajweedDurationStatus.underheld);
          expect(e.expectedPh, 'aa');
          expect((e.expectedDuration, e.actualDuration), (0.6, null));
          final out = e.expectedRule;
          expect(out.runtimeType, rule.runtimeType);
          expect(out?.ruleId, rule.ruleId);
          if (rule is rq.MaddRule) {
            expect((out! as rq.MaddRule).goldenLen, rule.goldenLen);
          }
        }
      }
    });

    /// All a listener can see of an error, in one comparable value.
    Object show(rq.ReciterError e) {
      final rule = e.expectedRule;
      final isTajweed = e.errorType == rq.ErrorCategory.tajweed;
      return (
        (e.errorType, e.speechErrorType, e.durationStatus, e.expectedPh),
        isTajweed ? '' : e.predictedPh,
        (rule.runtimeType, rule?.ruleId, rule?.goldenLen),
        rule is rq.MushaddadGhunnahRule ? rule.ghunnaExpected : 0,
        rule is rq.QalqalahRule ? rule.level : 0,
        (e.expectedDuration, e.actualDuration?.toStringAsFixed(2)),
      );
    }

    int sizeOf(WordJudged w) => MaglisPacket(
          type: MaglisPacketType.recitationUpdate,
          senderId: 'a',
          cursor: (surah: w.surah, ayah: w.ayah, word: w.wordInAyah),
          words: [w],
        ).pack().length;

    test('every mistake the primary grader can report, on every word', () {
      const config = rq.TajweedConfig(
        checkMadd: true,
        checkGhunnah: true,
        checkShaddah: true,
        checkQalqalah: true,
        checkLetterSwap: true,
        checkTashkeel: true,
        checkPlainLetters: true,
        qalqalahTau: 0.5,
      );
      const weakEcho = rq.TokenNeuralAcoustics(
          qalqalahScore: 0.1, isQalqalahComplete: true);
      final sizes = <String, (int, int, int)>{};
      int words = 0;
      for (int s = 1; s <= 114; s++) {
        for (final v in repo.getSurah(s)) {
          for (int w = 0; w < v.wordCount; w++, words++) {
            final speed = rq.RecitationSpeed.values[words % 3];
            final forms = [
              (v.phonemeWords[w], v.wordCharClasses[w], v.wordRules[w]),
              for (final f in v.wordForms[w])
                (f.phoneme, f.charRuleClasses, f.rules),
            ];
            for (final (text, classes, rules) in forms) {
              // Qalqalah alone picks a different rule for a held letter.
              for (final c in [
                config,
                const rq.TajweedConfig(checkShaddah: false, qalqalahTau: 0.5)
              ]) {
                final engine = TajweedEngine(config: c, recitationSpeed: speed);
                final errors = <rq.ReciterError>[];
                for (final span in engine.buildWordSpans(
                  fullPhonemes: text,
                  wordRefStart: 0,
                  wordRefEnd: text.length,
                  expectedWordRules: rules,
                  charRuleClasses: classes,
                )) {
                  for (final (heard, duration) in [
                    ('', 0.0),
                    ('قu', 0.3),
                    ('${span.refText}ں', 0.3),
                    (span.refText.replaceAll('a', 'i'), 0.01),
                    (span.refText, 5.0),
                  ]) {
                    errors.addAll(engine.evaluateSpan(
                      span: span,
                      predText: heard,
                      spanDuration: duration,
                      spanAcoustics: weakEcho,
                      wordRefEnd: text.length,
                    ));
                  }
                }
                WordJudged judged(List<rq.ReciterError> e) => WordJudged(
                      surah: s,
                      ayah: v.ayah,
                      wordInAyah: w,
                      verdict: rq.WordEvaluationVerdict.tajweedWarning,
                      tajweedErrors: e,
                    );
                final d = roundtrip(MaglisPacket(
                  type: MaglisPacketType.recitationUpdate,
                  senderId: 'a',
                  words: [judged(errors)],
                )).words.single;
                expect((d.surah, d.ayah, d.wordInAyah), (s, v.ayah, w));
                expect(d.tajweedErrors!.map(show), errors.map(show),
                    reason: '$s:${v.ayah}:$w');
                if (words % 50 != 0) continue;
                final plain = sizeOf(judged(const []));
                for (final e in errors) {
                  final n = sizeOf(judged([e])) - plain;
                  final kind = e.errorType == rq.ErrorCategory.tajweed
                      ? 'tajweed'
                      : 'letter/vowel';
                  final (count, total, top) = sizes[kind] ?? (0, 0, 0);
                  sizes[kind] = (count + 1, total + n, n > top ? n : top);
                }
              }
            }
          }
        }
      }
      expect(words, 77433);
      sizes.forEach((kind, x) => debugPrint('WIRE $kind error: '
          'avg ${(x.$2 / x.$1).toStringAsFixed(1)}, max ${x.$3} bytes'));
      expect(sizes['tajweed']!.$3, lessThanOrEqualTo(5));
    });

    test('snapshot, ping and relayed claim carry everything they need', () {
      const ts = 1797797699123456; // microseconds, beyond 32-bit JS shifts
      final s = roundtrip(const MaglisPacket(
        type: MaglisPacketType.snapshot,
        seq: 9,
        senderId: 'a',
        cursor: (surah: 114, ayah: 6, word: null),
        activeReciterId: 'guest_2',
        clears: {ts: 0, ts + 1: 77432},
        cursorRev: 300,
        takes: {
          'guest_2': {0: ts},
          'b': {500: ts + 1},
        },
        marks: {
          77432: (take: ts + 1, rev: 501),
          0: (take: ts, rev: 7),
        },
        words: [
          WordJudged(surah: 114, ayah: 6, wordInAyah: 2,
              verdict: rq.WordEvaluationVerdict.skipped),
          WordJudged(surah: 1, ayah: 1, wordInAyah: 0,
              verdict: rq.WordEvaluationVerdict.correct),
        ],
      ));
      expect(s.activeReciterId, 'guest_2');
      expect(s.cursor, (surah: 114, ayah: 6, word: null));
      expect(s.clears, {ts: 0, ts + 1: 77432});
      expect(s.cursorRev, 300);
      expect(s.takes, {
        'guest_2': {0: ts},
        'b': {500: ts + 1},
      });
      expect(s.marks[QuranWordId.of(114, 6, 2)], (take: ts + 1, rev: 501));
      expect(s.marks[0], (take: ts, rev: 7));
      expect([for (final w in s.words) (w.surah, w.ayah, w.wordInAyah)],
          [(114, 6, 2), (1, 1, 0)]);

      final ping = roundtrip(const MaglisPacket(
          type: MaglisPacketType.ping, senderId: 'a', peers: ['b', 'c'], hasReserve: true));
      expect((ping.peers.join(), ping.hasReserve), ('bc', true));

      final signal = roundtrip(const MaglisPacket(
        type: MaglisPacketType.signal,
        senderId: 'a',
        signal: MaglisSignal(
            type: 'offer', senderId: 'a', targetId: 'c', data: {'sdp': 'v=0'}),
      )).signal!;
      expect((signal.type, signal.senderId, signal.targetId, signal.data['sdp']),
          ('offer', 'a', 'c', 'v=0'));

      final claim = roundtrip(
        const MaglisPacket(
            type: MaglisPacketType.floorClaim,
            senderId: 'origin',
            cursor: (surah: 2, ayah: 1, word: 0),
            seq: 41,
            keepsAll: true,
            ts: ts),
        relayed: true,
      );
      expect((claim.senderId, claim.ts), ('origin', ts));
      expect((claim.seq, claim.keepsAll), (41, true));
    });

    test('rejects malformed, truncated and old-version bytes', () {
      Object? read(List<int> b) =>
          MaglisPacket.unpack(Uint8List.fromList(b), from: 'a');
      expect(read([]), isNull);
      expect(read([0x51, 1, 0, 0]), isNull);
      expect(read([0xA7, 0]), isNull);
      final bytes = const MaglisPacket(
              type: MaglisPacketType.ping,
              senderId: 'a',
              peers: ['peer_long_name'],
              ts: 1)
          .pack();
      expect(read(bytes.sublist(0, bytes.length - 3)), isNull);
    });
  });

  group('MaglisLinkService.extractRoomCode', () {
    final base = Uri.parse(MaglisLinkService.baseUrl);

    test('extracts 5-digit codes from all supported URI formats', () {
      expect(
        MaglisLinkService.extractRoomCode(
          Uri.parse(MaglisLinkService.formatUrl('48291')),
        ),
        '48291',
      );
      expect(
        MaglisLinkService.extractRoomCode(
          base.replace(pathSegments: const ['m', '48291']),
        ),
        '48291',
      );
      expect(
        MaglisLinkService.extractRoomCode(
          Uri(scheme: 'natlu', host: 'maglis', pathSegments: const ['48291']),
        ),
        '48291',
      );
      expect(
        MaglisLinkService.extractRoomCode(base.replace(fragment: '/48291')),
        '48291',
      );
      expect(
        MaglisLinkService.extractRoomCode(base.replace(fragment: '/m/48291')),
        '48291',
      );
      expect(
        MaglisLinkService.extractRoomCode(
          base.replace(queryParameters: const {'code': '48291'}),
        ),
        '48291',
      );
      expect(
        MaglisLinkService.extractRoomCode(
          base.replace(queryParameters: const {'m': '48291'}),
        ),
        '48291',
      );
    });

    test('rejects invalid or non-5-digit codes', () {
      expect(MaglisLinkService.extractRoomCode(base), isNull);
      expect(
        MaglisLinkService.extractRoomCode(
          base.replace(pathSegments: const ['1234']),
        ),
        isNull,
      );
      expect(
        MaglisLinkService.extractRoomCode(
          base.replace(pathSegments: const ['123456']),
        ),
        isNull,
      );
      expect(
        MaglisLinkService.extractRoomCode(
          base.replace(pathSegments: const ['about']),
        ),
        isNull,
      );
    });
  });
}
