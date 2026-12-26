// ignore_for_file: invalid_use_of_visible_for_testing_member, depend_on_referenced_packages
/// The app's audio on a real phone or in a real browser, with
/// tool/audio/local_server.py in the place of everyayah.com. That server says
/// what to test and prints what was heard. Nothing comes from the internet.
library;

import 'dart:async';
import 'dart:io' show File;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:the_great_quran/audio/quran_audio_service.dart';
import 'package:the_great_quran/audio/quran_download_service.dart';
import 'package:the_great_quran/audio/quran_timing_service.dart';
import 'package:the_great_quran/core/app_state.dart';
import 'package:the_great_quran/teacher/teacher_voice.dart';

/// A phone reaches the computer with: adb reverse tcp:8791 tcp:8791
final Uri server = kIsWeb ? Uri.base : Uri.parse('http://127.0.0.1:8791/');
final http.Client direct = http.Client();
final audio = QuranAudioService.instance;

/// Sends the requests for recitations to the local server.
class LocalClient extends http.BaseClient {
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) => direct.send(
    http.AbortableRequest(
      request.method,
      server.resolve('/audio/${request.url.pathSegments.last}'),
      abortTrigger: (request as http.AbortableRequest).abortTrigger,
    )..headers.addAll(request.headers),
  );
}

Future<void> tell(String what) async {
  debugPrint('AUDIO $what');
  try {
    await direct.post(server.resolve('/tell'), body: what);
  } catch (_) {}
}

