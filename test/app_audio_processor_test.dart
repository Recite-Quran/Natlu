import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:record/record.dart';
import 'package:the_great_quran/core/app_audio_processor.dart';

import 'fakes.dart';

void main() {
  late FakeMicrophone mic;
  late AppAudioProcessor audio;
  late int lost;
  late List<int> heard;

  Future<void> wait(int ms) => Future<void>.delayed(Duration(milliseconds: ms));

  Future<void> open({bool inMaglis = false}) async {
    mic = RecordPlatform.instance = FakeMicrophone();
    audio = AppAudioProcessor(maxPause: const Duration(milliseconds: 300));
    lost = 0;
    heard = [];
    await audio.start(
      inMaglisSession: inMaglis,
      onChunk: heard.addAll,
      onLost: () => lost++,
    );
    await wait(20);
    expect(mic.isOpen, isTrue);
  }

  Future<void> close() async {
    await audio.stop();
    await wait(400);
    expect(mic.isOpen, isFalse);
  }

  test('a short sound of another app only leaves a gap', () async {
    await open();
    expect(mic.config.audioInterruption, AudioInterruptionMode.pauseResume);
    mic.states.add(RecordState.pause);
    await wait(100);
    mic.states.add(RecordState.record);
    await wait(400);
    mic.sound.add(Uint8List.fromList([1, 0, 2, 0]));
    await wait(20);
    expect(heard, [1, 2]);
    await close();
    expect(lost, 0);
  });

  test('a sound that keeps the microphone ends the take', () async {
    await open();
    mic.states.add(RecordState.pause);
    await wait(500);
    expect(lost, 1);
    await close();
    expect(lost, 1);
  });

  test('closing a paused microphone reports nothing', () async {
    await open();
    mic.states.add(RecordState.pause);
    await wait(50);
    await close();
    expect(lost, 0);
  });

  test('a microphone that fails ends the take', () async {
    await open();
    mic.isOpen = false;
    mic.states
      ..addError(StateError('capture'))
      ..add(RecordState.stop);
    await wait(20);
    expect(lost, 1);
    await close();
  });

  test('unplugged headphones hand over to the device', () async {
    for (final inMaglis in [false, true]) {
      await open(inMaglis: inMaglis);
      expect(mic.config.audioRouteChange, AudioRouteChangeMode.follow);
      await close();
    }
  });
}
