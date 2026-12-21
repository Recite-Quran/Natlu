import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'package:web_socket_channel/web_socket_channel.dart';
import '../maglis_core.dart';
import 'maglis_config_manager.dart';
import 'maglis_reconnection_scheduler.dart';
import 'maglis_room_discovery.dart';

/// MaglisRelayFleet
///
/// Encapsulates multi-relay Nostr signaling transport (noscall pattern).
/// Manages WebSocket connection pools, ping/pong heartbeats, cryptographic signal
/// encryption/signing, and ephemeral room presence verification.
/// Integrated with [MaglisReconnectionScheduler] for jittered exponential backoff.
class MaglisRelayFleet {
  final String roomCode;
  final String localPeerId;
  final bool Function() isHost;
  final Function(MaglisSignal signal) onSignalReceived;
  final void Function(String url)? onRelayConnected;

  MaglisRelayFleet({
    required this.roomCode,
    required this.localPeerId,
    required this.isHost,
    required this.onSignalReceived,
    this.onRelayConnected,
  });

  late final String privHex = MaglisCrypto.randomHex32();
  String? _pubHex;
  List<String> get activeTags => MaglisCrypto.activeBlindedTags(roomCode);

  final Map<String, WebSocketChannel> sockets = {};
  final Map<String, Future<bool>> _inFlightConnections = {};
  final Set<WebSocketChannel> _inFlightSockets = {};
  final Map<WebSocketChannel, StreamSubscription<dynamic>> _socketSubs = {};
  final Map<WebSocketChannel, String> _socketSubIds = {};
  final Set<String> reconnectingRelays = {};
  final LinkedHashSet<String> seenNostrIds = LinkedHashSet<String>();
  final List<String> pendingOutboundSignals = [];
  final MaglisReconnectionScheduler _reconnectionScheduler =
      MaglisReconnectionScheduler();

  bool hasNetworkConnectivity = true;
  bool disposed = false;
  int _connectionEpoch = 0;
  bool isSocketSubscribed = false;
  String? lastSubId;
  DateTime lastRelayFrameTime = DateTime.now();
  final int engineStartTime = DateTime.now().millisecondsSinceEpoch ~/ 1000;

  Timer? relayHeartbeatTimer;
  static const int targetRelayCount = 3;

  List<String> get roomRelays =>
      MaglisConfigManager.roomRelaysForCode(roomCode);

  List<String> get targetRelayUrls {
    final list = roomRelays;
    if (list.isEmpty) return const [];

    // Prioritize the relay confirmed active during room discovery
    final cached = MaglisRoomDiscovery.getCachedRelayForRoom(roomCode);
    if (cached != null && list.contains(cached)) {
      final prioritized = [cached, ...list.where((r) => r != cached)];
      return prioritized.take(targetRelayCount).toList();
    }
    return list.take(targetRelayCount).toList();
  }

  static String formatRelayUrl(String baseUrl, String room) {
    try {
      final uri = Uri.parse(baseUrl);
      if (uri.host.contains('workers.dev')) {
        final cleanRoom = normalizeArabicDigits(room.trim()).toLowerCase();
        return uri.replace(
          path: '/room/$cleanRoom',
          queryParameters: {'room': cleanRoom},
        ).toString();
      }
    } catch (_) {}
    return baseUrl;
  }

  Future<bool> connectRelayFleet({
    Duration timeout = const Duration(seconds: 6),
  }) async {
    if (disposed) return false;
    final targets = targetRelayUrls;
    final futures = <Future<bool>>[];
    for (final url in targets) {
      if (!sockets.containsKey(url) && !reconnectingRelays.contains(url)) {
        futures.add(connectRelay(url));
      }
    }
    if (futures.isNotEmpty) {
      final anySuccess = Completer<void>();
      for (final f in futures) {
        unawaited(
          f.then((ok) {
            if (ok && !anySuccess.isCompleted) anySuccess.complete();
          }),
        );
      }
      await Future.any([
        Future.wait(futures),
        anySuccess.future,
        Future.delayed(timeout),
      ]);
    }
    return sockets.isNotEmpty && isSocketSubscribed;
  }

