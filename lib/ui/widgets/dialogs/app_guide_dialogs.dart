import 'package:flutter/material.dart';

import '../../../core/app_state.dart';
import '../../../l10n/l10n.dart';
import '../../design/ui_style.dart';
import '../meeting_guide.dart';
import 'dialog_base.dart';

/// What a meeting is and how to hold one, opened from the meeting sheet.
class MaglisExplanationDialog extends StatelessWidget {
  const MaglisExplanationDialog({super.key});

  @override
  Widget build(BuildContext context) {
    final app = AppState.instance;
    final c = app.colors;
    final l10n = context.l10n;
    // On a small screen the steps matter more than the picture.
    final bool hasRoom =
        MediaQuery.sizeOf(context).height /
            MediaQuery.textScalerOf(context).scale(1) >
        680;

    return AppDialog(
      title: l10n.dockMeetingTooltip,
      subtitle: l10n.introMeetingBody,
      content: Column(
        children: [
          if (hasRoom)
            Container(
              height: 160,
              width: double.infinity,
              margin: const EdgeInsets.fromLTRB(20, 0, 20, 16),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(UiRadius.lg),
                gradient: UiGradient.page(
                  c,
                  app.isDarkMode,
                  c.primary,
                  c.indigo,
                ),
              ),
              child: FittedBox(
                child: MediaQuery.withNoTextScaling(child: const MeetingDemo()),
              ),
            ),
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 24),
            child: MeetingSteps(),
          ),
        ],
      ),
      primaryAction: AppDialogActionItem(
        label: l10n.gotIt,
        onPressed: () => Navigator.of(context).pop(),
      ),
    );
  }
}
