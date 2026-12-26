import 'dart:async';
import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../l10n/l10n.dart';

class MaglisPlatform {
  static const MethodChannel _serviceChannel =
      MethodChannel('com.recitequran.app/maglis_service');
  static StreamSubscription? _deviceChangeSub;
  static StreamSubscription? _becomingNoisySub;
  static StreamSubscription? _interruptionSub;
  static bool _webrtcInitialized = false;
  static bool _audioInitialized = false;
  static bool? _lastIosExternalMode;
  static void Function(bool interrupted)? onAudioInterrupted;

  /// User's chosen speakerphone preference for the active meeting session.
  /// Everything else calls [applyPreferredSpeaker], so switching to Earpiece
  /// never snaps back to Loudspeaker.
  static bool _preferredSpeakerOn = true;
  static final ValueNotifier<bool> speakerNotifier = ValueNotifier<bool>(true);
  static final ValueNotifier<bool> hasExternalOutputNotifier =
      ValueNotifier<bool>(false);
  static bool get isSpeakerOn => _preferredSpeakerOn;
  static bool get hasExternalOutput => hasExternalOutputNotifier.value;

  static final AndroidAudioConfiguration _androidMediaConfig =
      AndroidAudioConfiguration(
    manageAudioFocus: true,
    androidAudioMode: AndroidAudioMode.normal,
    androidAudioFocusMode: AndroidAudioFocusMode.gain,
    androidAudioStreamType: AndroidAudioStreamType.music,
    androidAudioAttributesUsageType: AndroidAudioAttributesUsageType.media,
    androidAudioAttributesContentType:
        AndroidAudioAttributesContentType.speech,
    forceHandleAudioRouting: true,
  );

  static final AndroidAudioConfiguration _androidEarpieceConfig =
      AndroidAudioConfiguration(
    manageAudioFocus: true,
    androidAudioMode: AndroidAudioMode.inCommunication,
    androidAudioFocusMode: AndroidAudioFocusMode.gain,
    androidAudioStreamType: AndroidAudioStreamType.voiceCall,
    androidAudioAttributesUsageType:
        AndroidAudioAttributesUsageType.voiceCommunication,
    androidAudioAttributesContentType:
        AndroidAudioAttributesContentType.speech,
    forceHandleAudioRouting: true,
  );

  static Future<void> startBackgroundCallService() async {
    if (kIsWeb) return;
    if (defaultTargetPlatform == TargetPlatform.android) {
      // TODO(playstore-fgs): Temporarily disabled while FOREGROUND_SERVICE_MICROPHONE
      // is removed for Play Store update; uncomment next update.
    } else if (defaultTargetPlatform == TargetPlatform.iOS) {
      try {
        final session = await AudioSession.instance;
        await session.setActive(true);
      } catch (_) {}
    }
  }

  static Future<void> stopBackgroundCallService() async {
    if (kIsWeb) return;
    if (defaultTargetPlatform == TargetPlatform.android) {
      // TODO(playstore-fgs): Temporarily disabled while FOREGROUND_SERVICE_MICROPHONE
      // is removed for Play Store update; uncomment next update.
    } else if (defaultTargetPlatform == TargetPlatform.iOS) {
      try {
        final session = await AudioSession.instance;
        await session.setActive(false);
      } catch (_) {}
    }
  }

