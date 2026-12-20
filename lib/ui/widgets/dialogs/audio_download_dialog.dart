import 'package:flutter/material.dart';
import '../../../audio/quran_download_service.dart';
import '../../../core/app_state.dart';
import '../../design/ui_style.dart';
import 'dialog_base.dart';

class AudioDownloadDialog extends StatefulWidget {
  const AudioDownloadDialog({super.key});

  static Future<void> show(BuildContext context) {
    QuranDownloadService.instance.setMinimized(false);
    return showDialog<void>(
      context: context,
      barrierColor: DialogTokens.barrierColor,
      builder: (_) => const AudioDownloadDialog(),
    );
  }

  @override
  State<AudioDownloadDialog> createState() => _AudioDownloadDialogState();
}

class _AudioDownloadDialogState extends State<AudioDownloadDialog> {
  final Set<int> _selected = {for (int i = 1; i <= 114; i++) i};
  Set<int> _downloaded = {};
  Map<int, double> _remainingMap = {};
  bool _loading = true;

  late final Listenable _shellListenable = Listenable.merge([
    AppState.instance.themeAndLanguageListenable,
    QuranDownloadService.instance.isDownloading,
  ]);

  late final Listenable _progressListenable = Listenable.merge([
    QuranDownloadService.instance.progress,
    QuranDownloadService.instance.isPaused,
    QuranDownloadService.instance.statusMessage,
    QuranDownloadService.instance.downloadedMb,
    QuranDownloadService.instance.totalMb,
    QuranDownloadService.instance.completedAyahs,
    QuranDownloadService.instance.totalAyahs,
  ]);

  @override
  void initState() {
    super.initState();
    _loadStatus();
    QuranDownloadService.instance.isDownloading.addListener(_onStateChange);
  }

  @override
  void dispose() {
    QuranDownloadService.instance.isDownloading.removeListener(_onStateChange);
    super.dispose();
  }

  void _onStateChange() {
    if (!QuranDownloadService.instance.isDownloading.value && mounted) {
      _loadStatus();
    }
  }

  Future<void> _loadStatus() async {
    final status = await QuranDownloadService.getCachedStatus();
    if (mounted) {
      setState(() {
        _downloaded = status.downloadedSurahs;
        _remainingMap = status.remainingMb;
        _loading = false;
      });
    }
  }

  double get _totalRemainingMb =>
      _selected.fold(0.0, (sum, s) => sum + (_remainingMap[s] ?? 0.0));

  void _toggleSurah(int s) {
    setState(
        () => _selected.contains(s) ? _selected.remove(s) : _selected.add(s));
  }

  void _toggleAll() {
    setState(() {
      _selected.length == 114
          ? _selected.clear()
          : _selected.addAll([for (int i = 1; i <= 114; i++) i]);
    });
  }

  void _start() {
    final list = _selected.toList()..sort();
    QuranDownloadService.instance.startDownload(surahs: list);
  }

