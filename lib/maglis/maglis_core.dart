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
import '../engine/recitation_engine.dart' show WordJudged;

enum MaglisPacketType {
  snapshot,
  recitationUpdate,
  floorClaim,
  floorRelease,
  ping,
  pong,
  leave,
}

/// Quran-wide word numbers (0..77432): one integer names surah, ayah and word,
/// so peers derive the page and coordinates locally instead of receiving them.
abstract final class QuranWordId {
  static List<int> _ayahKeys = const [];
  static List<int> _starts = const [];
  static Map<int, int> _startOf = const {};

  static void load(rq.QuranRepository repo) {
    if (_startOf.isNotEmpty) return;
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
}

/// Where the reciter is. [word] is the awaited word, null when none is awaited.
typedef MaglisCursor = ({int surah, int ayah, int? word});

/// One binary DataChannel message. A recited word costs about 6 bytes.
class MaglisPacket {
  static const int _magic = 0xA0;
  static const int _hasSender = 0x08;
  static const int _hasCursor = 0x10;

  final MaglisPacketType type;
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

  /// Ping only: peers the sender has an open DataChannel with.
  final List<String> peers;

  /// Claim, release, ping and pong: the origin time, which identifies them.
  final int ts;

  const MaglisPacket({
    required this.type,
    required this.senderId,
    this.seq = 0,
    this.cursor,
    this.words = const [],
    this.activeReciterId,
    this.clears = const {},
    this.peers = const [],
    this.ts = 0,
  });

  bool get _isState =>
      type == MaglisPacketType.snapshot ||
      type == MaglisPacketType.recitationUpdate;

  /// Names the sender only when [relayed]: a direct channel already implies it.
  Uint8List pack({bool relayed = false}) {
    final w = _Writer();
    final c = cursor;
    w.bytes.addByte(_magic |
        type.index |
        (relayed ? _hasSender : 0) |
        (c != null ? _hasCursor : 0));
    if (relayed) w.text(senderId);
    w.varint(_isState ? seq : ts);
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
    }
    if (type == MaglisPacketType.ping) peers.forEach(w.text);
    for (final word in words) {
      // Neighbouring words differ by 1, so the zigzag gap fits one byte.
      final id = QuranWordId.of(word.surah, word.ayah, word.wordInAyah);
      final gap = id - prev;
      prev = id;
      w.varint((gap < 0 ? -2 * gap - 1 : 2 * gap) * 4 + word.verdict.index);
      if (word.verdict == rq.WordEvaluationVerdict.tajweedWarning) {
        final errors = word.tajweedErrors ?? const <rq.ReciterError>[];
        w.varint(errors.length);
        errors.forEach(w.error);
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
      final clears = <int, int>{};
      if (type == MaglisPacketType.snapshot) {
        final id = r.text();
        if (id.isNotEmpty) reciter = id;
        for (int n = r.varint(); n > 0; n--) {
          final ts = r.varint();
          clears[ts] = r.varint();
        }
      }
      final peers = <String>[];
      final words = <WordJudged>[];
      while (r.hasMore) {
        if (type == MaglisPacketType.ping) {
          peers.add(r.text());
          continue;
        }
        final raw = r.varint();
        final zigzag = raw ~/ 4;
        prev += zigzag.isOdd ? -(zigzag + 1) ~/ 2 : zigzag ~/ 2;
        final verdict = rq.WordEvaluationVerdict.values[raw % 4];
        final (surah, ayah, word) = QuranWordId.at(prev);
        words.add(WordJudged(
          surah: surah,
          ayah: ayah,
          wordInAyah: word,
          verdict: verdict,
          tajweedErrors: verdict == rq.WordEvaluationVerdict.tajweedWarning
              ? [for (int n = r.varint(); n > 0; n--) r.error()]
              : null,
        ));
      }
      final isState = type == MaglisPacketType.snapshot ||
          type == MaglisPacketType.recitationUpdate;
      return MaglisPacket(
        type: type,
        senderId: sender,
        seq: isState ? stamp : 0,
        ts: isState ? 0 : stamp,
        cursor: cursor,
        words: words,
        activeReciterId: reciter,
        clears: clears,
        peers: peers,
      );
    } catch (_) {
      return null;
    }
  }
}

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

  void error(rq.ReciterError e) {
    final rule = e.expectedRule;
    varint(e.errorType.index +
        e.speechErrorType.index * 4 +
        (e.durationStatus == null ? 0 : e.durationStatus!.index + 1) * 16);
    varint(rule?.ruleId ?? 0);
    if (rule != null) {
      varint(switch (rule) {
        rq.MaddRule(:final goldenLen) => goldenLen.toInt(),
        rq.MushaddadGhunnahRule(:final ghunnaExpected) => ghunnaExpected,
        rq.QalqalahRule(:final level) => level,
        _ => 0,
      });
    }
    text(e.expectedPh);
    text(e.predictedPh);
    seconds(e.expectedDuration);
    seconds(e.actualDuration);
  }
}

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

  rq.ReciterError error() {
    final kind = varint();
    final ruleId = varint();
    rq.TajweedRule? rule;
    if (ruleId > 0) {
      final detail = varint();
      rule = rq.TajweedRuleFactory.instantiateFromId(
          ruleId, rq.RecitationSpeed.normal, detail, detail);
      // The reciter's own beat count, never the listener's speed setting.
      if (rule is rq.MaddRule) {
        rule = rq.MaddRule(
            ruleType: rule.ruleType, ruleId: ruleId, goldenLen: detail);
      }
    }
    final status = kind ~/ 16;
    return rq.ReciterError(
      errorType: rq.ErrorCategory.values[kind % 4],
      speechErrorType: rq.SpeechErrorType.values[kind ~/ 4 % 4],
      durationStatus:
          status == 0 ? null : rq.TajweedDurationStatus.values[status - 1],
      expectedPh: text(),
      predictedPh: text(),
      expectedRule: rule,
      expectedDuration: seconds(),
      actualDuration: seconds(),
    );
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
