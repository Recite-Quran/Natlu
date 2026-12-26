// ignore_for_file: depend_on_referenced_packages
//
// Listening for a long time over a bad connection. A player that really moves
// from ayah to ayah (much faster than sound) and a server that can be slow, cut
// off, or answer with rubbish. What counts is what was heard: every ayah, once,
// in order, and downloaded once.
import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState, WidgetsBinding;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:just_audio_platform_interface/just_audio_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:the_great_quran/audio/quran_audio_service.dart';
import 'package:the_great_quran/audio/quran_download_service.dart';
import 'package:the_great_quran/core/app_state.dart';

typedef Ayah = (int surah, int ayah);

/// everyayah.com, or something standing in its way.
class Server {
  /// What happens to the next requests; the last one stays.
  List<String> weather = ['good'];
  int requests = 0;
  final Map<String, int> sent = {};

  static int sizeOf(String name) => 4000 + int.parse(name.substring(3, 6)) * 40;
  static List<int> mp3(String name) => [
    0xFF, 0xF3, 0x80, 0x64, //
    ...List.filled(sizeOf(name) - 4, 7),
  ];

  String get _now => weather.length > 1 ? weather.removeAt(0) : weather.first;

  Future<http.StreamedResponse> answer(http.BaseRequest request) async {
    requests++;
    final String now = _now;
    if (now == 'late') await Future<void>.delayed(const Duration(milliseconds: 380));
    if (now == 'offline') throw http.ClientException('no network');
    if (now == 'silent') await Completer<void>().future;
    if (now == 'broken') return _whole(503, List.filled(3000, 65), 'text/html');
    if (now == 'portal') return _whole(200, List.filled(3000, 65), 'text/html');

    final String name = request.url.pathSegments.last;
    final range = RegExp(r'bytes=(\d+)-').firstMatch(
      request.headers['Range'] ?? request.headers['range'] ?? '',
    );
    final int from = range == null ? 0 : int.parse(range[1]!);
    final all = mp3(name);
    final body = all.sublist(from);
    final int until = now == 'cut' ? math.min(1500, body.length) : body.length;
    Stream<List<int>> stream() async* {
      for (int i = 0; i < until; i += 500) {
        if (now == 'slow') await Future<void>.delayed(const Duration(milliseconds: 15));
        final piece = body.sublist(i, math.min(i + 500, until));
        sent[name] = (sent[name] ?? 0) + piece.length;
        yield piece;
      }
      if (until < body.length) throw http.ClientException('connection closed');
    }

    return http.StreamedResponse(
      stream(),
      from > 0 ? 206 : 200,
      contentLength: body.length,
      headers: {
        'content-type': 'audio/mpeg',
        if (from > 0) 'content-range': 'bytes $from-${all.length - 1}/${all.length}',
      },
    );
  }

  http.StreamedResponse _whole(int status, List<int> body, String type) =>
      http.StreamedResponse(
        Stream.value(body),
        status,
        contentLength: body.length,
        headers: {'content-type': type},
      );
}

/// Plays by itself, like the ones of the phones.
class LivePlayer extends AudioPlayerPlatform {
  LivePlayer(super.id);

  static final List<Ayah> heard = [];

  /// Where the app showed another ayah than the one that was heard.
  static final List<String> outOfStep = [];
  static late Server server;
  static int created = 0;
  static Duration ayahTakes = const Duration(milliseconds: 4);

  /// Answers "loaded" too early to be noticed, as on a busy Windows computer.
  static int missedLoads = 0;

  /// Track ends without saying so.
  static int silentEnds = 0;

  /// Reports its position all the time, and goes on by itself with a track that
  /// is added after the end.
  static bool isWindows = false;

  /// Stands still in the middle of a track without a word.
  static int freezes = 0;

  /// Fails in the middle, as when the sound card changes.
  static int breaks = 0;

