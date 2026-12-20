import 'package:flutter/material.dart';

import '../../meeting_screen.dart';

/// Entry point for the Quran Meeting experience.
///
/// The meeting is one bottom sheet over the Mushaf: the same sheet hosts
/// the entry lobby and the live session, and dismissing it only minimizes
/// — never ends — an active meeting.
///
/// Kept as a thin facade so deep links and existing callers keep working.
abstract final class MaglisEntryDialog {
  static Future<void> show(
    BuildContext context, {
    int initialTab = 1,
    String? initialCode,
  }) {
    return MeetingScreen.open(context, initialCode: initialCode);
  }
}
