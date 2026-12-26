import 'dart:async';
import 'dart:collection';
import 'package:flutter/foundation.dart' show kIsWeb;
import '../../core/quran_coordinate.dart' show QuranTypography;
import 'maglis_config.dart';
import 'maglis_relay.dart';
import 'maglis_signal.dart';

enum MaglisJoinResult { success, notFound, full, error }

/// Introduces peers to each other over several relays at once.
///
/// The free public Nostr relays carry everything. Cloudflare allows a limited
/// number of requests a day, so it is only the reserve: one person per room
/// listens there in silence, which costs nothing, for somebody who cannot get
/// through to the public relays. Only the two of them ever speak there.
class MaglisRelayFleet implements MaglisSignaling {
  final String roomCode;
  final String localPeerId;
  @override
  void Function(MaglisSignal signal)? onSignal;
  @override
  void Function()? onConnected;

  late final List<MaglisRelay> publicRelays;
  late final MaglisRelay reserve;
  final String _privateKey = MaglisCrypto.randomHex32();

  /// Peers last heard through the reserve only, and at which check that was.
  final Map<String, int> _onReserve = {};

  /// The latest signal of each kind that is waiting for a relay.
  final Map<String, (String type, String content, String? targetId)> _waiting =
      {};

  /// Recent messages, and whether a public relay delivered them.
  final LinkedHashMap<String, bool> _seen = LinkedHashMap();
  final DateTime _startedAt = DateTime.now();

  /// What was sent lately, to repeat it if our clock turns out to be wrong.
  final List<String> _sent = [];
  bool _isClockChecked = false;
  Completer<void>? _opened;
  Completer<MaglisJoinResult>? _answer;
  Timer? _checkTimer;
  int _checks = 0;

  /// The check at which the reserve last heard that we are here.
  int? _announcedAt;
  bool _disposed = false;

  MaglisRelayFleet({required String roomCode, required this.localPeerId})
      : roomCode = QuranTypography.toWesternDigits(roomCode.trim()) {
    publicRelays = [
      for (final url in MaglisConfig.publicRelays)
        MaglisRelay(
          url: Uri.parse(url),
          tags: () => MaglisCrypto.activeBlindedTags(this.roomCode),
          onOpen: _onOpen,
          onEvent: _onEvent,
          onRefused: _onRefused,
        ),
    ];
    reserve = MaglisRelay(
      url: Uri.parse('${MaglisConfig.reserveRelay}/room/${this.roomCode}'),
      // Every room has a relay of its own there, so its tag never has to change.
      tags: () => const [_reserveTag],
      onOpen: _onOpen,
      onEvent: _onEvent,
      // Answered at the edge, without waking the room.
      ping: 'ping',
      pingInterval: const Duration(seconds: 50),
      maxPause: const Duration(minutes: 5),
    );
  }

  static const String _reserveTag = 'room';

  Iterable<MaglisRelay> get _openPublic => publicRelays.where((r) => r.isOpen);
  bool get isConnected => reserve.isOpen || _openPublic.isNotEmpty;

  @override
  bool get hasReserve => reserve.isOpen;

  @override
  void openReserve() {
    if (!_disposed && !reserve.isPausing) unawaited(reserve.open());
  }

  /// Completes as soon as one relay is open. The reserve joins in when none of
  /// the public ones is within 2.5 seconds. Relays repeat failed attempts, so a
  /// moment without internet does not end it.
  @override
  Future<bool> connect() async {
    _checkTimer ??=
        Timer.periodic(const Duration(seconds: 25), (_) => _checkOpen());
    for (final relay in publicRelays) {
      unawaited(relay.open());
    }
    final opened = _opened = Completer<void>();
    Future<bool> isOpenWithin(int ms) async {
      if (!isConnected) {
        await opened.future
            .timeout(Duration(milliseconds: ms), onTimeout: () {});
      }
      return isConnected;
    }

    if (await isOpenWithin(2500)) return true;
    openReserve();
    return isOpenWithin(4000);
  }

  /// Asks for a meeting with this code that has a free place. The connections
  /// stay open, ready for joining it.
  Future<MaglisJoinResult> findRoom() async {
    final answer = _answer = Completer<MaglisJoinResult>();
    void found(MaglisJoinResult result) {
      if (!answer.isCompleted) answer.complete(result);
    }

    final timers = <Timer>[];
    void after(int ms, void Function() action) =>
        timers.add(Timer(Duration(milliseconds: ms), action));

    onSignal = (signal) {
      switch (signal.type) {
        case 'join_ack':
          found(MaglisJoinResult.success);
        case 'join_reject':
          found(MaglisJoinResult.full);
        case 'beacon' || 'offer' || 'floor':
          // It exists; if it is full, that answer is on its way.
          after(450, () => found(MaglisJoinResult.success));
      }
    };
    try {
      if (!await connect()) return MaglisJoinResult.error;
      unawaited(send('join_probe'));
      // Again for relays that opened later. Only when nobody answers at all, the
      // host may be one who has nothing but the reserve.
      after(750, () => send('join_probe'));
      after(3000, () {
        onConnected = () => send('join_probe');
        openReserve();
      });
      after(7000, () => found(MaglisJoinResult.notFound));
      return await answer.future;
    } finally {
      for (final timer in timers) {
        timer.cancel();
      }
      onSignal = onConnected = null;
    }
  }

  void _checkOpen() {
    _checks++;
    for (final relay in publicRelays) {
      relay.check();
    }
    if (_checks % 3 == 0) _checkReserve();
  }

