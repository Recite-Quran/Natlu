import 'dart:async';
import 'dart:typed_data';
import 'package:record/record.dart';
import '../maglis/maglis_controller.dart';
import '../maglis/maglis_core.dart';

/// AppAudioProcessor
///
/// Delivers 16kHz Float32 PCM chunks to the TajweedFormer V4 ASR engine.
/// - In Solo Recording Mode: Uses raw 16 kHz mono PCM capture with DSP disabled.
/// - In Maglis Mode: Harmonizes with active WebRTC room using [AndroidAudioSource.mic] and
///   [AudioManagerMode.modeInCommunication] without hardware AEC ([echoCancel: false])
///   to prevent buffer starvation while avoiding ducking.
class AppAudioProcessor {
  static const int recordSampleRate = 16000;
  static const int numChannels = 1;
  static const int bytesPerSample = 2; // 16-bit PCM
  static const int chunkMs =
      320; // 320ms matches TajweedFormer c16_l64 context native chunk size (5120 samples @ 16kHz)
  static const int recordChunkBytes =
      (recordSampleRate * numChannels * bytesPerSample * chunkMs) ~/ 1000;

  static const RecordConfig _soloRecordConfig = RecordConfig(
    encoder: AudioEncoder.pcm16bits,
    sampleRate: recordSampleRate,
    numChannels: numChannels,
    autoGain: false,
    echoCancel: false,
    noiseSuppress: false,
  );

  static const RecordConfig _maglisRecordConfig = RecordConfig(
    encoder: AudioEncoder.pcm16bits,
    sampleRate: recordSampleRate,
    numChannels: numChannels,
    autoGain: false,
    echoCancel: false,
    noiseSuppress: false,
    audioInterruption: AudioInterruptionMode.none,
    androidConfig: AndroidRecordConfig(
      audioSource: AndroidAudioSource.mic,
      audioManagerMode: AudioManagerMode.modeInCommunication,
      manageBluetooth: false,
    ),
    iosConfig: IosRecordConfig(
      categoryOptions: [
        IosAudioCategoryOption.defaultToSpeaker,
        IosAudioCategoryOption.allowBluetooth,
        IosAudioCategoryOption.allowBluetoothA2DP,
        IosAudioCategoryOption.allowAirPlay,
      ],
    ),
  );

  int? _carryByte;
  AudioRecorder? _recorder;
  StreamSubscription<Uint8List>? _subscription;
  Future<void>? _activeOp;

  Future<bool> hasPermission() async {
    final recorder = AudioRecorder();
    try {
      return await recorder.hasPermission();
    } finally {
      await recorder.dispose();
    }
  }

  Future<void> start({
    required void Function(Int16List chunk, bool isFinal) onChunk,
  }) async {
    while (_activeOp != null) {
      await _activeOp;
    }
    final completer = Completer<void>();
    _activeOp = completer.future;

    try {
      await _stopInternal();

      final bool inMaglis = MaglisController.instance.inSession;
      final recorder = AudioRecorder();
      _recorder = recorder;
      _carryByte = null;

      final recordStream = await recorder.startStream(
        inMaglis ? _maglisRecordConfig : _soloRecordConfig,
      );

      _subscription = recordStream.listen(
        (Uint8List rawData) {
          final samples = _decodePcm16Le(rawData);
          if (samples != null) {
            onChunk(samples, false);
          }
        },
        cancelOnError: false,
      );
    } finally {
      completer.complete();
      _activeOp = null;
    }
  }

  /// Frames an incoming little-endian PCM-16 byte packet into an [Int16List],
  /// carrying any trailing odd byte to the next packet.
  Int16List? _decodePcm16Le(Uint8List piece) {
    if (piece.isEmpty) return null;
    final carry = _carryByte;
    final Uint8List bytes;
    if (carry == null) {
      bytes = piece;
    } else {
      bytes = Uint8List(piece.length + 1)
        ..[0] = carry
        ..setRange(1, piece.length + 1, piece);
    }
    final even = bytes.length & ~1;
    _carryByte = bytes.length.isOdd ? bytes[bytes.length - 1] : null;
    if (even == 0) return null;

    final data = ByteData.sublistView(bytes, 0, even);
    final samples = Int16List(even ~/ 2);
    for (var i = 0; i < samples.length; i++) {
      samples[i] = data.getInt16(i * 2, Endian.little);
    }
    return samples;
  }

  void clearBuffer() {
    _carryByte = null;
  }

  Future<void> stop() async {
    while (_activeOp != null) {
      await _activeOp;
    }
    final completer = Completer<void>();
    _activeOp = completer.future;

    try {
      await _stopInternal();
    } finally {
      completer.complete();
      _activeOp = null;
    }
  }

  Future<void> _stopInternal() async {
    await _subscription?.cancel();
    _subscription = null;

    try {
      final recorder = _recorder;
      if (recorder != null && await recorder.isRecording()) {
        await recorder.stop();
      }
    } catch (_) {
    } finally {
      try {
        await _recorder?.dispose();
      } catch (_) {}
      _recorder = null;
      _carryByte = null;
    }

    // If still in active Maglis session (and not tearing down), preserve WebRTC call speakerphone
    if (MaglisController.instance.inSession &&
        !MaglisController.instance.isLeaving) {
      MaglisPlatform.setSpeaker(true);
      unawaited(MaglisPlatform.startBackgroundCallService());
    }
  }

  Future<void> dispose() async {
    await stop();
  }
}
