import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';
import '../../../core/app_state.dart';
import '../../../core/platform_utils.dart';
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
    final app = AppState.instance;
    final isAr = app.isArabic;
    final c = app.colors;
    final isDark = app.isDarkMode;

    final title = isAr ? 'السماح بالميكروفون' : 'Allow microphone';
    final message = isAr
        ? (reason == PermissionReason.tracking
              ? 'يحتاج التطبيق إلى الميكروفون لتتبع تلاوتك. فعّل الإذن من إعدادات الجهاز.'
              : 'يحتاج التطبيق إلى الميكروفون للبحث الصوتي. فعّل الإذن من إعدادات الجهاز.')
        : (reason == PermissionReason.tracking
              ? 'Microphone access is needed to follow your recitation. Turn it on in device settings.'
              : 'Microphone access is needed for voice search. Turn it on in device settings.');

    final Color accent =
        reason == PermissionReason.tracking ? c.warning : c.info;

    return AppDialog(
      heroIcon: AppDialogHeroIcon(
        icon: Icons.mic_off_rounded,
        color: accent,
      ),
      title: title,
      subtitle: message,
      banner: AppDialogInfoBanner(
        icon: Icons.shield_outlined,
        accentColor: accent,
        text: isAr
            ? 'لا يُرسل صوتك إلى أي مكان — تتم التلاوة على جهازك.'
            : 'Your voice never leaves your device — recitation runs on-device.',
        textAlign: isAr ? TextAlign.right : TextAlign.left,
      ),
      primaryAction: PlatformCapabilities.isMobile
          ? AppDialogActionItem(
              label: isAr ? 'فتح الإعدادات' : 'Open settings',
              onPressed: () {
                Navigator.pop(context);
                openAppSettings();
              },
            )
          : AppDialogActionItem(
              label: isAr ? 'حسناً' : 'OK',
              onPressed: () => Navigator.pop(context),
            ),
      secondaryAction: PlatformCapabilities.isMobile
          ? AppDialogActionItem(
              label: isAr ? 'لاحقاً' : 'Not now',
              onPressed: () => Navigator.pop(context),
            )
          : null,
      content: Container(
        height: 4,
        margin: const EdgeInsets.symmetric(horizontal: 60),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(UiRadius.pill),
          gradient: LinearGradient(
            colors: [
              accent.withValues(alpha: 0.0),
              accent.withValues(alpha: isDark ? 0.55 : 0.35),
              accent.withValues(alpha: 0.0),
            ],
          ),
        ),
      ),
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
    final app = AppState.instance;
    final bool isAr = app.isArabic;
    final bool isDark = app.isDarkMode;
    final ThemeColors c = app.colors;
    final bool showLater = allowLater ?? !PlatformCapabilities.isWeb;

    return AppDialog(
      heroIcon: AppDialogHeroIcon(
        icon: Icons.graphic_eq_rounded,
        color: c.primary,
      ),
      title: isAr ? 'تنزيل نموذج التلاوة' : 'Download recitation model',
      subtitle: isAr
          ? 'نزّل حزمة التعرف الصوتي مرة واحدة لبدء متابعة التلاوة والتجويد.'
          : 'Download the on-device voice model once to follow your recitation and Tajweed.',
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _Bullet(
            icon: Icons.offline_bolt_rounded,
            text: isAr
                ? 'يعمل بدون اتصال بعد التنزيل'
                : 'Works offline after download',
            c: c,
            isDark: isDark,
          ),
          const SizedBox(height: 8),
          _Bullet(
            icon: Icons.lock_outline_rounded,
            text: isAr
                ? 'صوتك يبقى على جهازك'
                : 'Your voice stays on your device',
            c: c,
            isDark: isDark,
          ),
          const SizedBox(height: 8),
          _Bullet(
            icon: Icons.sd_storage_rounded,
            text: isAr
                ? 'حجم تقريبي ~50 ميجابايت'
                : 'Approx. ~50 MB storage',
            c: c,
            isDark: isDark,
          ),
        ],
      ),
      primaryAction: AppDialogActionItem(
        label: isAr ? 'تنزيل' : 'Download',
        onPressed: () => Navigator.pop(context, true),
      ),
      secondaryAction: showLater
          ? AppDialogActionItem(
              label: isAr ? 'لاحقاً' : 'Later',
              onPressed: () => Navigator.pop(context, false),
            )
          : null,
    );
  }
}

class _Bullet extends StatelessWidget {
  final IconData icon;
  final String text;
  final ThemeColors c;
  final bool isDark;

  const _Bullet({
    required this.icon,
    required this.text,
    required this.c,
    required this.isDark,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: isDark
            ? Colors.white.withValues(alpha: 0.04)
            : c.surfaceHigh.withValues(alpha: 0.65),
        borderRadius: BorderRadius.circular(UiRadius.sm),
      ),
      child: Row(
        children: [
          Icon(icon, size: 17, color: c.primary),
          const SizedBox(width: 9),
          Expanded(
            child: Text(
              text,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: UiType.caption(
                c.textSecondary,
                size: 12.5,
                weight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
