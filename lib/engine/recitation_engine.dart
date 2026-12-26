import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/services.dart' show AssetBundle, rootBundle;
import 'package:quran_tarteel/quran_tarteel.dart';

import '../core/page_anchor.dart';

export '../core/page_anchor.dart';
export 'fallback_engine.dart';
export 'offline_engine.dart';
export 'tarteel_engine.dart';

final Expando<Future<void>> _repoLoadFutures = Expando<Future<void>>(
  'quranRepoLoad',
);

/// The Quran text, parsed away from the UI: its 6 MB would freeze the first page
/// for a second on a slow phone.
class BackgroundQuranRepository extends QuranRepository {
  QuranRepository _text = QuranRepository();

  @override
  Future<void> loadAsset({
    AssetBundle? bundle,
    String assetKey = QuranRepository.bundledAssetPath,
  }) async {
    final json = await (bundle ?? rootBundle).loadString(assetKey);
    _text = await compute(_parse, json);
  }

  static QuranRepository _parse(String json) =>
      QuranRepository()..loadJsonString(json);

  @override
  void loadJsonString(String jsonString, {bool forceReload = false}) =>
      _text.loadJsonString(jsonString, forceReload: forceReload);

  @override
  bool get isLoaded => _text.isLoaded;

  @override
  int get surahCount => _text.surahCount;

  @override
  List<QuranVerse> getSurah(int surah) => _text.getSurah(surah);

  @override
  QuranTrack buildRangeTrack(QuranWordKey start, QuranWordKey end) =>
      _text.buildRangeTrack(start, end);
}

/// Coalesces concurrent [QuranRepository.loadAsset] calls per [repository]
/// instance so startup preloading, engine setup, and background probes share
/// one in-flight load and never race into `QuranRepository is already loaded`.
/// Throws [QuranDataException] when the text cannot be read.
Future<void> ensureQuranRepositoryLoaded(QuranRepository repository) {
  if (repository.isLoaded) return Future<void>.value();
  return _repoLoadFutures[repository] ??= readQuranData(
    repository.loadAsset,
  ).whenComplete(() => _repoLoadFutures[repository] = null);
}

/// Runs [load], which reads Quran text from the app's assets, twice if needed.
///
/// Flutter keeps every `loadString` result, which is megabytes of text nobody
/// reads again. It keeps a *failed* one too, so without clearing its cache one
/// short failure would last until the app is restarted.
Future<void> readQuranData(Future<void> Function() load) async {
  try {
    await load();
  } catch (_) {
    rootBundle.clear();
    await Future<void>.delayed(const Duration(milliseconds: 200));
    try {
      await load();
    } catch (e) {
      throw QuranDataException(e);
    }
  } finally {
    rootBundle.clear();
  }
}

/// The Quran text bundled with the app could not be read. Both engines need it,
/// so this says nothing about either of them and must not switch engines.
class QuranDataException implements Exception {
  final Object cause;
  const QuranDataException(this.cause);

  @override
  String toString() => 'The Quran text could not be read: $cause';
}

/// The letters of the running stream so far, and whether a voice is heard now.
typedef Transcript = ({String text, bool isVoice, bool isFinal});

/// Unified ASR + word-scoring + voice-search contract implemented by
/// [TarteelRecitationEngine], [LegacyRecitationEngine], and
/// [FallbackRecitationEngine], and consumed by `RecitationOrchestrator`.
abstract class RecitationEngine {
  bool get isInitialized;

  /// Whether the open model can judge Qalqalah. True while none is open.
  bool get canCheckQalqalah => true;

  Stream<Transcript> get onTranscript;
  Stream<EngineEvent> get onRecitationEvent;
  Stream<PageAnchorEvent> get onPageAnchored;
  Stream<bool> get onSearchLoadingChanged;
  Stream<VoiceSearchResult?> get onSearchResult;
  Stream<Object> get onEngineError;
  VoiceSearchResult? get currentSearchResult;

  bool get isPageAnchorArmed;
  void armPageAnchor(PageAnchorScope scope);
  void cancelPageAnchor();

  /// Whether the whole model is on the device, so [initialize] needs no download.
  Future<bool> isModelCached();

  /// Deletes cached SDK models so the next initialization starts cleanly.
  Future<void> removeCachedModels() async {}

  /// Cancels any in-flight model download / initialization cleanly.
  Future<void> cancelPendingDownload() async {}

  Future<void> initialize({void Function(int done, int total)? onDownloadProgress});

