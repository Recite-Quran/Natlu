import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:fake_async/fake_async.dart'; // ignore: depend_on_referenced_packages
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:quran_tarteel/quran_tarteel.dart' as rq;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:the_great_quran/app/maglis_broadcaster.dart';
import 'package:the_great_quran/core/highlighting_controller.dart';
import 'package:the_great_quran/engine/recitation_engine.dart' show WordJudged;
import 'package:the_great_quran/maglis/maglis_controller.dart';
import 'package:the_great_quran/maglis/maglis_network.dart';
import 'package:the_great_quran/maglis/maglis_packet.dart';
import 'package:the_great_quran/maglis/network/maglis_signal.dart';

/// Simulated phones on a simulated internet, on a fake clock. Everything of
/// Maglis is real except WebRTC itself and the relays, which are replaced by
/// models that keep their rules: descriptions must match, a cut path is noticed
/// only after 5 s, a new network address needs an ICE restart, and data sent
/// into a cut arrives later unless the connection was closed.

const correct = rq.WordEvaluationVerdict.correct;
const warning = rq.WordEvaluationVerdict.tajweedWarning;
const skipped = rq.WordEvaluationVerdict.skipped;

final repo = rq.QuranRepository();

Future<void> setUpSimulator() async {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  SharedPreferences.setMockInitialValues({});
  // Phone audio routing waits on streams that never answer on a fake clock.
  debugDefaultTargetPlatformOverride = TargetPlatform.windows;
  await repo.loadAsset();
  QuranWordId.load(repo);
  // Platform plugins do not exist here: answer at once instead of never.
  messenger.allMessagesHandler = (channel, handler, message) async {
    if (channel != 'FlutterWebRTC.Method') return handler?.call(message);
    final call = const StandardMethodCodec().decodeMethodCall(message);
    const codec = StandardMethodCodec();
    if (call.method == 'getSources') {
      return codec.encodeSuccessEnvelope({
        'sources': [
          {'deviceId': 'mic', 'label': 'mic', 'kind': 'audioinput'},
        ],
      });
    }
    if (call.method != 'getUserMedia') return codec.encodeSuccessEnvelope(null);
    await Room.microphoneGate?.future;
    if (!Room.microphoneWorks) {
      return codec.encodeErrorEnvelope(
        code: 'denied',
        message: 'no microphone',
      );
    }
    return codec.encodeSuccessEnvelope({
      'streamId': 'mic',
      'audioTracks': [
        {'id': 'track', 'label': 'mic', 'kind': 'audio', 'enabled': true},
      ],
      'videoTracks': <dynamic>[],
    });
  };
}

class Room {
  static bool microphoneWorks = true;

  /// Opening the microphone takes until this completes.
  static Completer<void>? microphoneGate;

  final FakeAsync async;
  final Random random;
  final Map<String, Phone> phones = {};
  final Set<String> _cut = {};

  /// Signaling: how often it loses or repeats a message, and how slow it is.
  double loss = 0, repeats = 0;
  int minDelay = 5, maxDelay = 5;

  /// Whether the relays carry claims too, besides introducing people.
  bool floorSignals = true;

  /// One-way delay of the direct links.
  int linkDelay = 1;
  int messages = 0, bytes = 0, signals = 0;

  Room(this.async, {int seed = 1}) : random = Random(seed);

  Phone add(String id, {bool Function(String type)? loses}) {
    final phone = phones[id] = Phone(this, id);
    phone.signaling.loses = loses;
    unawaited(phone.net.start());
    async.flushMicrotasks();
    return phone;
  }

  List<Phone> join(int count) {
    final list = [
      for (final id in ['a', 'b', 'c', 'd'].take(count)) add(id),
    ];
    settle(3000);
    for (final phone in list) {
      expect(phone.linked, count - 1, reason: 'everyone meets everyone');
    }
    messages = bytes = signals = 0;
    return list;
  }