Future<int> until(
  bool Function() isDone,
  String what, {
  int seconds = 20,
}) async {
  final watch = Stopwatch()..start();
  while (!isDone()) {
    if (watch.elapsed.inSeconds >= seconds) {
      throw 'waited in vain for: $what, at ${audio.activeSurah}:${audio.activeAyah} '
          'playing=${audio.isPlaying} buffering=${audio.isBuffering} paused=${audio.isPaused}';
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  return watch.elapsedMilliseconds;
}

bool isAt(int surah, int ayah) =>
    audio.isPlaying && (audio.activeSurah, audio.activeAyah) == (surah, ayah);

/// Listens from an ayah on: is each heard once, in order, whole and without a
/// gap, and is each word shown when it is said?
Future<void> listen(
  int surah,
  int ayah, {
  double speed = 4,
  int minutes = 10,
}) async {
  final watch = Stopwatch()..start();
  final List<({int surah, int ayah, int ms})> began = [];
  final List<int> lasts = [];
  final List<({int ms, String where})> late = [];
  int? word;
  void look() {
    if (!audio.isPlaying || audio.activeSurah == null) return;
    final (s, a) = (audio.activeSurah!, audio.activeAyah!);
    if (began.isEmpty || (began.last.surah, began.last.ayah) != (s, a)) {
      began.add((surah: s, ayah: a, ms: watch.elapsedMilliseconds));
      lasts.add(0);
      word = 0;
    }
    lasts.last = audio.player!.duration?.inMilliseconds ?? lasts.last;
    if (audio.activeWordIndex != word) {
      word = audio.activeWordIndex;
      final timing = QuranTimingService.instance.timingOf(s, a);
      final int ms = audio.player!.position.inMilliseconds;
      final begins = timing?.words.where((w) => w.startMs <= ms).lastOrNull;
      if (begins != null && begins.wordIndex == word) {
        late.add((ms: ms - begins.startMs, where: '$s:$a word $word'));
      }
    }
  }

  audio.addListener(look);
  unawaited(audio.play(surah: surah, ayah: ayah, continuous: true));
  await audio.player!.setVolume(0);
  await audio.player!.setSpeed(speed);
  int told = 0;
  while (audio.activeSurah != null && watch.elapsed.inMinutes < minutes) {
    await Future<void>.delayed(const Duration(milliseconds: 200));
    if (watch.elapsed.inSeconds ~/ 30 > told) {
      told = watch.elapsed.inSeconds ~/ 30;
      unawaited(
        tell(
          '… ${watch.elapsed.inSeconds} s: ${began.length} ayahs, at '
          '${audio.activeSurah}:${audio.activeAyah} ${WidgetsBinding.instance.lifecycleState?.name}',
        ),
      );
    }
  }
  final bool isFinished = audio.activeSurah == null;
  await audio.stop();
  audio.removeListener(look);

  final List<String> wrong = [];
  final List<String> gaps = [];
  for (int i = 1; i < began.length; i++) {
    final (before, now) = (began[i - 1], began[i]);
    if (QuranMetadata.getNextAyah(before.surah, before.ayah) !=
        (now.surah, now.ayah)) {
      wrong.add('${before.surah}:${before.ayah}→${now.surah}:${now.ayah}');
    }
    final int extra = now.ms - before.ms - lasts[i - 1] ~/ speed;
    if (extra.abs() > 250) gaps.add('${before.surah}:${before.ayah} $extra');
  }
  late.sort((a, b) => a.ms - b.ms);
  await tell(
    'RESULT listen ${began.length} ayahs from $surah:$ayah to '
    '${began.last.surah}:${began.last.ayah}, finished=$isFinished, out of order: $wrong, '
    'gaps over 250 ms: $gaps, words shown late by ${late.isEmpty ? '-' : late[late.length ~/ 2].ms} ms '
    '(most ${late.reversed.take(3).toList()}) of ${late.length}, ${watch.elapsed.inSeconds} s',
  );
}

String measured(String what, int lasts, int took) =>
    'RESULT ${took < lasts || took > lasts + 1500 ? 'FAILED ' : ''}$what of '
    '$lasts ms took $took ms with loading';

/// Single words, pause, resume, skipping, one ayah alone, and the teacher.
Future<void> buttons() async {
  for (final word in [2, 0, 3]) {
    unawaited(audio.playWord(surah: 112, ayah: 1, wordIndex: word));
    await audio.player!.setVolume(0);
    await until(() => audio.isPlaying, 'word $word');
    final int took = await until(
      () => audio.activeSurah == null,
      'end of word $word',
    );
    final timing = QuranTimingService.instance.timingOf(112, 1)!.timingOf(word);
    await tell(measured('word', timing.endMs - timing.startMs, took));
  }
  unawaited(audio.play(surah: 112, ayah: 4, continuous: true));
  await until(
    () => isAt(112, 4) && audio.activeWordIndex == 1,
    'second word of 112:4',
  );
  await audio.pause();
  final at = audio.player!.position;
  await Future<void>.delayed(const Duration(seconds: 2));
  final int moved = (audio.player!.position - at).inMilliseconds;
  await audio.resume();
  await until(() => isAt(112, 4) && audio.activeWordIndex == 2, 'resumed');
  await audio.skipToNextAyah();
  await until(() => isAt(113, 1), 'next, into another surah');
  await audio.skipToPreviousAyah();
  await until(() => isAt(112, 4), 'previous');
  for (int a = 1; a <= 5; a++) {
    unawaited(audio.toggleAyah(surah: 113, ayah: a));
    await Future<void>.delayed(Duration(milliseconds: a * 20));
  }
  await until(() => isAt(113, 5), 'the last of five quick taps');
  await audio.toggleAyah(surah: 113, ayah: 5);
  await until(() => audio.activeSurah == null, 'tapped again: stops');
  unawaited(audio.play(surah: 114, ayah: 1, continuous: false));
  await until(() => isAt(114, 1), 'one ayah alone');
  await until(() => audio.activeSurah == null, 'one ayah alone ends');
  await tell(
    'RESULT pause (moved $moved ms), resume, next, previous, quick taps, stop, one alone: fine',
  );

  await AyahAudioFiles.ensure(112, 1);
  final voice = TeacherVoice();
  for (final (name, sound) in [
    ('a word', await QuranAudioService.cut(112, 1, 2)),
    ('a word', await QuranAudioService.cut(112, 1, 2)),
  ]) {
    final watch = Stopwatch()..start();
    await voice.play(sound);
    final int lasts = (sound.end! - sound.start!).inMilliseconds;
    await tell(measured('teacher, $name', lasts, watch.elapsedMilliseconds));
  }
}

/// Saved files that were damaged or taken away are downloaded once more.
Future<void> repair() async {
  if (!kIsWeb) {
    final folder =
        '${(await getApplicationSupportDirectory()).path}/quran_audio/Husary_64kbps';
    for (int a = 1; a <= 3; a++) {
      await AyahAudioFiles.ensure(112, a);
    }
    await File(
      '$folder/112002.mp3',
    ).writeAsString('<html>${'please log in ' * 500}');
    await File('$folder/112003.mp3').delete();
  }
  await listen(112, 1);
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(
    const Center(
      child: Text(
        'Audio test, about 5 minutes.\nPlease do not touch the phone.',
        textDirection: TextDirection.ltr,
        textAlign: TextAlign.center,
      ),
    ),
  );
  await http.runWithClient(AyahAudioFiles.saved, LocalClient.new);
  final plan = (await direct.get(server.resolve('/plan'))).body.trim();
  for (final test in plan.split(' ')) {
    try {
      await http.runWithClient(() async {
        switch (test.split(':')) {
          case ['buttons']:
            await buttons();
          case ['repair']:
            await repair();
          case ['listen', final surah, final speed, final minutes]:
            await listen(
              int.parse(surah),
              1,
              speed: double.parse(speed),
              minutes: int.parse(minutes),
            );
          case ['tap']:
            unawaited(audio.play(surah: 112, ayah: 3, continuous: true));
            await until(() => audio.isPaused, 'a browser that wants a tap');
            await tell('RESULT without a tap it is paused');
        }
      }, LocalClient.new);
    } catch (e) {
      await tell('RESULT FAILED $test: $e');
      await audio.stop();
    }
  }
  await tell('DONE last failure=${AyahAudioFiles.lastFailure.name}');
}
