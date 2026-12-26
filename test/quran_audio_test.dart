// ignore_for_file: depend_on_referenced_packages
import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:just_audio_platform_interface/just_audio_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:the_great_quran/audio/quran_audio_service.dart';
import 'package:the_great_quran/audio/quran_download_service.dart';
import 'package:the_great_quran/audio/quran_timing_service.dart';
import 'package:the_great_quran/core/app_state.dart';
import 'package:the_great_quran/teacher/teacher.dart';

/// Behaves like the native side: play() answers only when the sound ends.
class FakePlayer extends AudioPlayerPlatform {
  FakePlayer(super.id);
  final events = StreamController<PlaybackEventMessage>.broadcast();
  Completer<void>? sound;
  List<AudioSourceMessage> tracks = const [];
  int track = 0;
  static Completer<void>? holdLoad;
  static bool failLoad = false;
  Duration? startsAt;

  void emit(ProcessingStateMessage state, {int ms = 0, int? error}) =>
      events.add(
        PlaybackEventMessage(
          processingState: state,
          updateTime: DateTime.now(),
          updatePosition: Duration(milliseconds: ms),
          bufferedPosition: const Duration(seconds: 60),
          duration: const Duration(seconds: 60),
          icyMetadata: null,
          currentIndex: track,
          androidAudioSessionId: null,
          errorCode: error,
          errorMessage: error == null ? null : 'broken',
        ),
      );

  void at(int track, {int ms = 0}) {
    this.track = track;
    emit(ProcessingStateMessage.ready, ms: ms);
  }

  void endSound() {
    if (sound case final s? when !s.isCompleted) s.complete();
    sound = null;
  }

  /// Android sends the event first, then the answer to play().
  void complete() {
    track = tracks.length - 1;
    emit(ProcessingStateMessage.completed, ms: 60000);
    endSound();
  }

  @override
  Stream<PlaybackEventMessage> get playbackEventMessageStream => events.stream;

  @override
  Future<LoadResponse> load(LoadRequest r) async {
    await holdLoad?.future;
    if (failLoad) throw PlatformException(code: '0', message: 'no source');
    startsAt = r.initialPosition;
    tracks = (r.audioSourceMessage as ConcatenatingAudioSourceMessage).children;
    at(r.initialIndex ?? 0);
    return LoadResponse(duration: const Duration(seconds: 60));
  }

  @override
  Future<PlayResponse> play(PlayRequest r) async {
    await (sound ??= Completer()).future;
    return PlayResponse();
  }

  @override
  Future<PauseResponse> pause(PauseRequest r) async {
    endSound();
    return PauseResponse();
  }

  @override
  Future<ConcatenatingInsertAllResponse> concatenatingInsertAll(
    ConcatenatingInsertAllRequest r,
  ) async {
    tracks = [...tracks]..insertAll(r.index, r.children);
    return ConcatenatingInsertAllResponse();
  }

  @override
  Future<SeekResponse> seek(SeekRequest r) async {
    at(r.index ?? track, ms: r.position?.inMilliseconds ?? 0);
    return SeekResponse();
  }

  @override
  Future<DisposeResponse> dispose(DisposeRequest r) async {
    endSound();
    return DisposeResponse();
  }

  @override
  Future<SetVolumeResponse> setVolume(SetVolumeRequest r) async =>
      SetVolumeResponse();
  @override
  Future<SetSpeedResponse> setSpeed(SetSpeedRequest r) async =>
      SetSpeedResponse();
  @override
  Future<SetPitchResponse> setPitch(SetPitchRequest r) async =>
      SetPitchResponse();
  @override
  Future<SetSkipSilenceResponse> setSkipSilence(
    SetSkipSilenceRequest r,
  ) async => SetSkipSilenceResponse();
  @override
  Future<SetLoopModeResponse> setLoopMode(SetLoopModeRequest r) async =>
      SetLoopModeResponse();
  @override
  Future<SetShuffleModeResponse> setShuffleMode(
    SetShuffleModeRequest r,
  ) async => SetShuffleModeResponse();
  @override
  Future<SetShuffleOrderResponse> setShuffleOrder(
    SetShuffleOrderRequest r,
  ) async => SetShuffleOrderResponse();
  @override
  Future<SetAndroidAudioAttributesResponse> setAndroidAudioAttributes(
    SetAndroidAudioAttributesRequest r,
  ) async => SetAndroidAudioAttributesResponse();
}

class FakeJustAudio extends JustAudioPlatform {
  late FakePlayer player;