  final events = StreamController<PlaybackEventMessage>.broadcast();
  List<AudioSourceMessage> tracks = const [];
  int track = 0;
  bool playing = false;
  bool disposed = false;
  ProcessingStateMessage state = ProcessingStateMessage.idle;
  Completer<void>? _sound;
  Timer? _timer;
  Timer? _reports;

  void emit({int ms = 0, int? error}) {
    if (disposed) return;
    events.add(
      PlaybackEventMessage(
        processingState: state,
        updateTime: DateTime.now(),
        updatePosition: Duration(milliseconds: ms),
        bufferedPosition: Duration.zero,
        duration: const Duration(seconds: 60),
        icyMetadata: null,
        currentIndex: track,
        androidAudioSessionId: null,
        errorCode: error,
        errorMessage: error == null ? null : 'broken',
      ),
    );
  }

  Uri uriOf(int i) => Uri.parse((tracks[i] as UriAudioSourceMessage).uri);
  Ayah ayahOf(int i) {
    final name = uriOf(i).pathSegments.last;
    return (int.parse(name.substring(0, 3)), int.parse(name.substring(3, 6)));
  }

  /// A saved file must be there and be sound; a stream needs the network.
  Future<bool> opens(int i) async {
    final uri = uriOf(i);
    if (uri.isScheme('file')) {
      final file = File.fromUri(uri);
      return file.existsSync() && file.readAsBytesSync().first == 0xFF;
    }
    try {
      final answer = await server.answer(http.Request('GET', uri));
      final bytes = await answer.stream.toBytes();
      return answer.statusCode < 300 && bytes.first == 0xFF;
    } catch (_) {
      return false;
    }
  }

  Future<void> _open() async {
    _quiet();
    final int at = track;
    if (!await opens(at)) return _break();
    if (disposed || at != track) return;
    state = ProcessingStateMessage.ready;
    emit();
    _run();
  }

  void _quiet() {
    _timer?.cancel();
    _reports?.cancel();
  }

  void _break() {
    _quiet();
    state = ProcessingStateMessage.idle;
    emit(error: 1);
    _sound?.complete();
    _sound = null;
  }

  void _run() {
    _quiet();
    if (!playing || state != ProcessingStateMessage.ready) return;
    if (isWindows) {
      int ms = 0;
      _reports = Timer.periodic(const Duration(milliseconds: 20), (_) => emit(ms: ms += 20));
      if (freezes > 0) {
        freezes--;
        _timer = Timer(ayahTakes ~/ 2, () => _reports?.cancel());
        return;
      }
    }
    _timer = Timer(ayahTakes, () {
      _reports?.cancel();
      if (breaks > 0) {
        breaks--;
        return _break();
      }
      heard.add(ayahOf(track));
      final audio = QuranAudioService.instance;
      final shown = (audio.activeSurah, audio.activeAyah);
      if (shown != heard.last) outOfStep.add('${heard.last} as $shown');
      if (track + 1 < tracks.length) {
        track++;
        unawaited(_open());
      } else if (silentEnds > 0) {
        silentEnds--;
        emit(ms: 60000);
      } else {
        state = ProcessingStateMessage.completed;
        emit(ms: 60000);
        _sound?.complete();
        _sound = null;
      }
    });
  }

  /// Some way into the ayah.
  void later() => emit(ms: 2500);

  @override
  Stream<PlaybackEventMessage> get playbackEventMessageStream => events.stream;

  @override
  Future<LoadResponse> load(LoadRequest r) async {
    tracks = [...(r.audioSourceMessage as ConcatenatingAudioSourceMessage).children];
    track = r.initialIndex ?? 0;
    state = ProcessingStateMessage.loading;
    emit();
    if (!await opens(track)) {
      _break();
      throw PlatformException(code: '0', message: 'no source');
    }
    state = ProcessingStateMessage.ready;
    if (missedLoads > 0) {
      missedLoads--;
      return Completer<LoadResponse>().future;
    }
    emit();
    _run();
    return LoadResponse(duration: const Duration(seconds: 60));
  }

