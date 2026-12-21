import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';
import 'package:audio_session/audio_session.dart';
import 'package:bip340/bip340.dart' as bip340;
import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart' hide Hmac;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:quran_tarteel/quran_tarteel.dart' as rq;
import '../core/app_state.dart';

enum MaglisPacketType {
  snapshot,
  recitationUpdate,
  floorClaim,
  floorRelease,
  ping,
  pong,
}

class MaglisPacket {
  final MaglisPacketType type;
  final int seq;
  final String senderId;
  final int page;
  final int surah;
  final int ayah;
  final int? activeWord;
  final List<int> greenWords;
  final List<int> yellowWords;
  final List<int> redWords;
  final String? activeReciterId;
  final Map<String, int>? cumulative;
  final Map<String, List<Map<String, dynamic>>>? errors;
  final int ts;

  const MaglisPacket({
    required this.type,
    required this.seq,
    required this.senderId,
    required this.page,
    required this.surah,
    required this.ayah,
    this.activeWord,
    this.greenWords = const [],
    this.yellowWords = const [],
    this.redWords = const [],
    this.activeReciterId,
    this.cumulative,
    this.errors,
    required this.ts,
  });

  String pack() {
    final map = <String, dynamic>{
      't': type.index,
      'q': seq,
      'u': senderId,
      'p': page,
      's': surah,
      'a': ayah,
      'm': ts,
    };
    if (activeWord != null) map['w'] = activeWord;
    if (greenWords.isNotEmpty) map['g'] = greenWords;
    if (yellowWords.isNotEmpty) map['y'] = yellowWords;
    if (redWords.isNotEmpty) map['r'] = redWords;
    if (activeReciterId != null) map['c'] = activeReciterId;
    if (cumulative != null && cumulative!.isNotEmpty) map['k'] = cumulative;
    if (errors != null && errors!.isNotEmpty) map['e'] = errors;
    return jsonEncode(map);
  }

  factory MaglisPacket.unpack(String raw) {
    final m = jsonDecode(raw) as Map<String, dynamic>;
    final tIdx = (m['t'] as int?) ?? 0;

    final clampedSurah = QuranMetadata.clampSurah((m['s'] as int?) ?? 1);
    final maxAyah = QuranMetadata.getAyahCount(clampedSurah).clamp(1, 286);

    return MaglisPacket(
      type: MaglisPacketType
          .values[tIdx.clamp(0, MaglisPacketType.values.length - 1)],
      seq: (m['q'] as int?) ?? 0,
      senderId: (m['u'] as String?) ?? '',
      page: QuranMetadata.clampPage((m['p'] as int?) ?? 1),
      surah: clampedSurah,
      ayah: ((m['a'] as int?) ?? 1).clamp(1, maxAyah),
      activeWord: m['w'] as int?,
      greenWords:
          (m['g'] as List<dynamic>?)?.map((e) => e as int).toList() ?? const [],
      yellowWords:
          (m['y'] as List<dynamic>?)?.map((e) => e as int).toList() ?? const [],
      redWords:
          (m['r'] as List<dynamic>?)?.map((e) => e as int).toList() ?? const [],
      activeReciterId: m['c'] as String?,
      cumulative: (m['k'] as Map<String, dynamic>?)?.map(
        (k, v) => MapEntry(k, v as int),
      ),
      errors: (m['e'] as Map<String, dynamic>?)?.map(
        (k, v) => MapEntry(
          k,
          (v as List<dynamic>)
              .map((e) => Map<String, dynamic>.from(e as Map))
              .toList(),
        ),
      ),
      ts: (m['m'] as int?) ?? DateTime.now().millisecondsSinceEpoch,
    );
  }

  Uint8List packBinary() => MaglisBinaryPacker.pack(this);

  static MaglisPacket? unpackBinary(Uint8List bytes) =>
      MaglisBinaryPacker.unpack(bytes);

  /// Ultra-compact structured error map for minimum bandwidth over WebRTC.
  /// Preserves exact Tajweed rule identity, subtype, and measured durations
  /// without client-side guessing.
  static Map<String, dynamic> compactErrorMap(rq.ReciterError e) {
    final map = <String, dynamic>{
      'errorType': e.errorType.index,
      'speechErrorType': e.speechErrorType.index,
      'expectedPh': e.expectedPh,
      'predictedPh': e.predictedPh,
    };
    if (e.durationStatus != null) {
      map['durationStatus'] = e.durationStatus!.index;
    }
    final rule = e.expectedRule;
    if (rule != null) {
      map['ruleId'] = rule.ruleId;
      map['goldenLen'] = rule.goldenLen;
      if (rule is rq.MushaddadGhunnahRule) {
        map['ghunnaExpected'] = rule.ghunnaExpected;
      } else if (rule is rq.QalqalahRule) {
        map['qalqalahLevel'] = rule.level;
      }
    }
    if (e.expectedDuration != null) {
      map['expectedDuration'] = e.expectedDuration;
    }
    if (e.actualDuration != null) {
      map['actualDuration'] = e.actualDuration;
    }
    return map;
  }

