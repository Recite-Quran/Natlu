import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'maglis_media_helper.dart';
import 'maglis_platform.dart';

/// The one microphone every link shares, and the volume of every voice heard.
class MaglisAudio {
  MediaStream? _microphone;
  Future<MediaStream?>? _opening;
  bool _muted = false;
  bool _interrupted = false;
  bool _reciting = false;
  bool _closed = false;
  final Map<String, MediaStreamTrack> _voices = {};
  final Map<String, RTCVideoRenderer> _webPlayers = {};

  MaglisAudio() {
    MaglisPlatform.speakerNotifier.addListener(_applyVolume);
    MaglisPlatform.hasExternalOutputNotifier.addListener(_applyVolume);
    MaglisPlatform.onAudioInterrupted = (interrupted) {
      _interrupted = interrupted;
      _applyMicrophone();
      if (!interrupted) MaglisPlatform.setSpeaker(true);
    };
  }

  bool get isMuted => _muted;

  static bool get _isMobile =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);

  /// The open microphone, or null while there is none to use.
  Future<MediaStream?> microphone() async =>
      _microphone ?? await (_opening ??= _open());

  Future<MediaStream?> _open() async {
    try {
      if (!await MaglisMediaHelper.preflightDesktopMediaDevices()) return null;
      final external = await MaglisPlatform.hasExternalAudioDevice();
      MediaStream? stream;
      for (final constraints in [
        MaglisMediaHelper.buildAudioConstraints(useEchoCancellation: !external),
        const {'audio': true, 'video': false},
      ]) {
        try {
          stream = await navigator.mediaDevices.getUserMedia(constraints);
          break;
        } catch (_) {}
      }
      if (_closed) {
        await _release(stream);
        return null;
      }
      _microphone = stream;
      _applyMicrophone();
      return stream;
    } finally {
      _opening = null;
    }
  }

  /// Returns whether unmuting had to open the microphone first.
  Future<bool> setMuted(bool muted) async {
    _muted = muted;
    _applyMicrophone();
    return !muted && _microphone == null && await microphone() != null;
  }

  void _applyMicrophone() {
    for (final track in _microphone?.getAudioTracks() ?? const []) {
      track.enabled = !_muted && !_interrupted;
      if (!kIsWeb) {
        unawaited(Helper.setMicrophoneMute(_muted, track).catchError((_) {}));
      }
    }
  }

  set isReciting(bool value) {
    _reciting = value;
    _applyVolume();
  }

  /// While reciting on a phone's own loudspeaker the others play softly, so
  /// echo cancellation never clips the recitation.
  double get _volume {
    if (!_isMobile) return MaglisPlatform.isSpeakerOn ? 1 : 0;
    final soften = _reciting &&
        MaglisPlatform.isSpeakerOn &&
        !MaglisPlatform.hasExternalOutput;
    return soften ? 0.15 : 1;
  }

  void _applyVolume() => _voices.values.forEach(_play);

  void _play(MediaStreamTrack track) {
    final volume = _volume;
    track.enabled = volume > 0;
    if (!kIsWeb) {
      unawaited(Helper.setVolume(volume, track).catchError((_) {}));
    }
  }

  void addVoice(String peerId, RTCTrackEvent event) {
    _voices[peerId] = event.track;
    _play(event.track);
    if (kIsWeb) unawaited(_playOnWeb(peerId, event.streams.firstOrNull));
  }

  void removeVoice(String peerId) {
    _voices.remove(peerId)?.enabled = false;
    final player = _webPlayers.remove(peerId);
    player?.srcObject = null;
    unawaited(player?.dispose());
  }

  Future<void> _playOnWeb(String peerId, MediaStream? stream) async {
    if (stream == null) return;
    final player = _webPlayers[peerId] ??= RTCVideoRenderer();
    await player.initialize();
    if (_webPlayers[peerId] == player) player.srcObject = stream;
  }

  static Future<void> _release(MediaStream? stream) async {
    for (final track in stream?.getTracks() ?? const <MediaStreamTrack>[]) {
      await track.stop();
    }
    await stream?.dispose();
  }

  Future<void> dispose() async {
    _closed = true;
    MaglisPlatform.speakerNotifier.removeListener(_applyVolume);
    MaglisPlatform.hasExternalOutputNotifier.removeListener(_applyVolume);
    MaglisPlatform.onAudioInterrupted = null;
    List.of(_voices.keys).forEach(removeVoice);
    final stream = _microphone;
    _microphone = null;
    try {
      await _release(stream);
    } catch (_) {}
  }
}
