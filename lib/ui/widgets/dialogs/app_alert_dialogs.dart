import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';
import '../../../core/platform_utils.dart';
import '../../../l10n/l10n.dart';
import '../../design/ui_style.dart';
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
/// "Later" first says what the model is better at; only a second no closes it.
class ModelDownloadDialog extends StatefulWidget {
  /// Whether to show the "Later" button (defaults to `!PlatformCapabilities.isWeb`,
  /// omitted on Web where there is no bundled offline fallback model).
  final bool? allowLater;

  const ModelDownloadDialog({super.key, this.allowLater});

  @override
  State<ModelDownloadDialog> createState() => _ModelDownloadDialogState();
}

class _ModelDownloadDialogState extends State<ModelDownloadDialog> {
  bool _saidLater = false;

  void _later() {
    if (_saidLater) {
      Navigator.pop(context, false);
    } else {
      setState(() => _saidLater = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final c = context.colors;
    final bool showLater = widget.allowLater ?? !PlatformCapabilities.isWeb;

    return PopScope(
      canPop: !showLater,
      // The back button of the phone is a "Later" too.
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _later();
      },
      child: AppDialog(
        icon: _saidLater ? Icons.auto_awesome_rounded : Icons.download_rounded,
        title: _saidLater ? l10n.modelWhyTitle : l10n.modelDownloadTitle,
        subtitle: _saidLater ? l10n.modelWhyBody : l10n.modelDownloadBody,
        content: _saidLater
            ? Padding(
                padding: const EdgeInsets.symmetric(horizontal: 24),
                child: Column(
                  children: [
                    for (final reason in [
                      l10n.modelWhyRecognition,
                      l10n.modelWhyDictation,
                      l10n.modelWhyTajweed,
                    ])
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 5),
                        child: Row(
                          children: [
                            Icon(
                              Icons.check_circle_rounded,
                              size: 20,
                              color: c.primary,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(reason, style: UiType.rowTitle(c.text)),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              )
            : null,
        customActions: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AppButton(
              label: l10n.download,
              onPressed: () => Navigator.pop(context, true),
            ),
            if (showLater) ...[
              const SizedBox(height: 10),
              // Small on purpose: the download is what the app is made for.
              Center(
                child: TextButton(
                  onPressed: _later,
                  style: TextButton.styleFrom(
                    foregroundColor: c.muted,
                    minimumSize: const Size(0, 32),
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: Text(
                    _saidLater ? l10n.modelContinueWithout : l10n.later,
                    style: UiType.caption(c.muted, size: 12.5),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
