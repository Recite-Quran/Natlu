import 'package:flutter/material.dart';

import '../../../core/app_state.dart';
import '../../../l10n/l10n.dart';
import '../../design/ui_style.dart';
import 'dialog_base.dart';

/// Three short steps, opened from the "?" of the meeting sheet.
class MaglisExplanationDialog extends StatelessWidget {
  const MaglisExplanationDialog({super.key});

  @override
  Widget build(BuildContext context) {
    final c = AppState.instance.colors;
    final l10n = context.l10n;
    final steps = [
      (
        l10n.hintStartOrJoinTitle,
        l10n.meetingGuideStartBody,
      ),
      (
        l10n.hintInRoomTitle,
        l10n.meetingGuideShareBody,
      ),
      (
        l10n.meetingGuideHideTitle,
        l10n.meetingGuideHideBody,
      ),
    ];

    return AppDialog(
      title: l10n.dockMeetingTooltip,
      content: Column(
        children: [
          for (final (i, (title, body)) in steps.indexed)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  UiNumber(
                    l10n.digits(i + 1),
                    filled: true,
                    size: 38,
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(title, style: UiType.display(c.text, size: 15.5)),
                        const SizedBox(height: 2),
                        Text(
                          body,
                          style: UiType.body(c.textSecondary, size: 14),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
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
