import 'dart:async';
import 'dart:developer' show log;
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:just_audio/just_audio.dart' show AudioSource, UriAudioSource;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/app_state.dart';
import '../l10n/l10n.dart';
import 'web/ayah_audio_storage.dart'
    if (dart.library.js_interop) 'web/ayah_audio_storage_web.dart';

/// Al-Husary's recitation, one 64 kbps file per ayah: where it comes from and
/// what is saved on this device. Nothing is downloaded twice: what is saved is
/// used, one request serves everybody who asks, and a download that broke off
/// goes on from where it was.
abstract final class AyahAudioFiles {
  static const String _baseUrl = 'https://everyayah.com/data/Husary_64kbps';

  /// A connection that delivers nothing for this long is given up.
  static const Duration _stall = Duration(seconds: 12);

  static final http.Client _client = http.Client();
  static final Map<String, Future<bool>> _ensuring = {};

  /// What arrived of the downloads that broke off.
  static final Map<String, BytesBuilder> _parts = {};
  static Future<Set<String>>? _saved;
  static String? _dir;

  /// Browsers only: the address of each ayah that is ready to play.
  static final Map<String, String> _opened = {};

  /// Why the last download that failed did.
  static AudioFailureReason lastFailure = AudioFailureReason.networkOffline;

  static String nameOf(int surah, int ayah) =>
      '${'$surah'.padLeft(3, '0')}${'$ayah'.padLeft(3, '0')}.mp3';

  /// Names of the saved files. The folder is read once, then kept up to date.
  static Future<Set<String>> saved() async {
    if (kIsWeb) return const {};
    try {
      return await (_saved ??= _openFolder());
    } catch (e) {
      log('Cannot open the audio folder: $e', name: 'AyahAudioFiles');
      _saved = null;
      return {};
    }
  }

  static Future<Set<String>> _openFolder() async {
    final support = await getApplicationSupportDirectory();
    final dir = '${support.path}/quran_audio/Husary_64kbps';
    await Directory(dir).create(recursive: true);
    _dir = dir;
    return _list(dir);
  }

  /// Up to 6236 files, so not on the UI's thread.
  static Future<Set<String>> _list(String dir) => Isolate.run(() {
    final Set<String> names = {};
    for (final file in Directory(dir).listSync().whereType<File>()) {
      if (file.path.endsWith('.tmp')) {
        file.deleteSync(); // The app was closed in the middle of a download.
      } else if (file.path.endsWith('.mp3')) {
        names.add(file.uri.pathSegments.last);
      }
    }
    return names;
  });

  /// What the player should open: the saved file, or else the stream.
  static Future<UriAudioSource> sourceOf(int surah, int ayah) async {
    final name = nameOf(surah, ayah);
    return AudioSource.uri(
      (await saved()).contains(name)
          ? Uri.file('$_dir/$name')
          : Uri.parse(_opened[name] ?? '$_baseUrl/$name'),
    );
  }

  /// Saves an ayah unless it already is. Returns whether it is saved now.
  static Future<bool> ensure(int surah, int ayah, {http.Client? client}) {
    final name = nameOf(surah, ayah);
    return _ensuring[name] ??= _ensure(name, client ?? _client).whenComplete(
      () {
        _ensuring.remove(name);
      },
    );
  }

  static Future<bool> _ensure(String name, http.Client client) async {
    if (kIsWeb) {
      if (_opened.containsKey(name)) return true;
      final kept = await readKeptAudio('$_baseUrl/$name');
      if (kept == null) return _fetch(name, client);
      _opened[name] = openAudio(kept);
      return true;
    }
    final names = await saved();
    if (names.contains(name)) {
      if (await _isSound(File('$_dir/$name'))) return true;
      names.remove(name);
    }
    return _fetch(name, client);
  }

  /// Downloads an ayah the player cannot play once more. The old copy stays
  /// until the new one has arrived.
  static Future<bool> renew(int surah, int ayah) {
    final name = nameOf(surah, ayah);
    release(surah, ayah);
    return _ensuring[name] ??= _fetch(name, _client).whenComplete(() {
      _ensuring.remove(name);
    });
  }

  /// This ayah was heard: a browser need not hold it in memory any longer.
  static void release(int surah, int ayah) {
    if (_opened.remove(nameOf(surah, ayah)) case final address?) {
      closeAudio(address);
    }
  }

  /// Whether it is there, and a recitation: the login page of a public network
  /// also arrives as if it were the file.
  static Future<bool> _isSound(File file) async {
    try {
      return _isMp3(await file.openRead(0, 3).first);
    } catch (_) {
      return false;
    }
  }

  /// Begins with a frame of sound, or with a title ("ID3") before it.
  static bool _isMp3(List<int> bytes) =>
      bytes.length > 2 &&
      ((bytes[0] == 0xFF && bytes[1] >= 0xE0) ||
          (bytes[0] == 0x49 && bytes[1] == 0x44 && bytes[2] == 0x33));

