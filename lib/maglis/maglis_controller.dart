import 'dart:async';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import '../core/app_state.dart';
import '../core/highlighting_controller.dart';
import '../engine/recitation_engine.dart' show WordJudged;
import '../mushaf/mushaf_provider.dart';
import 'maglis_core.dart';
import 'maglis_network.dart';

class MaglisController extends ChangeNotifier {
  MaglisController._() {
    AppState.isMaglisSessionActive = () => inSession;
  }
  static final MaglisController instance = MaglisController._();

  @visibleForTesting
  MaglisController.forTesting(MaglisActiveSession session)
      : _session = session {
    session.pktSub = session.net.onPacket.listen(_handleIncomingPacket);
  }

  @visibleForTesting
  MaglisPacket buildSnapshotForTesting() => _buildSnapshot();

  void Function(int page, int surah, int ayah)? onSyncMushafUI;
  void Function(int surah, int ayah)? onRemoteFloorClaimed;
  Future<void> Function()? onBeforeSessionDisposed;
  VoidCallback? onSessionEnded;
  List<WordJudged> Function()? onGetJudgedWords;

  /// Loads the Quran word numbering that packets are written in.
  Future<void> Function()? onPrepareSession;
  void Function(HighlightPacket packet)? onRemoteRecitationProgress;

  MaglisActiveSession? _session;
  MaglisActiveSession? _pendingSession;
  String _fallbackPeerId = MaglisCrypto.randomHex32().substring(0, 10);
  bool _isStarting = false;
  bool _startCancelled = false;
  bool _isLeaving = false;

  bool get isStarting => _isStarting;
  bool get isLeaving => _isLeaving;

  final ChangeNotifier _sessionNotifier = ChangeNotifier();
  Listenable get sessionListenable => _sessionNotifier;

  void _notifySessionChanged() {
    _sessionNotifier.notifyListeners();
  }

  void _onPeerJoined(String peerId) {
    AppState.instance.showMaglisPeerJoinedBanner();
    _notifySessionChanged();
  }

  void _onPeerLeft(String peerId) {
    final s = _session;
    if (s == null) return;
    AppState.instance.showMaglisPeerLeftBanner();
    if (s.activeReciterId == peerId) {
      _clearRemoteFloor(s);
    } else {
      _notifySessionChanged();
    }
  }

  bool get inSession => _session != null;
  String get roomCode => _session?.roomCode ?? '';
  String get localPeerId => _session?.localPeerId ?? _fallbackPeerId;
  bool get isHost => _session?.isHost ?? false;
  String? get activeReciterId => _session?.activeReciterId;
  String? get natFailedPeer => _session?.natFailedPeer;
  int get participantCount => _session?.net.participantCount ?? 1;
  bool get isLocalReciting => inSession && _session!.isLocalReciting;
  bool get isRemoteReciting => inSession && _session!.isRemoteReciting;
  bool get isMicMuted => _session?.net.isMicMuted ?? true;
  Map<String, MaglisPeerDiagnostics> get peerDiagnostics =>
      _session?.net.peerDiagnostics ?? const {};

  Future<void> setMicMuted(bool muted) async {
    await _session?.net.setMicMuted(muted);
    _notifySessionChanged();
    notifyListeners();
  }

  Future<void> toggleMic() async {
    final next = !isMicMuted;
    await setMicMuted(next);
  }

  /// Re-establishes idle WebRTC/relay links after returning from background.
  Future<void> retryConnections() async {
    await _session?.net.retryConnections();
  }

  int get remoteSurah => _session?.cursor.surah ?? 1;
  int get remoteAyah => _session?.cursor.ayah ?? 1;
  Map<String, RTCIceConnectionState> get peers =>
      _session != null ? Map.unmodifiable(_session!.peers) : const {};

