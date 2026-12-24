import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:the_great_quran/maglis/network/maglis_config.dart';
import 'package:the_great_quran/maglis/network/maglis_relay.dart';
import 'package:the_great_quran/maglis/network/maglis_relay_fleet.dart';
import 'package:the_great_quran/maglis/network/maglis_signal.dart';

/// A small Nostr relay on this computer.
class Relay {
  final HttpServer server;
  final Set<WebSocket> clients = {};
  int connections = 0;

  /// What the phones said, other than plain pings.
  final List<String> heard = [];

  /// Repeated to whoever does not ask for new messages only, as real ones do.
  final List<Object?> _said = [];

  /// Keeps connections open but no longer answers, like a dead mobile path.
  bool frozen = false;

  /// How far its time is from ours. Like the real ones, it refuses what is
  /// older than a minute or more than 15 minutes ahead.
  Duration? clock;
  int timeRequests = 0;

  Relay._(this.server) {
    server.listen((request) async {
      if (!WebSocketTransformer.isUpgradeRequest(request)) {
        timeRequests++;
        request.response.headers.date = DateTime.now().add(clock!);
        return request.response.close();
      }
      final ws = await WebSocketTransformer.upgrade(request);
      connections++;
      clients.add(ws);
      ws.listen((frame) {
        if (frozen) return;
        if (frame == 'ping') return ws.add('pong');
        final message = jsonDecode(frame as String) as List;
        heard.add(message[0] as String);
        if (message[0] == 'REQ') {
          if ((message[2] as Map)['limit'] != 0) {
            for (final event in _said) {
              ws.add(jsonEncode(['EVENT', message[1], event]));
            }
          }
          ws.add(jsonEncode(['EOSE', message[1]]));
        }
        if (message[0] != 'EVENT') return;
        if (clock case final clock?) {
          final event = message[1] as Map;
          final age = DateTime.now().add(clock).millisecondsSinceEpoch ~/ 1000 -
              (event['created_at'] as int);
          final problem = age > 60
              ? 'invalid: ephemeral event expired'
              : age < -900
                  ? 'invalid: created_at too late'
                  : '';
          ws.add(jsonEncode(['OK', event['id'], problem.isEmpty, problem]));
          if (problem.isNotEmpty) return;
        }
        _said.add(message[1]);
        for (final other in clients) {
          other.add(jsonEncode(['EVENT', 'sub', message[1]]));
        }
      }, onDone: () => clients.remove(ws));
    });
  }

  static Future<Relay> start([int port = 0]) async {
    final relay =
        Relay._(await HttpServer.bind(InternetAddress.loopbackIPv4, port));
    addTearDown(relay.stop);
    return relay;
  }

  Future<void> stop() async {
    frozen = true;
    await server.close(force: true);
    await Future.wait([for (final ws in List.of(clients)) ws.close()]);
  }

  String get url => 'ws://127.0.0.1:${server.port}';
}

(MaglisRelayFleet, List<MaglisSignal>) join(String id) {
  final fleet = MaglisRelayFleet(roomCode: '12345', localPeerId: id);
  final received = <MaglisSignal>[];
  fleet.onSignal = received.add;
  addTearDown(fleet.dispose);
  return (fleet, received);
}

/// Waits in the room like someone who opened it.
Future<(MaglisRelayFleet, List<MaglisSignal>)> host({
  String answer = 'join_ack',
}) async {
  final (fleet, received) = join('host');
  fleet.onSignal = (signal) {
    received.add(signal);
    if (signal.type == 'join_probe') {
      fleet.send(answer, targetId: signal.senderId);
    }
  };
  fleet.openReserve();
  await fleet.connect();
  await settle();
  await fleet.send('beacon');
  await settle(200);
  return (fleet, received);
}

Future<void> settle([int ms = 500]) => Future.delayed(Duration(milliseconds: ms));

