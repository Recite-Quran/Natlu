import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';
import '../../../core/platform_utils.dart';
import '../../../l10n/l10n.dart';
import 'dialog_base.dart';

// ══════════════════════════════════════════════════════════════════════════════
// 1. PERMISSION REASON & PROMPT DIALOG
// ══════════════════════════════════════════════════════════════════════════════

enum PermissionReason { tracking, voiceSearch }

/// Dialog prompting user to grant microphone permissions.
class PermissionDialog extends StatelessWidget {
  final PermissionReason reason;

  const PermissionDialog({super.key, required this.reason});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;

    return AppDialog(
      icon: Icons.mic_off_rounded,
      title: l10n.micOffTitle,
      subtitle: switch (reason) {
        PermissionReason.tracking => l10n.micOffForReciting,
        PermissionReason.voiceSearch => l10n.micOffForSearch,
      },
      primaryAction: PlatformCapabilities.isMobile
          ? AppDialogActionItem(
              label: l10n.openSettings,
              onPressed: () {
                Navigator.pop(context);
                openAppSettings();
              },
            )
          : AppDialogActionItem(
              label: l10n.ok,
              onPressed: () => Navigator.pop(context),
            ),
      secondaryAction: PlatformCapabilities.isMobile
          ? AppDialogActionItem(
              label: l10n.notNow,
              onPressed: () => Navigator.pop(context),
            )
          : null,
    );
  }
}

// ══════════════════════════════════════════════════════════════════════════════
// 2. MODEL DOWNLOAD PROMPT DIALOG
// ══════════════════════════════════════════════════════════════════════════════

/// Dialog asking the user before downloading the on-device speech model.
class ModelDownloadDialog extends StatelessWidget {
  /// Whether to show the "Later" button (defaults to `!PlatformCapabilities.isWeb`,
  /// omitted on Web where there is no bundled offline fallback model).
  final bool? allowLater;

  const ModelDownloadDialog({super.key, this.allowLater});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final bool showLater = allowLater ?? !PlatformCapabilities.isWeb;

    return AppDialog(
      icon: Icons.download_rounded,
      title: l10n.modelDownloadTitle,
      subtitle: l10n.modelDownloadBody,
      primaryAction: AppDialogActionItem(
        label: l10n.download,
        onPressed: () => Navigator.pop(context, true),
      ),
      secondaryAction: showLater
          ? AppDialogActionItem(
              label: l10n.later,
              onPressed: () => Navigator.pop(context, false),
            )
          : null,
    );
  }
}