  /// Deserializes a [rq.ReciterError] from the compact wire payload and
  /// hydrates duration status for [speed] when timing bounds are present.
  static rq.ReciterError decodeError(
    Map<dynamic, dynamic> raw, {
    rq.RecitationSpeed speed = rq.RecitationSpeed.normal,
  }) {
    final int tIdx = (raw['errorType'] ?? raw['t'] ?? 0) as int;
    final int sIdx = (raw['speechErrorType'] ?? raw['s'] ?? 2) as int;
    final int? dIdx = (raw['durationStatus'] ?? raw['d']) as int?;
    final String expectedPh = (raw['expectedPh'] ?? raw['e'] ?? '') as String;
    final String predictedPh =
        (raw['predictedPh'] ?? raw['p'] ?? '') as String;
    final int? ruleId = raw['ruleId'] as int?;
    final num? goldenLen = raw['goldenLen'] as num?;
    final int? ghunnaExpected = raw['ghunnaExpected'] as int?;
    final int? qalqalahLevel = raw['qalqalahLevel'] as int?;
    final double? expectedDuration =
        (raw['expectedDuration'] as num?)?.toDouble();
    final double? actualDuration = (raw['actualDuration'] as num?)?.toDouble();

    final rq.TajweedRule? expectedRule = (ruleId != null && ruleId > 0)
        ? rq.TajweedRuleFactory.instantiateFromId(
            ruleId,
            goldenLen ?? 2,
            speed,
            ghunnaExpected ?? 0,
            qalqalahLevel ?? 0,
          )
        : null;

    final rq.ErrorCategory category = rq.ErrorCategory
        .values[tIdx.clamp(0, rq.ErrorCategory.values.length - 1)];
    final rq.TajweedDurationStatus? durationStatus = dIdx != null
        ? rq.TajweedDurationStatus
            .values[dIdx.clamp(0, rq.TajweedDurationStatus.values.length - 1)]
        : (category == rq.ErrorCategory.tajweed &&
                expectedRule != null &&
                actualDuration != null
            ? expectedRule.checkDurationStatus(actualDuration, speed)
            : null);

    return rq.ReciterError(
      errorType: category,
      speechErrorType: rq.SpeechErrorType
          .values[sIdx.clamp(0, rq.SpeechErrorType.values.length - 1)],
      durationStatus: durationStatus,
      expectedPh: expectedPh,
      predictedPh: predictedPh,
      expectedRule: expectedRule,
      expectedDuration: expectedDuration,
      actualDuration: actualDuration,
    );
  }

  /// Serializes active errors per word into radix-16 keyed map.
  static Map<String, List<Map<String, dynamic>>>? serializeErrors(
    int surah,
    int ayah,
    Map<int, List<rq.ReciterError>>? errors,
  ) {
    if (errors == null || errors.isEmpty) return null;
    final map = <String, List<Map<String, dynamic>>>{};
    for (final entry in errors.entries) {
      if (entry.value.isEmpty) continue;
      final key = rq.QuranCoordinate.packWordKey(surah, ayah, entry.key);
      map[key.toRadixString(16)] =
          entry.value.map((e) => compactErrorMap(e)).toList();
    }
    return map.isNotEmpty ? map : null;
  }
}

/// High-efficiency binary serialization inspired by PeerRTC Packer.
/// Achieves >60% payload reduction compared to JSON over WebRTC DataChannel.
/// Uses platform-safe arithmetic division/multiplication for varints so 41-bit+
/// epoch millisecond timestamps never suffer 32-bit bitwise truncation on Flutter Web.
class MaglisBinaryPacker {
  static const int magic = 0x51; // 'Q'
  static const int version = 0x01;

  static void writeVarint(BytesBuilder builder, int value) {
    if (value <= 0) {
      builder.addByte(0);
      return;
    }
    int v = value;
    while (v >= 0x80) {
      builder.addByte((v % 128) | 0x80);
      v ~/= 128;
    }
    builder.addByte(v % 128);
  }

