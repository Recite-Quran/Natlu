import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:the_great_quran/maglis/maglis_network.dart';
import 'package:the_great_quran/maglis/network/maglis_config.dart';
import 'package:the_great_quran/maglis/network/maglis_relay_fleet.dart';

Future<int> _getUnusedPort() async {
  final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final port = server.port;
  await server.close();
  return port;
}

Future<MaglisJoinResult> _findRoom() {
  final fleet = MaglisRelayFleet(roomCode: '12345', localPeerId: 'a');
  addTearDown(fleet.dispose);
  return fleet.findRoom();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() => MaglisConfig.setRelaysForTesting(null));

  group('MaglisNetworkEngine.hasConnectivityResult', () {
    test('returns false for empty or [none]', () {
      expect(MaglisNetworkEngine.hasConnectivityResult(const []), isFalse);
      expect(
        MaglisNetworkEngine.hasConnectivityResult(
            const [ConnectivityResult.none]),
        isFalse,
      );
    });

    test('returns true when at least one active interface is present', () {
      expect(
        MaglisNetworkEngine.hasConnectivityResult(
            const [ConnectivityResult.wifi]),
        isTrue,
      );
      expect(
        MaglisNetworkEngine.hasConnectivityResult(
          const [ConnectivityResult.wifi, ConnectivityResult.none],
        ),
        isTrue,
      );
      expect(
        MaglisNetworkEngine.hasConnectivityResult(
          const [ConnectivityResult.none, ConnectivityResult.mobile],
        ),
        isTrue,
      );
    });
  });

  group('MaglisRelayFleet.findRoom', () {
    test('returns error (not notFound) when no relay is reachable', () async {
      final closedPort = await _getUnusedPort();
      MaglisConfig.setRelaysForTesting(['ws://127.0.0.1:$closedPort']);

      final result = await _findRoom();
      expect(result, MaglisJoinResult.error);
    });

    test('returns notFound when relay connects but no host responds', () async {
      final httpServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => httpServer.close(force: true));

      httpServer.listen((request) async {
        if (WebSocketTransformer.isUpgradeRequest(request)) {
          final ws = await WebSocketTransformer.upgrade(request);
          await ws.first;
          await ws.close();
        }
      });

      MaglisConfig.setRelaysForTesting(
          ['ws://127.0.0.1:${httpServer.port}']);

      final result = await _findRoom();
      expect(result, MaglisJoinResult.notFound);
    });
  });
}