  /// Android only: says that the meeting is still open while the app is
  /// minimized. [onLeave] is its "Leave" button.
  static Future<void> showReminder({required VoidCallback onLeave}) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    _serviceChannel.setMethodCallHandler((call) async {
      if (call.method == 'leave') onLeave();
    });
    try {
      await _serviceChannel.invokeMethod('showReminder', {
        'channel': appL10n.meetingTitle,
        'title': appL10n.meetingOngoing,
        'text': appL10n.dockBackToMeeting,
        'leave': appL10n.leave,
      });
    } catch (_) {}
  }

  static Future<void> hideReminder() async {
    try {
      await _serviceChannel.invokeMethod('hideReminder');
    } catch (_) {}
  }

  static Future<bool> requestPermissions() async {
    if (kIsWeb) return true;
    try {
      if (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS) {
        final mic = await Permission.microphone.request();
        // For [showReminder]; the meeting goes on without it.
        if (mic.isGranted && defaultTargetPlatform == TargetPlatform.android) {
          await Permission.notification.request();
        }
        return mic.isGranted;
      }
      return true;
    } catch (_) {}
    return true;
  }

  static Future<void> _applyIosAudioMode(
    bool hasExternal, {
    bool force = false,
  }) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.iOS) return;
    if (!force && _lastIosExternalMode == hasExternal) return;
    _lastIosExternalMode = hasExternal;
    try {
      await Helper.setAppleAudioConfiguration(
        AppleAudioConfiguration(
          appleAudioCategory: AppleAudioCategory.playAndRecord,
          appleAudioMode: hasExternal
              ? AppleAudioMode.default_
              : AppleAudioMode.videoChat,
          appleAudioCategoryOptions: {
            AppleAudioCategoryOption.defaultToSpeaker,
            AppleAudioCategoryOption.allowBluetooth,
            AppleAudioCategoryOption.allowBluetoothA2DP,
            AppleAudioCategoryOption.allowAirPlay,
          },
        ),
      );
    } catch (_) {}
  }

  static Future<void> initAudio() async {
    if (kIsWeb) return;

    try {
      final bool hasExternal = await hasExternalAudioDevice();

      // 1. Initialize WebRTC ONCE with Media playout attributes so JavaAudioDeviceModule
      // creates a full-volume STREAM_MUSIC AudioTrack (never locked to quiet STREAM_VOICE_CALL).
      if (!_webrtcInitialized) {
        _webrtcInitialized = true;
        try {
          await WebRTC.initialize(options: {
            if (defaultTargetPlatform == TargetPlatform.android) ...{
              'androidAudioConfiguration': _androidMediaConfig.toMap(),
              'androidUseHardwareAudioProcessing': false,
              'bypassVoiceProcessing': true,
            },
          });
        } catch (_) {}
      }

      _audioInitialized = true;

      try {
        if (defaultTargetPlatform == TargetPlatform.iOS ||
            defaultTargetPlatform == TargetPlatform.macOS) {
          await Helper.setMicrophoneMuteMode(MicrophoneMuteMode.inputMixer);
        }
      } catch (_) {}

      // 2. Single platform audio owner
      if (defaultTargetPlatform == TargetPlatform.android) {
        final useMedia = _preferredSpeakerOn || hasExternal;
        if (useMedia) {
          try {
            await Helper.clearAndroidCommunicationDevice();
          } catch (_) {}
          await Helper.setAndroidAudioConfiguration(_androidMediaConfig);
        } else {
          await Helper.setAndroidAudioConfiguration(_androidEarpieceConfig);
          try {
            await Helper.selectAudioOutput('earpiece');
          } catch (_) {}
        }
      } else if (defaultTargetPlatform == TargetPlatform.iOS) {
        try {
          await Helper.ensureAudioSession();
        } catch (_) {}
        await _applyIosAudioMode(hasExternal, force: true);
      }

      // 3. Event listeners only (DO NOT call session.configure on Android or iOS;
      // flutter_webrtc owns AudioManager and AVAudioSession during Maglis).
      if (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS) {
        try {
          final session = await AudioSession.instance;

          await _deviceChangeSub?.cancel();
          _deviceChangeSub =
              session.devicesChangedEventStream.listen((_) async {
            if (!_audioInitialized) return;
            final hasExternal = await hasExternalAudioDevice();
            if (hasExternal) {
              if (defaultTargetPlatform == TargetPlatform.android) {
                try {
                  await _setEarpiece(false);
                  await Helper.clearAndroidCommunicationDevice();
                  await Helper.setAndroidAudioConfiguration(
                      _androidMediaConfig);
                } catch (_) {}
              } else if (defaultTargetPlatform == TargetPlatform.iOS) {
                await _applyIosAudioMode(true);
              }
              return;
            }
            if (defaultTargetPlatform == TargetPlatform.iOS) {
              await _applyIosAudioMode(false);
            }
            unawaited(applyPreferredSpeaker());
          });

          await _becomingNoisySub?.cancel();
          _becomingNoisySub = session.becomingNoisyEventStream.listen((_) {
            if (_audioInitialized) unawaited(applyPreferredSpeaker());
          });

          await _interruptionSub?.cancel();
          _interruptionSub = session.interruptionEventStream.listen((event) {
            if (!_audioInitialized) return;
            if (event.begin) {
              onAudioInterrupted?.call(true);
            } else {
              unawaited(applyPreferredSpeaker());
              onAudioInterrupted?.call(false);
            }
          });
        } catch (_) {}
      }

      await applyPreferredSpeaker();
    } catch (e) {
      if (kDebugMode) debugPrint('[MaglisPlatform] initAudio error: $e');
    }
  }

  static Future<bool> hasExternalAudioDevice() async {
    if (kIsWeb) return false;
    try {
      final session = await AudioSession.instance;
      final devices = await session.getDevices(includeInputs: false);
      // ignore: experimental_member_use
      final hasExternal = devices.any((d) =>
          // ignore: experimental_member_use
          d.type == AudioDeviceType.bluetoothSco ||
          // ignore: experimental_member_use
          d.type == AudioDeviceType.bluetoothA2dp ||
          // ignore: experimental_member_use
          d.type == AudioDeviceType.bluetoothLe ||
          // ignore: experimental_member_use
          d.type == AudioDeviceType.wiredHeadset ||
          // ignore: experimental_member_use
          d.type == AudioDeviceType.wiredHeadphones ||
          // ignore: experimental_member_use
          d.type == AudioDeviceType.usbAudio ||
          // ignore: experimental_member_use
          d.type == AudioDeviceType.airPlay);
      if (hasExternalOutputNotifier.value != hasExternal) {
        hasExternalOutputNotifier.value = hasExternal;
      }
      return hasExternal;
    } catch (_) {
      return false;
    }
  }

  static Future<void>? _movingVoices;
  static bool? _pendingSpeakerTarget;

  /// Explicit user toggle from the Zoom-style Speaker On/Off control.
  /// Persists the choice for the duration of the session so internal WebRTC
  /// hooks never clobber Earpiece back to Loudspeaker.
  static Future<void> setUserSpeaker(bool on) {
    _preferredSpeakerOn = on;
    if (speakerNotifier.value != on) {
      speakerNotifier.value = on;
    }
    return _applyHardwareSpeaker(on);
  }

  /// Re-applies the user's preferred audio route without overriding it.
  static Future<void> applyPreferredSpeaker() =>
      _applyHardwareSpeaker(_preferredSpeakerOn);

  /// Android only: the call settings below do not move the voices by themselves.
  static Future<void> _setEarpiece(bool on) async {
    try {
      await _serviceChannel.invokeMethod('setEarpiece', on);
    } catch (_) {}
  }

  /// One change at a time; of those asked for meanwhile only the last counts.
  static Future<void> _applyHardwareSpeaker(bool on) async {
    if (kIsWeb) return;
    _pendingSpeakerTarget = on;
    await (_movingVoices ??= _moveVoices());
  }

  static Future<void> _moveVoices() async {
    while (_pendingSpeakerTarget != null) {
      final target = _pendingSpeakerTarget!;
      _pendingSpeakerTarget = null;
      try {
        // A phone that never answers must not block the button for good.
        await _moveVoicesTo(target).timeout(const Duration(seconds: 3));
      } catch (_) {}
    }
    _movingVoices = null;
  }

  static Future<void> _moveVoicesTo(bool speaker) async {
    final hasExternal = await hasExternalAudioDevice();
    final isAndroid = defaultTargetPlatform == TargetPlatform.android;
    if (isAndroid) await _setEarpiece(!speaker && !hasExternal);
    if (hasExternal) return; // Never override wired headphones or Bluetooth.
    if (defaultTargetPlatform == TargetPlatform.iOS) {
      await Helper.setSpeakerphoneOn(speaker);
    } else if (isAndroid && speaker) {
      // MODE_NORMAL routes to the loudspeaker by itself: no setSpeakerphoneOn.
      try {
        await Helper.clearAndroidCommunicationDevice();
      } catch (_) {}
      await Helper.setAndroidAudioConfiguration(_androidMediaConfig);
    } else if (isAndroid) {
      await Helper.setAndroidAudioConfiguration(_androidEarpieceConfig);
      await Helper.setSpeakerphoneOn(false);
      try {
        await Helper.selectAudioOutput('earpiece');
      } catch (_) {}
    }
  }

  static Future<void> resetAudio() async {
    _preferredSpeakerOn = true;
    if (speakerNotifier.value != true) {
      speakerNotifier.value = true;
    }
    if (hasExternalOutputNotifier.value) {
      hasExternalOutputNotifier.value = false;
    }
    if (kIsWeb) return;
    try {
      await stopBackgroundCallService();
      _audioInitialized = false;
      _lastIosExternalMode = null;
      onAudioInterrupted = null;
      unawaited(_deviceChangeSub?.cancel());
      _deviceChangeSub = null;
      unawaited(_becomingNoisySub?.cancel());
      _becomingNoisySub = null;
      unawaited(_interruptionSub?.cancel());
      _interruptionSub = null;

      if (defaultTargetPlatform == TargetPlatform.android) {
        await Helper.setAndroidAudioConfiguration(
          AndroidAudioConfiguration.media,
        );
        await Helper.clearAndroidCommunicationDevice();
        try {
          await _serviceChannel.invokeMethod('resetAudioToNormal');
        } catch (_) {}
      } else if (defaultTargetPlatform == TargetPlatform.iOS) {
        await Helper.setAppleAudioConfiguration(
          AppleAudioConfiguration(
            appleAudioCategory: AppleAudioCategory.playback,
            appleAudioMode: AppleAudioMode.spokenAudio,
          ),
        );
      }

      final session = await AudioSession.instance;
      await session.configure(const AudioSessionConfiguration.music());
      await session.setActive(
        false,
        avAudioSessionSetActiveOptions:
            AVAudioSessionSetActiveOptions.notifyOthersOnDeactivation,
      );
    } catch (_) {}
  }
}