  static List<int> encodeVarint(int value) {
    if (value <= 0) {
      return const [0];
    }
    final bytes = <int>[];
    int v = value;
    while (v >= 0x80) {
      bytes.add((v % 128) | 0x80);
      v ~/= 128;
    }
    bytes.add(v % 128);
    return bytes;
  }

  static (int, int) decodeVarint(Uint8List bytes, int offset) {
    int result = 0;
    int multiplier = 1;
    int bytesRead = 0;

    while (offset + bytesRead < bytes.length) {
      final int byte = bytes[offset + bytesRead];
      result += (byte & 0x7F) * multiplier;
      bytesRead++;
      if ((byte & 0x80) == 0 || bytesRead >= 9) break;
      multiplier *= 128;
    }
    return (result, bytesRead);
  }

  static Uint8List pack(MaglisPacket packet) {
    final builder = BytesBuilder(copy: false);
    builder.addByte(magic);
    builder.addByte(version);
    builder.addByte(packet.type.index);
    writeVarint(builder, packet.seq);

    final senderBytes = utf8.encode(packet.senderId);
    writeVarint(builder, senderBytes.length);
    builder.add(senderBytes);

    writeVarint(builder, packet.page);
    writeVarint(builder, packet.surah);
    writeVarint(builder, packet.ayah);

    int flags = 0;
    if (packet.activeWord != null) flags |= (1 << 0);
    if (packet.activeReciterId != null) {
      flags |= (1 << 1);
      if (packet.activeReciterId == packet.senderId) {
        flags |= (1 << 2);
      }
    }
    if (packet.greenWords.isNotEmpty) flags |= (1 << 3);
    if (packet.yellowWords.isNotEmpty) flags |= (1 << 4);
    if (packet.redWords.isNotEmpty) flags |= (1 << 5);
    if (packet.cumulative != null && packet.cumulative!.isNotEmpty) {
      flags |= (1 << 6);
    }
    if (packet.errors != null && packet.errors!.isNotEmpty) {
      flags |= (1 << 7);
    }

    builder.addByte(flags);

    if (packet.activeWord != null) {
      writeVarint(builder, packet.activeWord!);
    }

    if (packet.greenWords.isNotEmpty) {
      writeVarint(builder, packet.greenWords.length);
      for (final w in packet.greenWords) {
        writeVarint(builder, w);
      }
    }

    if (packet.yellowWords.isNotEmpty) {
      writeVarint(builder, packet.yellowWords.length);
      for (final w in packet.yellowWords) {
        writeVarint(builder, w);
      }
    }

    if (packet.redWords.isNotEmpty) {
      writeVarint(builder, packet.redWords.length);
      for (final w in packet.redWords) {
        writeVarint(builder, w);
      }
    }

    if (packet.activeReciterId != null &&
        packet.activeReciterId != packet.senderId) {
      final reciterBytes = utf8.encode(packet.activeReciterId!);
      writeVarint(builder, reciterBytes.length);
      builder.add(reciterBytes);
    }

    final cumulative = packet.cumulative;
    if (cumulative != null && cumulative.isNotEmpty) {
      writeVarint(builder, cumulative.length);
      for (final entry in cumulative.entries) {
        final kBytes = utf8.encode(entry.key);
        writeVarint(builder, kBytes.length);
        builder.add(kBytes);
        writeVarint(builder, entry.value);
      }
    }

    if (packet.errors != null && packet.errors!.isNotEmpty) {
      final errBytes = utf8.encode(jsonEncode(packet.errors));
      writeVarint(builder, errBytes.length);
      builder.add(errBytes);
    }

    writeVarint(builder, packet.ts);

    return builder.takeBytes();
  }