  void settle([int ms = 40]) => async.elapse(Duration(milliseconds: ms));

  static String _key(String a, String b) => (([a, b])..sort()).join();
  void cut(Phone a, Phone b) => _cut.add(_key(a.id, b.id));
  void heal(Phone a, Phone b) => _cut.remove(_key(a.id, b.id));
  bool isOpen(Phone a, Phone b) =>
      a.online && b.online && !_cut.contains(_key(a.id, b.id));

  void signalTo(
    String to, {
    required String from,
    required String type,
    Map<String, dynamic> data = const {},
  }) => phones[to]!.signaling.onSignal?.call(
    MaglisSignal(type: type, senderId: from, targetId: to, data: data),
  );

  void close() {
    for (final phone in phones.values) {
      phone.broadcaster.reset();
      unawaited(phone.net.dispose());
    }
    settle(1000);
  }
}

/// Runs [body] in a room on a fake clock that starts at a real date.
void simulate(void Function(Room room) body, {int seed = 1}) {
  fakeAsync((async) {
    MaglisController.now = () =>
        async.getClock(DateTime(2026, 12)).now().millisecondsSinceEpoch;
    Room.microphoneWorks = true;
    Room.microphoneGate = null;
    final room = Room(async, seed: seed);
    try {
      body(room);
    } finally {
      room.close();
    }
  });
}

class Phone {
  final Room room;
  final String id;
  final HighlightingController ctrl = HighlightingController();
  final List<FakeConnection> connections = [];
  late final FakeSignaling signaling = FakeSignaling(this);
  late final MaglisNetworkEngine net;
  late final MaglisActiveSession session;
  late final MaglisController maglis;
  late final MaglisBroadcaster broadcaster;
  bool online = true;

  /// Counts address changes: a connection made on an old one cannot carry on.
  int address = 0;
  int stopped = 0, joined = 0;
  final List<String> left = [];

  Phone(this.room, this.id) {
    net = MaglisNetworkEngine(
      localPeerId: id,
      signaling: signaling,
      openConnection: () async {
        final pc = FakeConnection(this);
        connections.add(pc);
        return pc;
      },
      onBuildSnapshot: () => maglis.buildSnapshotForTesting(),
      onPacket: (packet) => maglis.handlePacketForTesting(packet),
      onChanged: () {},
      onParticipantJoined: () => joined++,
      onParticipantLeft: (id) {
        left.add(id);
        maglis.peerLeftForTesting(id);
      },
    );
    session = MaglisActiveSession(
      roomCode: '12345',
      localPeerId: id,
      net: net,
      page: 1,
      cursor: (surah: 1, ayah: 1, word: null),
    );
    maglis = MaglisController.forTesting(session)
      ..onGetJudgedWords = ctrl.judgedWords
      ..onRemoteRecitationProgress = ctrl.applyPacket
      // Same steps as RecitationOrchestrator.
      ..onRemoteFloorClaimed = (surah, ayah) {
        broadcaster.flush();
        ctrl.setCoordinate(
          surah,
          ayah,
          preserveOtherSurahStates: true,
          clearTargetSurah: false,
        );
        stopped++;
      };
    broadcaster = MaglisBroadcaster(ctrl, repo, maglis);
  }

  /// Direct links that really work, in both directions.
  int get linked => connections.where((c) => c.isUsable).length;

  void goOffline() {
    online = false;
    signaling.dropped();
  }

  void goOnline({bool newAddress = false}) {
    online = true;
    if (newAddress) {
      address++;
      net.retryConnections();
    }
    signaling.reopened();
  }

  void record(int surah, int ayah) {
    ctrl.startRecordingAt(surah, ayah);
    unawaited(maglis.claimFloor(surah: surah, ayah: ayah));
  }

