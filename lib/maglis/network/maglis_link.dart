import 'dart:async';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'maglis_media_helper.dart';

/// The direct WebRTC connection to one participant: voice, plus one ordered
/// and reliable DataChannel.
///
/// Only the lower peer ID makes offers, so two offers never cross. Every signal
/// names its connection (`s`) and the offer inside it (`r`), so lost, late and
/// repeated signals are harmless. While the link is down one timer keeps
/// trying, without giving up: it repeats an unanswered offer, then restarts
/// ICE, then rebuilds the connection. The answering side asks for the same with
/// `reconnect_request`.
class MaglisLink {
  final String peerId;
  final bool offers;
  final Future<RTCPeerConnection> Function() openConnection;
  final Future<MediaStream?> Function() microphone;
  final Future<void> Function(String type, Map<String, dynamic> data) signal;
  final void Function(MaglisLink link) onChanged;

  /// The channel has room again after messages had to be skipped.
  final void Function(MaglisLink link) onMissed;
  final void Function(MaglisLink link, Uint8List bytes) onMessage;
  final void Function(MaglisLink link, RTCTrackEvent event) onVoice;

  MaglisLink({
    required this.peerId,
    required this.offers,
    required this.openConnection,
    required this.microphone,
    required this.signal,
    required this.onChanged,
    required this.onMissed,
    required this.onMessage,
    required this.onVoice,
  });

  static const int _maxBuffered = 128 * 1024;

  /// Beats without any message before a connection that claims to be up is
  /// taken for dead. Peers ping each other on every beat.
  static const int _silentLimit = 6;

  RTCPeerConnection? _pc;
  RTCDataChannel? _channel;

  /// Names the current connection; every new one has a higher number.
  int _session = 0;
  int _round = 0;

  /// The round whose remote description is applied, or -1.
  int _agreed = -1;
  bool _iceUp = false;
  bool _broken = false;
  bool _wasUp = false;
  bool _missed = false;
  bool _closed = false;
  int _attempts = 0;
  int _silent = 0;
  int _beatsDown = 0;
  Timer? _retry;
  Timer? _iceTimer;
  final List<Map<String, dynamic>> _ownCandidates = [];
  final List<(int, int, RTCIceCandidate)> _earlyCandidates = [];
  Future<void> _work = Future.value();

  final MaglisVoiceRate _rate = MaglisVoiceRate();
  int _maxBitrate = MaglisVoiceRate.reciter;
  int? _appliedBitrate;

  /// Beats since anything at all was heard from this participant.
  int quiet = 0;

  /// Peers this participant reports a direct link with.
  Set<String> sees = const {};

  /// Whether they listen on the reserve relay for the room.
  bool hasReserve = false;

  bool get _channelOpen =>
      _channel?.state == RTCDataChannelState.RTCDataChannelOpen;

  bool get isUp => _iceUp && _channelOpen && !_broken;

  /// Down for 16 seconds despite trying: worth telling the user.
  bool get isStuck => _beatsDown >= 4;

  /// Connects now instead of waiting for the next attempt.
  void retry() {
    if (!isUp) _enqueue(_attempt);
  }

  /// The device moved to another network, so the old addresses are useless.
  void networkChanged() {
    if (_agreed < 0) _broken = true;
    _enqueue(() => _attempt(force: true));
  }

  /// The microphone opened only after this link was made.
  void addMicrophone() => _enqueue(() async {
        final pc = _pc;
        if (pc != null && await _addVoice(pc)) await _attempt(force: true);
      });

  void onSignal(String type, Map<String, dynamic> data) {
    final session = data['s'] as int? ?? 0;
    final round = data['r'] as int? ?? 0;
    switch (type) {
      case 'offer' when !offers:
        _enqueue(() => _onOffer(session, round, data));
      case 'answer' when offers:
        _enqueue(() => _onAnswer(session, round, data));
      case 'ice_batch':
        _enqueue(() => _onCandidates(session, round, data));
      case 'reconnect_request' when offers:
        _enqueue(() async {
          final agreed = _agreed >= 0;
          // Sent before they accepted the current connection.
          if (agreed && session > 0 && session < _session) return;
          // They no longer hold it, or know a newer one than we do.
          if (session > _session ||
              agreed && (session == 0 || data['lost'] == true)) {
            _broken = true;
            _session = max(_session, session);
          }
          await _attempt(force: true);
        });
    }
  }

