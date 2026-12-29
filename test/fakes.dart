import 'dart:async';
import 'dart:typed_data';

import 'package:quran_tarteel/quran_tarteel.dart';
import 'package:record/record.dart';
import 'package:the_great_quran/engine/recitation_engine.dart';
import 'package:the_great_quran/maglis/maglis_network.dart';

/// A meeting whose number of people the test sets. Nobody hears it.
class FakeNetwork implements MaglisNetworkEngine {
  @override
  int participantCount = 1;
  @override
  bool hasTrouble = false;
  @override
  bool isMicMuted = true;

  /// What the app asked of it, oldest first.
  final List<Symbol> asked = [];

  @override
  void setMicMuted(bool muted) => isMicMuted = muted;
  @override
  Future<void> dispose() async {}
  @override
  dynamic noSuchMethod(Invocation invocation) {
    asked.add(invocation.memberName);
  }
}

/// A microphone that the system can pause, resume and end.
class FakeMicrophone extends RecordPlatform {
  // ignore: close_sinks
  final states = StreamController<RecordState>.broadcast();
  // ignore: close_sinks
  final sound = StreamController<Uint8List>.broadcast();
  late RecordConfig config;
  bool isOpen = false;
  int starts = 0;

  /// Opening takes until this completes.
  Completer<void>? gate;
  Object? failure;

  @override
  Future<bool> hasPermission(String id, {bool request = true}) async => true;

  @override
  Future<Stream<Uint8List>> startStream(String id, RecordConfig config) async {
    this.config = config;
    starts++;
    await gate?.future;
    if (failure case final f?) throw f;
    isOpen = true;
    states.add(RecordState.record);
    return sound.stream;
  }

  @override
  Future<String?> stop(String id) async {
    isOpen = false;
    states.add(RecordState.stop);
    return null;
  }

  @override
  Stream<RecordState> onStateChanged(String id) => states.stream;
  @override
  Future<bool> isRecording(String id) async => isOpen;
  @override
  Future<void> create(String id) async {}
  @override
  Future<void> dispose(String id) async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// An engine whose every answer the test decides.
class FakeEngine extends RecitationEngine {
  bool cached;
  Object? initError;
  Object? verifyError;
  Object? prepareError;
  Object? searchError;
  Object? cacheError;
  Future<void> Function()? onFinish;
  Completer<void>? initGate;
  Completer<void>? cacheGate;
  Completer<void>? destroyGate;
  Completer<void>? searchGate;

  bool initialized = false;
  bool destroyed = false;
  bool closedClient = false;
  int searches = 0;
  int finalized = 0;
  int initCalls = 0;
  int cacheChecks = 0;
  int purges = 0;
  int verifies = 0;
  TrackerConfig? config;
  ({int surah, int ayah, int word})? target;

  /// The real engines both need the Quran text to track.
  late QuranRepository repository;

  final List<PageAnchorScope> armed = [];

  /// First sample of every chunk received, to follow audio across engines.
  final List<int> heard = [];

  final _transcripts =
      StreamController<Transcript>.broadcast(sync: true);
  final _events = StreamController<EngineEvent>.broadcast(sync: true);
  // ignore: close_sinks
  final _searchLoading = StreamController<bool>.broadcast();
  // ignore: close_sinks
  final _searchResults = StreamController<VoiceSearchResult?>.broadcast();
  final _errors = StreamController<Object>.broadcast(sync: true);

  FakeEngine({
    this.cached = true,
    this.initError,
    this.verifyError,
    this.prepareError,
    this.searchError,
    this.initGate,
    this.cacheGate,
    this.destroyGate,
  });

  void fail(Object error) => _errors.add(error);
  void say(String text, {bool isVoice = true}) =>
      _transcripts.add((text: text, isVoice: isVoice, isFinal: false));
  void place(int surah, int ayah, int word) =>
      _events.add(WordPlaced(surah: surah, ayah: ayah, wordInAyah: word));

