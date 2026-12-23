import 'dart:async';
import 'dart:math';
import 'package:flutter/foundation.dart';
import '../core/highlight_packet.dart';
import '../engine/recitation_engine.dart' show WordJudged;
import 'maglis_network.dart';
import 'maglis_packet.dart';
import 'network/maglis_config.dart';
import 'network/maglis_platform.dart';
import 'network/maglis_relay_fleet.dart';
import 'network/maglis_signal.dart';

/// The only door between the app and a meeting.
///
/// The app calls [claimFloor], [broadcastRecitation] and [releaseFloor] while
/// the user recites; everything others do comes back through the callbacks
/// below. Holds the rules of who recites and which highlights are cleared, and
/// leaves drawing to the app and moving packets to [MaglisNetworkEngine].
class MaglisController extends ChangeNotifier {
  MaglisController._();
  static final MaglisController instance = MaglisController._();

  @visibleForTesting
  static int Function() now = () => DateTime.now().millisecondsSinceEpoch;

  @visibleForTesting
  MaglisController.forTesting(MaglisActiveSession session)
      : _session = session;

  @visibleForTesting
  MaglisPacket buildSnapshotForTesting() => _buildSnapshot();

  @visibleForTesting
  void handlePacketForTesting(MaglisPacket packet) => _onPacket(packet);

  @visibleForTesting
  void peerLeftForTesting(String peerId) => _onPeerLeft(peerId);

  /// The page an ayah is on, for following the reciter across pages.
  int? Function(int surah, int ayah)? onFindPage;
  void Function(int page)? onSessionStarted;
  VoidCallback? onPeerJoined;
  VoidCallback? onPeerLeft;
  void Function(int page, int surah, int ayah)? onSyncMushafUI;
  void Function(int surah, int ayah)? onRemoteFloorClaimed;
  Future<void> Function()? onBeforeSessionDisposed;
  VoidCallback? onSessionEnded;
  List<WordJudged> Function()? onGetJudgedWords;

  /// Loads the Quran word numbering that packets are written in.
  Future<void> Function()? onPrepareSession;
  void Function(HighlightPacket packet)? onRemoteRecitationProgress;

  /// How long leaving waits for the device to stop recording or playing.
  static const Duration _patience = Duration(seconds: 3);

  MaglisActiveSession? _session;
  MaglisActiveSession? _pendingSession;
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

  void _onPeerLeft(String peerId) {
    final s = _session;
    if (s == null) return;
    onPeerLeft?.call();
    if (s.activeReciterId == peerId) {
      _clearRemoteFloor(s);
    } else {
      _notifySessionChanged();
    }
  }

  bool get inSession => _session != null;
  String get roomCode => _session?.roomCode ?? '';
  String get localPeerId => _session?.localPeerId ?? '';
  String? get activeReciterId => _session?.activeReciterId;

  /// Somebody cannot be reached directly right now, despite retrying.
  bool get hasTrouble => _session?.net.hasTrouble ?? false;
  int get participantCount => _session?.net.participantCount ?? 1;
  bool get isLocalReciting => inSession && _session!.isLocalReciting;
  bool get isRemoteReciting => inSession && _session!.isRemoteReciting;
  bool get isMicMuted => _session?.net.isMicMuted ?? true;

  Future<void> setMicMuted(bool muted) async {
    _session?.net.setMicMuted(muted);
    _notifySessionChanged();
    notifyListeners();
  }

  Future<void> toggleMic() async {
    final next = !isMicMuted;
    await setMicMuted(next);
  }

  /// Reconnects whatever was lost, e.g. after returning from the background.
  void retryConnections() => _session?.net.retryConnections();

  int get remoteSurah => _session?.cursor.surah ?? 1;
  int get remoteAyah => _session?.cursor.ayah ?? 1;

  /// Joins an existing meeting, or tells why that is not possible.
  Future<MaglisJoinResult> verifyAndJoinRoom({
    required String code,
    required int page,
    required int surah,
    required int ayah,
  }) async {
    if (normalizeArabicDigits(code.trim()).length != 5) {
      return MaglisJoinResult.notFound;
    }
    await MaglisConfig.load();
    final relays = _newRelays(code);
    var result = await relays.findRoom();
    if (result == MaglisJoinResult.success &&
        !await _start(relays, page: page, surah: surah, ayah: ayah)) {
      result = MaglisJoinResult.error;
    }
    if (result != MaglisJoinResult.success) relays.dispose();
    return result;
  }

