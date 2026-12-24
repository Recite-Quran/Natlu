import 'dart:async';
import 'dart:typed_data';
import 'package:record/record.dart';

/// AppAudioProcessor
///
/// Delivers 16kHz Int16 PCM chunks to the TajweedFormer V4 ASR engine.
/// - In Solo Recording Mode: Uses raw 16 kHz mono PCM capture with DSP disabled.
/// - In Maglis Mode: Harmonizes with active WebRTC room using [AndroidAudioSource.mic]
///   without forcing [AudioManagerMode.modeInCommunication] so WebRTC stays in MODE_NORMAL.
class AppAudioProcessor {
  AppAudioProcessor({
    this.onAfterStop,
    this.maxPause = const Duration(seconds: 4),
  });

  final void Function()? onAfterStop;

  /// How long another sound may hold the microphone. A short one, like a
  /// notification, only leaves a gap; after a longer one the take is over.
  final Duration maxPause;

  static const int recordSampleRate = 16000;
  static const int numChannels = 1;
  static const int _silentSampleThreshold = recordSampleRate * 2; // 2.0s exact digital zeros
  int _consecutiveZeroSamples = 0;
  bool _silentCallbackFired = false;

  static const RecordConfig _soloRecordConfig = RecordConfig(
    encoder: AudioEncoder.pcm16bits,
    sampleRate: recordSampleRate,
    numChannels: numChannels,
    autoGain: false,
    echoCancel: false,
    noiseSuppress: false,
    audioInterruption: AudioInterruptionMode.pauseResume,
    // Unplugged headphones hand over to the microphone of the device.
    audioRouteChange: AudioRouteChangeMode.follow,
  );

  static const RecordConfig _maglisRecordConfig = RecordConfig(
    encoder: AudioEncoder.pcm16bits,
    sampleRate: recordSampleRate,
    numChannels: numChannels,
    autoGain: false,
    echoCancel: false,
    noiseSuppress: false,
    audioInterruption: AudioInterruptionMode.none,
    audioRouteChange: AudioRouteChangeMode.follow,
    androidConfig: AndroidRecordConfig(
      audioSource: AndroidAudioSource.mic,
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
  StreamSubscription<RecordState>? _stateSubscription;
  Timer? _pauseTimer;
  Future<void>? _activeOp;
  bool _disposed = false;

  Future<bool> hasPermission() async {
    final recorder = AudioRecorder();
    try {
      return await recorder.hasPermission();
    } finally {
      await recorder.dispose();
    }
  }

  /// [onLost] is called when the device takes the microphone away for good.
  Future<void> start({
    required void Function(Int16List chunk) onChunk,
    void Function()? onLost,
    bool inMaglisSession = false,
    void Function()? onSilentCaptureDetected,
  }) async {
    if (_disposed) return;
    while (_activeOp != null) {
      await _activeOp;
    }
    if (_disposed) return;
    final completer = Completer<void>();
    _activeOp = completer.future;

    try {
      await _stopInternal(notifyAfterStop: false);

      final recorder = AudioRecorder();
      _recorder = recorder;
      _carryByte = null;
      _consecutiveZeroSamples = 0;
      _silentCallbackFired = false;

      final Stream<Uint8List> recordStream;
      try {
        recordStream = await recorder.startStream(
          inMaglisSession ? _maglisRecordConfig : _soloRecordConfig,
        );
      } catch (_) {
        try {
          await recorder.dispose();
        } catch (_) {}
        if (identical(_recorder, recorder)) {
          _recorder = null;
        }
        rethrow;
      }

      _subscription = recordStream.listen(
        (Uint8List rawData) {
          final samples = _decodePcm16Le(rawData);
          if (samples != null) {
            if (inMaglisSession &&
                onSilentCaptureDetected != null &&
                !_silentCallbackFired) {
              bool allZero = true;
              for (var i = 0; i < samples.length; i++) {
                if (samples[i] != 0) {
                  allZero = false;
                  break;
                }
              }
              if (allZero) {
                _consecutiveZeroSamples += samples.length;
                if (_consecutiveZeroSamples >= _silentSampleThreshold) {
                  _silentCallbackFired = true;
                  onSilentCaptureDetected();
                }
              } else {
                _consecutiveZeroSamples = 0;
              }
            }
            onChunk(samples);
          }
        },
        // A failure also ends the take, which the state below reports.
        onError: (_) {},
        cancelOnError: false,
      );
      _stateSubscription = recorder.onStateChanged().listen((state) {
        _pauseTimer?.cancel();
        switch (state) {
          case RecordState.pause:
            _pauseTimer = Timer(maxPause, () => onLost?.call());
          case RecordState.stop:
            onLost?.call();
          case RecordState.record:
            break;
        }
      }, onError: (_) {});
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

    final sampleCount = even ~/ 2;
    if (Endian.host == Endian.little && bytes.offsetInBytes.isEven) {
      return Int16List.fromList(
        bytes.buffer.asInt16List(bytes.offsetInBytes, sampleCount),
      );
    }

    final data = ByteData.sublistView(bytes, 0, even);
    final samples = Int16List(sampleCount);
    for (var i = 0; i < sampleCount; i++) {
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

  Future<void> _stopInternal({bool notifyAfterStop = true}) async {
    final bool hadActive = _subscription != null || _recorder != null;
    _pauseTimer?.cancel();
    await _stateSubscription?.cancel();
    _stateSubscription = null;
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
      _consecutiveZeroSamples = 0;
      _silentCallbackFired = false;
    }

    if (notifyAfterStop && hadActive) {
      onAfterStop?.call();
    }
  }

  Future<void> dispose() async {
    _disposed = true;
    await stop();
  }
}