  Future<bool> connectRelay(String url) {
    if (disposed) return Future.value(false);
    if (sockets.containsKey(url)) return Future.value(true);
    final existingInFlight = _inFlightConnections[url];
    if (existingInFlight != null) {
      return existingInFlight;
    }

    final future = _connectRelayInternal(url);
    _inFlightConnections[url] = future;
    future.whenComplete(() {
      if (_inFlightConnections[url] == future) {
        _inFlightConnections.remove(url);
      }
    });
    return future;
  }

  void _closeSocketCleanly(WebSocketChannel ws) {
    _inFlightSockets.remove(ws);
    _socketSubIds.remove(ws);
    final sub = _socketSubs.remove(ws);
    if (sub != null) {
      unawaited(sub.cancel().catchError((_) {}));
    }
    try {
      ws.sink.close();
    } catch (_) {}
  }

  Future<bool> _connectRelayInternal(String url) async {
    if (disposed) return false;
    final int epoch = _connectionEpoch;
    final completer = Completer<bool>();
    WebSocketChannel? ws;
    try {
      final targetUrl = formatRelayUrl(url, roomCode);
      ws = WebSocketChannel.connect(Uri.parse(targetUrl));
      _inFlightSockets.add(ws);

      bool errored = false;
      void handleFail() {
        final sock = ws;
        if (sock != null) {
          _closeSocketCleanly(sock);
          if (sockets[url] == sock) {
            sockets.remove(url);
          }
        }
        if (epoch != _connectionEpoch) {
          if (!completer.isCompleted) completer.complete(false);
          return;
        }
        if (sockets.isEmpty) {
          isSocketSubscribed = false;
        }
        if (!completer.isCompleted) completer.complete(false);
        if (!errored) {
          errored = true;
          scheduleReconnect(url, failedSocket: sock);
        }
      }

      unawaited(
        ws.ready.timeout(const Duration(milliseconds: 5500)).then((_) {
        final sock = ws;
        if (sock == null || disposed || errored || epoch != _connectionEpoch) {
          if (sock != null) {
            _closeSocketCleanly(sock);
            if (sockets[url] == sock) {
              sockets.remove(url);
            }
          }
          if (!completer.isCompleted) completer.complete(false);
          return;
        }
        try {
          _inFlightSockets.remove(sock);
          final prev = sockets[url];
          if (prev != null && prev != sock) {
            _closeSocketCleanly(prev);
          }
          sockets[url] = sock;
          _reconnectionScheduler.recordSuccess(url);
          reconnectingRelays.remove(url);
          subscribeRelay(sock);
          if (pendingOutboundSignals.isNotEmpty) {
            final toSend = List<String>.from(pendingOutboundSignals);
            pendingOutboundSignals.clear();
            for (final f in toSend) {
              try {
                sock.sink.add(f);
              } catch (_) {}
            }
          }
          if (!disposed) {
            onRelayConnected?.call(url);
          }
          if (!completer.isCompleted) completer.complete(true);
        } catch (_) {
          handleFail();
        }
        }).catchError((_) {
          handleFail();
        }),
      );

      _socketSubs[ws] = ws.stream.listen(
        onRelayFrame,
        onDone: handleFail,
        onError: (_) => handleFail(),
        cancelOnError: true,
      );
      return await completer.future;
    } catch (_) {
      final sock = ws;
      if (sock != null) {
        _closeSocketCleanly(sock);
        if (sockets[url] == sock) {
          sockets.remove(url);
        }
      }
      if (epoch == _connectionEpoch) {
        scheduleReconnect(url, failedSocket: sock);
      }
      return false;
    }
  }

  void subscribeRelay(WebSocketChannel ws) {
    final tags = activeTags;
    final newSubId = 'maglis_${tags.first}';
    final prevSubId = _socketSubIds[ws];
    if (prevSubId != null && prevSubId != newSubId) {
      try {
        ws.sink.add(jsonEncode(['CLOSE', prevSubId]));
      } catch (_) {}
    }
    _socketSubIds[ws] = newSubId;
    lastSubId = newSubId;
    try {
      ws.sink.add(jsonEncode([
        'REQ',
        newSubId,
        {
          'kinds': [20000],
          '#t': tags,
        }
      ]));
      isSocketSubscribed = true;
    } catch (_) {}
  }

