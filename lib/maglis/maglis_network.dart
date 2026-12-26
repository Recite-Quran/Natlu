import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'maglis_packet.dart';
import 'network/maglis_audio.dart';
import 'network/maglis_config.dart';
import 'network/maglis_link.dart';
import 'network/maglis_platform.dart';
import 'network/maglis_signal.dart';

/// One meeting: who is in it, and how packets and voice reach them.
///
/// Every participant has a direct [MaglisLink] to every other one. The
/// [MaglisSignaling] only introduces them; whatever cannot travel directly is
/// passed on by a participant both sides are linked with. Knows nothing about
/// the Mushaf: it moves [MaglisPacket]s and reports who joined and left.
class MaglisNetworkEngine {
  static const int maxRemotePeers = 3;
  static const Duration _beatInterval = Duration(seconds: 4);

  /// Beats of complete silence before somebody counts as gone (40 s). They are
  /// welcomed back whenever they return.
  static const int _goneAfter = 10;

  /// Beats of silence before a newcomer may take their place (20 s).
  static const int _replaceableAfter = 5;

  final String localPeerId;
  final MaglisPacket Function() onBuildSnapshot;
  final void Function(MaglisPacket packet) onPacket;

  /// Somebody's connection came up, went down or needs attention.
  final VoidCallback onChanged;
  final VoidCallback? onParticipantJoined;
  final void Function(String peerId)? onParticipantLeft;

  final MaglisSignaling _signaling;
  final Future<RTCPeerConnection> Function() _openConnection;
  final MaglisAudio _audio = MaglisAudio();

  final Map<String, MaglisLink> _links = {};

  /// Said goodbye. Whoever returns does so under a new ID.
  final Set<String> _departed = {};
  final Map<String, int> _lastSeq = {};
  final Map<String, int> _lastFloorTs = {};
  final Set<Timer> _timers = {};
  Timer? _beatTimer;
  Timer? _networkTimer;
  Timer? _reconnectTimer;
  StreamSubscription<List<ConnectivityResult>>? _connectivitySub;
  List<ConnectivityResult> _connectivity = const [];
  String? _activeReciterId;
  int _beats = 0;
  int _beatsUnguarded = 0;
  bool _disposed = false;
  Future<void>? _closing;

  MaglisNetworkEngine({
    required this.localPeerId,
    required this.onBuildSnapshot,
    required this.onPacket,
    required this.onChanged,
    this.onParticipantJoined,
    this.onParticipantLeft,
    required MaglisSignaling signaling,
    Future<RTCPeerConnection> Function()? openConnection,
  })  : _signaling = signaling,
        _openConnection = openConnection ??
            (() => createPeerConnection(MaglisConfig.rtc));

  int get participantCount => _links.length + 1;
  bool get isMicMuted => _audio.isMuted;

  /// Somebody cannot be reached directly despite several attempts.
  bool get hasTrouble => _links.values.any((link) => link.isStuck);

  static bool hasConnectivityResult(List<ConnectivityResult> results) =>
      results.any((r) => r != ConnectivityResult.none);

  // ── Joining and leaving ───────────────────────────────────────────────────

  /// Throws when no signaling relay can be reached.
  Future<void> start() async {
    await _within(8, () async {
      await MaglisPlatform.initAudio();
      unawaited(MaglisPlatform.startBackgroundCallService());
      await _openMicrophone();
    });
    unawaited(MaglisPlatform.applyPreferredSpeaker());
    if (!kIsWeb) await _within(2, _watchConnectivity);
    if (_disposed) return;

    _signaling.onSignal = _onSignal;
    final isConnected = await _signaling.connect();
    unawaited(MaglisConfig.refresh(isUrgent: !isConnected));
    if (!isConnected) {
      throw const SocketException('No Maglis signaling relay reachable');
    }
    if (_disposed) return;
    _signaling.onConnected = _reconnect;
    _beatTimer = Timer.periodic(_beatInterval, (_) => _beat());
    await _signaling.send('beacon');
  }

  /// A device does not always answer: its audio system can be busy, or WebRTC
  /// silent about a connection the other side closes at the same moment.
  /// Joining and leaving go on without it; the work itself is not cut off.
  static Future<void> _within(int seconds, Future<void> Function() work) =>
      work().timeout(Duration(seconds: seconds), onTimeout: () {});