List<String> types(List<MaglisSignal> signals) => [for (final s in signals) s.type];
int open(MaglisRelayFleet fleet) =>
    fleet.publicRelays.where((r) => r.isOpen).length;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;

  tearDown(() {
    MaglisConfig.setRelaysForTesting(null);
    MaglisClock.resetForTesting();
  });

  test('arrives once over every public relay, and only at its target', () async {
    final relays = [for (int i = 0; i < 3; i++) await Relay.start()];
    final reserve = await Relay.start();
    MaglisConfig.setRelaysForTesting([for (final r in relays) r.url],
        reserve: reserve.url);
    final (a, atA) = join('a');
    final (b, atB) = join('b');
    final (c, atC) = join('c');
    expect(await a.connect() && await b.connect() && await c.connect(), isTrue);
    await settle();
    expect([for (final r in relays) r.connections], [3, 3, 3]);
    expect(reserve.connections, 0, reason: 'not needed');

    await a.send('offer', targetId: 'b', data: {'x': 1});
    await a.send('beacon');
    await settle();
    expect(types(atB), ['offer', 'beacon']);
    expect(atB.first.data['x'], 1);
    expect(types(atC), ['beacon']);
    expect(atA, isEmpty, reason: 'never hears itself');
  });

  test('a signal sent while offline goes out later, the latest only', () async {
    final relay = await Relay.start();
    final port = relay.server.port;
    MaglisConfig.setRelaysForTesting([relay.url]);
    final (a, _) = join('a');
    final (b, atB) = join('b');
    await a.connect();
    await relay.stop();
    await settle(200);
    expect(a.isConnected, isFalse);
    await a.send('offer', targetId: 'b', data: {'r': 1});
    await a.send('offer', targetId: 'b', data: {'r': 2});
    await a.send('ice_batch', targetId: 'b');

    await Relay.start(port);
    await b.connect();
    a.networkChanged();
    await settle(1500);
    expect([for (final s in atB) '${s.type} ${s.data['r']}'],
        ['offer 2', 'ice_batch null']);
  });

  test('notices a relay that died without closing, and reconnects', () async {
    final relay = await Relay.start();
    MaglisConfig.setRelaysForTesting([relay.url]);
    final (a, _) = join('a');
    await a.connect();
    await settle(200);
    a.check();
    await settle(8500);
    expect(relay.connections, 1, reason: 'a healthy relay is left alone');
    relay.frozen = true;
    a.check();
    await settle(8500);
    expect(relay.connections, 2);
    expect(open(a), 1);
  });

  test('a relay that keeps failing is tried again, less and less often',
      () async {
    final gone = await Relay.start();
    final port = gone.server.port;
    await gone.stop();
    var opened = 0;
    final relay = MaglisRelay(
      url: Uri.parse('ws://127.0.0.1:$port'),
      tags: () => ['x'],
      onOpen: (_) => opened++,
      onEvent: (_, _) {},
    );
    addTearDown(relay.close);
    expect(await relay.open(), isFalse);
    expect(relay.isPausing, isTrue);
    final back = await Relay.start(port);
    await settle(5000);
    expect((opened, relay.isOpen, back.connections), (1, true, 1));
    relay.close();
    await settle(3500);
    expect(back.connections, 1, reason: 'closed for good');
  });

  for (final (name, off) in [
    ('slow', const Duration(hours: 1)),
    ('fast', const Duration(hours: -1)),
    ('two minutes slow', const Duration(minutes: 2)),
  ]) {
    test('a phone whose clock is $name still finds the others', () async {
      final relay = await Relay.start(), reserve = await Relay.start();
      relay.clock = off;
      MaglisConfig.setRelaysForTesting([relay.url], reserve: reserve.url);
      final (a, atA) = join('a');
      final (b, atB) = join('b');
      expect(await a.connect() && await b.connect(), isTrue);
      await settle(200);
      await a.send('beacon');
      await settle(800);
      await b.send('beacon');
      await settle(800);
      await a.send('offer', targetId: 'b');
      await settle(300);
      expect(types(atA), ['beacon']);
      expect(types(atB), contains('offer'));
      expect(relay.timeRequests, lessThanOrEqualTo(2), reason: 'asked once');
      expect(reserve.connections, 0);
    });
  }

  test('a meeting that has ended is not found again', () async {
    final relay = await Relay.start(), reserve = await Relay.start();
    MaglisConfig.setRelaysForTesting([relay.url], reserve: reserve.url);
    final (gone, _) = await host();
    gone.dispose();
    await settle(200);
    final (late, _) = join('late');
    expect(await late.findRoom(), MaglisJoinResult.notFound);
  });

  test('a right clock is never checked', () async {
    final relay = await Relay.start();
    relay.clock = Duration.zero;
    MaglisConfig.setRelaysForTesting([relay.url]);
    final (a, _) = join('a');
    await a.connect();
    for (int i = 0; i < 5; i++) {
      await a.send('beacon');
    }
    await settle(300);
    expect(relay.timeRequests, 0);
  });

  test('a moment without internet does not end joining', () async {
    final relay = await Relay.start();
    final port = relay.server.port;
    MaglisConfig.setRelaysForTesting([relay.url]);
    await relay.stop();
    final (a, _) = join('a');
    final connected = a.connect();
    await settle(1000);
    await Relay.start(port);
    expect(await connected, isTrue);
  });

  group('the reserve (Cloudflare)', () {
    late Relay public, reserve;
    late String nowhere;

    setUp(() async {
      public = await Relay.start();
      reserve = await Relay.start();
      final gone = await Relay.start();
      nowhere = gone.url;
      await gone.stop();
      MaglisConfig.setRelaysForTesting([public.url], reserve: reserve.url);
    });

    test('a normal meeting costs one connection and two messages', () async {
      final (a, atA) = await host();
      final (b, atB) = join('b');
      expect(await b.findRoom(), MaglisJoinResult.success);
      b.onSignal = atB.add;
      expect(await b.connect(), isTrue);
      await b.send('beacon');
      for (final type in ['offer', 'ice_batch', 'ice_batch']) {
        await a.send(type, targetId: 'b');
        await b.send(type, targetId: 'host');
      }
      for (int i = 0; i < 20; i++) {
        await a.send('floor');
      }
      await settle();
      expect(atB, hasLength(greaterThanOrEqualTo(23)));
      expect(atA.length, greaterThanOrEqualTo(5));
      expect(reserve.connections, 1);
      expect(reserve.heard, ['REQ', 'EVENT']);
      expect(public.connections, 2, reason: 'one each, kept after looking');
    });

    test('finds a host although the public relays are blocked here', () async {
      final (a, atA) = await host();
      MaglisConfig.setRelaysForTesting([nowhere], reserve: reserve.url);
      final (b, atB) = join('b');
      expect(await b.findRoom(), MaglisJoinResult.success);
      b.onSignal = atB.add;
      await b.send('beacon');
      await settle(200);
      await a.send('offer', targetId: 'b');
      await settle(200);
      expect(types(atA), containsAllInOrder(['join_probe', 'beacon']));
      expect(types(atB), ['offer']);
    });

    test('finds a host who has nothing but the reserve', () async {
      MaglisConfig.setRelaysForTesting([nowhere], reserve: reserve.url);
      await host();
      MaglisConfig.setRelaysForTesting([public.url], reserve: reserve.url);
      final (b, _) = join('b');
      expect(await b.findRoom(), MaglisJoinResult.success);
    });

    test('hears a lonely host without Nostr once, not on every beat', () async {
      MaglisConfig.setRelaysForTesting([nowhere], reserve: reserve.url);
      final (a, _) = await host();
      for (int i = 0; i < 10; i++) {
        await a.send('beacon');
      }
      await settle();
      expect(reserve.heard, ['REQ', 'EVENT']);
    });

    test('is left again once somebody is heard publicly', () async {
      final (a, _) = await host();
      final (b, atB) = join('b');
      b.openReserve();
      await b.connect();
      await settle();
      // Goes out on both; whichever copy comes last must not matter.
      await b.send('beacon');
      await settle();
      final before = reserve.heard.length;
      await a.send('offer', targetId: 'b');
      await settle();
      expect(types(atB), ['offer']);
      expect(reserve.heard, hasLength(before));
    });

    test('a full room says so; an unknown one is not found', () async {
      await host(answer: 'join_reject');
      final (b, _) = join('b');
      expect(await b.findRoom(), MaglisJoinResult.full);
      final other = MaglisRelayFleet(roomCode: '54321', localPeerId: 'c');
      addTearDown(other.dispose);
      expect(await other.findRoom(), MaglisJoinResult.notFound);
    });

    test('its limit being used up does not matter', () async {
      MaglisConfig.setRelaysForTesting([public.url], reserve: nowhere);
      await host();
      final (b, _) = join('b');
      expect(await b.findRoom(), MaglisJoinResult.success);
    });
  });
}