  @override
  Future<PlayResponse> play(PlayRequest r) async {
    if (playing) return PlayResponse();
    playing = true;
    emit();
    _run();
    if (state != ProcessingStateMessage.completed) {
      await (_sound ??= Completer()).future;
    }
    return PlayResponse();
  }

  @override
  Future<PauseResponse> pause(PauseRequest r) async {
    playing = false;
    _quiet();
    _sound?.complete();
    _sound = null;
    return PauseResponse();
  }

  @override
  Future<ConcatenatingInsertAllResponse> concatenatingInsertAll(
    ConcatenatingInsertAllRequest r,
  ) async {
    tracks.insertAll(r.index, r.children);
    if (isWindows && state == ProcessingStateMessage.completed) {
      track++;
      unawaited(_open());
    }
    return ConcatenatingInsertAllResponse();
  }

  @override
  Future<SeekResponse> seek(SeekRequest r) async {
    if (r.index case final index? when index != track) {
      track = index;
      await _open();
    } else {
      emit(ms: r.position?.inMilliseconds ?? 0);
    }
    return SeekResponse();
  }

  void close() {
    _quiet();
    disposed = true;
    _sound?.complete();
    _sound = null;
  }

  @override
  Future<DisposeResponse> dispose(DisposeRequest r) async {
    close();
    return DisposeResponse();
  }

  @override
  Future<SetVolumeResponse> setVolume(SetVolumeRequest r) async => SetVolumeResponse();
  @override
  Future<SetSpeedResponse> setSpeed(SetSpeedRequest r) async => SetSpeedResponse();
  @override
  Future<SetPitchResponse> setPitch(SetPitchRequest r) async => SetPitchResponse();
  @override
  Future<SetSkipSilenceResponse> setSkipSilence(SetSkipSilenceRequest r) async =>
      SetSkipSilenceResponse();
  @override
  Future<SetLoopModeResponse> setLoopMode(SetLoopModeRequest r) async =>
      SetLoopModeResponse();
  @override
  Future<SetShuffleModeResponse> setShuffleMode(SetShuffleModeRequest r) async =>
      SetShuffleModeResponse();
  @override
  Future<SetAndroidAudioAttributesResponse> setAndroidAudioAttributes(
    SetAndroidAudioAttributesRequest r,
  ) async => SetAndroidAudioAttributesResponse();
}

class LiveAudio extends JustAudioPlatform {
  LivePlayer? player;

  @override
  Future<AudioPlayerPlatform> init(InitRequest r) async {
    LivePlayer.created++;
    return player = LivePlayer(r.id);
  }

  @override
  Future<DisposePlayerResponse> disposePlayer(DisposePlayerRequest r) async {
    player?.close();
    return DisposePlayerResponse();
  }

  @override
  Future<DisposeAllPlayersResponse> disposeAllPlayers(
    DisposeAllPlayersRequest r,
  ) async => DisposeAllPlayersResponse();
}