  /// Opens a new meeting under a random code.
  Future<bool> startSession({int page = 1, int surah = 1, int ayah = 1}) async {
    await MaglisConfig.load();
    final code = 10000 + Random.secure().nextInt(90000);
    final relays = _newRelays('$code');
    final started = await _start(relays,
        page: page, surah: surah, ayah: ayah, isOurs: true);
    if (!started) relays.dispose();
    return started;
  }

  static MaglisRelayFleet _newRelays(String code) => MaglisRelayFleet(
        roomCode: code,
        localPeerId: MaglisCrypto.randomHex32().substring(0, 10),
      );

  Future<bool> _start(
    MaglisRelayFleet relays, {
    required int page,
    required int surah,
    required int ayah,
    bool isOurs = false,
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
        cancelPending: false,
      );
      await onPrepareSession?.call();
      if (_startCancelled) return false;

      late final MaglisActiveSession session;
      final net = MaglisNetworkEngine(
        localPeerId: relays.localPeerId,
        signaling: relays,
        onBuildSnapshot: _buildSnapshot,
        onPacket: (packet) {
          if (_session == session) _onPacket(packet);
        },
        onChanged: () {
          if (_session == session) _notifySessionChanged();
        },
        onParticipantJoined: () => onPeerJoined?.call(),
        onParticipantLeft: _onPeerLeft,
      );
      session = MaglisActiveSession(
        roomCode: relays.roomCode,
        localPeerId: relays.localPeerId,
        net: net,
        page: page,
        cursor: (surah: surah, ayah: ayah, word: null),
      );
      pendingSession = session;
      _pendingSession = session;

      // Connect and establish room presence across relays (throws if offline or unreachable)
      if (isOurs) relays.openReserve();
      await net.start();

      // If leaveSession() cancelled startup while net.start() was in flight,
      // abort cleanly instead of publishing a disposed session.
      if (_startCancelled || !identical(_pendingSession, session)) {
        if (identical(_pendingSession, session)) {
          _pendingSession = null;
        }
        try {
          await net.dispose();
        } catch (_) {}
        return false;
      }

      // Publish session atomically only after relay quorum is confirmed connected!
      _pendingSession = null;
      _session = session;
      onSessionStarted?.call(page);

      _notifySessionChanged();
      notifyListeners();
      return true;
    } catch (e, st) {
      if (kDebugMode) debugPrint('Maglis startSession failed: $e\n$st');
      _pendingSession = null;
      if (pendingSession != null) {
        try {
          await pendingSession.net.dispose();
        } catch (_) {}
      }
      try {
        await MaglisPlatform.resetAudio().timeout(_patience);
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

  List<WordJudged> get _shown => onGetJudgedWords?.call() ?? const [];

  /// Whether one of [clears] removed a word recited in [take] or earlier.
  static bool _isCleared(int id, int take, Map<int, int> clears) =>
      clears.entries.any((e) => e.key > take && e.value <= id);

  MaglisPacket _buildSnapshot() {
    final s = _session ?? _pendingSession;
    if (s == null) {
      return MaglisPacket(
          type: MaglisPacketType.snapshot, senderId: localPeerId);
    }
    return MaglisPacket(
      type: MaglisPacketType.snapshot,
      seq: s.seq,
      senderId: s.localPeerId,
      cursor: s.activeReciterId != null ? s.cursor : null,
      cursorRev: s.cursorRev,
      // A newcomer keeps older highlights of their own on their own screen.
      words: [
        for (final w in _shown)
          if (!_isCleared(_idOf(w), s.marks[_idOf(w)]?.take ?? 0, s.clears)) w,
      ],
      takes: s.takes,
      marks: s.marks,
      activeReciterId: s.activeReciterId,
      clears: s.clears,
    );
  }

  void _onPacket(MaglisPacket pkt) {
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
            MaglisPacketType.leave ||
            MaglisPacketType.signal:
        break; // Between the phones themselves.
    }
  }

  /// The newest claim holds the floor, for everyone and in any order of
  /// arrival. Every claim is stamped later than all claims its owner knew.
  void _onFloorClaim(MaglisActiveSession s, MaglisPacket pkt) {
    final cursor = pkt.cursor;
    if (cursor == null || s.clears.containsKey(pkt.ts)) return;
    s.learnTake(pkt.senderId, pkt.seq, pkt.ts);
    final age = now() - s.localFloorClaimTs;
    if (s.isLocalReciting &&
        age >= 0 &&
        age < 500 &&
        s.localPeerId.compareTo(pkt.senderId) < 0) {
      // Both pressed Record within 500ms: the lower peer ID wins, and the
      // other claim counts for nothing.
      s.clears[pkt.ts] = QuranWordId.none;
      _reclaim(s, pkt.ts);
      return;
    }
    final clears = {
      pkt.ts: pkt.keepsAll
          ? QuranWordId.none
          : QuranWordId.of(cursor.surah, cursor.ayah),
    };
    final cleared = _applyClears(s, clears);
    if (pkt.ts < s.claimTs) {
      // Overtaken by a newer claim on its way.
      _show(clearedWords: cleared);
      if (s.isLocalReciting) _remind(s);
      return;
    }
    s.claimTs = pkt.ts;
    if (pkt.ts <= (s.releasedTs[pkt.senderId] ?? 0)) {
      // Its owner has already released it.
      _show(clearedWords: cleared);
      return;
    }
    _yieldFloorTo(s, pkt.senderId, cursor);
    _follow(s, pkt.senderId, cursor, clearedWords: cleared, forcePage: true);
  }

  /// Keeps the floor over a claim that lost, for everyone who followed it.
  void _reclaim(MaglisActiveSession s, int lostTs) {
    _sendClaim(s, max(_stamp(s), lostTs + 1), s.cursor, keepsAll: true);
    s.net.sendPacket(_buildSnapshot());
  }

  /// Someone recites or thinks nobody does, without knowing of the newest
  /// claim. If they know a newer one, they answer the same way.
  void _remind(MaglisActiveSession s) {
    final time = now();
    if ((time - s.lastRemindTs).abs() < 300) return;
    s.lastRemindTs = time;
    if (s.isLocalReciting) s.net.sendFloor(s.localClaim!);
    s.net.sendPacket(_buildSnapshot());
  }

  void _onFloorRelease(MaglisActiveSession s, MaglisPacket pkt) {
    s.releasedTs[pkt.senderId] = pkt.ts;
    if (s.activeReciterId == pkt.senderId && pkt.ts > s.claimTs) {
      _clearRemoteFloor(s);
    }
  }

  void _onRecitationUpdate(MaglisActiveSession s, MaglisPacket pkt) {
    int start = -1, take = s.claimTs;
    s.takes[pkt.senderId]?.forEach((seq, ts) {
      if (seq < pkt.seq && seq > start) (start, take) = (seq, ts);
    });
    final words = [
      for (final w in pkt.words)
        if (_isNewer(s, _idOf(w), (take: take, rev: pkt.seq))) w,
    ];
    final cursor = pkt.cursor;
    final holder = s.activeReciterId ?? s.lastClaimant;
    final isHolder = holder == null || holder == pkt.senderId;
    if (cursor != null && isHolder && pkt.seq >= s.cursorRev) {
      s.cursorRev = pkt.seq;
      _follow(s, pkt.senderId, cursor, words: words);
      return;
    }
    // Late words of a take that was stopped or replaced: colors only.
    _show(words: words);
    if (cursor != null &&
        !isHolder &&
        (now() - s.lastFloorClaimTs).abs() >= 1500) {
      _remind(s); // They missed the newest claim.
    }
  }

  void _onSnapshot(MaglisActiveSession s, MaglisPacket pkt) {
    final reciter = pkt.activeReciterId;
    final cursor = pkt.cursor;
    final newestClaim = pkt.clears.keys.fold(0, max);
    final isNews = newestClaim > s.claimTs;
    // A newcomer's own older highlights stay on their screen.
    final isNewcomer = s.clears.isEmpty;
    final cleared = _applyClears(s, pkt.clears);
    s.claimTs = max(s.claimTs, newestClaim);
    pkt.takes.forEach((id, claims) =>
        claims.forEach((seq, ts) => s.learnTake(id, seq, ts)));
    final claimant = s.lastClaimant;
    final hasStopped = reciter == null &&
        claimant != null &&
        newestClaim >= s.claimTs &&
        (isNews || claimant == pkt.senderId);
    // Remembered, as others may still send older news about them.
    if (hasStopped) s.releasedTs[claimant] = s.claimTs;
    final shown = {for (final w in _shown) _idOf(w)};
    final words = [
      for (final w in pkt.words)
        // Highlights from before the meeting only fill gaps.
        if ((pkt.marks[_idOf(w)]!.take > 0 || !shown.contains(_idOf(w))) &&
            _isNewer(s, _idOf(w), pkt.marks[_idOf(w)]!))
          w,
    ];

    final isFollowing = reciter != null &&
        cursor != null &&
        reciter != s.localPeerId &&
        newestClaim >= s.claimTs &&
        (isNews ||
            reciter == pkt.senderId ||
            (s.activeReciterId ?? reciter) == reciter) &&
        (reciter == pkt.senderId ||
            (s.releasedTs[reciter] ?? -1) < s.claimTs) &&
        (isNews ||
            s.activeReciterId != reciter ||
            pkt.cursorRev >= s.cursorRev);
    if (isFollowing) {
      if (s.isLocalReciting) _yieldFloorTo(s, reciter, cursor);
      s.cursorRev = pkt.cursorRev;
    }
    _show(clearedWords: isNewcomer ? const [] : cleared, words: words);
    if (isFollowing) {
      _follow(s, reciter, cursor, forcePage: true);
    } else if (s.isLocalReciting) {
      // They missed our claim, or took the floor and gave it back meanwhile.
      if (isNews) {
        _reclaim(s, newestClaim);
      } else if (reciter != s.localPeerId) {
        _remind(s);
      }
    } else if (s.activeReciterId != null && hasStopped) {
      _clearRemoteFloor(s);
    }
  }

  /// Learns [clears] and returns the words shown here that they remove.
  List<WordJudged> _applyClears(MaglisActiveSession s, Map<int, int> clears) {
    final news = {
      for (final e in clears.entries)
        // The higher one wins: a claim can turn out to clear nothing.
        if (e.value > (s.clears[e.key] ?? -1)) e.key: e.value,
    };
    if (news.isEmpty) return const [];
    s.clears.addAll(news);
    final cleared = [
      for (final w in _shown)
        if (_isCleared(_idOf(w), s.marks[_idOf(w)]?.take ?? 0, news)) w,
    ];
    s.marks.removeWhere((id, mark) => _isCleared(id, mark.take, news));
    return cleared;
  }

  /// Notes the version of a received word. False for one we already have or
  /// that was cleared since.
  bool _isNewer(MaglisActiveSession s, int id, MaglisMark mark) {
    final own = s.marks[id];
    if (own != null &&
        (own.take > mark.take ||
            (own.take == mark.take && own.rev >= mark.rev))) {
      return false;
    }
    if (_isCleared(id, mark.take, s.clears)) return false;
    s.marks[id] = mark;
    return true;
  }

  void _yieldFloorTo(
      MaglisActiveSession s, String peerId, MaglisCursor cursor) {
    s.lastFloorClaimTs = now();
    s.cursorRev = 0;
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

  /// Changes highlights without moving the cursor.
  void _show({
    List<WordJudged> words = const [],
    List<WordJudged> clearedWords = const [],
  }) {
    if (words.isEmpty && clearedWords.isEmpty) return;
    onRemoteRecitationProgress?.call(
      HighlightPacket(
        source: HighlightSource.maglis,
        words: words,
        clearedWords: clearedWords,
        updateCoordinate: false,
      ),
    );
  }

  /// Moves to the reciter's cursor and page, and paints the words they sent.
  void _follow(
    MaglisActiveSession s,
    String reciter,
    MaglisCursor cursor, {
    List<WordJudged> words = const [],
    List<WordJudged> clearedWords = const [],
    bool forcePage = false,
  }) {
    final reciterChanged = s.activeReciterId != reciter;
    s.cursor = cursor;
    if (reciterChanged) {
      s.activeReciterId = reciter;
      s.net.updateActiveFloor(reciter);
    }
    if (reciterChanged || forcePage) _notifySessionChanged();
    notifyListeners();
    final page = onFindPage?.call(cursor.surah, cursor.ayah);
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
        words: words,
        clearedWords: clearedWords,
        isActive: true,
      ),
    );
  }