  /// Verifies room existence and capacity before connecting.
  Future<MaglisJoinResult> verifyAndJoinRoom({
    required String code,
    required int page,
    required int surah,
    required int ayah,
  }) async {
    final check = await MaglisNetworkEngine.verifyRoomJoinable(code);
    if (check != MaglisJoinResult.success) {
      return check;
    }
    final started = await startSession(
      code: code,
      isHost: false,
      page: page,
      surah: surah,
      ayah: ayah,
    );
    return started ? MaglisJoinResult.success : MaglisJoinResult.error;
  }

  Future<bool> startSession({
    String? code,
    bool isHost = true,
    int page = 1,
    int surah = 1,
    int ayah = 1,
  }) async {
    if (_isStarting || _isLeaving) return false;
    _isStarting = true;
    _startCancelled = false;
    MaglisActiveSession? pendingSession;
    try {
      final granted = await MaglisPlatform.requestPermissions();
      if (!granted || _startCancelled) return false;

      await leaveSession(
        resetHardwareAudio: false,
        restoreMode: false,
        cancelPending: false,
      );
      await onPrepareSession?.call();
      if (_startCancelled) return false;

      final sessionPeerId = MaglisCrypto.randomHex32().substring(0, 10);
      _fallbackPeerId = sessionPeerId;
      final sessionRoomCode = (code != null && code.trim().isNotEmpty)
          ? code.trim()
          : (10000 + Random.secure().nextInt(90000)).toString();

      final net = MaglisNetworkEngine(
        roomCode: sessionRoomCode,
        localPeerId: sessionPeerId,
        isHost: isHost,
        onBuildSnapshot: _buildSnapshot,
        onParticipantJoined: _onPeerJoined,
        onParticipantLeft: _onPeerLeft,
      );

      final session = MaglisActiveSession(
        roomCode: sessionRoomCode,
        localPeerId: sessionPeerId,
        isHost: isHost,
        net: net,
        page: page,
        cursor: (surah: surah, ayah: ayah, word: null),
      );
      pendingSession = session;
      _pendingSession = session;

      session.pktSub = net.onPacket.listen((pkt) {
        if (_session != session) return;
        _handleIncomingPacket(pkt);
      });
      session.stateSub = net.onPeerStates.listen((map) {
        if (_session != session) return;
        session.peers = map;
        _notifySessionChanged();
      });
      session.natSub = net.onNatFailure.listen((peerId) {
        if (_session != session) return;
        if (session.natFailedPeer != peerId) {
          session.natFailedPeer = peerId;
          _notifySessionChanged();
        }
      });
      session.participantSub = net.onParticipantCount.listen((_) {
        if (_session != session) return;
        _notifySessionChanged();
      });

      // Connect and establish room presence across relays (throws if offline or unreachable)
      await net.start();

      // If leaveSession() cancelled startup while net.start() was in flight,
      // abort cleanly instead of publishing a disposed session.
      if (_startCancelled || !identical(_pendingSession, session)) {
        if (identical(_pendingSession, session)) {
          _pendingSession = null;
        }
        try {
          await session.dispose();
        } catch (_) {}
        return false;
      }

      // Publish session atomically only after relay quorum is confirmed connected!
      _pendingSession = null;
      _session = session;
      session.peers = net.peerStates;
      AppState.instance.enterMaglisSession(page);

      _notifySessionChanged();
      notifyListeners();
      return true;
    } catch (e, st) {
      if (kDebugMode) debugPrint('Maglis startSession failed: $e\n$st');
      _pendingSession = null;
      if (pendingSession != null) {
        try {
          await pendingSession.dispose();
        } catch (_) {}
      }
      try {
        await MaglisPlatform.resetAudio();
      } catch (_) {}
      return false;
    } finally {
      if (identical(_pendingSession, pendingSession)) {
        _pendingSession = null;
      }
      _isStarting = false;
      _startCancelled = false;
    }
  }

  static int _idOf(WordJudged w) =>
      QuranWordId.of(w.surah, w.ayah, w.wordInAyah);