  static MaglisPacket? unpack(Uint8List bytes) {
    if (bytes.length < 3) return null;
    if (bytes[0] != magic || bytes[1] != version) return null;

    try {
      int offset = 2;
      if (offset >= bytes.length) return null;
      final typeIdx = bytes[offset++];
      final type = MaglisPacketType
          .values[typeIdx.clamp(0, MaglisPacketType.values.length - 1)];

      var (seq, read) = decodeVarint(bytes, offset);
      offset += read;

      var (senderLen, readLen) = decodeVarint(bytes, offset);
      offset += readLen;
      if (senderLen < 0 || offset + senderLen > bytes.length) return null;
      final senderId = utf8.decode(bytes.sublist(offset, offset + senderLen));
      offset += senderLen;

      var (page, readPage) = decodeVarint(bytes, offset);
      offset += readPage;

      var (surah, readSurah) = decodeVarint(bytes, offset);
      offset += readSurah;

      var (ayah, readAyah) = decodeVarint(bytes, offset);
      offset += readAyah;

      if (offset >= bytes.length) return null;
      final flags = bytes[offset++];

      int? activeWord;
      if ((flags & (1 << 0)) != 0) {
        if (offset >= bytes.length) return null;
        var (w, r) = decodeVarint(bytes, offset);
        offset += r;
        activeWord = w;
      }

      List<int> greenWords = const [];
      if ((flags & (1 << 3)) != 0) {
        var (count, r) = decodeVarint(bytes, offset);
        offset += r;
        if (count < 0 || count > 1024) return null;
        final list = <int>[];
        for (int i = 0; i < count; i++) {
          if (offset >= bytes.length) return null;
          var (val, rVal) = decodeVarint(bytes, offset);
          offset += rVal;
          list.add(val);
        }
        greenWords = list;
      }

      List<int> yellowWords = const [];
      if ((flags & (1 << 4)) != 0) {
        var (count, r) = decodeVarint(bytes, offset);
        offset += r;
        if (count < 0 || count > 1024) return null;
        final list = <int>[];
        for (int i = 0; i < count; i++) {
          if (offset >= bytes.length) return null;
          var (val, rVal) = decodeVarint(bytes, offset);
          offset += rVal;
          list.add(val);
        }
        yellowWords = list;
      }

      List<int> redWords = const [];
      if ((flags & (1 << 5)) != 0) {
        var (count, r) = decodeVarint(bytes, offset);
        offset += r;
        if (count < 0 || count > 1024) return null;
        final list = <int>[];
        for (int i = 0; i < count; i++) {
          if (offset >= bytes.length) return null;
          var (val, rVal) = decodeVarint(bytes, offset);
          offset += rVal;
          list.add(val);
        }
        redWords = list;
      }

      String? activeReciterId;
      if ((flags & (1 << 1)) != 0) {
        if ((flags & (1 << 2)) != 0) {
          activeReciterId = senderId;
        } else {
          var (rLen, rR) = decodeVarint(bytes, offset);
          offset += rR;
          if (rLen < 0 || offset + rLen > bytes.length) return null;
          activeReciterId = utf8.decode(bytes.sublist(offset, offset + rLen));
          offset += rLen;
        }
      }

      Map<String, int>? cumulative;
      if ((flags & (1 << 6)) != 0) {
        var (count, r) = decodeVarint(bytes, offset);
        offset += r;
        if (count < 0 || count > 100000) return null;
        final map = <String, int>{};
        for (int i = 0; i < count; i++) {
          if (offset >= bytes.length) return null;
          var (kLen, rK) = decodeVarint(bytes, offset);
          offset += rK;
          if (kLen < 0 || offset + kLen > bytes.length) return null;
          final k = utf8.decode(bytes.sublist(offset, offset + kLen));
          offset += kLen;
          if (offset >= bytes.length) return null;
          var (v, rV) = decodeVarint(bytes, offset);
          offset += rV;
          map[k] = v;
        }
        cumulative = map;
      }

      Map<String, List<Map<String, dynamic>>>? errors;
      if ((flags & (1 << 7)) != 0) {
        var (eLen, rE) = decodeVarint(bytes, offset);
        offset += rE;
        if (eLen < 0 || offset + eLen > bytes.length) return null;
        final rawErr = utf8.decode(bytes.sublist(offset, offset + eLen));
        offset += eLen;
        final decoded = jsonDecode(rawErr) as Map<String, dynamic>;
        errors = decoded.map((k, v) => MapEntry(
              k,
              (v as List<dynamic>)
                  .map((e) => Map<String, dynamic>.from(e as Map))
                  .toList(),
            ));
      }

      int ts = 0;
      if (offset < bytes.length) {
        var (tVal, rT) = decodeVarint(bytes, offset);
        offset += rT;
        ts = tVal;
      }

      final clampedSurah = QuranMetadata.clampSurah(surah);
      final maxAyah = QuranMetadata.getAyahCount(clampedSurah).clamp(1, 286);

      return MaglisPacket(
        type: type,
        seq: seq,
        senderId: senderId,
        page: QuranMetadata.clampPage(page),
        surah: clampedSurah,
        ayah: ayah.clamp(1, maxAyah),
        activeWord: activeWord,
        greenWords: greenWords,
        yellowWords: yellowWords,
        redWords: redWords,
        activeReciterId: activeReciterId,
        cumulative: cumulative,
        errors: errors,
        ts: ts == 0 ? DateTime.now().millisecondsSinceEpoch : ts,
      );
    } catch (_) {
      return null;
    }
  }
}

