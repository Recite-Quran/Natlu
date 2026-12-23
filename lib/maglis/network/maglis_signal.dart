import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:bip340/bip340.dart' as bip340;
import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart' hide Hmac;
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import '../../core/quran_coordinate.dart';

/// How peers find each other and set up their direct links. Carries a few
/// short messages, never voice or recitation.
abstract interface class MaglisSignaling {
  /// Set by the room before [connect].
  abstract void Function(MaglisSignal signal)? onSignal;

  /// A path to the other peers (re)opened.
  abstract void Function()? onConnected;

  /// Completes with false when nothing could be reached.
  Future<bool> connect();
  Future<void> send(
    String type, {
    String? targetId,
    Map<String, dynamic> data = const {},
  });

  /// Whether we listen on the reserve relay, for anybody the public ones
  /// cannot reach.
  bool get hasReserve;

  /// Listens there from now on. Whoever already does will notice and answer.
  void openReserve();

  /// Reopens whatever has died without telling us.
  void check();
  void networkChanged();
  void dispose();
}

class MaglisSignal {
  final String type;
  final String senderId;
  final String? targetId;
  final Map<String, dynamic> data;

  const MaglisSignal({
    required this.type,
    required this.senderId,
    this.targetId,
    required this.data,
  });

  String pack() => jsonEncode({
        't': type,
        'u': senderId,
        if (targetId != null) 'to': targetId,
        'd': data,
      });

  factory MaglisSignal.unpack(String raw) {
    final m = jsonDecode(raw) as Map<String, dynamic>;
    return MaglisSignal(
      type: (m['t'] as String?) ?? '',
      senderId: (m['u'] as String?) ?? '',
      targetId: m['to'] as String?,
      data: (m['d'] as Map<String, dynamic>?) ?? const {},
    );
  }
}

/// The time as the relays see it. They refuse messages dated more than a minute
/// back or 15 minutes ahead, and phones set by hand are often off by an hour.
abstract final class MaglisClock {
  static Duration _error = Duration.zero;

  static int get seconds => secondsAt(DateTime.now());

  /// When something happened that we noted by our own clock.
  static int secondsAt(DateTime own) =>
      own.add(_error).millisecondsSinceEpoch ~/ 1000;

  @visibleForTesting
  static void resetForTesting() => _error = Duration.zero;

  /// Reads the time from the [relay] itself. False if it did not tell.
  static Future<bool> readFrom(Uri relay) async {
    try {
      final response = await http
          .head(relay.replace(scheme: relay.scheme.replaceFirst('ws', 'http')))
          .timeout(const Duration(seconds: 4));
      _error = HttpDate.parse(response.headers['date']!)
          .difference(DateTime.now());
      return true;
    } catch (_) {
      return false;
    }
  }
}

class MaglisCrypto {
  /// Apps that cannot understand each other's packets must never meet: change
  /// this whenever they change incompatibly.
  static const String _version = 'maglis_v3';

  static final Random _rng = Random.secure();
  static final AesGcm _aes = AesGcm.with256bits();

  // Internal 256-bit application pepper to prevent public relay rainbow-table attacks on 5-digit room codes
  static const List<int> _appPepper = [
    0x51,
    0x75,
    0x72,
    0x61,
    0x6e,
    0x4d,
    0x61,
    0x67,
    0x6c,
    0x69,
    0x73,
    0x53,
    0x65,
    0x63,
    0x75,
    0x72,
    0x65,
    0x50,
    0x65,
    0x70,
    0x70,
    0x65,
    0x72,
    0x32,
    0x30,
    0x32,
    0x36,
    0x5f,
    0x76,
    0x32,
    0x21,
    0x24,
  ];

  static int get currentEpoch =>
      MaglisClock.seconds ~/ (15 * 60); // 15-minute rotation window

