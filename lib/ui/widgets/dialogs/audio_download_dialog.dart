import 'package:flutter/material.dart';
import '../../../audio/quran_download_service.dart';
import '../../../core/app_state.dart';
import '../../../l10n/l10n.dart';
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
      () => _selected.contains(s) ? _selected.remove(s) : _selected.add(s),
    );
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

  String _mb(double value) =>
      context.l10n.megabytes(context.l10n.digits(value.toStringAsFixed(1)));

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _shellListenable,
      builder: (context, _) {
        final c = AppState.instance.colors;
        final l10n = context.l10n;
        return QuranDownloadService.instance.isDownloading.value
            ? _buildDownloading(c, l10n)
            : _buildSelection(c, l10n);
      },
    );
  }

  Widget _buildSelection(ThemeColors c, AppLocalizations l10n) {
    final double remaining = _totalRemainingMb;
    final bool canDownload = !_loading && _selected.isNotEmpty && remaining > 0;
    final String action = l10n.download;
    final double textScale = MediaQuery.textScalerOf(
      context,
    ).scale(1.0).clamp(1.0, 1.4);

    return AppDialog(
      pinned: true,
      title: l10n.downloadTitle,
      subtitle: l10n.downloadSubtitle,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          InkWell(
            onTap: _toggleAll,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
              child: Row(
                children: [
                  UiCheck(_selected.length == 114),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Text(
                      _selected.length == 114
                          ? l10n.deselectAll
                          : l10n.selectAll,
                      style: UiType.body(c.primary, size: 15.5),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    l10n.digits('${_selected.length} / 114'),
                    style: UiType.number(
                      c.textSecondary,
                      size: 13.5,
                      letterSpacing: 0,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const UiDivider(),
          Flexible(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 320),
              child: ListView.builder(
                padding: EdgeInsets.zero,
                itemCount: 114,
                itemExtent: 52.0 + (textScale - 1.0) * 16.0,
                itemBuilder: (context, i) => _buildSurahRow(i + 1, c, l10n),
              ),
            ),
          ),
          const UiDivider(),
        ],
      ),
      primaryAction: AppDialogActionItem(
        icon: Icons.download_rounded,
        label: _loading || _selected.isEmpty
            ? action
            : (remaining <= 0
                  ? l10n.downloadAllDone
                  : '$action · ${_mb(remaining)}'),
        onPressed: canDownload ? _start : null,
      ),
      secondaryAction: AppDialogActionItem(
        label: l10n.cancel,
        onPressed: () => Navigator.pop(context),
      ),
    );
  }

  Widget _buildSurahRow(int surah, ThemeColors c, AppLocalizations l10n) {
    final bool isDownloaded = _downloaded.contains(surah);
    return InkWell(
      onTap: () => _toggleSurah(surah),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24),
        child: Row(
          children: [
            UiCheck(_selected.contains(surah)),
            const SizedBox(width: 16),
            Expanded(
              child: Text(
                '${l10n.digits(surah)}. ${l10n.surahName(surah)}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: UiType.body(c.text, size: 15.5),
              ),
            ),
            const SizedBox(width: 8),
            if (isDownloaded)
              Icon(Icons.download_done_rounded, size: 20, color: c.green)
            else
              Text(
                _mb((QuranMetadata.getAyahCount(surah) * 95) / 1024),
                style: UiType.caption(c.muted, size: 13),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildDownloading(ThemeColors c, AppLocalizations l10n) {
    final srv = QuranDownloadService.instance;

    return ListenableBuilder(
      listenable: _progressListenable,
      builder: (context, _) {
        final double progress = srv.progress.value.clamp(0.0, 1.0);
        final bool isPaused = srv.isPaused.value;
        final Color accent = isPaused ? c.warning : c.primary;
        final L10nText message =
            srv.statusMessage.value ??
            (l) => isPaused ? l.downloadPaused : l.downloadStarting;
        final TextStyle small = UiType.caption(c.textSecondary, size: 13);

        final cancel = AppTextButton(
          label: l10n.cancel,
          isDestructive: true,
          onPressed: () {
            srv.cancelDownload();
            Navigator.pop(context);
          },
        );
        final pause = IconButton(
          style: IconButton.styleFrom(
            backgroundColor: accent.withValues(alpha: 0.12),
            fixedSize: const Size.square(52),
            shape: UiRadius.buttonShape,
          ),
          tooltip: isPaused
              ? l10n.resume
              : l10n.downloadPause,
          iconSize: 26,
          color: accent,
          onPressed: isPaused ? srv.resumeDownload : srv.pauseDownload,
          icon: Icon(
            isPaused ? Icons.play_arrow_rounded : Icons.pause_rounded,
          ),
        );
        final minimize = AppButton(
          label: l10n.downloadMinimize,
          onPressed: () {
            srv.setMinimized(true);
            Navigator.pop(context);
          },
        );

        return AppDialog(
          title: l10n.downloadRunning,
          content: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.baseline,
                  textBaseline: TextBaseline.alphabetic,
                  children: [
                    Expanded(
                      child: Text(
                        l10n.digits(l10n.percent((progress * 100).round())),
                        style: UiType.number(
                          accent,
                          size: 36,
                          letterSpacing: 0,
                        ),
                      ),
                    ),
                    Text(
                      '${l10n.digits(srv.downloadedMb.value.toStringAsFixed(1))} / ${_mb(srv.totalMb.value)}',
                      style: small,
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                LinearProgressIndicator(
                  value: progress,
                  minHeight: 8,
                  color: accent,
                  backgroundColor: accent.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(UiRadius.pill),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        l10n.digits(message(l10n)),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: small,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      l10n.digits(
                        l10n.downloadVerses(
                          srv.totalAyahs.value,
                          srv.completedAyahs.value,
                        ),
                      ),
                      style: small,
                    ),
                  ],
                ),
              ],
            ),
          ),
          customActions: DialogTokens.isTight(context)
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    minimize,
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(child: cancel),
                        const SizedBox(width: 8),
                        pause,
                      ],
                    ),
                  ],
                )
              : Row(
                  children: [
                    cancel,
                    const SizedBox(width: 8),
                    pause,
                    const SizedBox(width: 8),
                    Expanded(child: minimize),
                  ],
                ),
        );
      },
    );
  }
}
