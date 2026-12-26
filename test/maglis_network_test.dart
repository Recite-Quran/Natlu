import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:the_great_quran/maglis/network/maglis_config.dart';
import 'package:the_great_quran/maglis/network/maglis_link.dart';
import 'package:the_great_quran/maglis/network/maglis_media_helper.dart';

import 'maglis_simulator.dart';

/// Expects every phone to be linked with every other one, and to be heard.
void expectWhole(Room room, {String? reason}) {
  final others = room.phones.length - 1;
  for (final phone in room.phones.values) {
    expect(phone.linked, others, reason: '${phone.id} links, $reason');
    expect(
      phone.connections.where((c) => c.isHeard).length,
      others,
      reason: '${phone.id} is heard, $reason',
    );
    expect(phone.net.participantCount, others + 1, reason: reason);
    expect(phone.net.hasTrouble, isFalse, reason: reason);
  }
}

/// Seconds until the room is whole again.
int secondsUntilWhole(Room room, {int limit = 120}) {
  for (int s = 0; s <= limit; s++) {
    if (room.phones.values.every((p) => p.linked == room.phones.length - 1)) {
      return s;
    }
    room.settle(1000);
  }
  fail('not reconnected after $limit s');
}

void main() {
  setUpAll(setUpSimulator);

  group('joining', () {
    test('four people meet, and an idle room costs no signaling', () {
      simulate((room) {
        room.join(4);
        expectWhole(room);
        room.settle(60 * 60 * 1000);
        expect(room.signals, 0);
        expectWhole(room, reason: 'an hour later');
        for (final p in room.phones.values) {
          expect(p.left, isEmpty);
          expect(p.connections, hasLength(3), reason: 'never rebuilt');
        }
      });
    });

    for (final lost in [
      'beacon',
      'reconnect_request',
      'offer',
      'answer',
      'ice_batch',
    ]) {
      test('survives losing the first "$lost" on both sides', () {
        simulate((room) {
          for (final id in ['a', 'b']) {
            var left = 2;
            room.add(id, loses: (t) => t == lost && left-- > 0);
          }
          expect(secondsUntilWhole(room), lessThanOrEqualTo(10));
          expectWhole(room);
        });
      });
    }

    test('connects over terrible signaling: 40% lost, up to 4 s late', () {
      final times = <int>[];
      for (int seed = 0; seed < 40; seed++) {
        simulate(seed: seed, (room) {
          room
            ..loss = 0.4
            ..repeats = 0.3
            ..minDelay = 100
            ..maxDelay = 4000;
          for (final id in ['a', 'b', 'c', 'd']) {
            room.add(id);
          }
          times.add(secondsUntilWhole(room));
          room.loss = 0;
          room.settle(30000);
          expectWhole(room, reason: 'seed $seed');
        });
      }
      times.sort();
      printOnFailure('$times');
      expect(times[20], lessThan(35), reason: 'typical: $times');
    });

    test('a fifth person is refused; a free place is taken', () {
      simulate((room) {
        final [a, _, _, d] = room.join(4);
        final e = room.add('e');
        room.settle(20000);
        expect(e.net.participantCount, 1);
        expect(a.net.participantCount, 4);
        d.net.dispose();
        room.phones.remove('d');
        room.settle(20000);
        expectWhole(room);
      });
    });

    test('someone who vanished gives up their place after 20 s', () {
      simulate((room) {
        final [_, _, _, d] = room.join(4);
        d.goOffline();
        room.phones.remove('d');
        room.settle(28000);
        room.add('e');
        room.settle(8000);
        expectWhole(room);
      });
    });
  });

  group('cuts', () {
    test('a short cut heals by itself, without a new connection', () {
      simulate((room) {
        final [a, b] = room.join(2);
        room.cut(a, b);
        room.settle(6500);
        room.heal(a, b);
        room.settle(3000);
        expectWhole(room);
        expect(a.left, isEmpty);
      });
    });

    for (final seconds in [15, 30, 60, 300, 1800]) {
      test('offline for $seconds s: back within 12 s, everyone hears all', () {
        simulate((room) {
          final [_, b, _] = room.join(3);
          b.goOffline();
          room.settle(seconds * 1000);
          b.goOnline();
          expect(secondsUntilWhole(room), lessThanOrEqualTo(12));
          room.settle(5000);
          expectWhole(room);
        });
      });
    }

    test('Wi-Fi to mobile data: reconnects on the new address', () {
      simulate((room) {
        final [a, _, c] = room.join(3);
        for (final phone in [c, a]) {
          phone.goOffline();
          room.settle(2000);
          phone.goOnline(newAddress: true);
          phone.net.retryConnections();
          expect(secondsUntilWhole(room), lessThanOrEqualTo(12));
          room.settle(5000);
          expectWhole(room);
        }
      });
    });

    test('all relays die: the meeting goes on, and heals once they return', () {
      simulate((room) {
        final [a, b, c] = room.join(3);
        for (final p in [a, b, c]) {
          p.signaling.cutAll();
        }
        room.settle(600000);
        expectWhole(room, reason: 'direct links need no relay');
        room.cut(a, b);
        room.settle(60000);
        room.heal(a, b);
        for (final p in [a, b, c]) {
          p.signaling.restoreAll();
        }
        expect(secondsUntilWhole(room), lessThanOrEqualTo(20));
      });
    });

    test('a connection that dies silently is noticed and rebuilt', () {
      simulate((room) {
        final [a, b] = room.join(2);
        // Still "connected", but nothing arrives any more.
        a.connections.last.channel!.onMessage = null;
        room.settle(40000);
        expectWhole(room);
        expect(b.connections.length, greaterThan(1));
      });
    });

    test('one side losing its connection rebuilds both', () {
      for (final victim in ['a', 'b']) {
        simulate((room) {
          room.join(2);
          room.phones[victim]!.connections.last.close();
          expect(secondsUntilWhole(room), lessThanOrEqualTo(12));
          room.settle(3000);
          expectWhole(room, reason: victim);
        });
      }
    });

    test('a room split in two halves becomes one again', () {
      simulate((room) {
        final [a, b, c, d] = room.join(4);
        for (final x in [a, b]) {
          for (final y in [c, d]) {
            room.cut(x, y);
          }
          x.signaling.cutAll();
        }
        room.settle(120000);
        expect(a.net.participantCount, 2);
        for (final x in [a, b]) {
          for (final y in [c, d]) {
            room.heal(x, y);
          }
          x.signaling.restoreAll();
        }
        expect(secondsUntilWhole(room), lessThanOrEqualTo(15));
        expectWhole(room);
      });
    });

    test('unreachable directly: still a participant, and the app is told', () {
      simulate((room) {
        final [a, b, c] = room.join(3);
        room.cut(a, b);
        room.settle(120000);
        expect(a.net.hasTrouble, isTrue);
        expect(a.left, isEmpty, reason: 'still heard of through signaling');
        expect(c.net.hasTrouble, isFalse);
        room.heal(a, b);
        room.settle(20000);
        expect(a.net.hasTrouble, isFalse, reason: 'the notice goes away');
        expectWhole(room);
      });
    });

    test('a clock set back on one side does not lock it out', () {
      simulate((room) {
        final [a, _] = room.join(2);
        // The other side has already seen a much higher connection number.
        final future = DateTime.now().millisecondsSinceEpoch + 86400000;
        room.signalTo(
          'b',
          from: 'a',
          type: 'offer',
          data: {'s': future, 'r': 1, 'new': true, 'sdp': 'broken'},
        );
        room.settle(60000);
        expectWhole(room);
        expect(a.left, isEmpty);
      });
    });

    test('a late repeated request does not disturb a working link', () {
      simulate((room) {
        final [a, b] = room.join(2);
        b.connections.last.close();
        room.settle(15000);
        expectWhole(room);
        final count = a.connections.length;
        room.signalTo(
          'a',
          from: 'b',
          type: 'reconnect_request',
          data: {'s': 5, 'lost': true},
        );
        room.settle(10000);
        expect(a.connections, hasLength(count));
        expectWhole(room);
      });
    });

    test('random cuts for ten minutes always end with a whole room', () {
      for (int seed = 0; seed < 40; seed++) {
        simulate(seed: seed, (room) {
          final phones = room.join(2 + seed % 3);
          room
            ..loss = 0.2
            ..repeats = 0.2
            ..maxDelay = 1500;
          for (int i = 0; i < 40; i++) {
            final p = phones[room.random.nextInt(phones.length)];
            final q = phones[room.random.nextInt(phones.length)];
            switch (room.random.nextInt(6)) {
              case 0:
                p.goOffline();
              case 1 || 2:
                p.goOnline(newAddress: room.random.nextBool());
              case 3 when p != q:
                room.cut(p, q);
              case 4 when p != q:
                room.heal(p, q);
              case 5:
                if (p.connections.isNotEmpty) p.connections.last.close();
            }
            room.settle(room.random.nextInt(30000));
          }
          for (final p in phones) {
            p.goOnline();
            for (final q in phones) {
              if (p != q) room.heal(p, q);
            }
          }
          room.settle(90000);
          expectWhole(room, reason: 'seed $seed');
        });
      }
    });
  });

  group('the reserve relay (Cloudflare)', () {
    int opens(Room room) =>
        room.phones.values.fold(0, (n, p) => n + p.signaling.reserveOpens);
    int spoken(Room room) =>
        room.phones.values.fold(0, (n, p) => n + p.signaling.reserveMessages);

    /// One person waits; [others] join a little later.
    List<Phone> meet(Room room, int others, {bool Function(int)? isBlocked}) {
      final host = room.add('m');
      host.signaling.openReserve();
      room.settle(60000);
      final list = [host];
      for (int i = 0; i < others; i++) {
        final phone = Phone(room, ['x', 'c', 'q'][i]);
        room.phones[phone.id] = phone;
        phone.signaling.blocked = isBlocked?.call(i) ?? false;
        phone.net.start();
        list.add(phone);
        room.settle(6000);
      }
      return list;
    }

    test('an hour with four people and many takes: one silent listener', () {
      simulate((room) {
        final phones = meet(room, 3);
        for (int i = 0; i < 60; i++) {
          phones[i % 4].record(112, 1 + i % 3);
          room.settle(50000);
          phones[i % 4].stop();
          room.settle(10000);
        }
        expectWhole(room);
        expect(opens(room), 1);
        expect(spoken(room), 1, reason: 'the first announcement');
      });
    });

    test('lets in somebody whose network blocks every public relay', () {
      simulate((room) {
        final phones = meet(room, 2, isBlocked: (i) => i == 1);
        expectWhole(room, reason: 'at once, introduced by the host');
        room.add('q');
        room.settle(6000);
        expectWhole(room);
        expect([for (final p in phones) p.signaling.hasReserve],
            [true, false, true],
            reason: 'nobody else needs it');
        expect(opens(room), 2);
        final cost = spoken(room);
        printOnFailure('$cost messages');
        expect(cost, lessThan(25));
        room.settle(3600000);
        expect(spoken(room), lessThanOrEqualTo(cost + 1),
            reason: 'silent again once everyone is linked');
      });
    });

    test('waiting alone without Nostr is nearly free, and still found', () {
      simulate((room) {
        final host = Phone(room, 'm');
        room.phones['m'] = host;
        host.signaling
          ..blocked = true
          ..openReserve();
        host.net.start();
        room.settle(3600000);
        expect(opens(room), 1);
        expect(spoken(room), lessThanOrEqualTo(13), reason: 'in an hour');
        final guest = Phone(room, 'x');
        room.phones['x'] = guest;
        guest.signaling.openReserve();
        guest.net.start();
        expect(secondsUntilWhole(room), lessThanOrEqualTo(10));
      });
    });

    test('somebody else listens when the first one leaves', () {
      simulate((room) {
        final [host, x, c, q] = meet(room, 3);
        host.net.dispose();
        room.phones.remove('m');
        room.settle(20000);
        expect([x, c, q].map((p) => p.signaling.hasReserve),
            [false, true, false],
            reason: 'the lowest ID, and only that one');
        final late = Phone(room, 'z');
        room.phones['z'] = late;
        late.signaling.blocked = true;
        late.net.start();
        room.settle(30000);
        expectWhole(room);
      });
    });

    test('cuts and rejoins do not run up the cost', () {
      simulate((room) {
        final phones = meet(room, 3);
        for (int i = 0; i < 30; i++) {
          final p = phones[1 + i % 3];
          p.goOffline();
          room.settle(8000 + 1000 * (i % 5));
          p.goOnline(newAddress: i.isEven);
          room.settle(60000);
        }
        expectWhole(room);
        expect(opens(room), 1);
        expect(spoken(room), 1, reason: 'the first announcement');
      });
    });

    test('with no relay left, a dead link is rebuilt through the others', () {
      simulate((room) {
        final [_, x, _, _] = meet(room, 3);
        for (final p in room.phones.values) {
          p.signaling.cutAll();
        }
        x.connections.last.close();
        room.settle(1000);
        expect(room.phones.values.any((p) => p.linked < 3), isTrue);
        expect(secondsUntilWhole(room), lessThanOrEqualTo(30));
        expectWhole(room);
      });
    });

    test('a working meeting survives losing the public relays', () {
      simulate((room) {
        final phones = meet(room, 2);
        for (final p in phones) {
          p.signaling.blocked = true;
        }
        room.cut(phones[0], phones[1]);
        room.settle(35000);
        room.heal(phones[0], phones[1]);
        phones[1].signaling.openReserve();
        expect(secondsUntilWhole(room), lessThanOrEqualTo(20));
      });
    });
  });

  group('voice', () {
    test('a microphone allowed only later is heard by everyone', () {
      simulate((room) {
        Room.microphoneWorks = false;
        final [a, b, c] = room.join(3);
        expect(a.connections.any((x) => x.isHeard), isFalse);
        Room.microphoneWorks = true;
        for (final p in [a, b, c]) {
          p.net.setMicMuted(false);
          room.settle(3000);
        }
        expectWhole(room);
      });
    });

    test('a microphone that does not answer holds up nobody', () {
      simulate((room) {
        final gate = Room.microphoneGate = Completer<void>();
        room
          ..add('a')
          ..add('b');
        room.settle(15000);
        expect([for (final p in room.phones.values) p.linked], [1, 1]);
        gate.complete();
        room.settle(5000);
        expectWhole(room);
      });
    });

    test('a closed browser tab is gone at once', () {
      simulate((room) {
        final [a, b] = room.join(2);
        a.maglis.sayGoodbye();
        room.settle(500);
        expect(b.net.participantCount, 1);
      });
    });

    test('leaving ends although the device never answers', () {
      simulate((room) {
        final [a, b] = room.join(2);
        a.maglis.onBeforeSessionDisposed = () => Completer<void>().future;
        a.maglis.leaveSession();
        room.settle(1000);
        expect(a.maglis.isLeaving, isTrue);
        room.settle(9000);
        expect((a.maglis.isLeaving, a.maglis.inSession), (false, false));
        expect(b.net.participantCount, 1);
        room.phones.remove('a');
      });
    });

    test('only addresses nobody can reach are left out', () {
      String at(String address, [String more = 'host']) =>
          'candidate:1 1 udp 41885439 $address 53211 typ $more';
      for (final good in [
        at('203.0.113.7', 'relay raddr 0.0.0.0 rport 0'),
        at('203.0.113.7', 'srflx raddr 127.0.0.1 rport 9'),
        at('192.168.1.7'),
        at('2001:4860:4860::1'),
        at('5f0c1e2a.local'),
      ]) {
        expect(MaglisMediaHelper.isValidCandidate(good), isTrue, reason: good);
      }
      for (final bad in [
        null,
        '',
        at('127.0.0.1'),
        at('0.0.0.0'),
        at('::1'),
        at('fe80::1'),
        at('169.254.3.4'),
      ]) {
        expect(MaglisMediaHelper.isValidCandidate(bad), isFalse, reason: bad);
      }
    });

    test('bitrate drops on a bad path and returns on a good one', () {
      final rate = MaglisVoiceRate();
      expect(rate.of(MaglisVoiceRate.reciter), 64000);
      rate.measure(loss: 0.05, roundTrip: 0.1);
      expect(rate.of(64000), 64000, reason: 'Opus repairs this much itself');
      rate.measure(loss: 0.2, roundTrip: 0.1);
      expect(rate.of(64000), 32000);
      rate.measure(loss: 0, roundTrip: 1.5);
      expect(rate.of(64000), 16000, reason: 'packets are queueing up');
      expect(rate.of(24000), 12000);
      for (int i = 0; i < 8; i++) {
        rate.measure(loss: 0, roundTrip: 0.1);
      }
      expect(rate.of(64000), 64000);
    });
  });

  test('never hands WebRTC more ICE servers than Windows has room for', () {
    final config = MaglisConfig.rtc;
    final servers = config['iceServers'] as List;
    expect(servers.length, lessThanOrEqualTo(8));
    expect(
      servers.where((s) => '${s['urls']}'.startsWith('turn')),
      hasLength(6),
    );
  });

  test('the published configuration is the built-in one', () {
    final file = jsonDecode(
        File('maglis_relay/maglis_config.json').readAsStringSync()) as Map;
    expect(file['iceServers'], MaglisConfig.rtc['iceServers']);
    expect(file['relays'],
        [...MaglisConfig.publicRelays, MaglisConfig.reserveRelay]);
  });
}