  MaglisPacket _buildSnapshot() {
    final s = _session ?? _pendingSession;
    return MaglisPacket(
      type: MaglisPacketType.snapshot,
      seq: s?.seq ?? 0,
      senderId: s?.localPeerId ?? localPeerId,
      cursor: s?.activeReciterId != null ? s!.cursor : null,
      words: [
        for (final w in onGetJudgedWords?.call() ?? const <WordJudged>[])
          if (s == null || !s.ownWords.contains(_idOf(w))) w,
      ],
      activeReciterId: s?.activeReciterId,
      clears: s?.clears ?? const {},
    );
  }

  void _handleIncomingPacket(MaglisPacket pkt) {
    final s = _session;
    if (s == null || pkt.senderId == s.localPeerId) return;
    switch (pkt.type) {
      case MaglisPacketType.floorClaim:
        _onFloorClaim(s, pkt);
      case MaglisPacketType.floorRelease:
        _onFloorRelease(s, pkt);
      case MaglisPacketType.recitationUpdate:
        _onRecitationUpdate(s, pkt);
      case MaglisPacketType.snapshot:
        _onSnapshot(s, pkt);
      case MaglisPacketType.ping ||
            MaglisPacketType.pong ||
            MaglisPacketType.leave:
        break;
    }
  }

