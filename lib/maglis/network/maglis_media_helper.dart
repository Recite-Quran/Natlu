import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

/// MaglisMediaHelper
///
/// Handles audio constraints, SDP Opus munging, candidate validation,
/// and hardware device preflighting for Maglis P2P sessions.
class MaglisMediaHelper {
  static final RegExp _ipv6LoopbackTokenRegex =
      RegExp(r'(?:^|\s)::1(?:\s|$)');
  static final RegExp _opusRtpmapRegex =
      RegExp(r'a=rtpmap:(\d+)\s+opus/48000/2', caseSensitive: false);

  /// Filters out private/loopback/bogus ICE candidates to conserve bandwidth
  /// while preserving valid public IPv6 candidates ending in `::1` (e.g. `2001:4860:4860::1`).
  static bool isValidCandidate(String? cand) {
    if (cand == null || cand.isEmpty) return false;
    final lower = cand.toLowerCase();
    if (lower.contains('fe80:') ||
        lower.contains(' 169.254.') ||
        lower.contains('127.0.0.') ||
        _ipv6LoopbackTokenRegex.hasMatch(lower) ||
        lower.contains('localhost') ||
        lower.contains(' 0.0.0.0 ')) {
      return false;
    }
    return true;
  }

  /// Tajweed Hi-Fi audio constraints: AGC, NS, and HPF disabled so whispered
  /// letters (Hams), Ghunnah, and Madd are never clipped or pumped.
  /// Echo cancellation is disabled on wired/Bluetooth headsets and enabled on loudspeaker.
  static Map<String, dynamic> buildAudioConstraints({
    String? inputDeviceId,
    bool useEchoCancellation = true,
  }) {
    return {
      'audio': {
        'echoCancellation': useEchoCancellation,
        'autoGainControl': false,
        'noiseSuppression': false,
        'highpassFilter': false,
        'sampleRate': 48000,
        'sampleSize': 16,
        'channelCount': 1,
        'deviceId': ?inputDeviceId,
        'optional': [
          {'echoCancellation': useEchoCancellation},
          {'googEchoCancellation': useEchoCancellation},
          {'googEchoCancellation2': useEchoCancellation},
          {'googDAEchoCancellation': useEchoCancellation},
          {'autoGainControl': false},
          {'googAutoGainControl': false},
          {'noiseSuppression': false},
          {'googNoiseSuppression': false},
          {'googNoiseSuppression2': false},
          {'highpassFilter': false},
          {'googHighpassFilter': false},
          {'googTypingNoiseDetection': false},
          if (inputDeviceId != null) {'sourceId': inputDeviceId},
        ],
      },
      'video': false,
    };
  }

  /// Munges Opus SDP to inject production Tajweed audio profile and RFC 4566 bandwidth limits.
  static String mungeOpusSdp(
    String sdp, {
    int maxAverageBitrate = 64000,
    bool enableDtx = false,
  }) {
    final match = _opusRtpmapRegex.firstMatch(sdp);
    if (match == null) return sdp;
    final pt = match.group(1)!;

    // Production Tajweed Voice Profile for High Packet-Loss & Slow Network Resilience:
    // - useinbandfec=1: In-Band Forward Error Correction seamless loss repair
    // - usedtx=0 (or 1): Continuous natural Tajweed audio preserving quiet Madd & breath pauses
    // - maxaveragebitrate=64000: Tajweed Hi-Fi full-band audio preserving fricatives (Hams) & Ghunnah
    // - maxplaybackrate=48000: Full-band 48 kHz
    // - sprop-maxcapturerate=48000: 48 kHz capture
    // - ptime=20: Optimal frame duration for audio fidelity
    // - minptime=10: Low-latency dynamic adaptation
    // - maxptime=20: Consistent packet pacing
    // - cbr=0: Dynamic Opus allocation
    final opusParams = [
      'useinbandfec=1',
      if (enableDtx) 'usedtx=1' else 'usedtx=0',
      'cbr=0',
      'ptime=20',
      'minptime=10',
      'maxptime=20',
      'stereo=0',
      'sprop-stereo=0',
      'maxaveragebitrate=$maxAverageBitrate',
      'maxplaybackrate=48000',
      'sprop-maxcapturerate=48000',
    ].join(';');

    String result = sdp;
    final lineEnd = result.contains('\r\n') ? '\r\n' : '\n';
    final fmtpRegex = RegExp('a=fmtp:$pt[^\r\n]*');
    if (fmtpRegex.hasMatch(result)) {
      result = result.replaceFirst(fmtpRegex, 'a=fmtp:$pt $opusParams');
    } else {
      result = result.replaceFirst(
        match.group(0)!,
        '${match.group(0)!}${lineEnd}a=fmtp:$pt $opusParams',
      );
    }

    return result;
  }

  /// Pre-flight check for desktop devices (inspired by noscall).
  /// Verifies hardware audio input presence before attempting media stream creation.
  static Future<bool> preflightDesktopMediaDevices() async {
    if (kIsWeb ||
        (defaultTargetPlatform != TargetPlatform.windows &&
            defaultTargetPlatform != TargetPlatform.linux &&
            defaultTargetPlatform != TargetPlatform.macOS)) {
      return true;
    }
    try {
      final devices = await navigator.mediaDevices.enumerateDevices();
      return devices.any((d) => d.kind == 'audioinput');
    } catch (_) {
      return true;
    }
  }
}