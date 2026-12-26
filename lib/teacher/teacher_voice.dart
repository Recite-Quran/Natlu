import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';

/// The teacher's own player. It asks for no audio focus, so on Android the
/// microphone stays open beside it.
class TeacherVoice {
  /// He never talks this long. A player that hangs must not end the lesson.
  static const Duration _longest = Duration(seconds: 12);

  /// On a busy computer the Windows player can miss that it has loaded. It
  /// plays all the same when it is told to.
  static const Duration _maxLoad = Duration(milliseconds: 1500);

  AudioPlayer? _player;
  int _turn = 0;

  /// Completes when [sound] was heard, or was stopped. Never throws.
  Future<void> play(AudioSource sound) async {
    final int turn = ++_turn;
    try {
      final player = _player ??= AudioPlayer(
        handleAudioSessionActivation: false,
      );
      await () async {
        // Or the web player says the first sound again and again.
        if (kIsWeb) await player.stop();
        await player
            .setAudioSource(sound)
            .timeout(_maxLoad, onTimeout: () => null);
        if (turn != _turn) return;
        unawaited(player.play().catchError((Object _) {}));
        // Events arrive late, so this looks at the player as it is now.
        await player.playerStateStream.firstWhere(
          (_) =>
              turn != _turn ||
              player.processingState == ProcessingState.completed,
        );
        // The Windows player says so a quarter of a second too early.
        if (!kIsWeb && defaultTargetPlatform == TargetPlatform.windows) {
          await Future<void>.delayed(const Duration(milliseconds: 250));
        }
      }().timeout(_longest);
    } catch (e) {
      debugPrint('[TEACHER] $e');
    }
    if (turn == _turn) await stop();
  }

  Future<void> stop() async {
    _turn++;
    try {
      await _player?.pause();
    } catch (_) {}
  }
}