  /// Called on every heartbeat of the room.
  void beat() {
    quiet++;
    if (!isUp) {
      if (++_beatsDown == 4) onChanged(this);
      return;
    }
    if (++_silent >= _silentLimit) {
      _fail();
      retry();
    } else {
      unawaited(_adaptVoice());
    }
  }

  /// Skipped while the link is down: a snapshot follows as soon as it is up.
  void send(Uint8List bytes) {
    final channel = _channel;
    if (channel == null || !_channelOpen) return;
    if ((channel.bufferedAmount ?? 0) > _maxBuffered) {
      _missed = true;
      return;
    }
    unawaited(channel
        .send(RTCDataChannelMessage.fromBinary(bytes))
        .catchError((_) => _missed = true));
  }

  set maxBitrate(int value) {
    _maxBitrate = value;
    unawaited(_applyBitrate());
  }

  Future<void> close() {
    _closed = true;
    _retry?.cancel();
    return _work = _work.then((_) => _closeConnection());
  }

  // ── One attempt at a time ─────────────────────────────────────────────────

  void _enqueue(Future<void> Function() job) {
    _work = _work.then((_) async {
      if (_closed) return;
      try {
        await job().timeout(const Duration(seconds: 10));
      } catch (e) {
        if (kDebugMode) debugPrint('[MaglisLink] $peerId: $e');
        if (_closed) return;
        _fail();
        if (!(_retry?.isActive ?? false)) _arm(_pause);
      }
    });
  }

  Duration get _pause => Duration(seconds: min(1 + _attempts, 15));

  void _arm(Duration delay) {
    _retry?.cancel();
    if (!_closed) _retry = Timer(delay, () => _enqueue(_attempt));
  }

  /// [force]: a link that is up needs new addresses or a new voice track.
  Future<void> _attempt({bool force = false}) async {
    if (isUp && !force && _agreed == _round) return;
    _attempts++;
    _arm(_pause);
    if (!offers) {
      return _requestOffer(lost: _broken);
    }
    final pc = _pc;
    if (pc == null || _broken || (_agreed >= 0 && _attempts % 4 == 0)) {
      return _rebuild();
    }
    // Still unanswered: the offer or its answer was lost.
    if (_agreed != _round) return _sendDescription('offer');
    if (!kIsWeb) await pc.restartIce();
    await _offer(pc, iceRestart: true);
  }

  Future<void> _requestOffer({required bool lost}) =>
      signal('reconnect_request', {'s': _session, if (lost) 'lost': true});

  Future<void> _rebuild() async {
    await _closeConnection();
    _session = max(DateTime.now().millisecondsSinceEpoch, _session + 1);
    final pc = await _open();
    _bindChannel(await pc.createDataChannel(
      'maglis_data',
      RTCDataChannelInit()
        ..ordered = true
        ..binaryType = 'binary',
    ));
    await _offer(pc);
  }

  Future<void> _offer(RTCPeerConnection pc, {bool iceRestart = false}) async {
    final offer = await pc.createOffer({
      'mandatory': {'OfferToReceiveAudio': true, 'OfferToReceiveVideo': false},
      'optional': [
        if (iceRestart) {'iceRestart': true},
      ],
      // Browsers read these two instead.
      'offerToReceiveAudio': true,
      'iceRestart': iceRestart,
    });
    _round++;
    await _setLocal(pc, offer);
    await _sendDescription('offer');
  }

  Future<void> _onOffer(int session, int round, Map<String, dynamic> data) async {
    if (session < _session) return;
    if (session == _session && !_broken) {
      if (round < _agreed) return;
      if (round == _agreed) return _sendDescription('answer'); // It was lost.
    } else if (data['new'] != true) {
      // It continues a connection we no longer have.
      return _requestOffer(lost: true);
    }
    if (session != _session || _broken || _pc == null) {
      await _closeConnection();
      _session = session;
      await _open();
    }
    final pc = _pc!;
    _arm(const Duration(seconds: 8));
    _round = round;
    await _agree(pc, data['sdp'] as String, 'offer');
    await _setLocal(pc, await pc.createAnswer(const {}));
    await _sendDescription('answer');
  }