  static Future<bool> _fetch(String name, http.Client client) async {
    final url = '$_baseUrl/$name';
    final part = _parts[name] ??= BytesBuilder(copy: false);
    final given = Completer<void>(); // Up: also ends a request without answer.
    try {
      final request = http.AbortableRequest(
        'GET',
        Uri.parse(url),
        abortTrigger: given.future,
      );
      // A browser would have to ask the server first whether it may send this.
      if (!kIsWeb) request.headers['User-Agent'] = 'Flutter/Natlu';
      if (part.isNotEmpty) request.headers['Range'] = 'bytes=${part.length}-';
      final response = await client.send(request).timeout(_stall);
      if (response.statusCode != 206) part.clear(); // Not the rest of it.
      if (response.statusCode != 200 && response.statusCode != 206) {
        lastFailure = response.statusCode == 429
            ? AudioFailureReason.rateLimited
            : AudioFailureReason.serverUnavailable;
        return false;
      }
      final int? size = switch (response.contentLength) {
        final rest? => part.length + rest,
        null => null,
      };
      await for (final chunk in response.stream.timeout(_stall)) {
        part.add(chunk);
      }
      if (size != null && part.length < size) {
        lastFailure = AudioFailureReason.networkOffline;
        return false;
      }
      final bytes = part.takeBytes();
      _parts.remove(name);
      if (!_isMp3(bytes)) {
        lastFailure = AudioFailureReason.serverUnavailable;
        return false;
      }
      if (kIsWeb) {
        _opened[name] = openAudio(bytes);
        unawaited(keepAudio(url, bytes));
        return true;
      }
      // Renamed only once complete, so a saved file is never half a file.
      final names = await saved();
      final file = File('$_dir/$name.tmp');
      await file.writeAsBytes(bytes, flush: true);
      await file.rename('$_dir/$name');
      names.add(name);
      return true;
    } catch (e) {
      log('$name: $e', name: 'AyahAudioFiles');
      lastFailure = e is FileSystemException
          ? AudioFailureReason.storageFull
          : AudioFailureReason.networkOffline;
      return false;
    } finally {
      if (part.isEmpty) _parts.remove(name);
      given.complete();
    }
  }
}

/// Downloads whole surahs for listening offline. It goes on while the app is
/// used, waits for a lost connection, and continues after a restart.
class QuranDownloadService {
  QuranDownloadService._();
  static final QuranDownloadService instance = QuranDownloadService._();

  static const String _queueKey = 'audio_download_queue';
  static const String _pausedKey = 'audio_download_paused';
  static const int _workers = 3;
  static const int _attempts = 5;
  static const double _mbPerAyah = 95 / 1024; // Average, for estimates.

  final ValueNotifier<bool> isDownloading = ValueNotifier(false);
  final ValueNotifier<bool> isPaused = ValueNotifier(false);

  /// Whether the download shows only as a small pill over the page.
  final ValueNotifier<bool> isMinimized = ValueNotifier(false);
  final ValueNotifier<double> progress = ValueNotifier(0);
  final ValueNotifier<int> completedAyahs = ValueNotifier(0);
  final ValueNotifier<int> totalAyahs = ValueNotifier(0);
  final ValueNotifier<double> downloadedMb = ValueNotifier(0);
  final ValueNotifier<double> totalMb = ValueNotifier(0);
  final ValueNotifier<L10nText?> statusMessage = ValueNotifier(null);

  /// Changes with every start and cancel, which ends the download before it.
  int _run = 0;
  List<int> _queue = const [];
  http.Client? _client;
  Completer<void>? _resumed;

  /// Continues the download that was running when the app was closed.
  Future<void> init() async {
    if (kIsWeb) return;
    final prefs = await SharedPreferences.getInstance();
    final queue = prefs.getStringList(_queueKey) ?? const [];
    if (queue.isEmpty || isDownloading.value) return;
    final bool wasPaused = prefs.getBool(_pausedKey) ?? false;
    isMinimized.value = true;
    final download = startDownload(
      surahs: queue.map(int.tryParse).nonNulls.toList(),
    );
    if (wasPaused) pauseDownload();
    await download;
  }