  @override
  Future<AudioPlayerPlatform> init(InitRequest r) async =>
      player = FakePlayer(r.id);
  @override
  Future<DisposePlayerResponse> disposePlayer(DisposePlayerRequest r) async {
    player.endSound();
    return DisposePlayerResponse();
  }

  @override
  Future<DisposeAllPlayersResponse> disposeAllPlayers(
    DisposeAllPlayersRequest r,
  ) async => DisposeAllPlayersResponse();
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = binding.defaultBinaryMessenger;
  final fake = JustAudioPlatform.instance = FakeJustAudio();
  final audio = QuranAudioService.instance;
  final files = Directory.systemTemp.createTempSync('natlu_audio');
  final folder = Directory('${files.path}/quran_audio/Husary_64kbps');
  final sessionCalls = <String>[];

  SharedPreferences.setMockInitialValues({});
  messenger.setMockMethodCallHandler(
    const MethodChannel('plugins.flutter.io/path_provider'),
    (_) async => files.path,
  );
  for (final name in ['audio_session', 'android_audio_manager']) {
    messenger.setMockMethodCallHandler(MethodChannel('com.ryanheise.$name'), (
      call,
    ) async {
      if (name == 'audio_session') sessionCalls.add(call.method);
      return null;
    });
  }

  String state() =>
      '${audio.activeSurah}:${audio.activeAyah}'
      '${audio.isPlaying ? ' playing' : ''}'
      '${audio.isBuffering ? ' buffering' : ''}'
      '${audio.isPaused ? ' paused' : ''}';