class MaglisSignal {
  final String type; // 'beacon' | 'offer' | 'answer' | 'ice' | 'leave'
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

class MaglisCrypto {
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
      DateTime.now().millisecondsSinceEpoch ~/
      (15 * 60 * 1000); // 15-minute rotation window

  static String randomHex32() {
    final bytes = List<int>.generate(32, (_) => _rng.nextInt(256));
    return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  /// Derives blinded tag using HMAC-SHA256 with 256-bit app pepper and dynamic 15-minute epoch.
  static String blindedTag(String code, {int? epoch}) {
    final ep = epoch ?? currentEpoch;
    final cleanCode = normalizeArabicDigits(code.trim());
    final hmac = Hmac(sha256, _appPepper);
    final digest = hmac.convert(utf8.encode('maglis_v2_${ep}_$cleanCode'));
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
      final bytes = hmac.convert(utf8.encode('maglis_v2_aes_$trimmed')).bytes;
      return SecretKey(bytes);
    });
  }

  /// Generates a HMAC admission token proving knowledge of the room code and peer identity
  static String admissionToken(String code, String peerId) {
    final cleanCode = normalizeArabicDigits(code.trim());
    final hmac = Hmac(sha256, _appPepper);
    final digest =
        hmac.convert(utf8.encode('maglis_v2_auth_${cleanCode}_$peerId'));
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

  static final Map<String, String> _pubKeyCache = {};

  static String getPublicKey(String privHex) {
    if (_pubKeyCache.length > 64 && !_pubKeyCache.containsKey(privHex)) {
      _pubKeyCache.remove(_pubKeyCache.keys.first);
    }
    return _pubKeyCache.putIfAbsent(
        privHex, () => bip340.getPublicKey(privHex));
  }

  static String signNostrEvent({
    required String privHex,
    String? pubHex,
    required String tag,
    List<String>? additionalTags,
    required String content,
  }) {
    final pub = pubHex ?? getPublicKey(privHex);
    final createdAt = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    const kind = 20000; // Ephemeral Nostr Event
    final tags = <List<String>>[
      ['t', tag],
      if (additionalTags != null)
        for (final t in additionalTags) ['t', t],
    ];
    final serialized = jsonEncode([0, pub, createdAt, kind, tags, content]);
    final idHex = sha256.convert(utf8.encode(serialized)).toString();
    final sigHex = bip340.sign(privHex, idHex, randomHex32());

    return jsonEncode([
      'EVENT',
      {
        'id': idHex,
        'pubkey': pub,
        'created_at': createdAt,
        'kind': kind,
        'tags': tags,
        'content': content,
        'sig': sigHex,
      }
    ]);
  }

  /// Asynchronously signs Nostr event in background isolate so UI thread never drops frames
  static Future<String> signNostrEventAsync({
    required String privHex,
    String? pubHex,
    required String tag,
    List<String>? additionalTags,
    required String content,
  }) {
    return compute(
      _signNostrEventWorker,
      _NostrSignParams(
        privHex: privHex,
        pubHex: pubHex,
        tag: tag,
        additionalTags: additionalTags,
        content: content,
      ),
    );
  }
}

class _NostrSignParams {
  final String privHex;
  final String? pubHex;
  final String tag;
  final List<String>? additionalTags;
  final String content;

  const _NostrSignParams({
    required this.privHex,
    this.pubHex,
    required this.tag,
    this.additionalTags,
    required this.content,
  });
}

String _signNostrEventWorker(_NostrSignParams p) {
  return MaglisCrypto.signNostrEvent(
    privHex: p.privHex,
    pubHex: p.pubHex,
    tag: p.tag,
    additionalTags: p.additionalTags,
    content: p.content,
  );
}

enum MaglisJoinResult {
  success,
  notFound,
  full,
  error,
}

class MaglisPlatform {
  static const MethodChannel _serviceChannel =
      MethodChannel('com.recitequran.app/maglis_service');
  static StreamSubscription? _deviceChangeSub;
  static StreamSubscription? _becomingNoisySub;
  static StreamSubscription? _interruptionSub;
  static bool _webrtcInitialized = false;
  static bool _audioInitialized = false;
  static bool? _lastIosExternalMode;
  static void Function(bool interrupted)? onAudioInterrupted;

  /// User's chosen speakerphone preference for the active meeting session.
  /// Internal WebRTC / floor hooks that call [setSpeaker(true)] honor this
  /// preference so switching to Earpiece never snaps back to Loudspeaker.
  static bool _preferredSpeakerOn = true;
  static final ValueNotifier<bool> speakerNotifier = ValueNotifier<bool>(true);
  static final ValueNotifier<bool> hasExternalOutputNotifier =
      ValueNotifier<bool>(false);
  static bool get isSpeakerOn => _preferredSpeakerOn;
  static bool get hasExternalOutput => hasExternalOutputNotifier.value;

