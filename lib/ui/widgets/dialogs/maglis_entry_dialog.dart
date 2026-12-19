import 'package:flutter/material.dart';

import '../../meeting_screen.dart';

/// Entry point for the Quran Meeting experience.
///
/// The meeting is one bottom sheet over the Mushaf: the same 65%-tall sheet
/// hosts the lobby and the live room, and it only ever minimises — never
/// ends — the meeting when dismissed.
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