  /// Tells the others at once that we are gone, without waiting for anything.
  void sayGoodbye() => _sendToAll(
      MaglisPacket(type: MaglisPacketType.leave, senderId: localPeerId));

  Future<void> dispose() => _closing ??= _close();

  Future<void> _close() async {
    _disposed = true;
    _beatTimer?.cancel();
    _networkTimer?.cancel();
    _reconnectTimer?.cancel();
    for (final timer in _timers) {
      timer.cancel();
    }
    unawaited(_connectivitySub?.cancel());
    unawaited(MaglisPlatform.stopBackgroundCallService());

    sayGoodbye();
    try {
      await _signaling.send('leave');
      // Lets the goodbye leave the device before the connections close.
      await Future<void>.delayed(const Duration(milliseconds: 80));
    } catch (_) {}
    _signaling.dispose();
    await _within(3, () async {
      await _audio.dispose();
      await Future.wait([for (final link in _links.values) link.close()]);
    });
    _links.clear();
  }

  /// Returns null when the room is full or they already said goodbye.
  MaglisLink? _admit(String id, {bool connect = true}) {
    final known = _links[id];
    if (known != null) return known;
    if (_disposed ||
        id.isEmpty ||
        id == localPeerId ||
        _departed.contains(id)) {
      return null;
    }
    if (_isFull) return null;
    if (_links.length >= maxRemotePeers) {
      _remove(_links.values.firstWhere(_isReplaceable).peerId);
    }
    final link = _links[id] = MaglisLink(
      peerId: id,
      offers: localPeerId.compareTo(id) < 0,
      openConnection: _openConnection,
      microphone: () {
        if (_audio.microphone == null) unawaited(_openMicrophone());
        return _audio.microphone;
      },
      signal: (type, data) => _signalTo(id, type, data),
      onChanged: _onLinkChanged,
      onMissed: _sendSnapshot,
      onMessage: _onMessage,
      onVoice: (link, event) => _audio.addVoice(link.peerId, event),
    )..maxBitrate = _voiceBitrate;
    if (connect) link.retry();
    onParticipantJoined?.call();
    onChanged();
    return link;
  }

  static bool _isReplaceable(MaglisLink link) =>
      !link.isUp && link.quiet >= _replaceableAfter;

  bool get _isFull =>
      _links.length >= maxRemotePeers && !_links.values.any(_isReplaceable);

  void _remove(String id) {
    final link = _links.remove(id);
    if (link == null) return;
    _audio.removeVoice(id);
    unawaited(link.close());
    onParticipantLeft?.call(id);
    onChanged();
  }

  void _onGoodbye(String id) {
    _departed.add(id);
    _remove(id);
  }

  // ── Keeping everyone connected ────────────────────────────────────────────

  void _beat() {
    _beats++;
    _ping();
    for (final link in List.of(_links.values)) {
      link.beat();
      if (!link.isUp && link.quiet >= _goneAfter) _remove(link.peerId);
    }
    _watchReserve();
    // Every 12 s for the first two minutes, when a room can still form in
    // separate pairs. Later only for rooms that fell apart: newcomers announce
    // themselves, and relays block whoever talks too much.
    final every = _beats <= 30 ? 3 : (_links.isEmpty ? 15 : 75);
    if (!_isFull && (_beats % every == 0 || _beats <= 2)) {
      unawaited(_signaling.send('beacon'));
    }
  }

  /// One listener on the reserve relay per room is enough: whoever was here
  /// first, or the lowest ID once they left.
  void _watchReserve() {
    if (_signaling.hasReserve) return;
    final up = _links.values.where((link) => link.isUp);
    _beatsUnguarded =
        up.any((link) => link.hasReserve) ? 0 : _beatsUnguarded + 1;
    if (_beatsUnguarded >= 2 &&
        up.every((link) => localPeerId.compareTo(link.peerId) < 0)) {
      _signaling.openReserve();
    }
  }

  /// Also tells every peer who we are linked with, so the mesh completes
  /// itself and nobody passes on what we already receive directly.
  void _ping() {
    final up = [for (final link in _links.values) if (link.isUp) link.peerId];
    for (final id in up) {
      _links[id]!.send(MaglisPacket(
        type: MaglisPacketType.ping,
        senderId: localPeerId,
        peers: [for (final other in up) if (other != id) other],
        hasReserve: _signaling.hasReserve,
      ).pack());
    }
  }