  void say(
    int s,
    int a,
    int w, {
    rq.WordEvaluationVerdict verdict = correct,
    List<rq.ReciterError>? errors,
    bool isFinishing = false,
  }) {
    if (!isFinishing) {
      final last = w + 1 >= repo.getVerse(s, a).wordCount;
      ctrl.applyPageAnchor(
        surah: s,
        ayah: last ? a + 1 : a,
        wordInAyah: last ? 0 : w + 1,
      );
    }
    broadcaster.judge(
      WordJudged(
        surah: s,
        ayah: a,
        wordInAyah: w,
        verdict: verdict,
        tajweedErrors: errors,
      ),
      isFinishing: isFinishing,
    );
  }

  void sayAyah(int s, int a) {
    for (int w = 0; w < repo.getVerse(s, a).wordCount; w++) {
      say(s, a, w);
    }
  }

  void stop() {
    broadcaster.flush();
    maglis.releaseFloor();
  }

  int? get lead {
    final (s, a) = ctrl.recitationCoordinate;
    return ctrl.getLeadWordIndex(
      surah: s,
      ayah: a ?? 0,
      totalWords: 999,
      isRecording: maglis.isLocalReciting,
    );
  }

  Map<int, rq.WordEvaluationVerdict> get marks => {
    for (final w in ctrl.judgedWords())
      QuranWordId.of(w.surah, w.ayah, w.wordInAyah): w.verdict,
  };

  List<rq.ReciterError>? errorsAt(int s, int a, int w) => ctrl
      .judgedWords()
      .where((x) => x.surah == s && x.ayah == a && x.wordInAyah == w)
      .firstOrNull
      ?.tajweedErrors;
}

/// The public relays plus the reserve one, with the rules of MaglisRelayFleet.
class FakeSignaling implements MaglisSignaling {
  final Phone phone;
  final Map<String, (String, String?, String)> _waiting = {};
  final Map<String, int> _onReserve = {};

  /// Messages this phone sends are lost while this returns true.
  bool Function(String type)? loses;

  /// This network blocks every public relay.
  bool blocked = false;

  /// The reserve is down, too.
  bool reserveBlocked = false;

  /// What this phone cost on the reserve.
  int reserveOpens = 0, reserveMessages = 0;
  bool _reserve = false;
  bool _isPausing = false;
  int? _announcedAt;
  bool _closed = false;

  @override
  void Function(MaglisSignal signal)? onSignal;
  @override
  void Function()? onConnected;

  FakeSignaling(this.phone);
  Room get room => phone.room;
  bool get _public => phone.online && !blocked && !_closed;
  bool get _onReserveNow =>
      _reserve && phone.online && !reserveBlocked && !_closed;

  @override
  bool get hasReserve => _onReserveNow;
  @override
  void openReserve() {
    if (_reserve || _closed) return;
    _isPausing = !phone.online || reserveBlocked;
    if (_isPausing) return;
    _reserve = true;
    _announcedAt = null;
    reserveOpens++;
    Timer(const Duration(milliseconds: 5), () => onConnected?.call());
  }

  @override
  Future<bool> connect() async {
    if (!_public) openReserve();
    return _public || _onReserveNow;
  }

  @override
  Future<void> send(String type,
      {String? targetId, Map<String, dynamic> data = const {}}) async {
    if (_closed) return;
    final json = jsonEncode(data);
    if (!_public && !_onReserveNow) {
      _waiting['$type $targetId'] = (type, targetId, json);
      return;
    }
    room.signals++;
    final viaReserve = _onReserveNow && _needsReserve(type, targetId);
    if (viaReserve) reserveMessages++;
    if (viaReserve && type == 'beacon') _announcedAt = _now;
    if (loses?.call(type) ?? false) return;
    if (type == 'floor' && !room.floorSignals) return;
    for (final other in List.of(room.phones.values)) {
      if (other == phone || (targetId != null && targetId != other.id)) {
        continue;
      }
      final copies = room.random.nextDouble() < room.repeats ? 2 : 1;
      for (int i = 0; i < copies; i++) {
        if (room.random.nextDouble() < room.loss) continue;
        final delay = room.minDelay +
            room.random.nextInt(room.maxDelay - room.minDelay + 1);
        final isPublic = _public;
        Timer(Duration(milliseconds: delay), () {
          final to = other.signaling;
          if (isPublic && to._public) {
            to._onReserve.remove(phone.id);
          } else if (viaReserve && to._onReserveNow) {
            to._onReserve[phone.id] = to._now;
          } else {
            return;
          }
          to.onSignal?.call(MaglisSignal(
              type: type,
              senderId: phone.id,
              targetId: targetId,
              data: jsonDecode(json) as Map<String, dynamic>));
        });
      }
    }
  }