  /// Proves an initialized engine can really take audio. Throws when it cannot.
  Future<void> verify() async {}

  /// Runs `model.sampleClips.first` + `client.diagnose()` in debug builds.
  Future<({String decodedText, String diagnosisJson})?>
      runDebugSampleClipAndDiagnose() async => null;

  Future<void> prepareTracker({
    int? surah,
    int? ayah,
    required TrackerConfig config,
    required bool isTajweed,
  });

  void transcribe(Int16List audioChunk);
  void resetBuffer();

  /// The user pressed Stop: scores what was said right before it, then ends the
  /// take. Its last words may still arrive until the future completes.
  Future<void> finishTake();

  /// Tracks from the 0-based [wordInAyah] of [ayah] (default: its first word).
  void setTarget({required int surah, int? ayah, int wordInAyah = 0});
  void finalize();
  void updateConfig(TrackerConfig config);
  void updateTajweedConfig(TajweedConfig config);
  void setTajweedMode(bool active);

  Future<void> startSearch();
  Future<({int surah, int ayah})?> processRealtimeSearch(String text);
  Future<({int surah, int ayah})?> stopSearch(String finalText);
  void clearSearch();

  void destroy();

  /// Async counterpart to [destroy] for callers that wait on native teardown.
  Future<void> destroyAsync({bool closeClient = true}) async => destroy();
}

/// What an engine reports while the user recites. Each engine resolves its own
/// track indexes, so listeners never depend on which engine is active.
///
/// [surah] and [ayah] are 1-based; [wordInAyah] is 0-based.
sealed class EngineEvent {
  final int surah;
  final int ayah;
  final int wordInAyah;

  const EngineEvent({
    required this.surah,
    required this.ayah,
    required this.wordInAyah,
  });
}

/// The reciter reached this word: moves the cursor, says nothing about quality.
class WordPlaced extends EngineEvent {
  const WordPlaced({
    required super.surah,
    required super.ayah,
    required super.wordInAyah,
  });
}

/// How this word was recited. Never moves the cursor.
class WordJudged extends EngineEvent {
  final WordEvaluationVerdict verdict;
  final List<ReciterError>? tajweedErrors;

  /// Why the word was not accepted, when the engine can tell.
  final SkipReason? skipReason;

  /// A later look at the same recitation, not another one.
  final bool isUpdate;

  const WordJudged({
    required super.surah,
    required super.ayah,
    required super.wordInAyah,
    required this.verdict,
    this.tajweedErrors,
    this.skipReason,
    this.isUpdate = false,
  });
}

/// The reciter jumped to this word.
class CursorReanchored extends EngineEvent {
  const CursorReanchored({
    required super.surah,
    required super.ayah,
    required super.wordInAyah,
  });
}

/// Fires [onStall] after [limit] of time the app was really running.
///
/// A plain [Timer] also fires when the OS froze the app in the background and
/// thawed it later, before the SDK's answer could be delivered. A late periodic
/// timer calls back once however long the freeze was, so a freeze costs one
/// tick here instead of the whole limit.
class StallGuard {
  static const int _ticksPerLimit = 8;

  Duration limit;
  final void Function() onStall;
  late Timer _timer;
  int _ticks = 0;

  StallGuard(this.limit, this.onStall) {
    _start();
  }

  void _start() {
    _ticks = 0;
    _timer = Timer.periodic(limit ~/ _ticksPerLimit, (timer) {
      if (++_ticks < _ticksPerLimit) return;
      timer.cancel();
      onStall();
    });
  }

  /// Progress was made: count again, up to [newLimit] when it is given.
  void restart([Duration? newLimit]) {
    _timer.cancel();
    limit = newLimit ?? limit;
    _start();
  }

  void cancel() => _timer.cancel();

  /// Fails with a [TimeoutException] saying [what] when [work] stalls. [onGuard]
  /// receives the guard, for callers that see progress [work] does not report.
  static Future<T> run<T>(
    Future<T> work,
    Duration limit,
    String what, {
    void Function(StallGuard guard)? onGuard,
  }) {
    final result = Completer<T>();
    final guard = StallGuard(limit, () {
      if (!result.isCompleted) {
        result.completeError(TimeoutException(what, limit), StackTrace.current);
      }
    });
    onGuard?.call(guard);
    work.then(
      (value) {
        guard.cancel();
        if (!result.isCompleted) result.complete(value);
      },
      onError: (Object e, StackTrace st) {
        guard.cancel();
        if (!result.isCompleted) result.completeError(e, st);
      },
    );
    return result.future;
  }
}