  void _onLinkChanged(MaglisLink link) {
    if (_disposed) return;
    if (link.isUp) {
      _sendSnapshot(link);
      // Repeated in case the first one was sent before they were listening.
      _after(const Duration(milliseconds: 350), () => _sendSnapshot(link));
      unawaited(MaglisPlatform.applyPreferredSpeaker());
    }
    _ping();
    onChanged();
  }

  /// Several relays usually come back within the same moment.
  void _reconnect() {
    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(const Duration(milliseconds: 300), () {
      // Nobody is missing in a full room, and a stranger should not hear it.
      if (!_isFull || _links.values.any((link) => !link.isUp)) {
        unawaited(_signaling.send('beacon'));
      }
      _retryLinks();
    });
  }

  /// Retries every link that is down right now.
  void retryConnections() {
    _signaling.check();
    _retryLinks();
  }

  void _retryLinks() {
    for (final link in _links.values) {
      link.retry();
    }
  }

  Future<void> _watchConnectivity() async {
    try {
      _connectivity = await Connectivity().checkConnectivity();
      if (_disposed) return;
      _connectivitySub = Connectivity().onConnectivityChanged.listen((now) {
        final online = hasConnectivityResult(now);
        final changed = !setEquals(_connectivity.toSet(), now.toSet());
        _connectivity = now;
        if (!changed || !online) return;
        _networkTimer?.cancel();
        _networkTimer = Timer(const Duration(milliseconds: 650), () {
          _signaling.networkChanged();
          for (final link in _links.values) {
            link.networkChanged();
          }
        });
      });
    } catch (_) {} // Not every platform reports this; links recover anyway.
  }

  void _after(Duration delay, VoidCallback action) {
    late final Timer timer;
    timer = Timer(delay, () {
      _timers.remove(timer);
      action();
    });
    _timers.add(timer);
  }

  // ── Signals ───────────────────────────────────────────────────────────────

  /// Through somebody linked with both of us if possible: that is faster than
  /// any relay and costs none. A link that stays down tries both ways.
  Future<void> _signalTo(
      String id, String type, Map<String, dynamic> data) async {
    final friend = _links.values
        .where((link) => link.isUp && link.sees.contains(id))
        .firstOrNull;
    friend?.send(MaglisPacket(
      type: MaglisPacketType.signal,
      senderId: localPeerId,
      signal: MaglisSignal(
          type: type, senderId: localPeerId, targetId: id, data: data),
    ).pack());
    if (friend == null || (_links[id]?.isStuck ?? true)) {
      await _signaling.send(type, targetId: id, data: data);
    }
  }

  void _onSignal(MaglisSignal signal) {
    final id = signal.senderId;
    if (_disposed || _departed.contains(id)) return;
    switch (signal.type) {
      case 'leave':
        _onGoodbye(id);
      case 'join_probe':
        _answerProbe(id);
      case 'floor':
        final packet = MaglisPacket.unpack(
            base64Decode(signal.data['p'] as String),
            from: id);
        _links[id]?.quiet = 0;
        if (packet != null) _onPacket(packet);
      case 'beacon' || 'reconnect_request' || 'offer' || 'answer' || 'ice_batch':
        final isNew = !_links.containsKey(id);
        final link = _admit(id, connect: signal.type != 'offer');
        if (link == null) return;
        link.quiet = 0;
        if (signal.type == 'beacon') {
          if (!isNew) link.retry();
        } else if (!isNew || signal.type != 'reconnect_request') {
          link.onSignal(signal.type, signal.data);
        }
    }
  }

  /// Someone asks whether they can join. "Full" goes out at once; "welcome"
  /// waits a moment while others are here, in case one of them knows better.
  void _answerProbe(String id) {
    void answer() {
      if (_disposed) return;
      unawaited(_isFull
          ? _signaling.send('join_reject', targetId: id)
          : _signaling.send('join_ack', targetId: id));
    }

    _links.isEmpty || _isFull
        ? answer()
        : _after(const Duration(milliseconds: 250), answer);
  }