  int get _now => room.async.elapsed.inMilliseconds;

  bool _needsReserve(String type, String? targetId) {
    if (targetId != null) return !_public || _onReserve.containsKey(targetId);
    final isUsed = !_public || _onReserve.values.any((t) => _now - t <= 125000);
    if (type != 'beacon') return isUsed;
    final last = _announcedAt;
    return last == null || isUsed && _now - last >= 300000;
  }

  void dropped() {}

  /// No way left to introduce anybody.
  void cutAll() => blocked = reserveBlocked = true;
  void restoreAll() {
    blocked = reserveBlocked = false;
    reopened();
  }

  void reopened() {
    if (_isPausing && !_public) openReserve();
    _isPausing = false;
    _announcedAt = null;
    if (!_public && !_onReserveNow) return;
    final waiting = List.of(_waiting.values);
    _waiting.clear();
    for (final (type, target, json) in waiting) {
      send(type,
          targetId: target, data: jsonDecode(json) as Map<String, dynamic>);
    }
    onConnected?.call();
  }

  @override
  void check() {}
  @override
  void networkChanged() => reopened();
  @override
  void dispose() => _closed = true;
}

/// Follows the rules of a real RTCPeerConnection closely enough that wrong
/// negotiation fails here as it would on a phone.
class FakeConnection implements RTCPeerConnection {
  static int _count = 0;

  final Phone phone;
  final int key = ++_count;
  final List<RTCRtpSender> _senders = [];
  Map<String, dynamic>? _local, _remote;
  FakeConnection? _other;
  FakeChannel? channel;
  int _ice = 0;
  bool _restart = false;
  bool _awaitingAnswer = false;
  bool closed = false;
  int _address = 0;
  final Set<int> _remoteCandidates = {};
  RTCIceConnectionState _state = RTCIceConnectionState.RTCIceConnectionStateNew;
  Timer? _watch;

  FakeConnection(this.phone);
  Room get room => phone.room;

  @override
  void Function(RTCIceCandidate)? onIceCandidate;
  @override
  void Function(RTCIceConnectionState)? onIceConnectionState;
  @override
  void Function(RTCDataChannel)? onDataChannel;
  @override
  void Function(RTCTrackEvent)? onTrack;

  bool get isUp =>
      _state == RTCIceConnectionState.RTCIceConnectionStateConnected;

  /// Both ends connected to each other over a working path, with data.
  bool get isUsable =>
      isUp &&
      !closed &&
      (_other?.isUp ?? false) &&
      !_other!.closed &&
      _pathOpen &&
      channel?.state == RTCDataChannelState.RTCDataChannelOpen;

  String get describe =>
      '$key->${_other?.key} ${_other?.phone.id} ${_state.name.substring(21)} ${channel?.state.name.substring(14)} ice $_ice address $_address';

  bool get _pathOpen =>
      _other != null &&
      room.isOpen(phone, _other!.phone) &&
      _address == phone.address &&
      _other!._address == _other!.phone.address;

  bool get sendsVoice => _senders.isNotEmpty;

  /// Whether the other side can hear this one: the track is in what was agreed.
  bool get isHeard => isUsable && _local?['voice'] == true;