  static final AndroidAudioConfiguration _androidMediaConfig =
      AndroidAudioConfiguration(
    manageAudioFocus: true,
    androidAudioMode: AndroidAudioMode.normal,
    androidAudioFocusMode: AndroidAudioFocusMode.gain,
    androidAudioStreamType: AndroidAudioStreamType.music,
    androidAudioAttributesUsageType: AndroidAudioAttributesUsageType.media,
    androidAudioAttributesContentType:
        AndroidAudioAttributesContentType.speech,
    forceHandleAudioRouting: true,
  );

  static final AndroidAudioConfiguration _androidEarpieceConfig =
      AndroidAudioConfiguration(
    manageAudioFocus: true,
    androidAudioMode: AndroidAudioMode.inCommunication,
    androidAudioFocusMode: AndroidAudioFocusMode.gain,
    androidAudioStreamType: AndroidAudioStreamType.voiceCall,
    androidAudioAttributesUsageType:
        AndroidAudioAttributesUsageType.voiceCommunication,
    androidAudioAttributesContentType:
        AndroidAudioAttributesContentType.speech,
    forceHandleAudioRouting: true,
  );

  static Future<void> startBackgroundCallService() async {
    if (kIsWeb) return;
    if (defaultTargetPlatform == TargetPlatform.android) {
      // TODO(playstore-fgs): Temporarily disabled while FOREGROUND_SERVICE_MICROPHONE
      // is removed for Play Store update; uncomment next update.
    } else if (defaultTargetPlatform == TargetPlatform.iOS) {
      try {
        final session = await AudioSession.instance;
        await session.setActive(true);
      } catch (_) {}
    }
  }

  static Future<void> stopBackgroundCallService() async {
    if (kIsWeb) return;
    if (defaultTargetPlatform == TargetPlatform.android) {
      // TODO(playstore-fgs): Temporarily disabled while FOREGROUND_SERVICE_MICROPHONE
      // is removed for Play Store update; uncomment next update.
    } else if (defaultTargetPlatform == TargetPlatform.iOS) {
      try {
        final session = await AudioSession.instance;
        await session.setActive(false);
      } catch (_) {}
    }
  }

  static Future<bool> requestPermissions() async {
    if (kIsWeb) return true;
    try {
      if (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS) {
        final mic = await Permission.microphone.request();
        return mic.isGranted;
      }
      return true;
    } catch (_) {}
    return true;
  }

