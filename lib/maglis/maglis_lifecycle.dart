import 'dart:async';
import 'package:flutter/foundation.dart';
import 'maglis_controller.dart';
import 'network/maglis_platform.dart';

/// What a meeting does while the app is in the background on a phone: Android
/// mutes the microphone, and a room nobody else is in closes after 10 minutes.
/// Never used on desktop and web, where switching windows changes nothing.
class MaglisLifecycle {
  static const Duration _aloneLimit = Duration(minutes: 10);

  final MaglisController _maglis = MaglisController.instance;
  Timer? _muteTimer;
  Timer? _aloneTimer;
  DateTime? _pausedAt;
  DateTime? _aloneSince;
  bool _autoMuted = false;

  MaglisLifecycle() {
    _maglis.sessionListenable.addListener(_watchForOthers);
  }

  bool get _isAlone => _maglis.inSession && _maglis.participantCount <= 1;

  void onPaused() {
    _pausedAt = DateTime.now();
    if (!_maglis.inSession) return;
    if (defaultTargetPlatform == TargetPlatform.android &&
        !_maglis.isMicMuted) {
      // Debounced, so quick system sheets (share, permissions) do not mute.
      _muteTimer?.cancel();
      _muteTimer = Timer(const Duration(milliseconds: 1500), () {
        if (_pausedAt == null || !_maglis.inSession || _maglis.isMicMuted) {
          return;
        }
        _autoMuted = true;
        unawaited(_maglis.setMicMuted(true));
      });
    }
    _watchForOthers();
  }

  void onResumed() {
    final pausedAt = _pausedAt, aloneSince = _aloneSince;
    final unmute = _autoMuted;
    reset();
    if (!_maglis.inSession) return;
    final now = DateTime.now();
    // Timers may not have run while the system had the app frozen.
    if (_isAlone &&
        aloneSince != null &&
        now.difference(aloneSince) >= _aloneLimit) {
      unawaited(_maglis.leaveSession());
    } else if (defaultTargetPlatform != TargetPlatform.android) {
      unawaited(MaglisPlatform.setSpeaker(true));
    } else if (unmute ||
        (pausedAt != null &&
            now.difference(pausedAt) >= const Duration(seconds: 3))) {
      // Only after a real pause: this would glitch the audio on quick overlays.
      unawaited(_restore(unmute: unmute));
    }
  }

  Future<void> _restore({required bool unmute}) async {
    await MaglisPlatform.initAudio();
    if (unmute && _maglis.inSession) await _maglis.setMicMuted(false);
    _maglis.retryConnections();
  }

  void _watchForOthers() {
    if (_pausedAt == null) return;
    if (!_isAlone) {
      _aloneTimer?.cancel();
      _aloneTimer = null;
      _aloneSince = null;
    } else if (_aloneTimer == null) {
      _aloneSince = DateTime.now();
      _aloneTimer = Timer(_aloneLimit, () {
        if (_pausedAt != null && _isAlone) unawaited(_maglis.leaveSession());
      });
    }
  }

  /// Forgets the pause, e.g. because the meeting ended.
  void reset() {
    _muteTimer?.cancel();
    _aloneTimer?.cancel();
    _muteTimer = _aloneTimer = null;
    _pausedAt = _aloneSince = null;
    _autoMuted = false;
  }

  void dispose() {
    reset();
    _maglis.sessionListenable.removeListener(_watchForOthers);
  }
}