  /// Waits for [expected], which must then also stay.
  Future<void> reaches(String expected) async {
    for (int i = 0; i < 150 && state() != expected; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(state(), expected);
  }

  /// The player goes on to [track], once it has been given it.
  Future<void> movesTo(int track) async {
    for (int i = 0; i < 100 && fake.player.tracks.length <= track; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    fake.player.at(track);
  }

  setUp(() {
    QuranAudioService.retryAfter = const Duration(milliseconds: 20);
    QuranAudioService.watchEvery = const Duration(milliseconds: 50);
  });
  tearDown(() async {
    FakePlayer.holdLoad = null;
    FakePlayer.failLoad = false;
    debugDefaultTargetPlatformOverride = null;
    audio.isMicActive = () => false;
    await audio.stop();
    AppState.instance.dismissBanner();
  });
  tearDownAll(() => files.deleteSync(recursive: true));

  http.Response mp3(http.Request _) =>
      http.Response.bytes([0xFF, 0xF3, ...List.filled(5000, 1)], 200);

  group('playback', () {
    setUpAll(() async {
      for (int surah = 111; surah <= 114; surah++) {
        for (int a = 1; a <= QuranMetadata.getAyahCount(surah); a++) {
          final client = MockClient((request) async => mp3(request));
          expect(await AyahAudioFiles.ensure(surah, a, client: client), isTrue);
        }
      }
    });
    tearDownAll(() async {
      (await AyahAudioFiles.saved()).clear();
      for (final file in folder.listSync()) {
        file.deleteSync();
      }
    });

    test('no ayah is downloaded a second time by the player', () async {
      final answers = [for (int a = 0; a < 3; a++) Completer<void>()];
      final client = MockClient((request) async {
        final name = request.url.pathSegments.last;
        await answers[int.parse(name.substring(3, 6)) - 1].future;
        return mp3(request);
      });
      for (int a = 1; a <= 3; a++) {
        unawaited(AyahAudioFiles.ensure(110, a, client: client));
      }
      void expectSaved(int count) {
        final tracks = fake.player.tracks.cast<UriAudioSourceMessage>();
        expect(tracks, hasLength(count));
        expect(tracks.map((t) => Uri.parse(t.uri).scheme).toSet(), {'file'});
      }

      unawaited(audio.play(surah: 110, ayah: 1, continuous: true));
      await reaches('110:1 buffering');
      answers[0].complete();
      await reaches('110:1 playing');
      expectSaved(1);
      answers[1].complete();
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expectSaved(2);
      fake.player.at(1);
      await reaches('110:2 playing');

      // Heard faster than it arrives.
      fake.player.complete();
      await reaches('110:3 buffering');
      answers[2].complete();
      await reaches('110:3 playing');
      expect(
        (fake.player.tracks.first as UriAudioSourceMessage).uri,
        endsWith('110003.mp3'),
      );
    });

    test('goes on from surah to surah until the end of the Quran', () async {
      unawaited(audio.play(surah: 111, ayah: 5, continuous: true));
      await reaches('111:5 playing');
      final player = fake.player;
      int track = 0;
      for (final (surah, count) in [(112, 4), (113, 5), (114, 6)]) {
        for (int ayah = 1; ayah <= count; ayah++) {
          await movesTo(++track);
          await reaches('$surah:$ayah playing');
        }
      }
      expect(fake.player, same(player), reason: 'no gap between surahs');
      fake.player.complete();
      await reaches('null:null');
    });

    test('a player that hangs at the end of a surah still goes on', () async {
      unawaited(audio.play(surah: 112, ayah: 4, continuous: true));
      await reaches('112:4 playing');
      fake.player.at(0, ms: 60000);
      await reaches('113:1 playing');
    });

    test('play returns when the sound starts, not when it ends', () async {
      await audio
          .play(surah: 112, ayah: 1, continuous: true)
          .timeout(const Duration(seconds: 3));
      expect(state(), '112:1 playing');
    });

    test('after a phone call the ayah goes on, still highlighted', () async {
      await audio.toggleAyah(surah: 112, ayah: 1);
      await movesTo(1);
      await reaches('112:2 playing');
      await audio.player!.pause(); // What the player does by itself.
      await reaches('112:2 paused');

      await audio.toggleAyah(surah: 112, ayah: 2);
      expect(fake.player.track, 1, reason: 'not loaded again');
      await reaches('112:2 playing');
      await movesTo(2);
      await reaches('112:3 playing');
      await audio.toggleAyah(surah: 112, ayah: 3);
      await reaches('null:null');
    });

    test('the end of a call may start the sound again by itself', () async {
      await audio.play(surah: 112, ayah: 1, continuous: true);
      await audio.player!.pause();
      await reaches('112:1 paused');
      unawaited(audio.player!.play());
      await reaches('112:1 playing');
    });

    test('another way of playing the paused ayah loads it anew', () async {
      await audio.play(surah: 112, ayah: 2, continuous: true);
      await audio.pause();
      await reaches('112:2 paused');
      await audio.play(surah: 112, ayah: 2, continuous: false);
      expect(fake.player.tracks, hasLength(1));
      await reaches('112:2 playing');
    });

    test('pause, resume and stop also work while it loads', () async {
      final hold = FakePlayer.holdLoad = Completer<void>();
      final first = audio.play(surah: 112, ayah: 1, continuous: true);
      await reaches('112:1 buffering');
      await audio.pause();
      hold.complete();
      await first;
      await reaches('112:1 paused');
      await audio.resume();
      await reaches('112:1 playing');

      final again = FakePlayer.holdLoad = Completer<void>();
      final second = audio.play(surah: 113, ayah: 1, continuous: true);
      await reaches('113:1 buffering');
      await audio.stop();
      again.complete();
      await second;
      await reaches('null:null');
    });

    test('of many quick taps the last one is heard', () async {
      for (int ayah = 1; ayah <= 6; ayah++) {
        unawaited(audio.toggleAyah(surah: 114, ayah: ayah));
        await Future<void>.delayed(Duration(milliseconds: ayah * 3));
      }
      await reaches('114:6 playing');
      expect(fake.player.tracks, hasLength(1));
    });

    test('one ayah stops with its last word', () async {
      await audio.play(surah: 112, ayah: 1, continuous: false);
      await QuranTimingService.instance.ensureSurahLoaded(112);
      final words = QuranTimingService.instance.timingOf(112, 1)!.words;
      fake.player.at(0, ms: words.last.startMs + 10);
      await reaches('112:1 playing');
      expect(audio.activeWordIndex, words.last.wordIndex);
      fake.player.at(0, ms: words.last.endMs + 100);
      await reaches('null:null');
    });

    test('a word is cut out of its ayah and played once', () async {
      await audio.playWord(surah: 114, ayah: 1, wordIndex: 2);
      await reaches('114:1 playing');
      expect((audio.isSingleWordMode, audio.activeWordIndex), (true, 2));
      final cut = fake.player.tracks.single as ClippingAudioSourceMessage;
      expect(cut.start, const Duration(milliseconds: 2414));
      expect(cut.end, const Duration(milliseconds: 3934));
      // Windows would take it as the start of the ayah and play all of it.
      expect(fake.player.startsAt, isNull);
      fake.player.complete();
      await reaches('null:null');
      expect(audio.isSingleWordMode, isFalse);
    });

    test('or a few words, to the end of the ayah at most', () async {
      for (final (count, endMs) in [(1, 3934), (2, 7198), (9, 7198)]) {
        final cut = await QuranAudioService.cut(114, 1, 2, count: count);
        expect(cut.start, const Duration(milliseconds: 2414));
        expect(cut.end!.inMilliseconds, endMs, reason: '$count');
      }
    });

    test('the teacher says a word to its end', () async {
      final voice = TeacherVoice();
      Future<void> isSpeaking() async {
        for (int i = 0; i < 150; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
          if (fake.player.sound != null) return;
        }
        fail('nothing is heard');
      }

      final word = await QuranAudioService.cut(114, 1, 2);
      var isSaid = false;
      final first = voice.play(word).then((_) => isSaid = true);
      await isSpeaking();
      expect(fake.player.tracks, hasLength(1));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(isSaid, isFalse, reason: 'the word is still heard');
      fake.player.complete();
      await first;
      expect(fake.player.sound, isNull);

      final second = voice.play(word);
      await isSpeaking();
      await voice.stop();
      await second;
      expect(fake.player.sound, isNull);

      // Stopped while it loads, it must not begin afterwards.
      final hold = FakePlayer.holdLoad = Completer();
      final third = voice.play(word);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await voice.stop();
      hold.complete();
      await third;
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(fake.player.sound, isNull);

      // Windows can miss that it has loaded.
      final missed = FakePlayer.holdLoad = Completer();
      final fourth = voice.play(word);
      await isSpeaking();
      fake.player.complete();
      await fourth;
      missed.complete();
    });

    test('next and previous cross from surah to surah', () async {
      await audio.play(surah: 113, ayah: 4, continuous: true);
      await audio.skipToNextAyah();
      await reaches('113:5 playing');
      await audio.skipToNextAyah();
      await reaches('114:1 playing');
      await audio.skipToPreviousAyah();
      await reaches('113:5 playing');
    });

    test('errors stop it and say why, once', () async {
      int banners = 0;
      void count() {
        if (AppState.instance.bannerNotifier.value != null) banners++;
      }

      AppState.instance.bannerNotifier.addListener(count);
      addTearDown(() => AppState.instance.bannerNotifier.removeListener(count));

      FakePlayer.failLoad = true;
      await audio.play(surah: 112, ayah: 1, continuous: true);
      await reaches('null:null');
      expect(banners, 1);
      AppState.instance.dismissBanner();

      // Only what stays broken: after a single error it is loaded again.
      FakePlayer.failLoad = false;
      await audio.play(surah: 112, ayah: 1, continuous: true);
      await reaches('112:1 playing');
      final broken = fake.player;
      broken.emit(ProcessingStateMessage.idle, error: 7);
      await reaches('112:1 playing');
      expect(fake.player, isNot(broken));
      expect(banners, 1);
    });

    test(
      'the microphone waits from the tap to the end, played or not',
      () async {
        final changes = <bool>[];
        void follow() {
          final isBusy = audio.isPlaying || audio.isBuffering;
          if (isBusy != (changes.lastOrNull ?? false)) changes.add(isBusy);
        }

        audio.addListener(follow);
        addTearDown(() => audio.removeListener(follow));
        await audio.play(surah: 112, ayah: 1, continuous: false);
        await reaches('112:1 playing');
        fake.player.complete();
        await reaches('null:null');
        expect(changes, [true, false]);

        // Stopped while it was still loading.
        changes.clear();
        final loading = audio.play(surah: 112, ayah: 2, continuous: false);
        await audio.stop();
        await loading;
        await reaches('null:null');
        expect(changes, [true, false]);
      },
    );

    test('on iOS a followed recitation keeps its audio session', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      Future<void> playAndStop() async {
        sessionCalls.clear();
        await audio.play(surah: 112, ayah: 1, continuous: false);
        await audio.stop();
        await reaches('null:null');
      }

      await playAndStop();
      expect(sessionCalls, contains('setConfiguration'));

      audio.isMicActive = () => true;
      await playAndStop();
      expect(sessionCalls, isEmpty);
      debugDefaultTargetPlatformOverride = null;
    });
  });

  test('every ayah has usable word timings', () async {
    final timings = QuranTimingService.instance;
    for (int surah = 1; surah <= 114; surah++) {
      await timings.ensureSurahLoaded(surah);
      for (int a = 1; a <= QuranMetadata.getAyahCount(surah); a++) {
        final timing = timings.timingOf(surah, a);
        expect(timing, isNotNull, reason: '$surah:$a');
        expect(timing!.words, isNotEmpty, reason: '$surah:$a');
        expect(timing.words.first.wordIndex, 0, reason: '$surah:$a');
        // Every word can be played alone, and starts in the order heard.
        final heard = {for (final word in timing.words) word.wordIndex};
        expect(heard.length, heard.reduce(math.max) + 1, reason: '$surah:$a');
        expect(
          timing.words.map((word) => word.startMs),
          orderedEquals(
            [for (final word in timing.words) word.startMs]..sort(),
          ),
          reason: '$surah:$a',
        );
        for (final word in timing.words) {
          expect(word.endMs, greaterThan(word.startMs), reason: '$surah:$a');
        }
      }
    }
  });

  group('downloads', () {
    final download = QuranDownloadService.instance;

    Future<List<String>> queue() async =>
        (await SharedPreferences.getInstance()).getStringList(
          'audio_download_queue',
        ) ??
        const [];

    Future<void> until(bool Function() isDone) async {
      for (int i = 0; i < 250 && !isDone(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(isDone(), isTrue);
    }

    test('one file for playing and downloading, fetched once', () async {
      int requests = 0;
      final client = MockClient((request) async {
        requests++;
        await Future<void>.delayed(const Duration(milliseconds: 30));
        return mp3(request);
      });
      final both = await Future.wait([
        for (int i = 0; i < 2; i++) AyahAudioFiles.ensure(1, 1, client: client),
      ]);
      expect(both, [true, true]);
      expect(requests, 1);
      expect(await AyahAudioFiles.ensure(1, 1, client: client), isTrue);
      expect(requests, 1);
      expect(folder.listSync().map((f) => f.uri.pathSegments.last), [
        '001001.mp3',
      ]);
      final sources = [
        for (final ayah in [1, 2]) await AyahAudioFiles.sourceOf(1, ayah),
      ];
      expect(sources.map((s) => s.uri.scheme), ['file', 'https']);
    });

    test('a failure is told apart and leaves nothing behind', () async {
      Future<AudioFailureReason> after(MockClientHandler answer) async {
        final client = MockClient(answer);
        expect(await AyahAudioFiles.ensure(1, 3, client: client), isFalse);
        return AyahAudioFiles.lastFailure;
      }

      http.Response status(int code) => http.Response('x' * 5000, code);
      expect(
        [
          await after((_) async => status(429)),
          await after((_) async => status(503)),
          await after((_) async => http.Response('', 200)),
          await after((_) => throw http.ClientException('no network')),
        ],
        [
          AudioFailureReason.rateLimited,
          AudioFailureReason.serverUnavailable,
          AudioFailureReason.serverUnavailable,
          AudioFailureReason.networkOffline,
        ],
      );
      expect(folder.listSync(), hasLength(1));
    });

    test('completes, counts what is saved, and forgets the queue', () async {
      await http.runWithClient(
        () => download.startDownload(surahs: [1, 112]),
        () => MockClient((request) async => mp3(request)),
      );
      expect(download.isDownloading.value, isFalse);
      expect(
        (download.completedAyahs.value, download.totalAyahs.value),
        (11, 11),
      );
      expect(await queue(), isEmpty);
      final status = await QuranDownloadService.getCachedStatus();
      expect(status.downloadedSurahs, {1, 112});
      expect(status.remainingMb[1], 0);
      expect(status.remainingMb[2], greaterThan(20));
    });

    test('continues after a restart, paused if it was paused', () async {
      final open = Completer<void>();
      Future<http.Response> slow(http.Request request) async {
        await open.future;
        return mp3(request);
      }

      // What a closed app leaves behind.
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList('audio_download_queue', ['113']);
      await prefs.setBool('audio_download_paused', true);

      final resumed = http.runWithClient(download.init, () => MockClient(slow));
      await until(() => download.isPaused.value);
      expect(download.isMinimized.value, isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(await queue(), ['113']);
      expect(prefs.getBool('audio_download_paused'), isTrue);

      open.complete();
      download.resumeDownload();
      await resumed;
      expect(download.completedAyahs.value, 5);
      expect(await queue(), isEmpty);
    });

    test('a cancelled download does not come back', () async {
      final never = Completer<http.Response>();
      final running = http.runWithClient(
        () => download.startDownload(surahs: [114]),
        () => MockClient((_) => never.future),
      );
      await until(() => download.statusMessage.value != null);
      download.cancelDownload();
      never.completeError(http.ClientException('closed'));
      await running;
      expect(download.isDownloading.value, isFalse);
      expect(await queue(), isEmpty);
      await download.init();
      expect(download.isDownloading.value, isFalse);
    });
  });
}
