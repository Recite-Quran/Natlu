import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

/// The connection to one signaling relay. Once opened it stays open, however
/// often it drops, until it is closed.
class MaglisRelay {
  static final Random _random = Random();

  final Uri url;

  /// The Nostr tags to listen for. Asked again on every [check], as they change.
  final List<String> Function() tags;
  final void Function(MaglisRelay relay) onOpen;
  final void Function(MaglisRelay relay, Map<String, dynamic> event) onEvent;

  /// It did not accept a message, and says why.
  final void Function(MaglisRelay relay, String reason)? onRefused;

  /// What a live relay answers at once.
  final String ping;

  /// For pings of the WebSocket protocol itself, which browsers do not offer.
  final Duration? pingInterval;
  final Duration maxPause;

  WebSocketChannel? _socket;
  Future<bool>? _opening;
  Timer? _retry;
  Timer? _verdict;
  String? _subscription;
  bool _isOpen = false;
  bool _heard = false;
  int _failures = 0;

  MaglisRelay({
    required this.url,
    required this.tags,
    required this.onOpen,
    required this.onEvent,
    this.onRefused,
    this.ping = '["REQ","ping",{"kinds":[20000],"limit":0}]',
    this.pingInterval,
    this.maxPause = const Duration(seconds: 45),
  });

  bool get isOpen => _isOpen;

  /// Whether the last attempt failed and the next one is still to come.
  bool get isPausing => _retry != null;

  /// Completes with whether this attempt worked. Failing ones are repeated.
  Future<bool> open() => _opening ??= _connect();

  Future<bool> _connect() async {
    _retry?.cancel();
    _retry = null;
    final socket = _socket = kIsWeb
        ? WebSocketChannel.connect(url)
        : IOWebSocketChannel.connect(url, pingInterval: pingInterval);
    void lost([Object? _]) {
      if (_socket != socket) return;
      _drop();
      _retry = Timer(_pause, open);
    }

    socket.stream.listen(
      (frame) {
        _heard = true;
        if (_socket == socket && frame is String) _onFrame(frame);
      },
      onDone: lost,
      onError: lost,
      cancelOnError: true,
    );
    try {
      await socket.ready.timeout(const Duration(milliseconds: 5500));
    } catch (e) {
      if (kDebugMode) debugPrint('[MaglisRelay] ${url.host}: $e');
      lost();
    }
    if (_socket != socket) return false;
    _isOpen = true;
    _subscribe();
    onOpen(this);
    return true;
  }

  /// 2, 4, 8… seconds, a little different on every phone.
  Duration get _pause {
    final seconds = min(1 << min(++_failures, 12), maxPause.inSeconds);
    return Duration(milliseconds: seconds * (800 + _random.nextInt(400)));
  }

  void _drop() {
    final socket = _socket;
    _socket = _opening = _subscription = null;
    _isOpen = false;
    _verdict?.cancel();
    if (socket != null) unawaited(socket.sink.close().catchError((_) {}));
  }

  void close() {
    _retry?.cancel();
    _retry = null;
    _drop();
  }

  /// Starts over at once, e.g. on another network.
  void reopen() {
    close();
    _failures = 0;
    unawaited(open());
  }

  /// Finds out whether the relay is still there: a live one answers within
  /// seconds, but the system may take many minutes to notice a dead one.
  void check() {
    if (!_isOpen) return;
    _subscribe();
    _heard = false;
    send(ping);
    _verdict?.cancel();
    _verdict = Timer(const Duration(seconds: 8), () {
      _heard ? _failures = 0 : reopen();
    });
  }

  void send(String frame) => _socket?.sink.add(frame);

  void _subscribe() {
    final current = tags();
    final id = 'maglis_${current.first}', previous = _subscription;
    if (id == previous) return;
    _subscription = id;
    send(jsonEncode([
      'REQ',
      id,
      {
        'kinds': [20000],
        '#t': current,
        // Only what is said from now on: some relays repeat the last minutes,
        // and people who left would seem to be there.
        'limit': 0,
      }
    ]));
    if (previous != null) send(jsonEncode(['CLOSE', previous]));
  }

  void _onFrame(String frame) {
    try {
      switch (jsonDecode(frame)) {
        case ['EVENT', _, final Map<String, dynamic> event]:
          onEvent(this, event);
        case ['OK', _, false, final String reason]:
          onRefused?.call(this, reason);
      }
    } on FormatException {
      return; // The answer to a plain "ping".
    }
  }
}
