import 'dart:async';
import 'package:flutter/foundation.dart';
import 'maglis_controller.dart';
import 'network/maglis_platform.dart';

/// What a meeting does while the app is in the background on a phone: Android
/// mutes the microphone and shows a reminder, and a room nobody else is in
/// closes after 10 minutes.
/// Never used on desktop and web, where switching windows changes nothing.
class MaglisLifecycle {
  static const Duration _aloneLimit = Duration(minutes: 10);

  final MaglisController _maglis = MaglisController.instance;
  Timer? _awayTimer;
  Timer? _aloneTimer;
  DateTime? _pausedAt;
  DateTime? _aloneSince;
  bool _autoMuted = false;
  bool _isReminding = false;

  MaglisLifecycle() {
    _maglis.sessionListenable.addListener(_watchSession);
  }

  bool get _isAlone => _maglis.inSession && _maglis.participantCount <= 1;

  void onPaused() {
    _pausedAt = DateTime.now();
    _watchSession();
  }

  /// Also for a meeting that was still being joined when the app was minimized.
  void _watchSession() {
    if (_pausedAt == null) return;
    if (!_maglis.inSession) {
      _awayTimer?.cancel();
      _awayTimer = null;
      _hideReminder();
    } else if (_awayTimer == null &&
        defaultTargetPlatform == TargetPlatform.android) {
      // Debounced, so quick system sheets (share, permissions) change nothing.
      // Kept once done: swiped away, the reminder stays away.
      _awayTimer = Timer(const Duration(milliseconds: 1500), () {
        if (_pausedAt == null || !_maglis.inSession) return;
        _isReminding = true;
        unawaited(MaglisPlatform.showReminder(
          onLeave: () => unawaited(_maglis.leaveSession()),
        ));
        if (_maglis.isMicMuted) return;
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
      unawaited(MaglisPlatform.applyPreferredSpeaker());
    } else if (unmute ||
        (pausedAt != null &&
            now.difference(pausedAt) >= const Duration(seconds: 3))) {
      // Only after a real pause: this would glitch the audio on quick overlays.
      // None waits for another: the audio system does not always answer.
      if (unmute) unawaited(_maglis.setMicMuted(false));
      _maglis.retryConnections();
      unawaited(MaglisPlatform.initAudio());
    }
  }

  void _watchForOthers() {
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

  void _hideReminder() {
    if (!_isReminding) return;
    _isReminding = false;
    unawaited(MaglisPlatform.hideReminder());
  }

  /// Forgets the pause, e.g. because the meeting ended.
  void reset() {
    _hideReminder();
    _awayTimer?.cancel();
    _aloneTimer?.cancel();
    _awayTimer = _aloneTimer = null;
    _pausedAt = _aloneSince = null;
    _autoMuted = false;
  }

  void dispose() {
    reset();
    _maglis.sessionListenable.removeListener(_watchSession);
  }
}