  RTCSessionDescription _describe(
    String type, {
    Map<String, dynamic>? answers,
  }) => RTCSessionDescription(
    jsonEncode({
      'key': key,
      'ice': _ice,
      'voice': sendsVoice,
      if (answers != null) 'to': [answers['key'], answers['ice']],
    }),
    type,
  );

  @override
  Future<RTCSessionDescription> createOffer([
    Map<String, dynamic> constraints = const {},
  ]) async {
    _check();
    if (_restart || _ice == 0) _ice++;
    _restart = false;
    return _describe('offer');
  }

  @override
  Future<RTCSessionDescription> createAnswer([
    Map<String, dynamic> constraints = const {},
  ]) async {
    _check();
    if (_remote == null || _awaitingAnswer) throw 'no offer to answer';
    if (_ice != _remote!['ice']) _ice = _remote!['ice'] as int;
    return _describe('answer', answers: _remote);
  }

  @override
  Future<void> setLocalDescription(RTCSessionDescription description) async {
    _check();
    _local = jsonDecode(description.sdp!) as Map<String, dynamic>;
    _awaitingAnswer = description.type == 'offer';
    _address = phone.address;
    final ice = _ice;
    // Addresses are found bit by bit.
    for (final delay in [2, 60, 300]) {
      Timer(Duration(milliseconds: delay), () {
        if (closed || ice != _ice) return;
        onIceCandidate?.call(
          RTCIceCandidate('candidate:$key udp $ice $delay typ host', '0', 0),
        );
      });
    }
    _tryConnect();
  }

  @override
  Future<void> setRemoteDescription(RTCSessionDescription description) async {
    _check();
    final sdp = jsonDecode(description.sdp!) as Map<String, dynamic>;
    if (description.type == 'offer') {
      if (_awaitingAnswer) throw 'offer while waiting for an answer';
    } else {
      if (!_awaitingAnswer) throw 'unexpected answer';
      final to = sdp['to'] as List;
      if (to[0] != key || to[1] != _ice) throw 'answer to another offer';
      _awaitingAnswer = false;
    }
    if (_remote != null && _remote!['key'] != sdp['key']) {
      throw 'fingerprint changed';
    }
    _remote = sdp;
    _tryConnect();
  }

  @override
  Future<RTCSessionDescription?> getLocalDescription() async {
    _check();
    return _local == null
        ? null
        : RTCSessionDescription(jsonEncode({..._local!, 'known': _ice}), '');
  }

  @override
  Future<void> addCandidate(RTCIceCandidate candidate) async {
    _check();
    if (_remote == null) throw 'candidate before the remote description';
    final parts = candidate.candidate!.split(' ');
    if (parts[0] != 'candidate:${_remote!['key']}') throw 'foreign candidate';
    _remoteCandidates.add(int.parse(parts[2]));
    _tryConnect();
  }

  @override
  Future<void> restartIce() async => _restart = true;

  void _tryConnect() {
    if (closed || _remote == null || _local == null || _awaitingAnswer) return;
    for (final other in room.phones.values.expand((p) => p.connections)) {
      if (other.key == _remote!['key']) _other = other;
    }
    final other = _other;
    if (other == null ||
        other._remote?['key'] != key ||
        other._awaitingAnswer) {
      return;
    }
    if (_ice != other._ice) return;
    // One side's addresses are enough, as in reality.
    if (!_remoteCandidates.contains(_ice) &&
        !other._remoteCandidates.contains(_ice)) {
      return;
    }
    Timer(const Duration(milliseconds: 50), () {
      if (closed || other.closed || _ice != other._ice || !_pathOpen) return;
      other._other = this;
      for (final side in [this, other]) {
        side._become(RTCIceConnectionState.RTCIceConnectionStateConnected);
      }
      _openChannel(other);
      other._openChannel(this);
      _flush();
      other._flush();
    });
  }

  void _become(RTCIceConnectionState state) {
    if (closed) return;
    _watch ??= Timer.periodic(const Duration(seconds: 1), (_) => _check1s());
    if (_state == state) return;
    _state = state;
    onIceConnectionState?.call(state);
  }

