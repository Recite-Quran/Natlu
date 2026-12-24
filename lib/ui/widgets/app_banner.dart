import 'package:flutter/material.dart';

import '../../core/app_state.dart';
import '../../l10n/l10n.dart';
import '../design/ui_style.dart';

/// The short note that tells what just happened. A tap puts it away.
class AppBannerCard extends StatelessWidget {
  final AppBannerInfo banner;

  const AppBannerCard({super.key, required this.banner});

  @override
  Widget build(BuildContext context) {
    final app = AppState.instance;
    final c = app.colors;
    final isDark = app.isDarkMode;
    final Color iconColor = switch (banner) {
      AppBannerInfo(isWarning: true) when isDark => c.gold,
      AppBannerInfo(:final customColor?) => customColor(c, isDark),
      AppBannerInfo(isWarning: true) => c.warning,
      _ => c.primary,
    };

    return Center(
      heightFactor: 1,
      child: GestureDetector(
        onTap: app.dismissBanner,
        child: Container(
          constraints: const BoxConstraints(maxWidth: 460),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
          decoration: UiFill.note(c, isDark),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: iconColor.withValues(alpha: 0.13),
                  shape: BoxShape.circle,
                ),
                child: Icon(banner.icon, color: iconColor, size: 19),
              ),
              const SizedBox(width: 11),
              Flexible(
                child: Text(
                  banner.message(context.l10n),
                  style: UiType.body(c.text, size: 13.5, height: 1.4),
                ),
              ),
              const SizedBox(width: 6),
            ],
          ),
        ),
      ),
    );
  }
}

/// Shows the banner on top of an open sheet, which hides the one on the page.
class BannerAboveSheet extends StatelessWidget {
  final Widget sheet;

  const BannerAboveSheet({super.key, required this.sheet});

  @override
  Widget build(BuildContext context) {
    final app = AppState.instance;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        ValueListenableBuilder<AppBannerInfo?>(
          valueListenable: app.bannerNotifier,
          builder: (context, banner, _) => AnimatedSwitcher(
            duration: UiMotion.normal,
            child: banner == null
                ? const SizedBox.shrink()
                : Directionality(
                    key: ValueKey(banner.id),
                    textDirection: app.lang.direction,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                      child: AppBannerCard(banner: banner),
                    ),
                  ),
          ),
        ),
        Flexible(child: sheet),
      ],
    );
  }
}