List<Ayah> ayahsFrom(int surah, int ayah, int lastSurah) => [
  for (int s = surah; s <= lastSurah; s++)
    for (int a = s == surah ? ayah : 1; a <= QuranMetadata.getAyahCount(s); a++) (s, a),
];

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  JustAudioPlatform.instance = LiveAudio();
  final files = Directory.systemTemp.createTempSync('natlu_endurance');
  final folder = Directory('${files.path}/quran_audio/Husary_64kbps');
  SharedPreferences.setMockInitialValues({});
  messenger.setMockMethodCallHandler(
    const MethodChannel('plugins.flutter.io/path_provider'),
    (_) async => files.path,
  );
  for (final name in ['audio_session', 'android_audio_manager']) {
    messenger.setMockMethodCallHandler(
      MethodChannel('com.ryanheise.$name'),
      (_) async => null,
    );
  }

  final audio = QuranAudioService.instance;
  late Server server;
  final client = MockClient.streaming((request, _) => server.answer(request));

  setUp(() async {
    QuranAudioService.retryAfter = const Duration(milliseconds: 40);
    QuranAudioService.watchEvery = const Duration(milliseconds: 50);
    QuranAudioService.maxLoad = const Duration(milliseconds: 500);
    server = LivePlayer.server = Server();
    LivePlayer.heard.clear();
    LivePlayer.outOfStep.clear();
    LivePlayer.created = 0;
    LivePlayer.missedLoads = LivePlayer.silentEnds = LivePlayer.breaks = 0;
    LivePlayer.ayahTakes = const Duration(milliseconds: 4);
    await http.runWithClient(AyahAudioFiles.saved, () => client);
    (await AyahAudioFiles.saved()).clear();
    if (folder.existsSync()) {
      for (final file in folder.listSync()) {
        file.deleteSync();
      }
    }
  });
  tearDown(() async {
    await audio.stop();
    AppState.instance.dismissBanner();
  });
  tearDownAll(() => files.deleteSync(recursive: true));

  Future<void> start(int surah, int ayah) => http.runWithClient(
    () => audio.play(surah: surah, ayah: ayah, continuous: true),
    () => client,
  );

  Future<void> until(bool Function() isDone, {int seconds = 20}) async {
    final watch = Stopwatch()..start();
    while (!isDone() && watch.elapsed.inSeconds < seconds) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }

  /// Listens to the end of the Quran.
  Future<void> hearsAll(int surah, int ayah, {int seconds = 20}) async {
    await until(() => audio.activeSurah == null, seconds: seconds);
    expect(LivePlayer.heard, ayahsFrom(surah, ayah, 114));
    expect(LivePlayer.outOfStep, isEmpty);
  }

  void expectDownloadedOnce() {
    for (final MapEntry(:key, :value) in server.sent.entries) {
      expect(value, Server.sizeOf(key), reason: key);
    }
  }

  test('a good connection: every ayah, once, in order', () async {
    await start(100, 1);
    await hearsAll(100, 1);
    expectDownloadedOnce();
  });

  test('one player is enough for all the surahs', () async {
    await start(105, 1);
    await hearsAll(105, 1);
    expect(LivePlayer.created, 1);
  });

  test('the second time nothing is downloaded', () async {
    await start(110, 1);
    await hearsAll(110, 1);
    final int before = server.requests;
    LivePlayer.heard.clear();
    server.weather = ['offline'];
    await start(110, 1);
    await hearsAll(110, 1);
    expect(server.requests, before);
  });

  test('a slow connection only makes pauses', () async {
    server.weather = ['slow'];
    await start(112, 1);
    await hearsAll(112, 1);
    expectDownloadedOnce();
  });

  test('the connection is lost for a while', () async {
    await start(108, 1);
    await until(() => LivePlayer.heard.length > 6);
    server.weather = ['offline'];
    await Future<void>.delayed(const Duration(seconds: 2));
    expect(audio.activeSurah, isNotNull, reason: 'it waits, it does not stop');
    server.weather = ['good'];
    await hearsAll(108, 1);
    expectDownloadedOnce();
  });

  test('it breaks off in the middle of files again and again', () async {
    await start(111, 1);
    server.weather = [
      for (int i = 0; i < 20; i++) ...['cut', 'good'],
    ];
    await hearsAll(111, 1);
    expectDownloadedOnce();
  });

  test('the server fails, or a login page answers for it', () async {
    await start(111, 1);
    server.weather = ['good', 'broken', 'broken', 'good', 'portal', 'portal', 'good'];
    await hearsAll(111, 1);
  });

  test('a login page saved as an ayah earlier is replaced', () async {
    await AyahAudioFiles.saved();
    File('${folder.path}/113002.mp3').writeAsBytesSync(List.filled(3000, 65));
    (await AyahAudioFiles.saved()).add('113002.mp3');
    await start(113, 1);
    await hearsAll(113, 1);
  });

  test('a saved file that is gone is downloaded again', () async {
    await start(112, 1);
    await hearsAll(112, 1);
    LivePlayer.heard.clear();
    File('${folder.path}/113004.mp3').deleteSync();
    await start(112, 1);
    await hearsAll(112, 1);
  });

  test('the player breaks now and then', () async {
    await start(112, 1);
    await until(() => LivePlayer.heard.length > 2);
    LivePlayer.breaks = 1;
    await until(() => LivePlayer.heard.length > 8);
    LivePlayer.breaks = 1;
    await hearsAll(112, 1);
  });

  test('a surah ends without saying so', () async {
    LivePlayer.silentEnds = 1;
    server.weather = ['good', 'offline', 'offline', 'good'];
    await start(114, 1);
    await hearsAll(114, 1, seconds: 30);
  });

  test('stopped early, little was downloaded in vain, and nothing after', () async {
    LivePlayer.ayahTakes = const Duration(seconds: 30);
    await start(2, 1);
    await until(() => audio.isPlaying);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    final names = server.sent.keys.toList();
    expect(names.first, '002001.mp3');
    expect(names.length, inInclusiveRange(3, 9), reason: '$names'); // A minute.
    await audio.stop();
    final int before = server.requests;
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(server.requests, before);
  });

  test('stopped while it waits for the network, it asks no more', () async {
    await start(112, 1);
    server.weather = ['offline'];
    await until(() => audio.isBuffering && LivePlayer.heard.isNotEmpty);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    await audio.stop();
    await Future<void>.delayed(const Duration(milliseconds: 400));
    final int before = server.requests;
    await Future<void>.delayed(const Duration(milliseconds: 600));
    expect(server.requests, before);
    expect(audio.activeSurah, isNull);
  });

  test('a tap without internet is answered soon, not kept waiting', () async {
    server.weather = ['offline'];
    await start(112, 1);
    await until(() => audio.activeSurah == null, seconds: 3);
    expect(audio.activeSurah, isNull);
    expect(AppState.instance.bannerNotifier.value?.id, 'audio_error');
  });

  test('paused and resumed, or sent elsewhere, during an outage', () async {
    LivePlayer.ayahTakes = const Duration(milliseconds: 30);
    await start(111, 1);
    server.weather = ['offline'];
    await until(() => audio.isBuffering && LivePlayer.heard.isNotEmpty);
    await audio.pause();
    expect((audio.isPaused, audio.isBuffering), (true, false));
    server.weather = ['good'];
    await Future<void>.delayed(const Duration(milliseconds: 600));
    expect((audio.isPaused, audio.isPlaying), (true, false));
    final int heard = LivePlayer.heard.length;
    await audio.resume();
    await until(() => LivePlayer.heard.length > heard + 3);
    expect(LivePlayer.heard, ayahsFrom(111, 1, 114).take(LivePlayer.heard.length));

    await start(113, 2);
    LivePlayer.heard.clear();
    await hearsAll(113, 2);
  });

  test('next and previous, also across surahs', () async {
    LivePlayer.ayahTakes = const Duration(seconds: 30);
    await start(112, 4);
    Future<void> reaches(Ayah ayah) async {
      await until(
        () => audio.isPlaying && (audio.activeSurah, audio.activeAyah) == ayah,
        seconds: 3,
      );
      expect((audio.activeSurah, audio.activeAyah), ayah);
    }

    await reaches((112, 4));
    await audio.skipToNextAyah();
    await reaches((113, 1));
    await audio.skipToPreviousAyah();
    await reaches((112, 4));
    await audio.skipToPreviousAyah();
    await reaches((112, 3));
  });

  test('words are highlighted in the tenth short surah too', () async {
    final Set<int> lit = {};
    void look() {
      if ((audio.activeWordIndex ?? 0) > 0) lit.add(audio.activeSurah!);
    }

    audio.addListener(look);
    addTearDown(() => audio.removeListener(look));
    LivePlayer.ayahTakes = const Duration(milliseconds: 60);
    await start(105, 1);
    await until(() {
      (JustAudioPlatform.instance as LiveAudio).player?.later();
      return audio.activeSurah == null;
    });
    expect(lit, {for (int s = 105; s <= 114; s++) s});
  });

  test('with the screen off, Android gets a quarter of an hour ahead', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final binding = WidgetsBinding.instance;
    for (final state in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
      binding.handleAppLifecycleStateChanged(state);
    }
    try {
      LivePlayer.ayahTakes = const Duration(seconds: 30);
      await start(78, 1);
      await until(() => server.sent.length >= 100);
      await Future<void>.delayed(const Duration(seconds: 1));
      expect(server.sent.length, inInclusiveRange(100, 300));
      debugPrint('screen off: ${server.sent.length} ayahs ahead');
      await audio.stop();
    } finally {
      debugDefaultTargetPlatformOverride = null;
      for (final state in [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
        binding.handleAppLifecycleStateChanged(state);
      }
    }
  });

  group('on Windows', () {
    setUp(() {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      LivePlayer.isWindows = true;
      LivePlayer.ayahTakes = const Duration(milliseconds: 320);
    });
    tearDown(() {
      debugDefaultTargetPlatformOverride = null;
      LivePlayer.isWindows = false;
    });

    test('an ayah that arrives just after the end of another', () async {
      server.weather = ['late'];
      await start(110, 1);
      await hearsAll(110, 1);
      expectDownloadedOnce();
    });

    test('a player that stands still in the middle of an ayah', () async {
      await start(112, 1);
      await until(() => LivePlayer.heard.length == 2);
      LivePlayer.freezes = 2;
      await hearsAll(112, 1);
      expect(LivePlayer.freezes, 0);
    });
  });

  test('with no room to save, it is streamed', () async {
    await AyahAudioFiles.saved();
    // A folder in the place of each temporary file: writing fails.
    for (final (surah, ayah) in ayahsFrom(113, 1, 114)) {
      Directory('${folder.path}/${AyahAudioFiles.nameOf(surah, ayah)}.tmp').createSync();
    }
    addTearDown(() {
      for (final entry in folder.listSync()) {
        entry.deleteSync(recursive: true);
      }
    });
    await start(113, 1);
    await hearsAll(113, 1);
  });

  test('listening while the same surahs are being saved', () async {
    server.weather = ['slow'];
    final saving = http.runWithClient(
      () => QuranDownloadService.instance.startDownload(surahs: [112, 113, 114]),
      () => client,
    );
    await start(112, 1);
    await hearsAll(112, 1);
    await saving;
    expectDownloadedOnce();
  });

  test('a long time, everything going wrong now and then', () async {
    const int from = int.fromEnvironment('FROM', defaultValue: 90);
    const int to = int.fromEnvironment('TO', defaultValue: 114);
    final chance = math.Random(from);
    LivePlayer.ayahTakes = const Duration(milliseconds: 2);
    await start(from, 1);
    final all = ayahsFrom(from, 1, to);
    await until(() {
      if (chance.nextInt(40) == 0) {
        server.weather = [
          for (int i = chance.nextInt(4); i >= 0; i--)
            ['offline', 'cut', 'broken', 'portal', 'slow'][chance.nextInt(5)],
          'good',
        ];
      }
      if (chance.nextInt(150) == 0) LivePlayer.breaks = 1;
      if (chance.nextInt(150) == 0) LivePlayer.silentEnds = 1;
      if (chance.nextInt(300) == 0) LivePlayer.missedLoads = 1;
      return LivePlayer.heard.length >= all.length;
    }, seconds: 90);
    debugPrint('now ${audio.activeSurah}:${audio.activeAyah} '
        'playing=${audio.isPlaying} buffering=${audio.isBuffering} '
        'banner=${AppState.instance.bannerNotifier.value?.id} weather=${server.weather}');
    debugPrint('heard ${LivePlayer.heard.length} of ${all.length} ayahs, '
        '${LivePlayer.created} players, ${server.requests} requests');
    expect(LivePlayer.heard.take(all.length), all);
    expect(LivePlayer.outOfStep, isEmpty);
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('the player misses that it has loaded', () async {
    LivePlayer.missedLoads = 1;
    await start(113, 1);
    await hearsAll(113, 1);
  });
}