  Future<void> _onAnswer(int session, int round, Map<String, dynamic> data) async {
    final pc = _pc;
    if (pc == null ||
        session != _session ||
        round != _round ||
        _agreed == round) {
      return;
    }
    await _agree(pc, data['sdp'] as String, 'answer');
    isUp ? _retry?.cancel() : _arm(const Duration(seconds: 8));
  }

  Future<void> _agree(RTCPeerConnection pc, String sdp, String type) async {
    await pc.setRemoteDescription(RTCSessionDescription(sdp, type));
    _agreed = _round;
    final early = List.of(_earlyCandidates);
    _earlyCandidates.clear();
    for (final (session, round, candidate) in early) {
      await _addCandidate(session, round, candidate);
    }
  }

  static Future<void> _setLocal(
          RTCPeerConnection pc, RTCSessionDescription d) =>
      pc.setLocalDescription(RTCSessionDescription(
          MaglisMediaHelper.mungeOpusSdp(d.sdp ?? ''), d.type));

  /// The current description holds every address found so far, so repeating it
  /// also replaces lost candidates.
  Future<void> _sendDescription(String type) async {
    final sdp = (await _pc?.getLocalDescription())?.sdp;
    if (sdp == null || _closed) return;
    await signal(type, {
      's': _session,
      'r': _round,
      if (type == 'offer' && _agreed < 0) 'new': true,
      'sdp': MaglisMediaHelper.mungeOpusSdp(sdp),
    });
  }

  // ── ICE candidates ────────────────────────────────────────────────────────

  void _sendCandidate(RTCIceCandidate c) {
    if (!MaglisMediaHelper.isValidCandidate(c.candidate)) return;
    _ownCandidates.add(c.toMap().cast<String, dynamic>());
    if (_iceTimer?.isActive ?? false) return;
    final session = _session, round = _round;
    _iceTimer = Timer(const Duration(milliseconds: 80), () {
      final list = List.of(_ownCandidates);
      _ownCandidates.clear();
      if (_closed || list.isEmpty) return;
      unawaited(signal(
          'ice_batch', {'s': session, 'r': round, 'candidates': list}));
    });
  }

  Future<void> _onCandidates(
      int session, int round, Map<String, dynamic> data) async {
    for (final c in data['candidates'] as List) {
      if (!MaglisMediaHelper.isValidCandidate(c['candidate'] as String?)) {
        continue;
      }
      await _addCandidate(
        session,
        round,
        RTCIceCandidate(c['candidate'] as String?, c['sdpMid'] as String?,
            c['sdpMLineIndex'] as int?),
      );
    }
  }

  /// Keeps candidates that overtook their offer or answer until it arrives.
  Future<void> _addCandidate(
      int session, int round, RTCIceCandidate candidate) async {
    if (session < _session || (session == _session && round < _agreed)) return;
    if (session == _session && round == _agreed && !_broken) {
      try {
        await _pc?.addCandidate(candidate);
      } catch (_) {} // One unusable address of many.
    } else if (_earlyCandidates.length < 100) {
      _earlyCandidates.add((session, round, candidate));
    }
  }

  // ── The connection itself ─────────────────────────────────────────────────

  Future<RTCPeerConnection> _open() async {
    final pc = await openConnection();
    if (_closed) {
      await _dispose(pc);
      throw StateError('left while connecting');
    }
    _pc = pc;
    pc.onIceCandidate = _sendCandidate;
    pc.onIceConnectionState = (state) {
      switch (state) {
        case RTCIceConnectionState.RTCIceConnectionStateConnected ||
              RTCIceConnectionState.RTCIceConnectionStateCompleted:
          _iceUp = true;
        case RTCIceConnectionState.RTCIceConnectionStateDisconnected:
          // Usually heals by itself within a moment.
          _iceUp = false;
          _arm(const Duration(seconds: 2));
        case RTCIceConnectionState.RTCIceConnectionStateFailed:
          _iceUp = false;
          _arm(Duration(seconds: min(_attempts, 10)));
        default:
          return;
      }
      _update();
    };
    pc.onDataChannel = _bindChannel;
    pc.onTrack = (event) {
      if (event.track.kind == 'audio') onVoice(this, event);
    };
    await _addVoice(pc);
    return pc;
  }