  /// Elsewhere the free pings of the WebSocket protocol do this.
  void _checkReserve() {
    if (kIsWeb) reserve.check();
  }

  @override
  void check() {
    for (final relay in publicRelays) {
      relay.isOpen ? relay.check() : unawaited(relay.open());
    }
    _checkReserve();
  }

  @override
  void networkChanged() {
    for (final relay in publicRelays) {
      relay.reopen();
    }
    if (reserve.isOpen || reserve.isPausing) reserve.reopen();
  }

  @override
  Future<void> send(
    String type, {
    String? targetId,
    Map<String, dynamic> data = const {},
  }) async {
    if (_disposed) return;
    final signal = MaglisSignal(
      type: type,
      senderId: localPeerId,
      targetId: targetId,
      data: {
        ...data,
        'auth': MaglisCrypto.admissionToken(roomCode, localPeerId),
      },
    );
    final content = await MaglisCrypto.encrypt(signal.pack(), roomCode);
    if (!isConnected) {
      _waiting['$type $targetId'] = (type, content, targetId);
      return;
    }
    await _publish(type, content, targetId);
  }

  Future<void> _publish(String type, String content, String? targetId) async {
    if (reserve.isOpen && _needsReserve(type, targetId)) {
      if (type == 'beacon') _announcedAt = _checks;
      reserve.send(await _sign(const [_reserveTag], content));
    }
    if (_openPublic.isEmpty) return;
    if (!_isClockChecked) _sent.add(content);
    if (_sent.length > 10) _sent.removeAt(0);
    await _publishPublicly(content);
  }

  Future<void> _publishPublicly(String content) async {
    final frame = await _sign(MaglisCrypto.activeBlindedTags(roomCode), content);
    for (final relay in _openPublic) {
      relay.send(frame);
    }
  }

  Future<String> _sign(List<String> tags, String content) =>
      MaglisCrypto.signNostrEvent(
          privateKey: _privateKey, tags: tags, content: content);

  Future<void> _onRefused(MaglisRelay relay, String reason) async {
    final isAboutTime = reason.contains('expired') ||
        reason.contains('created_at') ||
        reason.contains('too late');
    if (_isClockChecked || !isAboutTime) return;
    _isClockChecked = true;
    _isClockChecked = await MaglisClock.readFrom(relay.url);
    if (!_isClockChecked || _disposed) return;
    for (final relay in publicRelays) {
      relay.check(); // The tags to listen for depend on the time, too.
    }
    final missed = List.of(_sent);
    _sent.clear();
    for (final content in missed) {
      await _publishPublicly(content);
    }
  }

  bool _needsReserve(String type, String? targetId) {
    if (type == 'join_probe') return true;
    final isAlone = _openPublic.isEmpty;
    if (targetId != null) return isAlone || _onReserve.containsKey(targetId);
    // Whoever is silent there for two minutes is linked by now, or gone.
    final isUsed = isAlone || _onReserve.values.any((c) => _checks - c <= 5);
    if (type != 'beacon') return isUsed;
    // Newcomers announce themselves, so once is enough, and every 5 minutes for
    // rooms that fell apart.
    final last = _announcedAt;
    return last == null || isUsed && _checks - last >= 12;
  }

  void _onOpen(MaglisRelay relay) {
    if (_opened?.isCompleted == false) _opened!.complete();
    if (relay == reserve) {
      _announcedAt = null;
    } else if (reserve.isPausing) {
      reserve.close(); // It was our own internet that was gone.
    }
    unawaited(_sendWaiting());
    onConnected?.call();
  }

  Future<void> _sendWaiting() async {
    final waiting = List.of(_waiting.values);
    _waiting.clear();
    for (final (type, content, targetId) in waiting) {
      await _publish(type, content, targetId);
    }
  }

  Future<void> _onEvent(MaglisRelay relay, Map<String, dynamic> event) async {
    final content = event['content'], createdAt = event['created_at'];
    if (_disposed || content is! String) return;
    final isPublic = relay != reserve, wasPublic = _seen[content];
    // Left over from an earlier meeting. The reserve keeps nothing, and accepts
    // any clock.
    if (isPublic &&
        createdAt is int &&
        createdAt < MaglisClock.secondsAt(_startedAt) - 900) {
      return;
    }
    if (wasPublic != null && (wasPublic || !isPublic)) return;
    _seen[content] = isPublic;
    if (_seen.length > 200) _seen.remove(_seen.keys.first);

    final clear = await MaglisCrypto.decrypt(content, roomCode);
    if (clear == null || _disposed) return;
    final MaglisSignal signal;
    try {
      signal = MaglisSignal.unpack(clear);
    } catch (_) {
      return;
    }
    final sender = signal.senderId, auth = signal.data['auth'];
    if (sender.isEmpty || sender == localPeerId) return;
    if (signal.targetId != null && signal.targetId != localPeerId) return;
    if (auth is! String ||
        !MaglisCrypto.verifyAdmissionToken(roomCode, sender, auth)) {
      return;
    }
    isPublic ? _onReserve.remove(sender) : _onReserve[sender] = _checks;
    if (wasPublic == null) onSignal?.call(signal);
  }

  @override
  void dispose() {
    _disposed = true;
    if (_opened?.isCompleted == false) _opened!.complete();
    if (_answer?.isCompleted == false) {
      _answer!.complete(MaglisJoinResult.error);
    }
    _checkTimer?.cancel();
    for (final relay in [...publicRelays, reserve]) {
      relay.close();
    }
    _waiting.clear();
  }
}
