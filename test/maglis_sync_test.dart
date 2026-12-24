import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quran_tarteel/quran_tarteel.dart' as rq;
import 'package:the_great_quran/engine/recitation_engine.dart' show WordJudged;
import 'package:the_great_quran/maglis/maglis_controller.dart';
import 'package:the_great_quran/maglis/maglis_packet.dart';

import 'maglis_simulator.dart';

rq.ReciterError maddError({int golden = 6}) => rq.ReciterError(
  errorType: rq.ErrorCategory.tajweed,
  speechErrorType: rq.SpeechErrorType.replace,
  durationStatus: rq.TajweedDurationStatus.values.first,
  expectedPh: 'ااا',
  predictedPh: 'ا',
  expectedRule: rq.MaddRule(
    ruleType:
        (rq.TajweedRuleFactory.instantiateFromId(
                  2,
                  rq.RecitationSpeed.fast,
                  0,
                  0,
                )
                as rq.MaddRule)
            .ruleType,
    ruleId: 2,
    goldenLen: golden,
  ),
  expectedDuration: 1.2,
  actualDuration: 0.35,
);

void main() {
  setUpAll(setUpSimulator);

  test('word IDs name all 77433 words and convert back', () {
    int id = 0;
    for (int s = 1; s <= 114; s++) {
      for (final v in repo.getSurah(s)) {
        for (int w = 0; w < v.wordCount; w++, id++) {
          if (QuranWordId.of(s, v.ayah, w) != id ||
              QuranWordId.at(id) != (s, v.ayah, w)) {
            fail('$s:${v.ayah}:$w is not $id');
          }
        }
      }
    }
    expect(id, 77433);
  });

  test('selecting an ayah syncs before any word is spoken', () {
    simulate((room) {
      final [a, b] = room.join(2);
      a.record(18, 50);
      room.settle(3);
      expect(b.ctrl.recitationCoordinate, (18, 50));
      expect(b.lead, 0, reason: 'first word awaited in the lead color');
      expect(b.marks, isEmpty, reason: 'not green until spoken');
      expect(b.maglis.isRemoteReciting, isTrue);
      a.ctrl.applyPageAnchor(surah: 19, ayah: 1, wordInAyah: 0);
      room.settle();
      expect(b.ctrl.recitationCoordinate, (19, 1));
      expect(b.marks, isEmpty);
    });
  });

  test('last word of an ayah arrives at once, with its error', () {
    simulate((room) {
      final [a, b] = room.join(2);
      a.record(112, 1);
      a.say(112, 1, 0);
      a.say(112, 1, 1);
      a.say(112, 1, 2);
      a.say(112, 1, 3, verdict: warning, errors: [maddError()]);
      room.settle();
      expect(b.ctrl.recitationCoordinate, (112, 2));
      expect(b.lead, 0);
      expect(b.marks, a.marks);
      expect(b.errorsAt(112, 1, 3), hasLength(1));
    });
  });

  test('late corrections reach peers, even in an earlier ayah', () {
    simulate((room) {
      final [a, b] = room.join(2);
      a.record(112, 1);
      a.say(112, 1, 0, verdict: skipped);
      a.say(112, 1, 1, verdict: warning, errors: [maddError()]);
      for (int w = 2; w < 4; w++) {
        a.say(112, 1, w);
      }
      a.say(112, 2, 0);
      room.settle();
      void revise(
        int w,
        rq.WordEvaluationVerdict v,
        List<rq.ReciterError>? e,
      ) => a.broadcaster.judge(
        WordJudged(
          surah: 112,
          ayah: 1,
          wordInAyah: w,
          verdict: v,
          tajweedErrors: e,
        ),
        isFinishing: false,
      );
      revise(0, correct, null);
      revise(1, warning, [maddError(), maddError(golden: 4)]);
      room.settle();
      expect(b.marks, a.marks);
      expect(b.marks[QuranWordId.of(112, 1)], correct);
      expect(b.errorsAt(112, 1, 1), hasLength(2));
      expect(b.ctrl.recitationCoordinate, (112, 2));
    });
  });

  test('words judged after Stop still reach peers', () {
    simulate((room) {
      final [a, b] = room.join(2);
      a.record(112, 1);
      a.say(112, 1, 0);
      a.stop();
      room.settle();
      expect(b.marks, hasLength(1), reason: 'flushed before release');
      expect(b.maglis.isRemoteReciting, isFalse);
      a.say(
        112,
        1,
        1,
        verdict: warning,
        errors: [maddError()],
        isFinishing: true,
      );
      room.settle();
      expect(b.marks, a.marks);
      expect(b.errorsAt(112, 1, 1), hasLength(1));
      expect(b.maglis.isRemoteReciting, isFalse, reason: 'floor stays free');
    });
  });

  test('recording on an old ayah clears it and what follows, for all', () {
    simulate((room) {
      final [a, b, c] = room.join(3);
      a.record(112, 1);
      for (int y = 1; y <= 3; y++) {
        a.sayAyah(112, y);
      }
      a.stop();
      room.settle();
      final before = a.marks;
      b.record(112, 2);
      room.settle();
      final kept = {
        for (final e in before.entries)
          if (e.key < QuranWordId.of(112, 2)) e.key: e.value,
      };
      expect(kept, hasLength(4));
      for (final p in [a, b, c]) {
        expect(p.marks, kept, reason: p.id);
        expect(p.ctrl.recitationCoordinate, (112, 2), reason: p.id);
      }
      b.say(112, 2, 0);
      room.settle();
      expect(a.marks, b.marks);
      expect(c.marks, b.marks);
    });
  });

  test('a new reciter forward keeps everything recited before', () {
    simulate((room) {
      final [a, b] = room.join(2);
      a.record(112, 1);
      a.sayAyah(112, 1);
      a.stop();
      room.settle();
      b.record(112, 3);
      room.settle();
      expect(a.marks, hasLength(4));
      expect(b.marks, hasLength(4));
    });
  });

  test('takeover stops the old reciter; their cursor then works again', () {
    simulate((room) {
      final [a, b] = room.join(2);
      a.record(2, 3);
      a.say(2, 3, 0);
      room.settle(520); // not a simultaneous press
      b.record(3, 5);
      room.settle();
      expect(a.stopped, 1);
      expect(a.maglis.isLocalReciting, isFalse);
      expect(a.ctrl.recitationCoordinate, (3, 5));
      room.settle(520);
      // Hands-free takeover, as in _onPageAnchored.
      a.ctrl.setRemoteReciting(false);
      a.ctrl.applyPageAnchor(
        surah: 4,
        ayah: 7,
        wordInAyah: 0,
        clearForward: true,
      );
      a.maglis.claimFloor(surah: 4, ayah: 7);
      a.say(4, 7, 0);
      room.settle();
      expect(a.ctrl.recitationCoordinate, (4, 7));
      expect(b.ctrl.recitationCoordinate, (4, 7));
      expect(b.lead, 1);
      expect(b.stopped, 2, reason: 'once per claim, never twice');
    });
  });

  test('both press Record together: the lower ID wins for everyone', () {
    for (int gap = 0; gap < 25; gap++) {
      simulate(seed: gap, (room) {
        room.linkDelay = gap * 7;
        final [a, b, c] = room.join(3);
        final order = gap.isEven ? [a, b] : [b, a];
        order.first.record(order.first == a ? 2 : 3, 1);
        room.settle(gap * 5);
        order.last.record(order.last == a ? 2 : 3, 1);
        room.settle(3000);
        expect(a.maglis.isLocalReciting, isTrue, reason: '$gap');
        expect(b.maglis.isLocalReciting, isFalse, reason: '$gap');
        for (final p in [b, c]) {
          expect(p.session.activeReciterId, 'a', reason: '${p.id} $gap');
          expect(p.ctrl.recitationCoordinate, (2, 1), reason: '${p.id} $gap');
        }
      });
    }
  });

  test('late joiner gets words, errors and cursor; keeps their own', () {
    simulate((room) {
      final a = room.add('a');
      a.record(112, 1);
      a.say(112, 1, 0, verdict: warning, errors: [maddError()]);
      a.say(112, 1, 1);
      final b = room.add('b');
      b.ctrl.applyWordVerdict(
        const WordJudged(surah: 114, ayah: 1, wordInAyah: 0, verdict: correct),
      );
      room.settle(3000);
      expect(b.ctrl.recitationCoordinate, (112, 1));
      expect(b.lead, 2);
      expect(b.errorsAt(112, 1, 0), hasLength(1));
      expect(b.marks[QuranWordId.of(114, 1)], correct, reason: 'not deleted');
      expect(a.marks, hasLength(2), reason: 'reciter is not polluted');
    });
  });

  test('a clear missed while offline is applied on reconnect', () {
    simulate((room) {
      room.floorSignals = false;
      final [a, b, c] = room.join(3);
      a.record(112, 1);
      for (int y = 1; y <= 3; y++) {
        a.sayAyah(112, y);
      }
      a.stop();
      room.settle();
      expect(c.marks, a.marks);
      room.cut(a, c);
      room.cut(b, c);
      room.settle(30000);
      a.record(112, 2);
      a.say(112, 2, 0);
      a.stop();
      room.settle();
      expect(c.marks.length, greaterThan(a.marks.length));
      // Reconnects through the listener first: old marks must not come back.
      room.heal(b, c);
      room.settle(15000);
      expect(c.marks, a.marks);
      expect(b.marks, a.marks);
      room.heal(a, c);
      room.settle(15000);
      expect(a.marks, hasLength(5));
      expect(c.marks, a.marks);
    });
  });

  test('a stop missed while offline frees the floor on reconnect', () {
    simulate((room) {
      room.floorSignals = false;
      final [a, b] = room.join(2);
      a.record(112, 1);
      a.say(112, 1, 0);
      room.settle();
      room.cut(a, b);
      room.settle(30000);
      a.stop();
      room.heal(a, b);
      room.settle(15000);
      expect(b.maglis.isRemoteReciting, isFalse);
      expect(b.marks, a.marks);
    });
  });

  test('a stale peer cannot bring back a reciter who stopped', () {
    simulate((room) {
      room.floorSignals = false;
      final [a, b, c] = room.join(3);
      a.record(112, 1);
      room.settle();
      room.cut(a, c);
      room.cut(b, c);
      room.settle(30000);
      a.stop();
      room.settle();
      room.heal(b, c);
      room.settle(15000);
      expect(b.maglis.isRemoteReciting, isFalse);
    });
  });

  test('an older release that comes late hides no newer one', () {
    simulate((room) {
      final [_, b] = room.join(2);
      final time = MaglisController.now();
      void hear(MaglisPacketType type, int ts) =>
          b.maglis.handlePacketForTesting(MaglisPacket(
            type: type,
            senderId: 'a',
            ts: ts,
            cursor: type == MaglisPacketType.floorClaim
                ? (surah: 112, ayah: 1, word: null)
                : null,
          ));
      hear(MaglisPacketType.floorRelease, time + 20);
      hear(MaglisPacketType.floorRelease, time + 5);
      hear(MaglisPacketType.floorClaim, time + 10);
      expect(b.maglis.isRemoteReciting, isFalse);
      hear(MaglisPacketType.floorClaim, time + 30);
      expect(b.maglis.isRemoteReciting, isTrue);
    });
  });

  test('leaving twice at once leaves once, and both wait for it', () {
    simulate((room) {
      final [a, b] = room.join(2);
      int stopped = 0, ended = 0, left = 0;
      a.maglis
        ..onBeforeSessionDisposed = () async {
          stopped++;
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
        ..onSessionEnded = () => ended++;
      for (int i = 0; i < 2; i++) {
        unawaited(a.maglis.leaveSession().then((_) => left++));
      }
      room.settle(50);
      expect((stopped, ended, left), (1, 0, 0));
      room.settle(10000);
      expect((stopped, ended, left), (1, 1, 2));
      expect(a.maglis.isLeaving, isFalse);
      expect(b.left, ['a']);
    });
  });

  test('sends one message per peer, and relays only where needed', () {
    for (final n in [2, 3, 4]) {
      simulate((room) {
        room.floorSignals = false;
        final list = room.join(n);
        list[0].record(2, 5);
        room.settle();
        expect(room.messages, n - 1, reason: '$n peers: claim');
        room.messages = 0;
        list[0].say(2, 5, 0);
        room.settle();
        expect(room.messages, n - 1, reason: '$n peers: word');
      });
    }
  });

  test('without a direct link somebody else carries the words across', () {
    simulate((room) {
      room.floorSignals = false;
      final [a, b, c] = room.join(3);
      a.record(2, 5);
      room.cut(a, c);
      room.settle(15000);
      a.say(2, 5, 0);
      room.settle(300);
      expect(c.marks, a.marks);
      expect(b.marks, a.marks);
      a.stop();
      room.settle(300);
      expect(c.maglis.isRemoteReciting, isFalse);
    });
  });

  test('a recited word costs a few bytes', () {
    simulate((room) {
      room.floorSignals = false;
      final [a, b] = room.join(2);
      room.settle(400);
      a.record(2, 282);
      room.settle();
      room.messages = room.bytes = 0;
      for (int w = 0; w < 127; w++) {
        a.say(2, 282, w);
        room.settle(18);
      }
      room.settle();
      debugPrint(
        'WIRE ${room.messages} messages, ${room.bytes} bytes, '
        '${(room.bytes / 127).toStringAsFixed(1)} bytes/word',
      );
      expect(b.marks, a.marks);
      expect(room.bytes / 127, lessThan(8));
      debugPrint(
        'WIRE snapshot of 127 words: '
        '${a.maglis.buildSnapshotForTesting().pack().length} bytes',
      );
    });
  });

  test('words said during a cut arrive after it, in order', () {
    for (final seconds in [2, 8, 30, 90]) {
      simulate((room) {
        final [a, b] = room.join(2);
        a.record(2, 282);
        a.say(2, 282, 0);
        room.settle(500);
        a.goOffline();
        for (int w = 1; w < 40; w++) {
          a.say(2, 282, w);
          room.settle(seconds * 1000 ~/ 40);
        }
        a.goOnline();
        room.settle(20000);
        expect(b.marks, a.marks, reason: '$seconds s');
        expect(b.lead, a.lead);
        expect(b.maglis.isRemoteReciting, isTrue);
      });
    }
  });

  test('both recite while cut off: the later one keeps the floor', () {
    for (final late in ['a', 'b']) {
      simulate((room) {
        final [a, b, c] = room.join(3);
        room.cut(a, b);
        room.cut(b, c);
        for (final p in [a, b, c]) {
          p.signaling.cutAll();
        }
        room.settle(30000);
        final last = late == 'a' ? a : b, first = late == 'a' ? b : a;
        first.record(112, 1);
        first.sayAyah(112, 1);
        room.settle(5000);
        last.record(113, 1);
        last.say(113, 1, 0);
        room.settle(5000);
        expect(a.maglis.isLocalReciting && b.maglis.isLocalReciting, isTrue);
        room.heal(a, b);
        room.heal(b, c);
        for (final p in [a, b, c]) {
          p.signaling.restoreAll();
        }
        for (int i = 1; i < 4; i++) {
          room.settle(5000);
          last.say(113, 1, i);
        }
        room.settle(5000);
        expect(last.maglis.isLocalReciting, isTrue, reason: late);
        expect(first.maglis.isLocalReciting, isFalse, reason: late);
        expect(first.stopped, 1);
        for (final p in [first, c]) {
          expect(p.session.activeReciterId, last.id, reason: p.id);
          expect(p.marks, last.marks, reason: '${p.id}, $late is later');
        }
        expect(
          last.marks[QuranWordId.of(112, 1)],
          correct,
          reason: 'what the other one recited meanwhile is kept',
        );
      });
    }
  });

  test('the reciter vanishing frees the floor; their words stay', () {
    simulate((room) {
      final [a, b] = room.join(2);
      a.record(112, 1);
      a.sayAyah(112, 1);
      room.settle(200);
      a.goOffline();
      room.settle(60000);
      expect(b.left, ['a']);
      expect(b.maglis.isRemoteReciting, isFalse);
      expect(b.marks, hasLength(4));
    });
  });

  test('random reciters, cuts and rejoins always end identical', () {
    int words = 0;
    final failures = <String>[];
    for (int seed = 0; seed < 60; seed++) {
      simulate(seed: seed, (room) {
        final random = room.random;
        final phones = room.join(2 + seed % 3);
        room
          ..loss = 0.15
          ..maxDelay = 1000
          ..linkDelay = 1 + random.nextInt(400);
        for (int i = 0; i < 60; i++) {
          final p = phones[random.nextInt(phones.length)];
          final q = phones[random.nextInt(phones.length)];
          switch (random.nextInt(9)) {
            case 0 || 1:
              p.record(112 + random.nextInt(2), 1 + random.nextInt(3));
            case 2 when p.maglis.isLocalReciting:
              p.stop();
            case 3:
              p.goOffline();
            case 4 || 5:
              p.goOnline(newAddress: random.nextBool());
            case 6 when p != q:
              room.cut(p, q);
            case 7 when p != q:
              room.heal(p, q);
          }
          for (final r in phones) {
            if (!r.maglis.isLocalReciting) continue;
            final (s, a) = r.ctrl.recitationCoordinate;
            final w = r.lead;
            if (a == null || a > 3 || w == null) continue;
            r.say(s, a, w, verdict: random.nextBool() ? correct : warning);
            words++;
          }
          room.settle(random.nextInt(8000));
        }
        for (final p in phones) {
          p.goOnline();
          for (final q in phones) {
            if (p != q) room.heal(p, q);
          }
        }
        room.settle(120000);
        final reciters = phones.where((p) => p.maglis.isLocalReciting);
        final source = reciters.firstOrNull ?? phones.first;
        for (final p in phones) {
          final wrong = {
            for (final id in {...p.marks.keys, ...source.marks.keys})
              if (p.marks[id] != source.marks[id])
                id: '${p.marks[id]?.name} ${p.session.marks[id]} not '
                    '${source.marks[id]?.name} ${source.session.marks[id]}',
          };
          if (wrong.isEmpty &&
              reciters.length <= 1 &&
              p.session.activeReciterId == reciters.firstOrNull?.id) {
            continue;
          }
          failures.add('seed $seed: ${p.id} follows '
              '${p.session.activeReciterId}, reciting '
              '${[for (final r in reciters) r.id]}, $wrong');
        }
      });
    }
    expect(failures, isEmpty);
    expect(words, greaterThan(1000));
  });
}