  void _bindChannel(RTCDataChannel channel) {
    _channel = channel;
    channel.bufferedAmountLowThreshold = _maxBuffered ~/ 2;
    channel.onBufferedAmountLow = (_) {
      if (!_missed) return;
      _missed = false;
      onMissed(this);
    };
    channel.onMessage = (message) {
      if (!message.isBinary) return;
      _silent = 0;
      onMessage(this, message.binary);
    };
    channel.onDataChannelState = (state) {
      if (state == RTCDataChannelState.RTCDataChannelClosed) {
        _fail();
        _arm(const Duration(seconds: 1));
      }
      _update();
    };
    _update();
  }

  /// Marks the connection as beyond repair, so the next attempt rebuilds it.
  void _fail() {
    _broken = true;
    _update();
  }

  void _update() {
    if (_closed || isUp == _wasUp) return;
    _wasUp = isUp;
    if (_wasUp) {
      _attempts = _silent = _beatsDown = 0;
      if (_agreed == _round) _retry?.cancel();
      _appliedBitrate = null;
      unawaited(_applyBitrate());
    }
    onChanged(this);
  }

  Future<void> _closeConnection() async {
    final pc = _pc, channel = _channel;
    _pc = _channel = null;
    _iceUp = _broken = _missed = false;
    _round = 0;
    _agreed = -1;
    _iceTimer?.cancel();
    _ownCandidates.clear();
    channel?.onDataChannelState = null;
    channel?.onMessage = null;
    channel?.onBufferedAmountLow = null;
    _update();
    if (pc != null) await _dispose(pc);
  }

  static Future<void> _dispose(RTCPeerConnection pc) async {
    pc.onIceCandidate = null;
    pc.onIceConnectionState = null;
    pc.onDataChannel = null;
    pc.onTrack = null;
    try {
      await pc.close();
      await pc.dispose();
    } catch (_) {}
  }

  // ── Voice ─────────────────────────────────────────────────────────────────

  /// Returns whether a track was added, which needs a new offer to be heard.
  Future<bool> _addVoice(RTCPeerConnection pc) async {
    final stream = await microphone();
    final track = stream?.getAudioTracks().firstOrNull;
    if (track == null) return false;
    if ((await pc.getSenders()).any((s) => s.track?.kind == 'audio')) {
      return false;
    }
    await pc.addTrack(track, stream!);
    return true;
  }

  /// Lowers the voice bitrate while this path loses or delays packets.
  Future<void> _adaptVoice() async {
    try {
      for (final report in await _pc?.getStats() ?? const <StatsReport>[]) {
        if (report.type != 'remote-inbound-rtp') continue;
        final values = report.values;
        _rate.measure(
          loss: (values['fractionLost'] as num?)?.toDouble() ?? 0,
          roundTrip: (values['roundTripTime'] as num?)?.toDouble() ?? 0,
        );
        return await _applyBitrate();
      }
    } catch (_) {}
  }

  Future<void> _applyBitrate() async {
    final bitrate = _rate.of(_maxBitrate);
    final pc = _pc;
    if (pc == null || !isUp || bitrate == _appliedBitrate) return;
    _appliedBitrate = bitrate;
    try {
      for (final sender in await pc.getSenders()) {
        if (sender.track?.kind != 'audio') continue;
        final parameters = sender.parameters;
        parameters.encodings?.forEach((e) => e.maxBitrate = bitrate);
        await sender.setParameters(parameters);
      }
    } catch (_) {
      _appliedBitrate = null;
    }
  }
}

/// Picks the voice bitrate of one link. Full quality by default; on a path that
/// cannot carry it, less bitrate sounds far better than missing audio.
class MaglisVoiceRate {
  static const int reciter = 64000;
  static const int listener = 24000;
  static const int _lowest = 12000;

  int _step = 0;
  int _good = 0;
  double _bestRoundTrip = double.infinity;

  int of(int maximum) => max(_lowest, maximum >> _step);

  /// One report per heartbeat: down at once, back up after four good ones.
  void measure({required double loss, required double roundTrip}) {
    if (roundTrip > 0) _bestRoundTrip = min(_bestRoundTrip, roundTrip);
    final queueing = roundTrip > max(0.6, _bestRoundTrip * 3);
    if (loss > 0.08 || queueing) {
      _good = 0;
      _step = min(_step + 1, 2);
    } else if (loss < 0.02 && _step > 0 && ++_good >= 4) {
      _good = 0;
      _step--;
    }
  }
}
