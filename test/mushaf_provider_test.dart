import 'dart:async';
import 'dart:convert';
import 'dart:ffi' show DynamicLibrary;
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qvp_flutter/qvp_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:the_great_quran/core/app_state.dart';
import 'package:the_great_quran/mushaf/mushaf_provider.dart';
import 'package:the_great_quran/mushaf/tajweed_colors.dart';

void _loadEngine() {
  if (!Platform.isWindows) return;
  final config = jsonDecode(
    File('.dart_tool/package_config.json').readAsStringSync(),
  ) as Map<String, dynamic>;
  final package = (config['packages'] as List)
      .cast<Map<String, dynamic>>()
      .firstWhere((p) => p['name'] == 'qvp_flutter');
  final root = Directory.fromUri(Uri.parse(package['rootUri'] as String)).path;
  DynamicLibrary.open('$root/windows/qvp_ffi.dll');
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = binding.defaultBinaryMessenger;
  final provider = MushafProvider.instance;

  late Directory tempRoot;
  late ByteData realArchive;
  int archiveRequests = 0;
  bool failArchive = false;

  void setSupportDir(Directory dir) {
    messenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (_) async => dir.path,
    );
  }

  void copyCompleteInstall(Directory targetRoot) {
    final src = Directory('${Directory.current.path}/build/test_support/mushaf_pages');
    final dst = Directory('${targetRoot.path}/mushaf_pages')..createSync(recursive: true);
    for (final name in ['.extracted_v090', 'atlas.qva', '001.qvl', '001.qvp']) {
      File('${src.path}/$name').copySync('${dst.path}/$name');
    }
  }

  setUpAll(() async {
    _loadEngine();
    SharedPreferences.setMockInitialValues({});
    realArchive = await rootBundle.load('assets/pages.tar.xz');

    // Warm the shared unpacked fixture once so individual tests run fast.
    final warmDir = Directory('${Directory.current.path}/build/test_support');
    setSupportDir(warmDir);
    provider.resetForTest();
    expect(await provider.ensureAtlas(), isTrue);
    provider.resetForTest();
  });

  setUp(() {
    tempRoot = Directory.systemTemp.createTempSync('natlu_mushaf_test_');
    setSupportDir(tempRoot);
    provider.resetForTest();
    archiveRequests = 0;
    failArchive = false;
    rootBundle.evict('assets/pages.tar.xz');
    messenger.setMockMessageHandler('flutter/assets', (message) async {
      final key = utf8.decode(message!.buffer.asUint8List());
      if (key == 'assets/pages.tar.xz') {
        archiveRequests++;
        if (failArchive) return null;
        return realArchive;
      }
      final file = File(key);
      if (!file.existsSync()) return null;
      final bytes = file.readAsBytesSync();
      return ByteData.sublistView(bytes);
    });
  });

  tearDown(() {
    provider.resetForTest();
    messenger.setMockMessageHandler('flutter/assets', null);
    if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
  });

  test('ensureAtlas(allowExtract: false) skips extraction on empty or incomplete dir', () async {
    expect(await provider.ensureAtlas(allowExtract: false), isFalse);
    expect(provider.hasAtlas, isFalse);
    expect(provider.isReady, isFalse);
    expect(archiveRequests, 0);
    expect(Directory('${tempRoot.path}/mushaf_pages').existsSync(), isFalse);

    // Incomplete install (0-byte atlas.qva) also refuses to extract.
    final pagesDir = Directory('${tempRoot.path}/mushaf_pages')..createSync();
    File('${pagesDir.path}/.extracted_v090').writeAsStringSync('ok');
    File('${pagesDir.path}/atlas.qva').writeAsBytesSync(const []);
    File('${pagesDir.path}/001.qvl').writeAsBytesSync(const [1]);

    expect(await provider.ensureAtlas(allowExtract: false), isFalse);
    expect(provider.hasAtlas, isFalse);
    expect(archiveRequests, 0);
  });

  test('ensureAtlas(allowExtract: false) loads already-extracted atlas without setting isReady', () async {
    copyCompleteInstall(tempRoot);

    expect(await provider.ensureAtlas(allowExtract: false), isTrue);
    expect(provider.hasAtlas, isTrue);
    expect(provider.isReady, isFalse);
    expect(archiveRequests, 0);
    expect(provider.getPageForAyah(1, 1), 1);
    expect(provider.getFirstAyahOnPage(1), (1, 1));
    expect(
      provider.isAyahOnPage(pageNumber: 1, surah: 1, ayah: 1),
      isTrue,
    );
    expect(
      provider.isAyahOnPage(pageNumber: 1, surah: 114, ayah: 6),
      isFalse,
    );
  });

  test('concurrent ensureAtlas(allowExtract: true) shares one future and allowExtract: false does not poison it', () async {
    final noExtract = provider.ensureAtlas(allowExtract: false);
    final first = provider.ensureAtlas(allowExtract: true);
    final second = provider.ensureAtlas(allowExtract: true);
    expect(identical(first, second), isTrue);

    expect(await noExtract, isFalse);
    expect(await first, isTrue);
    expect(await second, isTrue);
    expect(provider.hasAtlas, isTrue);
    expect(archiveRequests, 1);
  });

  test('missing file self-heals once, and a non-existent page does not loop repairs', () async {
    copyCompleteInstall(tempRoot);
    await provider.loadData();
    expect(provider.isReady, isTrue);

    // Requesting missing 999.qvp repairs once, then stops permanently.
    final before = archiveRequests;
    expect(await provider.getPage(999), isNull);
    expect(archiveRequests, before + 1);

    // Second request for a missing page must NOT trigger another force-extract.
    expect(await provider.getPage(998), isNull);
    expect(archiveRequests, before + 1);
  });

  test('transient repair failure allows one retry then stops permanently', () async {
    copyCompleteInstall(tempRoot);
    await provider.loadData();
    expect(provider.isReady, isTrue);

    failArchive = true;
    expect(await provider.getPage(999), isNull);
    expect(archiveRequests, 1);

    // First repair failed transiently, so one retry is permitted and recovers.
    rootBundle.evict('assets/pages.tar.xz');
    failArchive = false;
    expect(await provider.getPage(999), isNull);
    expect(archiveRequests, 2);

    // After succeeding once, missing page 998 never extracts again.
    rootBundle.evict('assets/pages.tar.xz');
    expect(await provider.getPage(998), isNull);
    expect(archiveRequests, 2);
  });

  test('repeated repair failure stops after max attempts without looping', () async {
    copyCompleteInstall(tempRoot);
    await provider.loadData();
    expect(provider.isReady, isTrue);

    failArchive = true;
    expect(await provider.getPage(999), isNull);
    expect(archiveRequests, 1);

    rootBundle.evict('assets/pages.tar.xz');
    expect(await provider.getPage(998), isNull);
    expect(archiveRequests, 2);

    // Cap reached: third missing file does not attempt another extraction.
    rootBundle.evict('assets/pages.tar.xz');
    expect(await provider.getPage(997), isNull);
    expect(archiveRequests, 2);
  });

  test('concurrent TajweedColors.sync calls on the same page deduplicate reads', () async {
    copyCompleteInstall(tempRoot);
    await provider.loadData();
    final page = (await provider.getPage(1))!;
    final qvl = File('${tempRoot.path}/mushaf_pages/001.qvl').readAsBytesSync();
    await AppState.instance.setTajweedColors(true);
    addTearDown(() => AppState.instance.setTajweedColors(false));

    var reads = 0;
    final gate = Completer<void>();
    final colors = TajweedColors();
    final engine = QvpEngine.open();
    Future<Uint8List?> read(String name) async {
      reads++;
      await gate.future;
      return qvl;
    }

    colors.sync(page, engine: engine, read: read);
    colors.sync(page, engine: engine, read: read);
    gate.complete();
    await Future<void>.delayed(const Duration(milliseconds: 50));

    expect(reads, 1);
    expect(page.isDisposed, isFalse);
  });
}
