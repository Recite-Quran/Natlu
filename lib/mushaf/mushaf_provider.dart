import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:qvp_flutter/qvp_flutter.dart';

import '../core/app_state.dart';
import 'tajweed_colors.dart';
import 'web/mushaf_web_storage.dart'
    if (dart.library.js_interop) 'web/mushaf_web_storage_web.dart'
    as web_storage;

/// Loads the Mushaf's pages and knows which ayah is on which page.
///
/// Native apps unpack the bundled pages once, in an isolate, and read them from
/// disk. The web app downloads each page once and keeps it in IndexedDB.
class MushafProvider {
  MushafProvider._();
  static final MushafProvider instance = MushafProvider._();

  static const QvpViewLayout mushafLayout = QvpViewLayout(
    padTop: 0,
    padBottom: 0,
    padSide: 4,
    lineSpacing: 1.0,
    fillHeight: true,
    surahFrames: false,
  );

  static const int _maxCachedPages = 8;

  /// How many outlines one slice of [_warmPage] builds before it lets a frame run.
  static const int _warmSlice = 64;

  static const String _extractedMarker = '.extracted_v090';

  late final QvpEngine _engine;
  QvpAtlas? _atlas;
  final TajweedColors tajweed = TajweedColors();
  bool _isReady = false;
  String? _pagesPath;
  Future<void>? _loading, _extracting;
  final Map<int, QvpPage> _pages = {};
  final Map<int, Future<QvpPage?>> _pendingPages = {};
  int _preloadEpoch = 0;

  bool get isReady => _isReady;
  QvpAtlas get atlas => _atlas!;

  /// Every live decoded page, by page number.
  Map<int, QvpPage> get cachedPages => UnmodifiableMapView(_pages);

  // ── Loading ──

  Future<void> loadData() async {
    if (_isReady) return;
    await (_loading ??= _load().whenComplete(() {
      _loading = null;
    }));
  }

  Future<void> _load() async {
    try {
      if (_atlas == null) {
        if (kIsWeb) await QvpEngine.initWeb();
        final engine = QvpEngine.open();
        final bytes = await _read('atlas.qva');
        if (bytes == null || bytes.isEmpty) throw StateError('No atlas.qva');
        _atlas = engine.loadAtlas(bytes);
        _engine = engine;
      }
      // On native the first page is decoded before the Mushaf shows, so that it
      // is there in the first frame. The web does not wait for its download.
      final first = _loadPage(resolveInitialPage());
      if (!kIsWeb) await first;
      _isReady = true;
    } catch (e, st) {
      if (kDebugMode) debugPrint('Error loading the Mushaf: $e\n$st');
    }
  }

  /// The page to open: the last one shown, or else the page of the last ayah.
  int resolveInitialPage() {
    final app = AppState.instance;
    final page = app.currentMushafPage.value;
    // Page 1 is also what a reader who never opened the Mushaf has.
    if ((page > 1 || app.hasSavedMushafPage) &&
        QuranMetadata.isValidPage(page)) {
      return page;
    }
    return _atlas?.pageOf(app.lastSurah, app.lastAyah) ??
        _atlas?.pageOf(app.lastSurah, 1) ??
        QuranMetadata.clampPage(page);
  }

  Future<QvpPage?> getPage(int pageNumber) async {
    await loadData();
    return _atlas == null ? null : _loadPage(pageNumber);
  }

  QvpPage? getCachedPage(int pageNumber) => _pages[pageNumber];

  Future<QvpPage?> _loadPage(int pageNumber) async =>
      _pages[pageNumber] ??
      await (_pendingPages[pageNumber] ??= _decodePage(pageNumber).whenComplete(
        () {
          _pendingPages.remove(pageNumber);
        },
      ));