  // ── Packets ───────────────────────────────────────────────────────────────

  void sendPacket(MaglisPacket packet) {
    if (!_disposed) _sendToAll(packet);
  }

  /// Claims and releases also travel over signaling, so whoever is reciting
  /// stops at once even while the direct link is down.
  void sendFloor(MaglisPacket packet) {
    sendPacket(packet);
    unawaited(
        _signaling.send('floor', data: {'p': base64Encode(packet.pack())}));
  }

  void _sendToAll(MaglisPacket packet) {
    final bytes = packet.pack();
    for (final link in _links.values) {
      link.send(bytes);
    }
  }

  void _sendSnapshot(MaglisLink link) {
    if (link.isUp) link.send(onBuildSnapshot().pack());
  }

  void _onMessage(MaglisLink link, Uint8List bytes) {
    final packet = MaglisPacket.unpack(bytes, from: link.peerId);
    if (packet == null || _disposed) return;
    link.quiet = 0;
    // Only about the direct link itself, so never taken from anyone else.
    if (packet.type == MaglisPacketType.ping) {
      if (packet.senderId == link.peerId) _onPing(link, packet);
    } else if (packet.type == MaglisPacketType.leave) {
      if (packet.senderId == link.peerId) _onGoodbye(link.peerId);
    } else if (packet.signal case final signal?) {
      signal.targetId == localPeerId
          ? _onSignal(signal)
          : _links[signal.targetId]?.send(bytes);
    } else {
      _onPacket(packet);
    }
  }

  void _onPing(MaglisLink link, MaglisPacket ping) {
    final sees = ping.peers.toSet();
    link.hasReserve = ping.hasReserve;
    final lost = link.sees.difference(sees);
    link.sees = sees;
    // From now on we pass on what they no longer get directly: fill the gap.
    if (lost.any((id) => !_departed.contains(id))) _sendSnapshot(link);
    sees.forEach(_admit);
  }

  void _onPacket(MaglisPacket packet) {
    final sender = packet.senderId;
    if (sender == localPeerId || _departed.contains(sender)) return;
    // The same packet can arrive directly, relayed and through signaling.
    switch (packet.type) {
      case MaglisPacketType.recitationUpdate:
        if (packet.seq <= (_lastSeq[sender] ?? -1)) return;
        _lastSeq[sender] = packet.seq;
        _passOn(packet);
      case MaglisPacketType.snapshot:
        if (packet.seq > (_lastSeq[sender] ?? -1)) {
          _lastSeq[sender] = packet.seq;
        }
      default:
        if (packet.ts > (_lastFloorTs[sender] ?? 0)) {
          _lastFloorTs[sender] = packet.ts;
          _passOn(packet);
        }
    }
    onPacket(packet);
  }

  /// To those without a direct link to the sender, one hop at most.
  void _passOn(MaglisPacket packet) {
    final bytes = packet.pack(relayed: true);
    for (final link in _links.values) {
      if (link.peerId != packet.senderId &&
          !link.sees.contains(packet.senderId)) {
        link.send(bytes);
      }
    }
  }

  // ── Voice ─────────────────────────────────────────────────────────────────

  void setMicMuted(bool muted) {
    _audio.isMuted = muted;
    if (!muted && _audio.microphone == null) unawaited(_openMicrophone());
  }

  /// Links made before it was open get their voice then.
  Future<void> _openMicrophone() async {
    if (await _audio.openMicrophone() == null || _disposed) return;
    for (final link in _links.values) {
      link.addMicrophone();
    }
  }

  /// Voice is nearly all of the traffic: while someone recites, only they need
  /// full Tajweed quality and everyone else talks at clear speech quality.
  int get _voiceBitrate =>
      _activeReciterId == null || _activeReciterId == localPeerId
          ? MaglisVoiceRate.reciter
          : MaglisVoiceRate.listener;

  void updateActiveFloor(String? activeReciterId) {
    if (_activeReciterId == activeReciterId) return;
    _activeReciterId = activeReciterId;
    _audio.isReciting = activeReciterId == localPeerId;
    for (final link in _links.values) {
      link.maxBitrate = _voiceBitrate;
    }
    unawaited(MaglisPlatform.applyPreferredSpeaker());
  }
}
