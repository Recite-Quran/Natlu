import 'dart:async';
import 'dart:math';
import 'package:flutter/foundation.dart';
import '../core/highlight_packet.dart';
import '../core/quran_coordinate.dart' show QuranTypography;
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

  @visibleForTesting
  void peerJoinedForTesting() => _onPeerJoined();

  @visibleForTesting
  void showSessionForTesting(MaglisActiveSession? session) {
    _session = session;
    _notifySessionChanged();
  }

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

  /// How long after joining somebody new to us counts as already in the room.
  static const int _arrivalMs = 8000;

  /// How long leaving waits for the device to stop recording or playing.
  static const Duration _patience = Duration(seconds: 3);

  MaglisActiveSession? _session;
  MaglisActiveSession? _pendingSession;

  /// While a start is running: whether it is a room of our own.
  bool? _startsOwn;
  bool _startCancelled = false;

  /// The relays of the meeting that is being looked for or started.
  MaglisRelayFleet? _starting;
  Future<void>? _leaving;

  /// From the first press until we are in the room, or know why not.
  bool get isStarting => _startsOwn != null;

  /// The same, for somebody else's room.
  bool get isJoining => _startsOwn == false;
  bool get isLeaving => _leaving != null;

  final ChangeNotifier _sessionNotifier = ChangeNotifier();
  Listenable get sessionListenable => _sessionNotifier;

  void _notifySessionChanged() {
    _sessionNotifier.notifyListeners();
  }

  /// Tells of everyone who comes, but not of those we found here on joining.
  void _onPeerJoined() {
    final joinedTs = _session?.joinedTs;
    if (joinedTs != null && now() - joinedTs < _arrivalMs) return;
    onPeerJoined?.call();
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
    _session?.mutesAfterReciting = false;
    _session?.net.setMicMuted(muted);
    _notifySessionChanged();
    notifyListeners();
  }

  Future<void> toggleMic() => setMicMuted(!isMicMuted);

  /// Reconnects whatever was lost, e.g. after returning from the background.
  void retryConnections() => _session?.net.retryConnections();

  /// Joins an existing meeting, or tells why that is not possible.
  Future<MaglisJoinResult> verifyAndJoinRoom({
    required String code,
    required int page,
    required int surah,
    required int ayah,
  }) async {
    if (QuranTypography.toWesternDigits(code.trim()).length != 5) {
      return MaglisJoinResult.notFound;
    }
    return _enter(code, page: page, surah: surah, ayah: ayah, isOurs: false);
  }

  /// Gives up the meeting that is being started or joined, unless it is [code],
  /// and answers once another can begin.
  Future<void> cancelStart({required String code}) async {
    if (!isStarting || _starting?.roomCode == code) return;
    final ended = Completer<void>();
    void check() {
      if (!isStarting && !ended.isCompleted) ended.complete();
    }

    _sessionNotifier.addListener(check);
    unawaited(leaveSession());
    await ended.future;
    _sessionNotifier.removeListener(check);
  }

  /// Opens a new meeting under a random code.
  Future<bool> startSession({int page = 1, int surah = 1, int ayah = 1}) async {
    final code = 10000 + Random.secure().nextInt(90000);
    final result = await _enter('$code',
        page: page, surah: surah, ayah: ayah, isOurs: true);
    return result == MaglisJoinResult.success;
  }

  /// One attempt at a time, whoever asks: the sheet can be closed and opened
  /// again meanwhile.
  Future<MaglisJoinResult> _enter(
    String code, {
    required int page,
    required int surah,
    required int ayah,
    required bool isOurs,
  }) async {
    if (isStarting) return MaglisJoinResult.error;
    _startsOwn = isOurs;
    _startCancelled = false;
    _notifySessionChanged();
    MaglisRelayFleet? relays;
    var result = MaglisJoinResult.error;
    try {
      await _leaving;
      await MaglisConfig.load();
      if (_startCancelled) return result;
      relays = _starting = MaglisRelayFleet(
        roomCode: code,
        localPeerId: MaglisCrypto.randomHex32().substring(0, 10),
      );
      if (!isOurs) result = await relays.findRoom();
      if (isOurs || result == MaglisJoinResult.success) {
        result = await _start(relays,
                page: page, surah: surah, ayah: ayah, isOurs: isOurs)
            ? MaglisJoinResult.success
            : MaglisJoinResult.error;
      }
      return result;
    } finally {
      if (result != MaglisJoinResult.success) relays?.dispose();
      _startsOwn = null;
      _starting = null;
      _notifySessionChanged();
    }
  }

  Future<bool> _start(
    MaglisRelayFleet relays, {
    required int page,
    required int surah,
    required int ayah,
    required bool isOurs,
  }) async {
    if (_startCancelled) return false;
    if (!await MaglisPlatform.requestPermissions() || _startCancelled) {
      return false;
    }
    void stopIfCancelled() {
      if (_startCancelled) throw StateError('Left while joining');
    }

    MaglisNetworkEngine? net;
    try {
      await leaveSession(resetHardwareAudio: false, cancelPending: false);
      await onPrepareSession?.call();
      stopIfCancelled();

      late final MaglisActiveSession session;
      net = MaglisNetworkEngine(
        localPeerId: relays.localPeerId,
        signaling: relays,
        onBuildSnapshot: _buildSnapshot,
        onPacket: (packet) {
          if (_session == session) _onPacket(packet);
        },
        onChanged: () {
          if (_session == session) _notifySessionChanged();
        },
        onParticipantJoined: () {
          if (_session == session) _onPeerJoined();
        },
        onParticipantLeft: _onPeerLeft,
      );
      session = MaglisActiveSession(
        roomCode: relays.roomCode,
        localPeerId: relays.localPeerId,
        net: net,
        page: page,
        cursor: (surah: surah, ayah: ayah, word: null),
      );
      _pendingSession = session;

      // Throws when no relay can be reached.
      if (isOurs) relays.openReserve();
      await net.start();
      stopIfCancelled();

      _pendingSession = null;
      if (!isOurs) session.joinedTs = now();
      _session = session;
      onSessionStarted?.call(page);

      _notifySessionChanged();
      notifyListeners();
      return true;
    } catch (e, st) {
      if (kDebugMode) debugPrint('Maglis startSession failed: $e\n$st');
      _pendingSession = null;
      await _close(net, resetHardwareAudio: true);
      return false;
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
          if (_idOf(w) case final id
              when !_isCleared(id, s.marks[id]?.take ?? 0, s.clears))
            w,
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
    // One that comes late must not hide a newer one.
    s.releasedTs.update(pkt.senderId, (known) => max(known, pkt.ts),
        ifAbsent: () => pkt.ts);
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
        if ((_idOf(w), pkt.marks[_idOf(w)]!) case (final id, final mark)
            when (mark.take > 0 || !shown.contains(id)) &&
                _isNewer(s, id, mark))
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
        if (_idOf(w) case final id
            when _isCleared(id, s.marks[id]?.take ?? 0, news))
          w,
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
    _muteAgain(s);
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
      _muteAgain(s);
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
    if (s.net.isMicMuted) s.mutesAfterReciting = true;
    s.net.setMicMuted(false);
    _notifySessionChanged();
    notifyListeners();
  }

  /// Reciting opened the microphone of somebody who had muted it.
  void _muteAgain(MaglisActiveSession s) {
    if (!s.mutesAfterReciting) return;
    s.mutesAfterReciting = false;
    s.net.setMicMuted(true);
  }

  /// Called when the local user stops recording
  void releaseFloor() {
    final s = _session;
    if (s == null || !s.isLocalReciting) return;
    s.activeReciterId = null;
    s.localFloorClaimTs = 0;
    s.net.updateActiveFloor(null);
    _muteAgain(s);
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

  /// For a browser tab that is being closed: there is no time to leave.
  void sayGoodbye() => _session?.net.sayGoodbye();

  /// Leaves the meeting, and one that is being joined unless [cancelPending] is
  /// off. Asked again meanwhile, it answers when the first one is done.
  Future<void> leaveSession({
    bool resetHardwareAudio = true,
    bool cancelPending = true,
  }) async {
    if (cancelPending && isStarting) {
      _startCancelled = true;
      // Ends its wait for the relays; [_start] cleans up the rest.
      if (_pendingSession == null) _starting?.dispose();
      unawaited(_pendingSession?.net.dispose());
    }
    final session = _session;
    if (session == null || _leaving != null) return _leaving;
    final left = Completer<void>();
    _leaving = left.future;
    try {
      await onBeforeSessionDisposed?.call().timeout(_patience);
    } catch (_) {}
    _session = null;
    onSessionEnded?.call();
    onRemoteRecitationProgress?.call(
      const HighlightPacket(source: HighlightSource.maglis, isActive: false),
    );
    await _close(session.net, resetHardwareAudio: resetHardwareAudio);
    _leaving = null;
    left.complete();
    _notifySessionChanged();
    notifyListeners();
  }

  static Future<void> _close(
    MaglisNetworkEngine? net, {
    required bool resetHardwareAudio,
  }) async {
    try {
      await net?.dispose();
    } catch (_) {}
    if (!resetHardwareAudio) return;
    try {
      await MaglisPlatform.resetAudio().timeout(_patience);
    } catch (_) {}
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

  /// Whether the microphone was muted before the local user began to recite.
  bool mutesAfterReciting = false;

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

  /// When we entered somebody else's room (local ms), null in our own.
  int? joinedTs;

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