  Future<void> _remember() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_queueKey, [for (final s in _queue) '$s']);
    await prefs.setBool(_pausedKey, isPaused.value);
  }

  /// The surahs saved completely, and roughly what each one still needs.
  static Future<({Set<int> downloadedSurahs, Map<int, double> remainingMb})>
  getCachedStatus() async {
    final Map<int, int> missing = {
      for (int s = 1; s <= 114; s++) s: QuranMetadata.getAyahCount(s),
    };
    for (final name in await AyahAudioFiles.saved()) {
      final surah = int.tryParse(name.substring(0, 3));
      if (missing[surah] case final count?) missing[surah!] = count - 1;
    }
    return (
      downloadedSurahs: {
        for (final MapEntry(:key, :value) in missing.entries)
          if (value <= 0) key,
      },
      remainingMb: missing.map((s, count) => MapEntry(s, count * _mbPerAyah)),
    );
  }

  static int _ayahsIn(Iterable<int> surahs) =>
      surahs.fold(0, (sum, s) => sum + QuranMetadata.getAyahCount(s));

  static double estimateSizeMb(Iterable<int> surahs) =>
      _ayahsIn(surahs) * _mbPerAyah;

  void _report(int done) {
    completedAyahs.value = done;
    downloadedMb.value = done * _mbPerAyah;
    progress.value = done / totalAyahs.value;
  }

  Future<void> startDownload({required List<int> surahs}) async {
    final queue = surahs.where(QuranMetadata.isValidSurah).toSet().toList();
    if (isDownloading.value || queue.isEmpty) return;

    final int run = ++_run;
    final client = _client = http.Client();
    statusMessage.value = null;
    totalAyahs.value = _ayahsIn(queue);
    totalMb.value = estimateSizeMb(queue);
    _report(0);
    _queue = queue;
    isPaused.value = false;
    isDownloading.value = true;

    int done = 0;
    int failed = 0;
    try {
      await _remember();
      final saved = await AyahAudioFiles.saved();
      for (final surah in queue) {
        final int count = QuranMetadata.getAyahCount(surah);
        final missing = [
          for (int a = 1; a <= count; a++)
            if (!saved.contains(AyahAudioFiles.nameOf(surah, a))) a,
        ];
        _report(done += count - missing.length);

        final next = missing.iterator;
        Future<void> work() async {
          while (true) {
            await _resumed?.future;
            if (run != _run || !next.moveNext()) return;
            final int ayah = next.current;
            statusMessage.value = (l) =>
                l.downloadSurah(l.surahName(surah), ayah, count);
            final bool isSaved = await _download(surah, ayah, client, run);
            if (run != _run) return;
            isSaved ? _report(++done) : failed++;
          }
        }

        await Future.wait([for (int i = 0; i < _workers; i++) work()]);
        if (run != _run) return;
      }
      _announce(queue.length, failed);
    } finally {
      client.close();
      if (run == _run) await _finish();
    }
  }

  void _announce(int surahs, int failed) => AppState.instance.showBanner(
    AppBannerInfo(
      id: failed == 0 ? 'download_complete' : 'download_partial',
      message: (l) => l.digits(
        failed == 0
            ? l.downloadCompleteBanner(surahs)
            : l.downloadPartialBanner(failed),
      ),
      icon: failed == 0
          ? Icons.check_circle_rounded
          : Icons.warning_amber_rounded,
      isWarning: failed > 0,
      customDuration: Duration(milliseconds: failed == 0 ? 4000 : 4500),
    ),
  );

  Future<void> _finish() {
    _queue = const [];
    isPaused.value = false;
    isDownloading.value = false;
    return _remember();
  }

  Future<bool> _download(
    int surah,
    int ayah,
    http.Client client,
    int run,
  ) async {
    for (int attempt = 1; ; attempt++) {
      await _resumed?.future;
      if (run != _run) return false;
      if (await AyahAudioFiles.ensure(surah, ayah, client: client)) return true;
      if (run != _run) return false;

      if (AyahAudioFiles.lastFailure == AudioFailureReason.storageFull) {
        // Every other ayah would fail the same way.
        cancelDownload();
        AppState.instance.triggerAudioError(AudioFailureReason.storageFull);
        return false;
      }
      if (!await _isOnline()) {
        // Costs no attempt: it goes on by itself once there is a connection.
        while (run == _run && !await _isOnline()) {
          _say((l) => l.downloadOffline);
          await Future<void>.delayed(const Duration(seconds: 3));
        }
        if (run == _run) _say((l) => l.downloadBackOnline);
        attempt = 0;
        continue;
      }
      if (attempt == _attempts) return false;
      final int current = attempt;
      _say((l) => l.downloadRetrying(current, _attempts));
      await Future<void>.delayed(Duration(milliseconds: 1200 * attempt));
    }
  }

  /// Work that was under way when the reader paused must not hide the pause.
  void _say(L10nText text) {
    if (!isPaused.value) statusMessage.value = text;
  }

  static Future<bool> _isOnline() async {
    try {
      final found = await InternetAddress.lookup(
        'everyayah.com',
      ).timeout(const Duration(seconds: 4));
      return found.isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  void pauseDownload() {
    if (!isDownloading.value || isPaused.value) return;
    _resumed = Completer();
    isPaused.value = true;
    statusMessage.value = (l) => l.downloadPaused;
    unawaited(_remember());
  }

  void resumeDownload() {
    if (!isPaused.value) return;
    isPaused.value = false;
    statusMessage.value = null;
    _release();
    unawaited(_remember());
  }

  void _release() {
    _resumed?.complete();
    _resumed = null;
  }

  void cancelDownload() {
    _run++;
    _client?.close();
    _release();
    isMinimized.value = false;
    unawaited(_finish());
  }

  void setMinimized(bool minimized) => isMinimized.value = minimized;
}