  Future<QvpPage?> _decodePage(int pageNumber) async {
    try {
      final bool withTajweed =
          AppState.instance.isTajweedColorsOn && tajweed.isLoaded;
      final results = await Future.wait([
        _read(QuranMetadata.formatPageKey(pageNumber)),
        if (withTajweed) _read(TajweedColors.formatLetterKey(pageNumber)),
      ]);
      final bytes = results[0];
      if (bytes == null || bytes.isEmpty) return null;
      final page = _engine.loadPage(bytes)
        ..hide(Sel.kind(QvpKind.ayahMarkOrnament))
        ..setDefaultColor(AppState.instance.colors.text);
      if (withTajweed) tajweed.attachOnDecode(page, results[1]);
      _makeRoom();
      return _pages[pageNumber] = page;
    } catch (e) {
      if (kDebugMode) debugPrint('Error loading Mushaf page $pageNumber: $e');
      return null;
    }
  }

  void syncTajweed(QvpPage page) =>
      tajweed.sync(page, engine: _engine, read: _read);

  /// Drops the pages furthest from the reader, but never one within reach.
  void _makeRoom() {
    final current = AppState.instance.currentMushafPage.value;
    int distance(int page) => (page - current).abs();
    while (_pages.length >= _maxCachedPages) {
      final furthest = _pages.keys.reduce(
        (a, b) => distance(a) >= distance(b) ? a : b,
      );
      if (distance(furthest) <= 2) return;
      _pages.remove(furthest)!.dispose();
    }
  }

  /// Warms the pages around [pageNumber], one at a time. During a swipe only the
  /// direct neighbours are warmed; [settled] adds the next two, so that the
  /// following swipe finds its pages already decoded.
  Future<void> preloadAdjacentPages(
    int pageNumber, {
    required bool settled,
  }) async {
    final epoch = ++_preloadEpoch;
    for (final offset in settled ? const [1, -1, 2, -2] : const [1, -1]) {
      await _warmPage(pageNumber + offset, epoch);
      if (epoch != _preloadEpoch) return;
    }
  }

  /// Loads a page and builds its outlines in short slices on the UI isolate, so
  /// its first paint has only to record them.
  Future<void> _warmPage(int pageNumber, int epoch) async {
    if (!QuranMetadata.isValidPage(pageNumber)) return;
    final page = await getPage(pageNumber);
    if (page == null) return;
    for (int i = 0; i < page.nPaths; i++) {
      if (i % _warmSlice == 0) {
        await Future<void>.delayed(Duration.zero);
        if (page.isDisposed || epoch != _preloadEpoch) return;
      }
      page.path(i);
    }
  }

  // ── Files ──

  Future<Uint8List?> _read(String name) async {
    if (kIsWeb) {
      final saved = await web_storage.getPageFromIndexedDb(name);
      if (saved != null && saved.isNotEmpty) return saved;
      final bytes = await web_storage.fetchPageFromCdn(name);
      if (bytes != null && bytes.isNotEmpty) {
        unawaited(web_storage.savePageToIndexedDb(name, bytes));
      }
      return bytes;
    }
    if (_pagesPath == null || !await File('$_pagesPath/$name').exists()) {
      await (_extracting ??= _extract(force: _pagesPath != null).whenComplete(
        () {
          _extracting = null;
        },
      ));
    }
    return _pagesPath == null ? null : File('$_pagesPath/$name').readAsBytes();
  }

  /// Unpacks the bundled pages, unless an earlier launch did ([force] does it
  /// again), and sets [_pagesPath] once they are complete.
  Future<void> _extract({required bool force}) async {
    try {
      final path =
          '${(await getApplicationSupportDirectory()).path}/mushaf_pages';
      final marker = File('$path/$_extractedMarker');
      final atlas = File('$path/atlas.qva');
      final letters = File('$path/001.qvl');
      Future<bool> isComplete() async =>
          await marker.exists() &&
          await atlas.exists() &&
          await atlas.length() > 0 &&
          await letters.exists() &&
          await letters.length() > 0;

      if (force || !await isComplete()) {
        // Without the marker, a crash half way unpacks again on the next launch.
        if (await marker.exists()) await marker.delete();
        final data = await rootBundle.load('assets/pages.tar.xz');
        await compute(_unpack, (Uint8List.sublistView(data), path));
        if (!await isComplete()) return;
      }
      _pagesPath = path;
      if (defaultTargetPlatform == TargetPlatform.iOS) {
        await const MethodChannel(
          'com.recitequran.app/storage',
        ).invokeMethod('excludeFromBackup', {'path': path});
      }
    } catch (e) {
      if (kDebugMode) debugPrint('Error unpacking pages.tar.xz: $e');
    }
  }