  int _secondsCut = 0;
  void _check1s() {
    final alive = _pathOpen && !_other!.closed;
    _secondsCut = alive ? 0 : _secondsCut + 1;
    if (_secondsCut == 5) {
      _become(RTCIceConnectionState.RTCIceConnectionStateDisconnected);
    } else if (_secondsCut == 25) {
      _become(RTCIceConnectionState.RTCIceConnectionStateFailed);
    } else if (alive &&
        _state == RTCIceConnectionState.RTCIceConnectionStateDisconnected) {
      _become(RTCIceConnectionState.RTCIceConnectionStateConnected);
    }
    if (alive) _flush();
  }

  @override
  Future<RTCDataChannel> createDataChannel(
    String label,
    RTCDataChannelInit init,
  ) async => channel = FakeChannel(this);

  void _openChannel(FakeConnection other) {
    if (channel == null && other.channel != null) {
      channel = FakeChannel(this)
        ..state = RTCDataChannelState.RTCDataChannelOpen;
      onDataChannel?.call(channel!);
    } else {
      channel?.become(RTCDataChannelState.RTCDataChannelOpen);
    }
  }

  /// Reliable and ordered: what could not be delivered yet goes out now.
  void _flush() {
    final from = channel, to = _other?.channel;
    if (from == null || to == null || !_pathOpen) return;
    final data = List.of(from.unsent);
    from.unsent.clear();
    for (final bytes in data) {
      Timer(Duration(milliseconds: room.linkDelay), () {
        if (_other!.closed) return;
        to.onMessage?.call(RTCDataChannelMessage.fromBinary(bytes));
      });
    }
  }

  @override
  Future<List<RTCRtpSender>> getSenders() async => _senders;

  @override
  Future<RTCRtpSender> addTrack(
    MediaStreamTrack track, [
    MediaStream? stream,
  ]) async {
    _check();
    final sender = FakeSender(track);
    _senders.add(sender);
    return sender;
  }

  @override
  Future<List<StatsReport>> getStats([MediaStreamTrack? track]) async => [];

  void _check() {
    if (closed) throw 'connection is closed';
  }

  @override
  Future<void> close() async {
    if (closed) return;
    closed = true;
    _watch?.cancel();
    final other = _other;
    if (other != null && _pathOpen) {
      Timer(const Duration(milliseconds: 20), () {
        if (!other.closed) {
          other.channel?.become(RTCDataChannelState.RTCDataChannelClosed);
        }
      });
    }
  }

  @override
  Future<void> dispose() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class FakeSender implements RTCRtpSender {
  @override
  final MediaStreamTrack track;
  @override
  final RTCRtpParameters parameters = RTCRtpParameters(
    encodings: [RTCRtpEncoding()],
  );
  FakeSender(this.track);
  @override
  Future<bool> setParameters(RTCRtpParameters parameters) async => true;
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class FakeChannel implements RTCDataChannel {
  final FakeConnection connection;
  final List<Uint8List> unsent = [];
  FakeChannel(this.connection);

  @override
  RTCDataChannelState state = RTCDataChannelState.RTCDataChannelConnecting;
  @override
  void Function(RTCDataChannelMessage)? onMessage;
  @override
  void Function(RTCDataChannelState)? onDataChannelState;
  @override
  void Function(int)? onBufferedAmountLow;
  @override
  int? bufferedAmountLowThreshold;
  @override
  int get bufferedAmount => unsent.fold(0, (sum, b) => sum + b.length);

  void become(RTCDataChannelState next) {
    if (state == next) return;
    state = next;
    onDataChannelState?.call(next);
  }

  @override
  Future<void> send(RTCDataChannelMessage message) async {
    if (state != RTCDataChannelState.RTCDataChannelOpen) throw 'not open';
    connection.room
      ..messages += 1
      ..bytes += message.binary.length;
    unsent.add(message.binary);
    connection._flush();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}
