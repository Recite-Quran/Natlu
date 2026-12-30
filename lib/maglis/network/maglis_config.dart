import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

/// Dynamic Maglis configuration (relays and WebRTC ICE servers). Built in, and
/// replaceable without an app update by editing
/// `maglis_relay/maglis_config.json`.
abstract final class MaglisConfig {
  static const Map<String, dynamic> _builtIn = {
    'version': 10,
    'relays': [
      'wss://relay.primal.net',
      'wss://nostr.mom',
      'wss://relay.snort.social',
      'wss://purplerelay.com',
      'wss://quran-maglis.recitequrankarem.workers.dev',
    ],
    'iceServers': [
      {'urls': 'stun:stun.l.google.com:19302'},
      {'urls': 'stun:stun.cloudflare.com:3478'},
      {
        'urls': 'turn:global.relay.metered.ca:80',
        'username': '44f9116bb80fac8c92b6bd6c',
        'credential': 'YunizT++uS0H1GRg',
      },
      {
        'urls': 'turn:global.relay.metered.ca:80?transport=tcp',
        'username': '44f9116bb80fac8c92b6bd6c',
        'credential': 'YunizT++uS0H1GRg',
      },
      {
        'urls': 'turn:global.relay.metered.ca:443',
        'username': '44f9116bb80fac8c92b6bd6c',
        'credential': 'YunizT++uS0H1GRg',
      },
      {
        'urls': 'turns:global.relay.metered.ca:443?transport=tcp',
        'username': '44f9116bb80fac8c92b6bd6c',
        'credential': 'YunizT++uS0H1GRg',
      },
      {
        'urls': 'turn:free.expressturn.com:3478',
        'username': '000000002109057653',
        'credential': 'mtGI2hInpxcwhvd4+cP1mdqXcSo=',
      },
      {
        'urls': 'turn:free.expressturn.com:3478?transport=tcp',
        'username': '000000002109057653',
        'credential': 'mtGI2hInpxcwhvd4+cP1mdqXcSo=',
      },
    ],
  };

  /// Tried in this order: GitHub first, so that Cloudflare is not asked at all.
  static const List<String> _sources = [
    'https://cdn.jsdelivr.net/gh/Recite-Quran/Natlu@quran/maglis_relay/maglis_config.json',
    'https://raw.githubusercontent.com/Recite-Quran/Natlu/quran/maglis_relay/maglis_config.json',
    'https://quran-maglis.recitequrankarem.workers.dev/config',
  ];
  static const String _savedKey = 'maglis_config';
  static const String _savedAtKey = 'maglis_config_saved_at';

  static Map<String, dynamic> _current = _builtIn;
  static Future<void>? _loading;
  static bool _refreshing = false;

  static bool _isReserve(String url) => url.contains('workers.dev');
  static List<String> get _relays => (_current['relays'] as List).cast();

  /// Free Nostr relays. Every phone uses all of them, so any two always share
  /// one; more than four would only cost data.
  static List<String> get publicRelays =>
      _testPublic ?? _relays.where((r) => !_isReserve(r)).take(4).toList();

  /// Our own relay on Cloudflare.
  static String get reserveRelay =>
      _testReserve ??
      _relays.firstWhere(
        _isReserve,
        orElse: () => (_builtIn['relays'] as List)
            .cast<String>()
            .firstWhere(_isReserve),
      );

  static List<String>? _testPublic;
  static String? _testReserve;

  @visibleForTesting
  static void setRelaysForTesting(List<String>? public, {String? reserve}) {
    _testPublic = public;
    _testReserve = reserve ?? (public == null ? null : 'ws://127.0.0.1:1');
  }

  static Map<String, dynamic> get rtc {
    final servers = _current['iceServers'] as List;
    bool isStun(dynamic s) => '${s['urls']}'.startsWith('stun:');
    return {
      // Two STUN servers find our address as well as five do. The Windows
      // WebRTC library has room for eight servers and crashes on a ninth.
      'iceServers': [
        ...servers.where(isStun).take(2),
        ...servers.where((s) => !isStun(s)).take(6),
      ],
      'iceTransportPolicy': 'all',
      'sdpSemantics': 'unified-plan',
      'bundlePolicy': 'max-bundle',
      'rtcpMuxPolicy': 'require',
      'iceCandidatePoolSize': 2,
      // Also look for a path on networks that appear during the meeting.
      'continualGatheringPolicy': 'gather_continually',
    };
  }

  @visibleForTesting
  static void forgetForTesting() => _loading = null;

  @visibleForTesting
  static void resetForTesting() {
    _current = _builtIn;
    _loading = null;
    _refreshing = false;
  }

  /// Reads what the last [refresh] saved.
  static Future<void> load() => _loading ??= () async {
        try {
          final saved =
              (await SharedPreferences.getInstance()).getString(_savedKey);
          if (saved != null) _apply(saved);
        } catch (_) {} // The built-in one works too.
      }();

  /// Downloads the latest version for the next meeting, once a day at most
  /// unless [isUrgent].
  static Future<void> refresh({bool isUrgent = false}) async {
    if (_refreshing) return;
    _refreshing = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final now = DateTime.now().millisecondsSinceEpoch;
      final age = now - (prefs.getInt(_savedAtKey) ?? 0);
      if (!isUrgent && age >= 0 && age < Duration.millisecondsPerDay) return;
      for (final source in _sources) {
        try {
          final response = await http
              .get(Uri.parse(source))
              .timeout(const Duration(milliseconds: 2500));
          if (response.statusCode != 200) continue;
          if (_apply(response.body)) {
            await prefs.setString(_savedKey, response.body);
          }
          await prefs.setInt(_savedAtKey, now);
          return;
        } catch (_) {} // Unreachable or damaged: try the next one.
      }
    } catch (_) {
    } finally {
      _refreshing = false;
    }
  }

  /// False for anything older than we have, or unusable.
  static bool _apply(String json) {
    final config = jsonDecode(json);
    if (config is! Map<String, dynamic>) return false;
    final relays = config['relays'], servers = config['iceServers'];
    final version = config['version'];
    if (version is! int ||
        version < (_current['version'] as int) ||
        relays is! List ||
        relays.length < 2 ||
        relays.any((r) => r is! String || !r.startsWith('wss://')) ||
        servers is! List ||
        servers.isEmpty) {
      return false;
    }
    _current = config;
    return true;
  }
}