  void resubscribeRelays() {
    if (disposed) return;
    for (final ws in List<WebSocketChannel>.from(sockets.values)) {
      try {
        subscribeRelay(ws);
      } catch (_) {}
    }
  }

  void checkSocketSleepState() {
    if (disposed) return;
    if (!isSocketSubscribed && sockets.isNotEmpty) {
      resubscribeRelays();
    }
  }

  /// Cleanly tears down all active and in-flight sockets before reconnecting
  /// on a network interface transition (Wi-Fi <-> cellular) without letting
  /// old socket onDone callbacks evict newly opened replacements.
  void closeAllSocketsForReconnect() {
    _connectionEpoch++;
    final allSockets = <WebSocketChannel>{
      ...sockets.values,
      ..._inFlightSockets,
    };
    sockets.clear();
    _inFlightSockets.clear();
    _inFlightConnections.clear();
    reconnectingRelays.clear();
    isSocketSubscribed = false;
    _reconnectionScheduler.resetAll();
    for (final ws in allSockets) {
      _closeSocketCleanly(ws);
    }
  }

  void scheduleReconnect(String url, {WebSocketChannel? failedSocket}) {
    if (failedSocket != null &&
        sockets[url] != null &&
        sockets[url] != failedSocket) {
      return; // Stale socket closed after a newer connection replaced it
    }
    if (failedSocket == null || sockets[url] == failedSocket) {
      sockets.remove(url);
    }
    if (disposed) return;

    reconnectingRelays.add(url);
    final scheduled = _reconnectionScheduler.schedule(
      relay: url,
      hasNetworkConnectivity: hasNetworkConnectivity,
      isRelayManaged: () => !disposed && roomRelays.contains(url),
      maxAttempts: null,
      reconnect: () {
        reconnectingRelays.remove(url);
        if (!disposed && sockets.length < targetRelayCount) {
          connectRelayFleet();
        }
      },
    );
    if (!scheduled) {
      reconnectingRelays.remove(url);
    }
  }

  void startHeartbeat() {
    relayHeartbeatTimer?.cancel();
    relayHeartbeatTimer = Timer.periodic(const Duration(seconds: 25), (_) {
      if (disposed) return;
      final pingTag = 'hb_${DateTime.now().millisecondsSinceEpoch}';
      for (final entry
          in List<MapEntry<String, WebSocketChannel>>.from(sockets.entries)) {
        try {
          if (entry.key.contains('workers.dev')) {
            // Handled at Cloudflare edge by setWebSocketAutoResponse (0 DO requests)
            entry.value.sink.add('ping');
          } else {
            entry.value.sink.add(jsonEncode([
              'REQ',
              pingTag,
              {'limit': 0}
            ]));
            entry.value.sink.add(jsonEncode(['CLOSE', pingTag]));
          }
        } catch (_) {}
      }
    });
  }

  Future<void> sendSignal(
    String type, {
    String? targetId,
    required Map<String, dynamic> data,
  }) async {
    if (disposed) return;
    final payloadData = Map<String, dynamic>.from(data);
    payloadData['auth'] = MaglisCrypto.admissionToken(roomCode, localPeerId);
    if (isHost()) {
      payloadData['host'] = true;
    }

    final sig = MaglisSignal(
      type: type,
      senderId: localPeerId,
      targetId: targetId,
      data: payloadData,
    );
    final cipher = await MaglisCrypto.encrypt(sig.pack(), roomCode);
    final tags = activeTags;
    final frame = await MaglisCrypto.signNostrEventAsync(
      privHex: privHex,
      pubHex: _pubHex,
      tag: tags.first,
      additionalTags: tags.length > 1 ? tags.sublist(1) : null,
      content: cipher,
    );
    if (_pubHex == null) {
      try {
        final decoded = jsonDecode(frame);
        if (decoded is List && decoded.length >= 2 && decoded[1] is Map) {
          final derived = decoded[1]['pubkey'];
          if (derived is String && derived.isNotEmpty) {
            _pubHex = derived;
          }
        }
      } catch (_) {}
    }
    if (disposed) return;

    if (sockets.isEmpty) {
      if (!pendingOutboundSignals.contains(frame)) {
        pendingOutboundSignals.add(frame);
        if (pendingOutboundSignals.length > 25) {
          pendingOutboundSignals.removeAt(0);
        }
      }
      return;
    }
    for (final ws in List<WebSocketChannel>.from(sockets.values)) {
      try {
        ws.sink.add(frame);
      } catch (_) {}
    }

    // Hedge critical reconnection signals to the primary relay to eliminate split-brain relay partitioning
    final bool isCriticalSignaling = type == 'reconnect_request' ||
        (type == 'offer' &&
            (data['iceRestart'] == true || data['dcRecovery'] == true)) ||
        type == 'answer';

    if (isCriticalSignaling && sockets.length < 2 && roomRelays.isNotEmpty) {
      final primaryUrl = roomRelays.first;
      if (!sockets.containsKey(primaryUrl) &&
          !reconnectingRelays.contains(primaryUrl) &&
          !_inFlightConnections.containsKey(primaryUrl)) {
        if (!pendingOutboundSignals.contains(frame)) {
          pendingOutboundSignals.add(frame);
          if (pendingOutboundSignals.length > 25) {
            pendingOutboundSignals.removeAt(0);
          }
        }
        unawaited(connectRelay(primaryUrl));
      }
    }
  }