  static Future<void> _applyIosAudioMode(
    bool hasExternal, {
    bool force = false,
  }) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.iOS) return;
    if (!force && _lastIosExternalMode == hasExternal) return;
    _lastIosExternalMode = hasExternal;
    try {
      await Helper.setAppleAudioConfiguration(
        AppleAudioConfiguration(
          appleAudioCategory: AppleAudioCategory.playAndRecord,
          appleAudioMode: hasExternal
              ? AppleAudioMode.default_
              : AppleAudioMode.videoChat,
          appleAudioCategoryOptions: {
            AppleAudioCategoryOption.defaultToSpeaker,
            AppleAudioCategoryOption.allowBluetooth,
            AppleAudioCategoryOption.allowBluetoothA2DP,
            AppleAudioCategoryOption.allowAirPlay,
          },
        ),
      );
    } catch (_) {}
  }

  static Future<void> initAudio() async {
    if (kIsWeb) return;

    try {
      final bool hasExternal = await hasExternalAudioDevice();

      // 1. Initialize WebRTC ONCE with Media playout attributes so JavaAudioDeviceModule
      // creates a full-volume STREAM_MUSIC AudioTrack (never locked to quiet STREAM_VOICE_CALL).
      if (!_webrtcInitialized) {
        _webrtcInitialized = true;
        try {
          await WebRTC.initialize(options: {
            if (defaultTargetPlatform == TargetPlatform.android) ...{
              'androidAudioConfiguration': _androidMediaConfig.toMap(),
              'androidUseHardwareAudioProcessing': false,
              'bypassVoiceProcessing': true,
            },
          });
        } catch (_) {}
      }

      _audioInitialized = true;

      try {
        if (defaultTargetPlatform == TargetPlatform.iOS ||
            defaultTargetPlatform == TargetPlatform.macOS) {
          await Helper.setMicrophoneMuteMode(MicrophoneMuteMode.inputMixer);
        }
      } catch (_) {}

      // 2. Single platform audio owner
      if (defaultTargetPlatform == TargetPlatform.android) {
        final useMedia = _preferredSpeakerOn || hasExternal;
        if (useMedia) {
          try {
            await Helper.clearAndroidCommunicationDevice();
          } catch (_) {}
          await Helper.setAndroidAudioConfiguration(_androidMediaConfig);
        } else {
          await Helper.setAndroidAudioConfiguration(_androidEarpieceConfig);
          try {
            await Helper.selectAudioOutput('earpiece');
          } catch (_) {}
        }
      } else if (defaultTargetPlatform == TargetPlatform.iOS) {
        try {
          await Helper.ensureAudioSession();
        } catch (_) {}
        await _applyIosAudioMode(hasExternal, force: true);
      }

      // 3. Event listeners only (DO NOT call session.configure on Android or iOS;
      // flutter_webrtc owns AudioManager and AVAudioSession during Maglis).
      if (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS) {
        try {
          final session = await AudioSession.instance;

          await _deviceChangeSub?.cancel();
          _deviceChangeSub =
              session.devicesChangedEventStream.listen((_) async {
            if (!_audioInitialized) return;
            final hasExternal = await hasExternalAudioDevice();
            if (hasExternal) {
              if (defaultTargetPlatform == TargetPlatform.android) {
                try {
                  await Helper.clearAndroidCommunicationDevice();
                  await Helper.setAndroidAudioConfiguration(
                      _androidMediaConfig);
                } catch (_) {}
              } else if (defaultTargetPlatform == TargetPlatform.iOS) {
                await _applyIosAudioMode(true);
              }
              return;
            }
            if (defaultTargetPlatform == TargetPlatform.iOS) {
              await _applyIosAudioMode(false);
            }
            unawaited(applyPreferredSpeaker());
          });

          await _becomingNoisySub?.cancel();
          _becomingNoisySub = session.becomingNoisyEventStream.listen((_) {
            if (_audioInitialized) unawaited(applyPreferredSpeaker());
          });

          await _interruptionSub?.cancel();
          _interruptionSub = session.interruptionEventStream.listen((event) {
            if (!_audioInitialized) return;
            if (event.begin) {
              onAudioInterrupted?.call(true);
            } else {
              unawaited(applyPreferredSpeaker());
              onAudioInterrupted?.call(false);
            }
          });
        } catch (_) {}
      }

      await applyPreferredSpeaker();
    } catch (e) {
      if (kDebugMode) debugPrint('[MaglisPlatform] initAudio error: $e');
    }
  }

  static Future<bool> hasExternalAudioDevice() async {
    if (kIsWeb) return false;
    try {
      final session = await AudioSession.instance;
      final devices = await session.getDevices(includeInputs: false);
      // ignore: experimental_member_use
      final hasExternal = devices.any((d) =>
          // ignore: experimental_member_use
          d.type == AudioDeviceType.bluetoothSco ||
          // ignore: experimental_member_use
          d.type == AudioDeviceType.bluetoothA2dp ||
          // ignore: experimental_member_use
          d.type == AudioDeviceType.bluetoothLe ||
          // ignore: experimental_member_use
          d.type == AudioDeviceType.wiredHeadset ||
          // ignore: experimental_member_use
          d.type == AudioDeviceType.wiredHeadphones ||
          // ignore: experimental_member_use
          d.type == AudioDeviceType.usbAudio ||
          // ignore: experimental_member_use
          d.type == AudioDeviceType.airPlay);
      if (hasExternalOutputNotifier.value != hasExternal) {
        hasExternalOutputNotifier.value = hasExternal;
      }
      return hasExternal;
    } catch (_) {
      return false;
    }
  }

  static Completer<void>? _setSpeakerAction;
  static bool? _pendingSpeakerTarget;

  /// Explicit user toggle from the Zoom-style Speaker On/Off control.
  /// Persists the choice for the duration of the session so internal WebRTC
  /// hooks never clobber Earpiece back to Loudspeaker.
  static Future<void> setUserSpeaker(bool on) {
    _preferredSpeakerOn = on;
    if (speakerNotifier.value != on) {
      speakerNotifier.value = on;
    }
    return _applyHardwareSpeaker(on);
  }

  /// Re-applies the user's preferred audio route without overriding it.
  static Future<void> applyPreferredSpeaker() =>
      _applyHardwareSpeaker(_preferredSpeakerOn);

  /// Backward-compatible speaker hook: passing `false` updates the preference;
  /// passing `true` respects an active user Earpiece selection.
  static Future<void> setSpeaker(bool on) async {
    if (!on) {
      return setUserSpeaker(false);
    }
    return _applyHardwareSpeaker(_preferredSpeakerOn);
  }

  static Future<void> _applyHardwareSpeaker(bool on) async {
    if (kIsWeb) return;
    _pendingSpeakerTarget = on;
    if (_setSpeakerAction != null && !_setSpeakerAction!.isCompleted) {
      return _setSpeakerAction!.future;
    }
    final action = Completer<void>();
    _setSpeakerAction = action;

    try {
      while (_pendingSpeakerTarget != null) {
        final target = _pendingSpeakerTarget!;
        _pendingSpeakerTarget = null;
        if (await hasExternalAudioDevice()) {
          continue; // Never override wired headphones or Bluetooth
        }
        if (defaultTargetPlatform == TargetPlatform.android) {
          if (target) {
            // MODE_NORMAL routes automatically to loudspeaker -- do NOT call setSpeakerphoneOn(true)
            try {
              await Helper.clearAndroidCommunicationDevice();
            } catch (_) {}
            await Helper.setAndroidAudioConfiguration(_androidMediaConfig);
          } else {
            await Helper.setAndroidAudioConfiguration(_androidEarpieceConfig);
            await Helper.setSpeakerphoneOn(false);
            try {
              await Helper.selectAudioOutput('earpiece');
            } catch (_) {}
          }
        } else if (defaultTargetPlatform == TargetPlatform.iOS) {
          await Helper.setSpeakerphoneOn(target);
        }
      }
    } catch (_) {
    } finally {
      action.complete();
    }
  }

  static Future<void> resetAudio() async {
    _preferredSpeakerOn = true;
    if (speakerNotifier.value != true) {
      speakerNotifier.value = true;
    }
    if (hasExternalOutputNotifier.value) {
      hasExternalOutputNotifier.value = false;
    }
    if (kIsWeb) return;
    try {
      await stopBackgroundCallService();
      _audioInitialized = false;
      _lastIosExternalMode = null;
      onAudioInterrupted = null;
      unawaited(_deviceChangeSub?.cancel());
      _deviceChangeSub = null;
      unawaited(_becomingNoisySub?.cancel());
      _becomingNoisySub = null;
      unawaited(_interruptionSub?.cancel());
      _interruptionSub = null;

      if (defaultTargetPlatform == TargetPlatform.android) {
        await Helper.setAndroidAudioConfiguration(
          AndroidAudioConfiguration.media,
        );
        await Helper.clearAndroidCommunicationDevice();
        try {
          await _serviceChannel.invokeMethod('resetAudioToNormal');
        } catch (_) {}
      } else if (defaultTargetPlatform == TargetPlatform.iOS) {
        await Helper.setAppleAudioConfiguration(
          AppleAudioConfiguration(
            appleAudioCategory: AppleAudioCategory.playback,
            appleAudioMode: AppleAudioMode.spokenAudio,
          ),
        );
      }

      final session = await AudioSession.instance;
      await session.configure(
        const AudioSessionConfiguration(
          avAudioSessionCategory: AVAudioSessionCategory.playback,
          avAudioSessionCategoryOptions:
              AVAudioSessionCategoryOptions.duckOthers,
          avAudioSessionMode: AVAudioSessionMode.spokenAudio,
          androidAudioAttributes: AndroidAudioAttributes(
            contentType: AndroidAudioContentType.music,
            usage: AndroidAudioUsage.media,
          ),
          androidAudioFocusGainType: AndroidAudioFocusGainType.gain,
        ),
      );
      await session.setActive(
        false,
        avAudioSessionSetActiveOptions:
            AVAudioSessionSetActiveOptions.notifyOthersOnDeactivation,
      );
    } catch (_) {}
  }
}

/// Converts any Eastern Arabic digits (Ù -Ù©) in [input] to standard ASCII digits (0-9).
String normalizeArabicDigits(String input) =>
    QuranTypography.toWesternDigits(input);

/// Formats a 5-digit room code according to locale.
String formatMaglisCode(String code, {required bool isArabic}) =>
    QuranTypography.formatDigits(code, isArabic: isArabic);

/// Connection health diagnostics model for a connected WebRTC peer (noscall pattern).
class MaglisPeerDiagnostics {
  final String peerId;
  final int rttMs;
  final RTCIceConnectionState state;
  final int lastSeenMs;

  const MaglisPeerDiagnostics({
    required this.peerId,
    required this.rttMs,
    required this.state,
    required this.lastSeenMs,
  });

  @override
  String toString() =>
      'MaglisPeerDiagnostics(peerId: $peerId, rtt: ${rttMs}ms, state: $state, lastSeen: ${lastSeenMs}ms)';
}