  void _onFloorClaim(MaglisActiveSession s, MaglisPacket pkt) {
    final cursor = pkt.cursor;
    // Claims arrive twice (DataChannel + signaling): apply each one once, and
    // never re-lock a floor its owner has already released.
    if (cursor == null ||
        s.clears.containsKey(pkt.ts) ||
        pkt.ts <= (s.releasedTs[pkt.senderId] ?? 0)) {
      return;
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    if (s.isLocalReciting) {
      // Both pressed Record within 500ms: the lower peer ID wins. Any later
      // claim is a deliberate takeover and always wins.
      final age = now - s.localFloorClaimTs;
      if (age >= 0 && age < 500 && s.localPeerId.compareTo(pkt.senderId) < 0) {
        // A fresh claim, so peers that saw the loser's claim last switch back.
        s.clears[pkt.ts] = QuranWordId.of(cursor.surah, cursor.ayah);
        _sendClaim(s, max(_stamp(s), pkt.ts + 1), s.localClaim!.cursor!);
        return;
      }
    }
    s.clears[pkt.ts] = QuranWordId.of(cursor.surah, cursor.ayah);
    s.claimTs = pkt.ts;
    _yieldFloorTo(s, pkt.senderId, cursor);
    _follow(s, pkt, cursor, forcePage: true);
  }

  void _onFloorRelease(MaglisActiveSession s, MaglisPacket pkt) {
    s.releasedTs[pkt.senderId] = pkt.ts;
    if (s.activeReciterId != pkt.senderId ||
        (s.lastReciterId == pkt.senderId && pkt.ts < s.claimTs)) {
      return;
    }
    _clearRemoteFloor(s);
  }

  void _onRecitationUpdate(MaglisActiveSession s, MaglisPacket pkt) {
    final cursor = pkt.cursor;
    final reciter = s.activeReciterId;
    if (cursor == null) {
      // Last words of a take, judged after Stop: colors only.
      if (reciter == null || reciter == pkt.senderId) _mergeWords(s, pkt.words);
      return;
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    if (s.isLocalReciting) {
      final age = now - s.localFloorClaimTs;
      if (age >= 0 && age < 1500) {
        // The previous reciter has not seen our claim yet: remind them.
        if (now - s.lastPreemptionRemindTs >= 300) {
          s.lastPreemptionRemindTs = now;
          s.net.sendFloor(s.localClaim!);
        }
        return;
      }
      // Fail-safe: they really are reciting and we missed their claim.
      _yieldFloorTo(s, pkt.senderId, cursor);
    } else if (reciter != null && reciter != pkt.senderId) {
      // Late packets from a reciter who was just replaced.
      final age = now - s.lastFloorClaimTs;
      if (age >= 0 && age < 1500) return;
    }
    _follow(s, pkt, cursor);
  }

  void _onSnapshot(MaglisActiveSession s, MaglisPacket pkt) {
    // Words the sender still shows only because it missed one of our clears.
    int limit = s.isLocalReciting
        ? QuranWordId.of(s.cursor.surah, s.cursor.ayah)
        : 1 << 30;
    s.clears.forEach((ts, id) {
      if (!pkt.clears.containsKey(ts)) limit = min(limit, id);
    });
    final words = {
      for (final w in pkt.words)
        if (_idOf(w) < limit) _idOf(w): w,
    };
    // Clears we missed. A newcomer keeps its own older highlights instead, but
    // never sends the ones the room has already cleared.
    final missed = [
      for (final e in pkt.clears.entries)
        if (!s.clears.containsKey(e.key)) e.value,
    ];
    (int, int)? clearFrom;
    if (missed.isNotEmpty && !s.isLocalReciting) {
      final first = missed.reduce(min);
      if (s.clears.isEmpty) {
        s.ownWords.addAll([
          for (final w in onGetJudgedWords?.call() ?? const <WordJudged>[])
            if (_idOf(w) >= first) _idOf(w),
        ]);
      } else {
        final (surah, ayah, _) = QuranWordId.at(first);
        clearFrom = (surah, ayah);
      }
    }
    s.clears.addAll(pkt.clears);
    _mergeWords(
      s,
      words.values.toList(),
      clearFrom: clearFrom,
      // The reciter's colors win; anyone else may only fill gaps.
      keepExisting: s.isLocalReciting ||
          (missed.isEmpty &&
              pkt.senderId != s.lastReciterId &&
              pkt.senderId != pkt.activeReciterId),
    );
    if (s.isLocalReciting) return;

    final reciter = pkt.activeReciterId;
    final cursor = pkt.cursor;
    if (reciter == null || cursor == null) {
      // The reciter stopped while we were disconnected.
      if (s.activeReciterId == pkt.senderId) _clearRemoteFloor(s);
      return;
    }
    // Never follow stale news about ourselves or a reciter who has stopped, and
    // never displace a live one.
    if (reciter == s.localPeerId ||
        (reciter != pkt.senderId &&
            (s.releasedTs[reciter] ?? -1) >= s.clears.keys.fold(0, max)) ||
        (s.activeReciterId != null &&
            s.activeReciterId != reciter &&
            s.activeReciterId != pkt.senderId)) {
      return;
    }
    _follow(s, pkt, cursor, reciter: reciter, forcePage: true, words: const []);
  }

  void _yieldFloorTo(
      MaglisActiveSession s, String peerId, MaglisCursor cursor) {
    s.lastFloorClaimTs = DateTime.now().millisecondsSinceEpoch;
    s.lastReciterId = peerId;
    s.activeReciterId = peerId;
    s.net.updateActiveFloor(peerId);
    onRemoteFloorClaimed?.call(cursor.surah, cursor.ayah);
  }

  void _clearRemoteFloor(MaglisActiveSession s) {
    s.activeReciterId = null;
    s.net.updateActiveFloor(null);
    _notifySessionChanged();
    notifyListeners();
    onRemoteRecitationProgress?.call(
      const HighlightPacket(source: HighlightSource.maglis, isActive: false),
    );
  }

  void _mergeWords(
    MaglisActiveSession s,
    List<WordJudged> words, {
    (int, int)? clearFrom,
    bool keepExisting = false,
  }) {
    if (words.isEmpty && clearFrom == null) return;
    s.ownWords.removeAll(words.map(_idOf));
    onRemoteRecitationProgress?.call(
      HighlightPacket(
        source: HighlightSource.maglis,
        words: words,
        clearFrom: clearFrom,
        keepExisting: keepExisting,
        updateCoordinate: false,
      ),
    );
  }

  /// Moves to the reciter's cursor and page, and paints the words they sent.
  void _follow(
    MaglisActiveSession s,
    MaglisPacket pkt,
    MaglisCursor cursor, {
    String? reciter,
    bool forcePage = false,
    List<WordJudged>? words,
  }) {
    final reciterId = reciter ?? pkt.senderId;
    final reciterChanged = s.activeReciterId != reciterId;
    s.cursor = cursor;
    s.lastReciterId = reciterId;
    s.ownWords.removeAll(pkt.words.map(_idOf));
    if (reciterChanged) {
      s.activeReciterId = reciterId;
      s.net.updateActiveFloor(reciterId);
    }
    if (reciterChanged || forcePage) _notifySessionChanged();
    notifyListeners();
    final page =
        MushafProvider.instance.getPageForAyah(cursor.surah, cursor.ayah);
    if (page != null && (forcePage || page != s.page)) {
      s.page = page;
      onSyncMushafUI?.call(page, cursor.surah, cursor.ayah);
    }
    onRemoteRecitationProgress?.call(
      HighlightPacket(
        source: HighlightSource.maglis,
        surah: cursor.surah,
        ayah: cursor.ayah,
        leadWord: cursor.word,
        clearLeadWord: cursor.word == null,
        words: words ?? pkt.words,
        isActive: true,
      ),
    );
  }

  /// Identifies a claim or release. Device clocks can be too coarse to tell two
  /// simultaneous presses apart, so the last three digits are random.
  static int _stamp(MaglisActiveSession s) => max(
        DateTime.now().millisecondsSinceEpoch * 1000 + Random().nextInt(1000),
        s.claimTs + 1,
      );

  void _sendClaim(MaglisActiveSession s, int ts, MaglisCursor cursor) {
    s.clears[ts] = QuranWordId.of(cursor.surah, cursor.ayah);
    s.claimTs = ts;
    s.net.sendFloor(
      s.localClaim = MaglisPacket(
        type: MaglisPacketType.floorClaim,
        senderId: s.localPeerId,
        cursor: cursor,
        ts: ts,
      ),
    );
  }

  /// Called when the local user presses Record to start reciting
  Future<void> claimFloor({
    required int surah,
    required int ayah,
    int activeWord = 0,
  }) async {
    final s = _session;
    if (s == null) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    s.localFloorClaimTs = now;
    s.lastFloorClaimTs = now;
    s.lastPreemptionRemindTs = now;
    s.activeReciterId = s.lastReciterId = s.localPeerId;
    s.cursor = (surah: surah, ayah: ayah, word: activeWord);
    s.net.updateActiveFloor(s.localPeerId);
    _sendClaim(s, _stamp(s), s.cursor);
    _notifySessionChanged();
    notifyListeners();

    final bool wasMuted = s.net.isMicMuted;
    await s.net.setMicMuted(false);
    if (_session == s && wasMuted && !s.net.isMicMuted) {
      _notifySessionChanged();
      notifyListeners();
    }
  }

  /// Called when the local user stops recording
  void releaseFloor() {
    final s = _session;
    if (s == null || !s.isLocalReciting) return;
    s.activeReciterId = null;
    s.localFloorClaimTs = 0;
    s.net.updateActiveFloor(null);
    s.net.sendFloor(
      MaglisPacket(
        type: MaglisPacketType.floorRelease,
        senderId: s.localPeerId,
        ts: _stamp(s),
      ),
    );
    _notifySessionChanged();
    notifyListeners();
  }

  /// Sends the reciter's [cursor] and the [words] judged since the last call.
  /// A null [cursor] sends late words after Stop, while nobody else recites.
  void broadcastRecitation(MaglisCursor? cursor, List<WordJudged> words) {
    final s = _session;
    if (s == null) return;
    if (cursor == null ? s.activeReciterId != null : !s.isLocalReciting) return;
    if (words.isEmpty && (cursor == null || cursor == s.cursor)) return;
    if (cursor != null) s.cursor = cursor;
    s.ownWords.removeAll(words.map(_idOf));
    s.net.sendPacket(
      MaglisPacket(
        type: MaglisPacketType.recitationUpdate,
        seq: ++s.seq,
        senderId: s.localPeerId,
        cursor: cursor,
        words: words,
      ),
    );
  }

  Future<void> leaveSession({
    bool resetHardwareAudio = true,
    bool restoreMode = true,
    bool cancelPending = true,
  }) async {
    if (restoreMode) {
      try {
        AppState.instance.exitMaglisSession();
      } catch (_) {}
    }

    MaglisActiveSession? pending;
    if (cancelPending) {
      if (_isStarting) {
        _startCancelled = true;
      }
      pending = _pendingSession;
      _pendingSession = null;
    }

    final oldSession = _session;
    if (oldSession == null && pending == null) return;

    _isLeaving = true;
    if (oldSession != null) {
      try {
        await onBeforeSessionDisposed?.call();
      } catch (_) {}

      _session = null;
      onSessionEnded?.call();
      onRemoteRecitationProgress?.call(
        const HighlightPacket(source: HighlightSource.maglis, isActive: false),
      );
    }

    try {
      if (oldSession != null) {
        await oldSession.dispose();
      }
      if (pending != null && !identical(pending, oldSession)) {
        await pending.dispose();
      }
    } catch (_) {
    } finally {
      if (resetHardwareAudio) {
        try {
          await MaglisPlatform.resetAudio();
        } catch (_) {}
      }
      _isLeaving = false;
      _notifySessionChanged();
      notifyListeners();
    }
  }
}

/// MaglisActiveSession
///
/// Encapsulates the live state of an active Maglis room session (Noscall pattern).
/// Instantiated fresh upon room entry and disposed completely upon room exit,
/// guaranteeing zero state leakage, zero lingering timers, and zero memory leaks.
class MaglisActiveSession {
  final String roomCode;
  final String localPeerId;
  final bool isHost;
  final MaglisNetworkEngine net;

  StreamSubscription<MaglisPacket>? pktSub;
  StreamSubscription<Map<String, RTCIceConnectionState>>? stateSub;
  StreamSubscription<String>? natSub;
  StreamSubscription<int>? participantSub;

  int seq = 0;
  String? activeReciterId;
  String? natFailedPeer;
  Map<String, RTCIceConnectionState> peers = {};

  /// Local epoch timestamp (ms) when the local user last pressed Record (claimFloor).
  /// Used to distinguish true <500ms simultaneous button-press glare from deliberate takeovers
  /// without relying on remote peer wall-clock synchronization.
  int localFloorClaimTs = 0;

  /// Local epoch timestamp (ms) when the most recent floor claim (local or remote) was accepted.
  /// Used to fence out stale in-flight recitationUpdate packets from a preempted reciter.
  int lastFloorClaimTs = 0;

  /// Local timestamp (ms) of the last reminder sent to a preempted reciter.
  int lastPreemptionRemindTs = 0;

  /// Our own latest claim, re-sent as is to a reciter who missed it.
  MaglisPacket? localClaim;

  /// Origin time of the latest applied claim, on the claimant's clock.
  int claimTs = 0;

  /// Every claim made in this room -> the first word ID it cleared.
  final Map<int, int> clears = {};

  /// Word IDs highlighted here before joining that the room already cleared.
  final Set<int> ownWords = {};

  /// Origin time of each peer's latest release.
  final Map<String, int> releasedTs = {};

  /// Holder of the floor, or its last holder: the authority on word colors.
  String? lastReciterId;

  int page;
  MaglisCursor cursor;

  MaglisActiveSession({
    required this.roomCode,
    required this.localPeerId,
    required this.isHost,
    required this.net,
    required this.page,
    required this.cursor,
  });

  bool get isLocalReciting => activeReciterId == localPeerId;
  bool get isRemoteReciting =>
      activeReciterId != null && activeReciterId != localPeerId;

  Future<void> dispose() async {
    await pktSub?.cancel();
    await stateSub?.cancel();
    await natSub?.cancel();
    await participantSub?.cancel();
    pktSub = null;
    stateSub = null;
    natSub = null;
    participantSub = null;
    try {
      await net.dispose();
    } catch (_) {}
  }
}