  Future<void> onRelayFrame(dynamic rawFrame) async {
    if (disposed || rawFrame is! String) return;
    lastRelayFrameTime = DateTime.now();
    if (rawFrame == 'pong') return;
    try {
      final list = jsonDecode(rawFrame);
      if (list is! List || list.length < 3 || list[0] != 'EVENT') return;
      final ev = list[2] as Map<String, dynamic>;
      final id = ev['id'] as String?;
      final content = ev['content'] as String?;
      final createdAt = ev['created_at'] as int?;
      if (id == null || content == null) return;

      final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      // Discard stale events from prior sessions or older than 900s (15 min),
      // matching MaglisCrypto.activeBlindedTags's ±15-minute clock-skew window.
      if (createdAt != null &&
          (createdAt < (engineStartTime - 900) || createdAt < (nowSec - 900))) {
        return;
      }

      if (seenNostrIds.contains(id)) return;
      seenNostrIds.add(id);
      if (seenNostrIds.length > 400) {
        seenNostrIds.remove(seenNostrIds.first);
      }

      final clear = await MaglisCrypto.decrypt(content, roomCode);
      if (clear == null || disposed) return;

      final sig = MaglisSignal.unpack(clear);
      if (sig.senderId.isEmpty || sig.senderId == localPeerId) return;
      if (sig.targetId != null && sig.targetId != localPeerId) return;

      // Host Admission Shield: Authenticate admission token derived from roomCode + peerId + pepper
      final auth = sig.data['auth'] as String?;
      if (auth == null ||
          !MaglisCrypto.verifyAdmissionToken(roomCode, sig.senderId, auth)) {
        return; // Reject unauthenticated probes
      }

      onSignalReceived(sig);
    } catch (_) {}
  }

  void resetReconnectionScheduler() {
    _reconnectionScheduler.resetAll();
  }

  void updateConnectivity(bool hasConnection) {
    hasNetworkConnectivity = hasConnection;
    if (hasConnection) {
      _reconnectionScheduler.resetAll();
    }
  }

  void dispose() {
    disposed = true;
    _reconnectionScheduler.cancelAll();
    relayHeartbeatTimer?.cancel();
    relayHeartbeatTimer = null;
    final allSockets = <WebSocketChannel>{
      ...sockets.values,
      ..._inFlightSockets,
    };
    sockets.clear();
    _inFlightSockets.clear();
    _inFlightConnections.clear();
    for (final ws in allSockets) {
      _closeSocketCleanly(ws);
    }
    for (final sub in List<StreamSubscription<dynamic>>.from(_socketSubs.values)) {
      unawaited(sub.cancel().catchError((_) {}));
    }
    _socketSubs.clear();
    _socketSubIds.clear();
    reconnectingRelays.clear();
    pendingOutboundSignals.clear();
  }

  // --- Static Presence and Verification Delegations (Noscall Facade Pattern) ---

  static Future<MaglisJoinResult> verifyRoomJoinable(String roomCode) =>
      MaglisRoomDiscovery.verifyRoomJoinable(roomCode);
}