  @override
  Widget build(BuildContext context) {
    final app = AppState.instance;

    return ListenableBuilder(
      listenable: _shellListenable,
      builder: (context, _) {
        final c = app.colors;
        final isAr = app.isArabic;
        final isDark = app.isDarkMode;
        final isDownloading = QuranDownloadService.instance.isDownloading.value;

        return Directionality(
          textDirection: isAr ? TextDirection.rtl : TextDirection.ltr,
          child: AppDialog(
            maxWidth: 390,
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 18),
            heroIcon: AppDialogHeroIcon(
              icon: isDownloading
                  ? Icons.downloading_rounded
                  : Icons.headphones_rounded,
              color: c.primary,
              iconSize: 26,
              padding: 13,
            ),
            title: isDownloading
                ? (isAr ? 'جاري التنزيل' : 'Downloading')
                : (isAr ? 'تنزيل التلاوة' : 'Download recitations'),
            subtitle: isDownloading
                ? null
                : (isAr
                    ? 'اختر السور التي تريد سماعها بدون اتصال'
                    : 'Pick the surahs you want to listen to offline'),
            content: AnimatedSwitcher(
              duration: UiMotion.normal,
              switchInCurve: UiMotion.curve,
              switchOutCurve: Curves.easeIn,
              child: isDownloading
                  ? _buildDownloading(c, isAr, isDark)
                  : _buildSelection(context, c, isAr, isDark),
            ),
          ),
        );
      },
    );
  }

  Widget _buildSelection(
    BuildContext context,
    ThemeColors c,
    bool isAr,
    bool isDark,
  ) {
    final allSelected = _selected.length == 114;
    final someSelected = _selected.isNotEmpty;
    final remainingMb = _totalRemainingMb;
    final canDownload = someSelected && remainingMb > 0;
    final tableHeight =
        (MediaQuery.sizeOf(context).height * 0.34).clamp(180.0, 250.0);
    final double textScale =
        MediaQuery.textScalerOf(context).scale(1.0).clamp(1.0, 1.4);
    final double rowExtent = 48.0 + (textScale - 1.0) * 16.0;

    return Column(
      key: const ValueKey('download_selection'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 4),
        Row(
          children: [
            Expanded(
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: AppScaleButton(
                  onTap: _toggleAll,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 7,
                    ),
                    decoration: BoxDecoration(
                      color: someSelected
                          ? c.primary.withValues(alpha: isDark ? 0.16 : 0.09)
                          : (isDark
                              ? Colors.white.withValues(alpha: 0.05)
                              : c.surfaceHigh),
                      borderRadius: BorderRadius.circular(UiRadius.pill),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          allSelected
                              ? Icons.check_circle_rounded
                              : (someSelected
                                  ? Icons.remove_circle_outline_rounded
                                  : Icons.radio_button_unchecked_rounded),
                          size: 17,
                          color: someSelected ? c.primary : c.muted,
                        ),
                        const SizedBox(width: 6),
                        Flexible(
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: AlignmentDirectional.centerStart,
                            child: Text(
                              allSelected
                                  ? (isAr ? 'إلغاء تحديد الكل' : 'Deselect All')
                                  : (isAr ? 'تحديد الكل' : 'Select All'),
                              maxLines: 1,
                              style: UiType.chip(
                                someSelected ? c.primary : c.text,
                                size: 12,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Text(
              isAr
                  ? '${QuranTypography.toArabicDigits(_selected.length)} / ١١٤'
                  : '${_selected.length} / 114',
              maxLines: 1,
              style: UiType.number(c.muted, size: 12, letterSpacing: 0.3),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Container(
          height: tableHeight,
          decoration: BoxDecoration(
            color: isDark
                ? Colors.white.withValues(alpha: 0.03)
                : c.surfaceHigh.withValues(alpha: 0.55),
            borderRadius: BorderRadius.circular(UiRadius.md),
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(UiRadius.md),
            child: ListView.builder(
              physics: const BouncingScrollPhysics(),
              addAutomaticKeepAlives: false,
              itemCount: 114,
              itemExtent: rowExtent,
              itemBuilder: (context, idx) {
                final s = idx + 1;
                final isSel = _selected.contains(s);
                final isDown = _downloaded.contains(s);
                final name = isAr
                    ? QuranMetadata.getSurahNameArabic(s)
                    : QuranMetadata.getSurahNameEnglish(s);
                final sizeMb = ((QuranMetadata.getAyahCount(s) * 95) / 1024)
                    .toStringAsFixed(1);

                return Material(
                  color: isSel
                      ? c.primary.withValues(alpha: isDark ? 0.08 : 0.05)
                      : Colors.transparent,
                  child: InkWell(
                    onTap: () => _toggleSurah(s),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      decoration: BoxDecoration(
                        border: idx < 113
                            ? Border(
                                bottom: BorderSide(
                                  color: isDark
                                      ? Colors.white.withValues(alpha: 0.05)
                                      : c.border.withValues(alpha: 0.45),
                                  width: 0.7,
                                ),
                              )
                            : null,
                      ),
                      child: Row(
                        children: [
                          AnimatedContainer(
                            duration: UiMotion.fast,
                            width: 21,
                            height: 21,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: isSel ? c.primary : Colors.transparent,
                              border: Border.all(
                                color: isSel
                                    ? c.primary
                                    : c.muted.withValues(alpha: 0.45),
                                width: 1.6,
                              ),
                            ),
                            alignment: Alignment.center,
                            child: AnimatedScale(
                              duration: UiMotion.fast,
                              scale: isSel ? 1 : 0,
                              curve: Curves.easeOutBack,
                              child: Icon(
                                Icons.check_rounded,
                                size: 13,
                                color: c.onPrimary,
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Container(
                            width: 26,
                            height: 26,
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: isSel
                                  ? c.primary
                                      .withValues(alpha: isDark ? 0.18 : 0.10)
                                  : (isDark
                                      ? Colors.white.withValues(alpha: 0.05)
                                      : c.surface),
                              shape: BoxShape.circle,
                            ),
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text(
                                isAr ? QuranTypography.toArabicDigits(s) : '$s',
                                style: UiType.number(
                                  isSel ? c.primary : c.muted,
                                  size: 10.5,
                                  letterSpacing: 0,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            flex: 2,
                            child: Text(
                              name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: UiType.rowTitle(
                                isSel ? c.text : c.textSecondary,
                                isAr: isAr,
                              ).copyWith(fontSize: 14),
                            ),
                          ),
                          if (isDown)
                            Padding(
                              padding: const EdgeInsetsDirectional.only(start: 6),
                              child: Icon(
                                Icons.check_rounded,
                                size: 14,
                                color: c.green,
                              ),
                            ),
                          Flexible(
                            child: Padding(
                              padding: const EdgeInsetsDirectional.only(start: 8),
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text(
                                  isAr
                                      ? '${QuranTypography.toArabicDigits(sizeMb)} م.ب'
                                      : '$sizeMb MB',
                                  maxLines: 1,
                                  style: UiType.chip(
                                    isDown ? c.green : c.muted,
                                    size: 11.5,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 11),
          decoration: BoxDecoration(
            color: isDark
                ? Colors.white.withValues(alpha: 0.045)
                : c.surfaceHigh.withValues(alpha: 0.75),
            borderRadius: BorderRadius.circular(UiRadius.md),
          ),
          child: Row(
            children: [
              Icon(Icons.sd_storage_rounded, size: 18, color: c.primary),
              const SizedBox(width: 9),
              Expanded(
                child: Text(
                  isAr ? 'حجم التنزيل' : 'Download size',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: UiType.body(c.textSecondary, size: 13),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                _loading
                    ? '...'
                    : (_selected.isEmpty
                        ? (isAr ? '٠ م.ب' : '0 MB')
                        : (remainingMb <= 0
                            ? (isAr ? 'محمّلة' : 'Downloaded')
                            : (isAr
                                ? '${QuranTypography.toArabicDigits(remainingMb.toStringAsFixed(1))} م.ب'
                                : '${remainingMb.toStringAsFixed(1)} MB'))),
                maxLines: 1,
                style: UiType.number(
                  remainingMb > 0 ? c.primary : c.green,
                  size: 13,
                  letterSpacing: 0,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        Row(
          children: [
            Expanded(
              child: TextButton(
                onPressed: () => Navigator.pop(context),
                style: TextButton.styleFrom(
                  minimumSize: const Size(0, 48),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(UiRadius.button),
                  ),
                ),
                child: Text(
                  isAr ? 'إلغاء' : 'Cancel',
                  maxLines: 1,
                  style: UiType.button(c.textSecondary, size: 14.5),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              flex: 2,
              child: FilledButton(
                onPressed: canDownload ? _start : null,
                style: FilledButton.styleFrom(
                  backgroundColor: c.primary,
                  foregroundColor: c.onPrimary,
                  disabledBackgroundColor: c.primary.withValues(alpha: 0.35),
                  disabledForegroundColor: c.onPrimary.withValues(alpha: 0.8),
                  elevation: 0,
                  minimumSize: const Size(0, 48),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(UiRadius.button),
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.download_rounded, size: 19, color: c.onPrimary),
                    const SizedBox(width: 6),
                    Flexible(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: AlignmentDirectional.centerStart,
                        child: Text(
                          isAr ? 'تنزيل' : 'Download',
                          maxLines: 1,
                          style: UiType.button(c.onPrimary, size: 14.5),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildDownloading(ThemeColors c, bool isAr, bool isDark) {
    final srv = QuranDownloadService.instance;
    return ListenableBuilder(
      key: const ValueKey('download_progress'),
      listenable: _progressListenable,
      builder: (context, _) {
        final progress = srv.progress.value.clamp(0.0, 1.0);
        final isPaused = srv.isPaused.value;
        final percent = (progress * 100).toStringAsFixed(0);
        final msg = srv.statusMessage.value;
        final accent = isPaused ? c.warning : c.primary;

        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 12),
        Center(
          child: SizedBox(
            width: 116,
            height: 116,
            child: Stack(
              alignment: Alignment.center,
              children: [
                SizedBox.expand(
                  child: CircularProgressIndicator(
                    value: progress,
                    strokeWidth: 7,
                    strokeCap: StrokeCap.round,
                    backgroundColor: isDark
                        ? Colors.white.withValues(alpha: 0.08)
                        : c.border.withValues(alpha: 0.55),
                    valueColor: AlwaysStoppedAnimation<Color>(accent),
                  ),
                ),
                Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      isAr
                          ? '${QuranTypography.toArabicDigits(percent)}٪'
                          : '$percent%',
                      style: UiType.number(c.text, size: 24, letterSpacing: 0),
                    ),
                    const SizedBox(height: 4),
                    Icon(
                      isPaused
                          ? Icons.pause_rounded
                          : Icons.downloading_rounded,
                      color: accent,
                      size: 18,
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 14),
        Center(
          child: Text(
            isAr
                ? '${QuranTypography.toArabicDigits(srv.downloadedMb.value.toStringAsFixed(1))} / ${QuranTypography.toArabicDigits(srv.totalMb.value.toStringAsFixed(1))} م.ب'
                : '${srv.downloadedMb.value.toStringAsFixed(1)} / ${srv.totalMb.value.toStringAsFixed(1)} MB',
            style: UiType.number(c.textSecondary, size: 13, letterSpacing: 0.2),
          ),
        ),
        const SizedBox(height: 10),
        ClipRRect(
          borderRadius: BorderRadius.circular(UiRadius.hair),
          child: LinearProgressIndicator(
            minHeight: 5,
            value: progress,
            backgroundColor: c.border.withValues(alpha: isDark ? 0.35 : 0.6),
            valueColor: AlwaysStoppedAnimation<Color>(accent),
          ),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: Text(
                msg.isNotEmpty
                    ? msg
                    : (isPaused
                        ? (isAr ? 'التنزيل متوقف مؤقتاً' : 'Download paused')
                        : (isAr ? 'جاري التنزيل...' : 'Downloading...')),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: UiType.caption(c.textSecondary, size: 12),
              ),
            ),
            const SizedBox(width: 8),
            Text(
              isAr
                  ? '${QuranTypography.toArabicDigits(srv.completedAyahs.value)} / ${QuranTypography.toArabicDigits(srv.totalAyahs.value)} آية'
                  : '${srv.completedAyahs.value} / ${srv.totalAyahs.value} ayahs',
              style: UiType.chip(c.muted, size: 11),
            ),
          ],
        ),
        const SizedBox(height: 16),
        Row(
          children: [
            Expanded(
              child: TextButton(
                onPressed: () {
                  srv.cancelDownload();
                  Navigator.pop(context);
                },
                style: TextButton.styleFrom(
                  minimumSize: const Size(0, 48),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(UiRadius.button),
                  ),
                ),
                child: Text(
                  isAr ? 'إلغاء' : 'Cancel',
                  maxLines: 1,
                  style: UiType.button(c.red, size: 13.5),
                ),
              ),
            ),
            const SizedBox(width: 6),
            Tooltip(
              message: isPaused
                  ? (isAr ? 'استئناف' : 'Resume')
                  : (isAr ? 'إيقاف مؤقت' : 'Pause'),
              child: AppScaleButton(
                onTap: () {
                  isPaused ? srv.resumeDownload() : srv.pauseDownload();
                },
                child: Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: accent.withValues(alpha: isDark ? 0.18 : 0.11),
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    isPaused ? Icons.play_arrow_rounded : Icons.pause_rounded,
                    color: accent,
                    size: 22,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              flex: 2,
              child: FilledButton(
                onPressed: () {
                  srv.setMinimized(true);
                  Navigator.pop(context);
                },
                style: FilledButton.styleFrom(
                  backgroundColor: c.primary,
                  foregroundColor: c.onPrimary,
                  elevation: 0,
                  minimumSize: const Size(0, 48),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(UiRadius.button),
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.picture_in_picture_alt_rounded,
                      size: 17,
                      color: c.onPrimary,
                    ),
                    const SizedBox(width: 6),
                    Flexible(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: AlignmentDirectional.centerStart,
                        child: Text(
                          isAr ? 'تصغير' : 'Minimize',
                          maxLines: 1,
                          style: UiType.button(c.onPrimary, size: 13.5),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ],
    );
      },
    );
  }
}
