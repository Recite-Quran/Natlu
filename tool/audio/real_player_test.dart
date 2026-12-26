// ignore_for_file: depend_on_referenced_packages, close_sinks, invalid_use_of_visible_for_testing_member
/// The app's audio with the real Windows player and a real (local) server that
/// can be slow or cut off. Silent, and faster than it sounds. It needs no
/// internet: it serves recitations saved by the app on this computer.
///
///   flutter test tool/audio/real_player_test.dart --dart-define=CASE=good
///
/// CASE is good, bad (slow, cut off and gone for seconds) or words.
library;

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show TargetPlatform, Uint8List, debugDefaultTargetPlatformOverride, debugPrintSynchronously;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:just_audio_media_kit/just_audio_media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:the_great_quran/audio/quran_audio_service.dart';
import 'package:the_great_quran/audio/quran_download_service.dart';
import 'package:the_great_quran/audio/quran_timing_service.dart';
import 'package:the_great_quran/core/app_state.dart';

const String scenario = String.fromEnvironment('CASE', defaultValue: 'good');
const int from = int.fromEnvironment('FROM', defaultValue: 108);
const double speed = 8;

/// Sends every request to this computer instead.
class LocalClient extends http.BaseClient {
  final int port;
  final _inner = IOClient(HttpClient());
  LocalClient(this.port);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    final sent = http.AbortableRequest(
      request.method,
      request.url.replace(scheme: 'http', host: '127.0.0.1', port: port),
      abortTrigger: (request as http.AbortableRequest).abortTrigger,
    )..headers.addAll(request.headers);
    return _inner.send(sent);
  }
}

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  HttpOverrides.global = null;
  final kept = Directory(
    '${Platform.environment['APPDATA']}/com.recitequran/the_great_quran/'
    'quran_audio/Husary_64kbps',
  );
  final files = Directory.systemTemp.createTempSync('natlu_real');
  SharedPreferences.setMockInitialValues({});
  messenger.setMockMethodCallHandler(
    const MethodChannel('plugins.flutter.io/path_provider'),
    (_) async => files.path,
  );
  messenger.setMockMethodCallHandler(
    const MethodChannel('com.ryanheise.audio_session'),
    (_) async => null,
  );
  JustAudioMediaKit.bufferSize = 2 * 1024 * 1024;
  JustAudioMediaKit.ensureInitialized(
    windows: true,
    libmpv: File('build/windows/x64/libmpv/libmpv-2.dll').absolute.path,
  );

  // Without this, tests run as if on Android.
  setUp(() => debugDefaultTargetPlatformOverride = TargetPlatform.windows);
  tearDown(() => debugDefaultTargetPlatformOverride = null);
  final audio = QuranAudioService.instance;
  final chance = math.Random(const int.fromEnvironment('SEED', defaultValue: 3));
  bool isOffline = false;
  final Map<String, int> sent = {};

  /// The saved recitation, or as much sound of another one as the ayah takes.
  final donor = File('${kept.path}/002282.mp3').readAsBytesSync();
  final Map<String, Uint8List> served = {};
  Future<Uint8List> soundOf(String name) async {
    if (served[name] case final ready?) return ready;
    final file = File('${kept.path}/$name');
    if (file.existsSync()) return served[name] = file.readAsBytesSync();
    final int surah = int.parse(name.substring(0, 3));
    await QuranTimingService.instance.ensureSurahLoaded(surah);
    final timing = QuranTimingService.instance.timingOf(surah, int.parse(name.substring(3, 6)))!;
    int at = 200; // Past the first frame, which tells the length of the whole.
    while (donor[at] != 0xFF || donor[at + 1] != 0xF3) {
      at++;
    }
    return served[name] = donor.sublist(at, at + (timing.words.last.endMs + 200) * 8);
  }

  Future<void> serve(HttpRequest request) async {
    final name = request.uri.pathSegments.last;
    final response = request.response;
    if (isOffline) return (await response.detachSocket(writeHeaders: false)).destroy();
    final all = await soundOf(name);
    final range = RegExp(r'bytes=(\d+)-').firstMatch(request.headers.value('range') ?? '');
    final int start = range == null ? 0 : int.parse(range[1]!);
    response.persistentConnection = false;
    if (start > 0) {
      response.statusCode = 206;
      response.headers.set('content-range', 'bytes $start-${all.length - 1}/${all.length}');
    }
    response.headers.set('content-type', 'audio/mpeg');
    response.contentLength = all.length - start;
    final bool isCut = scenario == 'bad' && chance.nextInt(3) == 0;
    try {
      final socket = await response.detachSocket();
      for (int i = start; i < all.length; i += 8192) {
        if (isCut && i > start + 20000) {
          return socket.destroy();
        }
        final piece = all.sublist(i, math.min(i + 8192, all.length));
        socket.add(piece);
        await socket.flush();
        sent[name] = (sent[name] ?? 0) + piece.length;
        // A slow phone connection, as fast as the sound is played here.
        if (scenario != 'good') await Future<void>.delayed(const Duration(milliseconds: 60));
      }
      await socket.close();
    } catch (_) {}
  }

  tearDownAll(() {
    try {
      files.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('real player: words, pause, resume and skipping', () async {
    final server = await HttpServer.bind('127.0.0.1', 0);
    server.listen((request) => unawaited(serve(request).catchError((Object _) {})));
    final client = LocalClient(server.port);
    await http.runWithClient(AyahAudioFiles.saved, () => client);
    Future<int> until(bool Function() isDone, String what) async {
      final watch = Stopwatch()..start();
      while (!isDone()) {
        if (watch.elapsed.inSeconds > 8) fail('$what: ${audio.activeSurah}:${audio.activeAyah}');
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      return watch.elapsedMilliseconds;
    }

    bool isAt(int surah, int ayah) =>
        audio.isPlaying && (audio.activeSurah, audio.activeAyah) == (surah, ayah);
    await http.runWithClient(() async {
      for (final word in [2, 0, 3]) {
        unawaited(audio.playWord(surah: 112, ayah: 1, wordIndex: word));
        await audio.player!.setVolume(0);
        await until(() => audio.isPlaying, 'word $word begins');
        final first = audio.player!.position;
        Duration last = first;
        final int took = await until(() {
          if (audio.activeSurah != null) last = audio.player!.position;
          return audio.activeSurah == null;
        }, 'word $word ends');
        final timing = QuranTimingService.instance.timingOf(112, 1)!.timingOf(word);
        final int lasts = timing.endMs - timing.startMs;
        debugPrintSynchronously('RESULT word $word took $took ms, lasts $lasts ms, '
            'heard ${first.inMilliseconds}-${last.inMilliseconds} of ${timing.startMs}-${timing.endMs}');
        expect(took, inInclusiveRange(lasts - 100, lasts + 900));
      }
      unawaited(audio.play(surah: 112, ayah: 4, continuous: true));
      await until(() => isAt(112, 4) && audio.activeWordIndex == 1, '112:4');
      await audio.pause();
      final at = audio.player!.position;
      await Future<void>.delayed(const Duration(milliseconds: 1500));
      expect(audio.isPaused, isTrue);
      expect((audio.player!.position - at).inMilliseconds.abs(), lessThan(200));
      await audio.resume();
      await until(() => isAt(112, 4) && audio.activeWordIndex == 2, 'goes on');
      await audio.skipToNextAyah();
      await until(() => isAt(113, 1), 'next');
      await audio.skipToPreviousAyah();
      await until(() => isAt(112, 4), 'previous');
      unawaited(audio.play(surah: 114, ayah: 1, continuous: false));
      await until(() => isAt(114, 1), 'another surah');
      await until(() => audio.activeSurah == null, 'one ayah alone ends');
    }, () => client);
    await server.close(force: true);
  }, skip: scenario != 'words', timeout: const Timeout(Duration(minutes: 1)));

  test('real player, $scenario connection, from surah $from', () async {
    final server = await HttpServer.bind('127.0.0.1', 0);
    server.listen((request) => unawaited(serve(request).catchError((Object _) {})));
    final client = LocalClient(server.port);
    await http.runWithClient(AyahAudioFiles.saved, () => client);

    final watch = Stopwatch()..start();
    final List<({int surah, int ayah, int ms})> began = [];
    final Map<(int, int), int> lastWord = {};
    final List<int> waits = [];
    int? waitingSince;
    audio.addListener(() {
      final surah = audio.activeSurah, ayah = audio.activeAyah;
      if (surah == null || ayah == null) return;
      if (audio.isBuffering) {
        waitingSince ??= watch.elapsedMilliseconds;
      } else if (waitingSince case final since?) {
        waits.add(watch.elapsedMilliseconds - since);
        waitingSince = null;
      }
      if (!audio.isPlaying) return;
      if (began.isEmpty || (began.last.surah, began.last.ayah) != (surah, ayah)) {
        began.add((surah: surah, ayah: ayah, ms: watch.elapsedMilliseconds));
      }
      lastWord[(surah, ayah)] = math.max(lastWord[(surah, ayah)] ?? 0, audio.activeWordIndex ?? 0);
    });
    await http.runWithClient(() async {
      unawaited(audio.play(surah: from, ayah: 1, continuous: true));
      await audio.player!.setVolume(0);
      await audio.player!.setSpeed(speed);
    }, () => client);

    Timer? outages;
    if (scenario == 'bad') {
      outages = Timer.periodic(const Duration(seconds: 6), (_) async {
        isOffline = true;
        await Future<void>.delayed(const Duration(milliseconds: 2500));
        isOffline = false;
      });
    }
    int still = 0;
    int seen = 0;
    while (audio.activeSurah != null && watch.elapsed.inSeconds < 85 && still < 250) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
      still = began.length == seen ? still + 1 : 0;
      seen = began.length;
    }
    outages?.cancel();
    final bool isFinished = audio.activeSurah == null;
    await audio.stop();

    final expected = [
      for (int s = from; s <= 114; s++)
        for (int a = 1; a <= QuranMetadata.getAyahCount(s); a++) (s, a),
    ];
    final heard = [for (final b in began) (b.surah, b.ayah)];
    double sound = 0;
    final List<String> cutShort = [];
    final List<String> gaps = [];
    for (int i = 0; i < heard.length; i++) {
      final (s, a) = heard[i];
      await QuranTimingService.instance.ensureSurahLoaded(s);
      final words = QuranTimingService.instance.timingOf(s, a)!.words;
      final int last = words.map((w) => w.wordIndex).reduce(math.max);
      // At this speed the very last word can fall between two looks.
      if (lastWord[(s, a)]! < last - 1) cutShort.add('$s:$a ${lastWord[(s, a)]}/$last');
      sound += words.last.endMs / speed;
      if (i + 1 < began.length) {
        final int extra = began[i + 1].ms - began[i].ms - words.last.endMs ~/ speed;
        if (extra > 700) gaps.add('$s:$a +$extra ms');
      }
    }
    debugPrintSynchronously(
      'RESULT $scenario from $from: heard ${heard.length}/${expected.length} ayahs, '
      'finished=$isFinished, waits=$waits, sound ${sound ~/ 1000} s in '
      '${watch.elapsed.inSeconds} s, cut short: $cutShort, pauses: $gaps',
    );
    int wasted = 0;
    sent.forEach((name, bytes) => wasted += bytes - served[name]!.length);
    debugPrintSynchronously('RESULT downloaded ${sent.length} files, $wasted bytes twice');
    await server.close(force: true);
    expect(heard, expected);
    expect(cutShort, isEmpty);
    expect(isFinished, isTrue);
  }, skip: scenario == 'words', timeout: const Timeout(Duration(minutes: 2)));
}