  static String randomHex32() {
    final bytes = List<int>.generate(32, (_) => _rng.nextInt(256));
    return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  /// Derives blinded tag using HMAC-SHA256 with 256-bit app pepper and dynamic 15-minute epoch.
  static String blindedTag(String code, {int? epoch}) {
    final ep = epoch ?? currentEpoch;
    final cleanCode = normalizeArabicDigits(code.trim());
    final hmac = Hmac(sha256, _appPepper);
    final digest = hmac.convert(utf8.encode('${_version}_${ep}_$cleanCode'));
    return digest.toString().substring(0, 32);
  }

  /// Returns current, previous, and next 15-minute epoch tags.
  static List<String> activeBlindedTags(String code) {
    final ep = currentEpoch;
    return [
      blindedTag(code, epoch: ep),
      blindedTag(code, epoch: ep - 1),
      blindedTag(code, epoch: ep + 1),
    ];
  }

  static final Map<String, SecretKey> _keyCache = {};

  static SecretKey _deriveKey(String code) {
    final trimmed = normalizeArabicDigits(code.trim());
    if (_keyCache.length > 64 && !_keyCache.containsKey(trimmed)) {
      _keyCache.remove(_keyCache.keys.first);
    }
    return _keyCache.putIfAbsent(trimmed, () {
      final hmac = Hmac(sha256, _appPepper);
      final bytes = hmac.convert(utf8.encode('${_version}_aes_$trimmed')).bytes;
      return SecretKey(bytes);
    });
  }

  /// Generates a HMAC admission token proving knowledge of the room code and peer identity
  static String admissionToken(String code, String peerId) {
    final cleanCode = normalizeArabicDigits(code.trim());
    final hmac = Hmac(sha256, _appPepper);
    final digest =
        hmac.convert(utf8.encode('${_version}_auth_${cleanCode}_$peerId'));
    return digest.toString().substring(0, 16);
  }

  /// Validates an incoming admission token in constant time
  static bool verifyAdmissionToken(String code, String peerId, String token) {
    final expected = admissionToken(code, peerId);
    if (expected.length != token.length) return false;
    int diff = 0;
    for (int i = 0; i < expected.length; i++) {
      diff |= expected.codeUnitAt(i) ^ token.codeUnitAt(i);
    }
    return diff == 0;
  }

  static Future<String> encrypt(String plain, String code) async {
    final nonce = List<int>.generate(12, (_) => _rng.nextInt(256));
    final box = await _aes.encrypt(
      utf8.encode(plain),
      secretKey: _deriveKey(code),
      nonce: nonce,
    );
    return base64Encode(box.concatenation());
  }

  static Future<String?> decrypt(String b64, String code) async {
    try {
      final raw = base64Decode(b64);
      if (raw.length < 28) return null;
      final box = SecretBox.fromConcatenation(
        raw,
        nonceLength: 12,
        macLength: 16,
      );
      final clear = await _aes.decrypt(box, secretKey: _deriveKey(code));
      return utf8.decode(clear);
    } catch (_) {
      return null;
    }
  }

  /// Returns a signed, ephemeral Nostr event. Signing is slow, so it happens
  /// off the UI thread.
  static Future<String> signNostrEvent({
    required String privateKey,
    required List<String> tags,
    required String content,
  }) =>
      compute(
          _signNostrEvent, (privateKey, tags, content, MaglisClock.seconds));

  static String _signNostrEvent((String, List<String>, String, int) input) {
    final (privateKey, tagNames, content, createdAt) = input;
    const kind = 20000;
    final publicKey = bip340.getPublicKey(privateKey);
    final tags = [
      for (final t in tagNames) ['t', t],
    ];
    final id = sha256
        .convert(utf8.encode(
            jsonEncode([0, publicKey, createdAt, kind, tags, content])))
        .toString();
    return jsonEncode([
      'EVENT',
      {
        'id': id,
        'pubkey': publicKey,
        'created_at': createdAt,
        'kind': kind,
        'tags': tags,
        'content': content,
        'sig': bip340.sign(privateKey, id, randomHex32()),
      }
    ]);
  }
}

/// Converts Eastern Arabic digits in [input] to 0-9.
String normalizeArabicDigits(String input) =>
    QuranTypography.toWesternDigits(input);

/// Formats a 5-digit room code according to locale.
String formatMaglisCode(String code, {required bool isArabic}) =>
    QuranTypography.formatDigits(code, isArabic: isArabic);