  static void _unpack((Uint8List archive, String path) args) {
    final (bytes, path) = args;
    Directory(path).createSync(recursive: true);
    for (final file in TarDecoder().decodeBytes(
      XZDecoder().decodeBytes(bytes),
    )) {
      final name = file.name.replaceAll(r'\', '/').split('/').last;
      if (!file.isFile || name.isEmpty) continue;
      File('$path/$name').writeAsBytesSync(file.content as List<int>);
    }
    final oldMarker = File('$path/.extracted');
    if (oldMarker.existsSync()) oldMarker.deleteSync();
    File('$path/$_extractedMarker').writeAsStringSync('ok');
  }

  // ── Where an ayah is ──

  int? getPageForAyah(int surah, int ayah) =>
      _isReady ? _atlas!.pageOf(surah, ayah) : null;

  (int surah, int ayah)? getFirstAyahOnPage(int pageNumber) =>
      _isReady ? _atlas!.pageRange(pageNumber)?.first : null;

  int? getDominantSurahOnPage(int pageNumber) =>
      getFirstAyahOnPage(pageNumber)?.$1;

  /// [surah] when some of it is on the page, else the surah the page opens with.
  int? surahShownOnPage(int pageNumber, int surah) {
    final range = _isReady ? _atlas!.pageRange(pageNumber) : null;
    if (range == null) return null;
    return surah >= range.first.$1 && surah <= range.last.$1
        ? surah
        : range.first.$1;
  }

  /// Every ayah of the page in reading order; null while pages are not loaded.
  List<(int surah, int ayah)>? ayahsOnPage(int pageNumber) {
    final range = _isReady ? _atlas!.pageRange(pageNumber) : null;
    if (range == null) return null;
    final ayahs = <(int, int)>[];
    (int, int)? next = range.first;
    while (next != null) {
      ayahs.add(next);
      if (next == range.last) break;
      final (surah, ayah) = next;
      next =
          QuranMetadata.getNextAyah(surah, ayah) ??
          (surah < QuranMetadata.maxSurah ? (surah + 1, 1) : null);
    }
    return ayahs;
  }

  bool isAyahOnPage({
    required int pageNumber,
    required int surah,
    required int ayah,
  }) {
    if (!_isReady || surah <= 0 || ayah <= 0) return false;
    final range = _atlas!.pageRange(pageNumber);
    if (range == null) return false;
    final key = QuranCoordinate.packAyahKey(surah, ayah);
    return key >= QuranCoordinate.packAyahKey(range.first.$1, range.first.$2) &&
        key <= QuranCoordinate.packAyahKey(range.last.$1, range.last.$2);
  }

  /// Saves the selected ayah and its page, preferring [preferredPage] when the
  /// ayah is on it. Returns the page.
  int? syncPositionAndPage(int surah, int? ayah, {int? preferredPage}) {
    final app = AppState.instance;
    if (ayah != null) app.saveLastPosition(surah, ayah);
    final int lookup = ayah ?? 1;
    final page =
        preferredPage != null &&
            isAyahOnPage(pageNumber: preferredPage, surah: surah, ayah: lookup)
        ? preferredPage
        : getPageForAyah(surah, lookup);
    if (page != null) app.saveMushafPage(page);
    return page;
  }
}