  /// Identifies a claim or release. Device clocks can be too coarse to tell two
  /// simultaneous presses apart, so the last three digits are random.
  static int _stamp(MaglisActiveSession s) => max(
        now() * 1000 + Random().nextInt(1000),
        max(s.claimTs, s.releasedTs[s.localPeerId] ?? 0) + 1,
      );

  void _sendClaim(MaglisActiveSession s, int ts, MaglisCursor cursor,
      {bool keepsAll = false}) {
    final first =
        keepsAll ? QuranWordId.none : QuranWordId.of(cursor.surah, cursor.ayah);
    s.clears[ts] = first;
    s.learnTake(s.localPeerId, s.seq, ts);
    s.marks.removeWhere((id, _) => id >= first);
    s.claimTs = ts;
    s.cursorRev = 0;
    s.net.sendFloor(
      s.localClaim = MaglisPacket(
        type: MaglisPacketType.floorClaim,
        senderId: s.localPeerId,
        cursor: cursor,
        seq: s.seq,
        ts: ts,
        keepsAll: keepsAll,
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
    final time = now();
    s.localFloorClaimTs = time;
    s.lastFloorClaimTs = time;
    s.activeReciterId = s.localPeerId;
    s.cursor = (surah: surah, ayah: ayah, word: activeWord);
    s.net.updateActiveFloor(s.localPeerId);
    _sendClaim(s, _stamp(s), s.cursor);
    s.net.setMicMuted(false);
    _notifySessionChanged();
    notifyListeners();
  }

  /// Called when the local user stops recording
  void releaseFloor() {
    final s = _session;
    if (s == null || !s.isLocalReciting) return;
    s.activeReciterId = null;
    s.localFloorClaimTs = 0;
    s.net.updateActiveFloor(null);
    final ts = s.releasedTs[s.localPeerId] = _stamp(s);
    s.net.sendFloor(
      MaglisPacket(
        type: MaglisPacketType.floorRelease,
        senderId: s.localPeerId,
        ts: ts,
      ),
    );
    _notifySessionChanged();
    notifyListeners();
  }

  /// Sends the reciter's [cursor] and the [words] judged since the last call.
  /// A null [cursor] sends late words of a take that has already ended.
  void broadcastRecitation(MaglisCursor? cursor, List<WordJudged> words) {
    final s = _session;
    if (s == null) return;
    if (cursor != null && !s.isLocalReciting) return;
    if (words.isEmpty && (cursor == null || cursor == s.cursor)) return;
    s.seq++;
    for (final w in words) {
      s.marks[_idOf(w)] = (take: s.localClaim?.ts ?? 0, rev: s.seq);
    }
    if (cursor != null) {
      s.cursor = cursor;
      s.cursorRev = s.seq;
    }
    s.net.sendPacket(
      MaglisPacket(
        type: MaglisPacketType.recitationUpdate,
        seq: s.seq,
        senderId: s.localPeerId,
        cursor: cursor,
        words: words,
      ),
    );
  }

  Future<void> leaveSession({
    bool resetHardwareAudio = true,
    bool cancelPending = true,
  }) async {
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
        await onBeforeSessionDisposed?.call().timeout(_patience);
      } catch (_) {}

      _session = null;
      onSessionEnded?.call();
      onRemoteRecitationProgress?.call(
        const HighlightPacket(source: HighlightSource.maglis, isActive: false),
      );
    }

    try {
      if (oldSession != null) {
        await oldSession.net.dispose();
      }
      if (pending != null && !identical(pending, oldSession)) {
        await pending.net.dispose();
      }
    } catch (_) {
    } finally {
      if (resetHardwareAudio) {
        try {
          await MaglisPlatform.resetAudio().timeout(_patience);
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
  final MaglisNetworkEngine net;

  int seq = 0;
  String? activeReciterId;

  /// Local epoch timestamp (ms) when the local user last pressed Record (claimFloor).
  /// Used to distinguish true <500ms simultaneous button-press glare from deliberate takeovers
  /// without relying on remote peer wall-clock synchronization.
  int localFloorClaimTs = 0;

  /// Local epoch timestamp (ms) when the most recent floor claim (local or remote) was accepted.
  /// Used to fence out stale in-flight recitationUpdate packets from a preempted reciter.
  int lastFloorClaimTs = 0;

  /// Local timestamp (ms) of the last [MaglisController._remind].
  int lastRemindTs = 0;

  /// Our own latest claim, sent again to a reciter who missed it.
  MaglisPacket? localClaim;

  /// Stamp of the newest claim known here.
  int claimTs = 0;

  /// Every claim made in this room -> the first word ID it cleared,
  /// or [QuranWordId.none].
  final Map<int, int> clears = {};

  /// Each reciter's claims, by the number of the last packet before them.
  final Map<String, Map<int, int>> takes = {};

  /// The version of every highlight that came from this meeting, by word ID.
  final Map<int, MaglisMark> marks = {};

  /// The reciter's packet that [cursor] comes from.
  int cursorRev = 0;

  /// Origin time of each peer's latest release.
  final Map<String, int> releasedTs = {};

  /// Who made the newest claim, whether or not they still recite.
  String? get lastClaimant => takes.keys
      .where((id) => takes[id]!.containsValue(claimTs))
      .firstOrNull;

  void learnTake(String peerId, int seq, int ts) =>
      (takes[peerId] ??= {}).update(seq, (known) => max(known, ts),
          ifAbsent: () => ts);

  int page;
  MaglisCursor cursor;

  MaglisActiveSession({
    required this.roomCode,
    required this.localPeerId,
    required this.net,
    required this.page,
    required this.cursor,
  });

  bool get isLocalReciting => activeReciterId == localPeerId;
  bool get isRemoteReciting =>
      activeReciterId != null && activeReciterId != localPeerId;
}
