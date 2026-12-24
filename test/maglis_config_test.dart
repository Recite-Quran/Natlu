import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:the_great_quran/maglis/network/maglis_config.dart';

String config(int version, String relay) => jsonEncode({
      'version': version,
      'relays': ['wss://quran-maglis.recitequrankarem.workers.dev', relay],
      'iceServers': [
        {'urls': 'stun:stun.l.google.com:19302'},
      ],
    });

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  /// Downloads with [answers] by host; returns the hosts asked, in order.
  Future<List<String>> refresh(Map<String, http.Response> answers,
      {bool isUrgent = false}) async {
    final asked = <String>[];
    await http.runWithClient(
      () => MaglisConfig.refresh(isUrgent: isUrgent),
      () => MockClient((request) async {
        final host = request.url.host.split('.').reversed.skip(1).first;
        asked.add(host);
        return answers[host] ?? http.Response('', 503);
      }),
    );
    return asked;
  }

  setUp(() => SharedPreferences.setMockInitialValues({}));

  // In this order: a version, once accepted, stays for the tests after it.
  test('nothing reachable: the built-in settings stay, all three were asked',
      () async {
    final builtIn = MaglisConfig.publicRelays;
    expect(await refresh({}), ['jsdelivr', 'githubusercontent', 'workers']);
    expect(MaglisConfig.publicRelays, builtIn);
    expect(builtIn, hasLength(4));
  });

  test('an older file is ignored, and not asked for again today', () async {
    final builtIn = MaglisConfig.publicRelays;
    final old = {'jsdelivr': http.Response(config(6, 'wss://old'), 200)};
    expect(await refresh(old), ['jsdelivr']);
    expect(MaglisConfig.publicRelays, builtIn);
    expect(await refresh(old), isEmpty);
    expect(await refresh(old, isUrgent: true), ['jsdelivr']);
  });

  test('a damaged file is skipped; a newer one is used and saved', () async {
    expect(
        await refresh({
          'jsdelivr': http.Response('<html>Log in to this Wi-Fi</html>', 200),
          'githubusercontent': http.Response(config(1000, 'wss://new'), 200),
        }),
        ['jsdelivr', 'githubusercontent']);
    expect(MaglisConfig.publicRelays, ['wss://new']);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('maglis_config'), contains('wss://new'));
  });

  test('the saved file is used after a restart', () async {
    SharedPreferences.setMockInitialValues(
        {'maglis_config': config(1001, 'wss://saved')});
    await MaglisConfig.load();
    expect(MaglisConfig.publicRelays, ['wss://saved']);
  });
}