  /// Hears a word and finds it correct. Like the real engine it drops the
  /// verdict when the app chose another target in between.
  void judge(int surah, int ayah, int word) {
    final before = target;
    place(surah, ayah, word);
    if (target != before) return;
    _events.add(WordJudged(
      surah: surah,
      ayah: ayah,
      wordInAyah: word,
      verdict: WordEvaluationVerdict.correct,
    ));
  }

  /// Hears a word and finds it wrong.
  void misread(int surah, int ayah, int word) => _events.add(WordJudged(
    surah: surah,
    ayah: ayah,
    wordInAyah: word,
    verdict: WordEvaluationVerdict.skipped,
    skipReason: SkipReason.mismatch,
  ));

  /// Finds the reader at another word.
  void jump(int surah, int ayah, int word) => _events.add(
    CursorReanchored(surah: surah, ayah: ayah, wordInAyah: word),
  );

  @override
  bool get isInitialized => initialized && !destroyed;
  @override
  Stream<Transcript> get onTranscript => _transcripts.stream;
  @override
  Stream<EngineEvent> get onRecitationEvent => _events.stream;
  @override
  Stream<PageAnchorEvent> get onPageAnchored => const Stream.empty();
  @override
  Stream<bool> get onSearchLoadingChanged => _searchLoading.stream;
  @override
  Stream<VoiceSearchResult?> get onSearchResult => _searchResults.stream;
  @override
  Stream<Object> get onEngineError => _errors.stream;
  @override
  VoiceSearchResult? get currentSearchResult => null;
  @override
  bool get isPageAnchorArmed => false;
  @override
  void armPageAnchor(PageAnchorScope scope) => armed.add(scope);
  @override
  void cancelPageAnchor() {}

  @override
  Future<bool> isModelCached() async {
    cacheChecks++;
    await cacheGate?.future;
    if (cacheError case final e?) throw e;
    return cached;
  }

  @override
  Future<void> removeCachedModels() async {
    purges++;
    cached = false;
  }

  @override
  Future<void> initialize({
    void Function(int done, int total)? onDownloadProgress,
  }) async {
    initCalls++;
    onDownloadProgress?.call(1, 2);
    await initGate?.future;
    if (initError != null) throw initError!;
    cached = true;
    initialized = true;
  }

  @override
  Future<void> cancelPendingDownload() async => initGate?.completeError(
    const TajweedError(TajweedErrorCode.cancelled, 'cancelled'),
  );

  @override
  Future<void> verify() async {
    verifies++;
    if (verifyError != null) throw verifyError!;
  }

  @override
  Future<void> prepareTracker({
    int? surah,
    int? ayah,
    required TrackerConfig config,
    required bool isTajweed,
  }) async {
    await ensureQuranRepositoryLoaded(repository);
    if (prepareError != null) throw prepareError!;
    this.config = config;
  }

  @override
  void transcribe(Int16List audioChunk) =>
      heard.add(audioChunk.first);
  @override
  void resetBuffer() {}
  @override
  Future<void> finishTake() async => onFinish?.call();
  @override
  void setTarget({required int surah, int? ayah, int wordInAyah = 0}) =>
      target = (surah: surah, ayah: ayah ?? 1, word: wordInAyah);
  @override
  void finalize() => finalized++;
  @override
  void updateConfig(TrackerConfig config) => this.config = config;
  @override
  void updateTajweedConfig(TajweedConfig config) =>
      this.config = this.config?.copyWith(tajweed: config);
  @override
  void setTajweedMode(bool active) {}
  @override
  Future<void> startSearch() async {
    if (searchError != null) throw searchError!;
    searches++;
    await searchGate?.future;
  }

  @override
  Future<({int surah, int ayah})?> processRealtimeSearch(String text) async =>
      null;
  @override
  Future<({int surah, int ayah})?> stopSearch(String finalText) async => null;
  @override
  void clearSearch() {}

  @override
  Future<void> destroyAsync({bool closeClient = true}) async {
    destroyed = true;
    closedClient = closeClient;
    await destroyGate?.future;
  }

  @override
  void destroy() => unawaited(destroyAsync());
}
