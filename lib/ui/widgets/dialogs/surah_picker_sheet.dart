import 'dart:async';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../../core/app_state.dart';
import '../../../core/surah_names.dart';
import '../../../l10n/l10n.dart';
import '../../../mushaf/mushaf_provider.dart';
import '../../design/ui_style.dart';
import '../../feature_hints.dart';
import 'dialog_base.dart';
import 'hifz_plan_sheet.dart';

class SurahListTile extends StatelessWidget {
  final int surahNumber;
  final bool isSelected;
  final bool isLast;
  final VoidCallback onTap;
  final ThemeColors colors;
  final double height;

  const SurahListTile({
    super.key,
    required this.surahNumber,
    required this.isSelected,
    this.isLast = false,
    required this.onTap,
    required this.colors,
    this.height = 67.0,
  });

  @override
  Widget build(BuildContext context) {
    final c = colors;
    final l10n = context.l10n;
    final bool isRtl = l10n.language.isRtl;
    final int ayahs = QuranMetadata.getAyahCount(surahNumber);
    final int? page = MushafProvider.instance.getPageForAyah(surahNumber, 1);
    // Those who read the Arabic name look for the page; others for that name.
    final String end = !isRtl
        ? SurahNames.arabic(surahNumber)
        : page == null
        ? ''
        : l10n.digits(l10n.pageNumber(page));

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: SizedBox(
          height: height,
          child: Column(
            children: [
              Expanded(
                child: Container(
                  margin: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 3,
                  ),
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  decoration: BoxDecoration(
                    color: isSelected
                        ? c.primary.withValues(alpha: 0.10)
                        : null,
                    borderRadius: BorderRadius.circular(UiRadius.md),
                  ),
                  child: Row(
                    children: [
                      UiNumber(l10n.digits(surahNumber), filled: isSelected),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              l10n.surahName(surahNumber),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: UiType.title(
                                isSelected ? c.primary : c.text,
                                size: 16.5,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              l10n.digits(l10n.versesCount(ayahs)),
                              maxLines: 1,
                              style: UiType.caption(
                                c.textSecondary,
                                size: 12.5,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 12),
                      Text(
                        end,
                        maxLines: 1,
                        style: UiType.body(
                          c.textSecondary,
                          size: isRtl ? 13 : 15,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              if (!isLast && !isSelected)
                const UiDivider(indent: 72, endIndent: 18),
            ],
          ),
        ),
      ),
    );
  }
}

class SurahBrowser extends StatefulWidget {
  final int current;
  final void Function(int surah) onPick;
  final bool showLayoutToggle;
  final VoidCallback? onVoiceSearchToggle;
  final int initialScrollIndex;

  const SurahBrowser({
    super.key,
    required this.current,
    required this.onPick,
    this.showLayoutToggle = true,
    this.onVoiceSearchToggle,
    this.initialScrollIndex = 0,
  });

  @override
  State<SurahBrowser> createState() => _SurahBrowserState();
}

class _SurahBrowserState extends State<SurahBrowser> {
  static const double _baseItemExtent = 67.0;

  static final List<int> _allIndices = List<int>.generate(
    114,
    (i) => i,
    growable: false,
  );

  /// The names ready to compare: Arabic without marks, English in lower case.
  static final List<(String, String)> _searchNames = [
    for (int surah = 1; surah <= 114; surah++)
      (
        _normalizeArabicFast(SurahNames.arabic(surah)),
        SurahNames.english(surah).toLowerCase(),
      ),
  ];

  final ValueNotifier<String> _queryNotifier = ValueNotifier('');
  final TextEditingController _searchCtrl = TextEditingController();
  late final ScrollController _scrollCtrl;
  late final Listenable _listenable = Listenable.merge([
    AppState.instance.themeAndLanguageListenable,
    AppState.instance.mushafModeNotifier,
  ]);

  @override
  void initState() {
    super.initState();
    final int targetIdx = widget.initialScrollIndex.clamp(0, 113);
    final double initialOffset = (targetIdx > 0
        ? (targetIdx - 1) * _baseItemExtent
        : 0.0);
    _scrollCtrl = ScrollController(initialScrollOffset: initialOffset);
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    _queryNotifier.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  void _onQueryChanged(String value) {
    _queryNotifier.value = value;
    if (_scrollCtrl.hasClients && _scrollCtrl.offset > 0) {
      _scrollCtrl.jumpTo(0.0);
    }
  }

  List<int> _filteredIndices(String trimmedQuery) {
    final normQuery = _normalizeArabicFast(trimmedQuery);
    final lowerQuery = trimmedQuery.toLowerCase();
    final number = QuranTypography.toWesternDigits(trimmedQuery);
    final filtered = <int>[];
    for (int i = 0; i < _searchNames.length; i++) {
      final sNum = i + 1;
      final (arabic, english) = _searchNames[i];
      if (arabic.contains(normQuery) ||
          english.contains(lowerQuery) ||
          '$sNum'.contains(number)) {
        filtered.add(i);
      }
    }
    return filtered;
  }

  static String _normalizeArabicFast(String text) {
    final sb = StringBuffer();
    for (int i = 0; i < text.length; i++) {
      final code = text.codeUnitAt(i);
      if ((code >= 0x064B && code <= 0x065F) || code == 0x0670) {
        continue;
      }
      switch (code) {
        case 0x0622:
        case 0x0623:
        case 0x0625:
        case 0x0671:
          sb.write('ا');
          break;
        case 0x0629:
        case 0x06BE: // ھ ہ ۃ of Urdu
        case 0x06C1:
        case 0x06C3:
          sb.write('ه');
          break;
        case 0x0649:
        case 0x06CC: // ی of Persian and Urdu
          sb.write('ي');
          break;
        case 0x06A9: // ک of Persian and Urdu
          sb.write('ك');
          break;
        default:
          sb.writeCharCode(code);
      }
    }
    return sb.toString();
  }

  @override
  Widget build(BuildContext context) {
    return HintPointerHost(
      child: ListenableBuilder(
        listenable: _listenable,
        builder: (context, _) => _buildBody(context),
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
    final app = AppState.instance;
    final c = app.colors;
    final l10n = context.l10n;
    final isDark = app.isDarkMode;
    final double textScale = MediaQuery.textScalerOf(
      context,
    ).scale(1.0).clamp(1.0, 1.5);
    final bool isTight = DialogTokens.isTight(context);
    final double rowExtent = _baseItemExtent + (textScale - 1.0) * 26.0;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.showLayoutToggle)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
            child: AppSegmentedPillSelector(
              icons: const [
                Icons.format_list_bulleted_rounded,
                Icons.auto_stories_rounded,
              ],
              labels: [l10n.surahListView, l10n.surahMushafView],
              selected: app.isMushafMode ? 1 : 0,
              c: c,
              height: 30,
              onSelected: (i) {
                final enableMushaf = (i == 1);
                if (app.isMushafMode != enableMushaf) {
                  unawaited(
                    FeatureHints.instance.used(FeatureHint.readingView),
                  );
                  app.setMushafMode(enableMushaf);
                  setState(() {});
                }
              },
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
          child: Row(
            children: [
              Expanded(
                child: Container(
                  height: 40,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  decoration: BoxDecoration(
                    color: UiFill.card(c, isDark),
                    borderRadius: BorderRadius.circular(UiRadius.button),
                    border: Border.all(color: UiFill.line(c, isDark)),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.search_rounded, color: c.muted, size: 18),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: _searchCtrl,
                          onChanged: _onQueryChanged,
                          style: UiType.body(
                            c.text,
                            size: 13,
                            weight: FontWeight.w500,
                          ),
                          cursorColor: c.primary,
                          decoration: InputDecoration(
                            hintText: l10n.surahSearchHint,
                            hintStyle: UiType.body(c.textSecondary, size: 13),
                            border: InputBorder.none,
                            enabledBorder: InputBorder.none,
                            focusedBorder: InputBorder.none,
                            filled: false,
                            isDense: true,
                            contentPadding: const EdgeInsets.symmetric(
                              vertical: 8,
                            ),
                          ),
                        ),
                      ),
                      ValueListenableBuilder<String>(
                        valueListenable: _queryNotifier,
                        builder: (_, q, _) => q.isNotEmpty
                            ? IconButton(
                                visualDensity: VisualDensity.compact,
                                padding: EdgeInsets.zero,
                                constraints: const BoxConstraints(
                                  minWidth: 30,
                                  minHeight: 30,
                                ),
                                icon: const Icon(Icons.close_rounded, size: 17),
                                color: c.textSecondary,
                                onPressed: () {
                                  _searchCtrl.clear();
                                  _onQueryChanged('');
                                },
                              )
                            : const SizedBox.shrink(),
                      ),
                    ],
                  ),
                ),
              ),
              if (widget.onVoiceSearchToggle != null) ...[
                const SizedBox(width: 8),
                AppScaleButton(
                  onTap: () {
                    unawaited(
                      FeatureHints.instance.used(FeatureHint.voiceSearch),
                    );
                    unawaited(
                      FeatureHints.instance.used(FeatureHint.searchBySpeaking),
                    );
                    widget.onVoiceSearchToggle!();
                  },
                  child: HintGlow(
                    hints: const {FeatureHint.searchBySpeaking},
                    radius: UiRadius.button,
                    child: Container(
                      height: 40,
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      decoration: BoxDecoration(
                        gradient: UiFill.accent(c.primary),
                        borderRadius: BorderRadius.circular(UiRadius.button),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.mic_rounded, color: c.onPrimary, size: 17),
                          const SizedBox(width: 5),
                          Flexible(
                            child: Text(
                              isTight ? l10n.voiceSearchShort : l10n.voiceSearch,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: UiType.button(c.onPrimary, size: 12),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
        if (widget.onVoiceSearchToggle != null)
          const InlineHint(
            FeatureHint.searchBySpeaking,
            padding: EdgeInsets.fromLTRB(16, 6, 16, 8),
          ),
        Flexible(
          child: ValueListenableBuilder<String>(
            valueListenable: _queryNotifier,
            builder: (context, query, _) {
              final trimmedQuery = query.trim();
              final List<int> items = trimmedQuery.isEmpty
                  ? _allIndices
                  : _filteredIndices(trimmedQuery);
              if (items.isEmpty) {
                return Center(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 28),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.search_off_rounded,
                          size: 40,
                          color: c.muted,
                        ),
                        const SizedBox(height: 14),
                        Text(
                          l10n.surahNotFound,
                          textAlign: TextAlign.center,
                          style: UiType.rowTitle(c.textSecondary),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          l10n.surahNotFoundTip,
                          textAlign: TextAlign.center,
                          style: UiType.caption(c.textSecondary, size: 12.5),
                        ),
                      ],
                    ),
                  ),
                );
              }
              return ListView.builder(
                controller: _scrollCtrl,
                physics: const BouncingScrollPhysics(),
                padding: const EdgeInsets.only(bottom: 12, top: 2),
                itemCount: items.length,
                itemExtent: rowExtent,
                addAutomaticKeepAlives: false,
                addRepaintBoundaries: true,
                itemBuilder: (context, i) {
                  final int idx = items[i];
                  final int sNum = idx + 1;
                  final bool isSel = widget.current == sNum;

                  return SurahListTile(
                    surahNumber: sNum,
                    isSelected: isSel,
                    // No line against the card of the current surah either.
                    isLast:
                        i == items.length - 1 ||
                        items[i + 1] + 1 == widget.current,
                    colors: c,
                    height: rowExtent,
                    onTap: () {
                      FeatureHints.instance.suggest(FeatureHint.voiceSearch);
                      widget.onPick(sNum);
                    },
                  );
                },
              );
            },
          ),
        ),
      ],
    );
  }
}

class SurahPickerSheet extends StatefulWidget {
  final int current;
  final int? currentAyah;
  final void Function(int surah, {int? ayah}) onPick;
  final bool isRecording;
  final bool isVoiceSearching;
  final bool showLayoutToggle;
  final VoidCallback onToggleRecord;
  final VoidCallback onVoiceSearchToggle;

  const SurahPickerSheet({
    super.key,
    required this.current,
    this.currentAyah,
    required this.onPick,
    required this.isRecording,
    required this.isVoiceSearching,
    this.showLayoutToggle = true,
    required this.onToggleRecord,
    required this.onVoiceSearchToggle,
  });

  @override
  State<SurahPickerSheet> createState() => _SurahPickerSheetState();
}

class _SurahPickerSheetState extends State<SurahPickerSheet> {
  final HifzStore _hifz = HifzStore.instance;

  @override
  void initState() {
    super.initState();
    unawaited(_hifz.ensureLoaded());
  }

  void _openAfterPop(
    BuildContext context,
    void Function(BuildContext navContext) open,
  ) {
    if (ModalRoute.of(context)?.isCurrent != true) return;
    final nav = Navigator.of(context);
    if (nav.canPop()) nav.pop();
    if (nav.context.mounted) open(nav.context);
  }

  @override
  Widget build(BuildContext context) {
    return AppBottomSheet(
      maxHeightFactor: 0.65,
      isFixed: true,
      builder: (context, c, isDark) => Column(
        children: [
          Expanded(
            child: SurahBrowser(
              current: widget.current,
              showLayoutToggle: widget.showLayoutToggle,
              initialScrollIndex: (widget.current - 1).clamp(0, 113),
              onPick: widget.onPick,
              onVoiceSearchToggle: () {
                if (Navigator.of(context).canPop()) Navigator.pop(context);
                widget.onVoiceSearchToggle();
              },
            ),
          ),
          const UiDivider(),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: Row(
              children: [
                Expanded(
                  child: ListenableBuilder(
                    listenable: _hifz,
                    builder: (context, _) {
                      final count = _hifz.surahCount;
                      return _BottomActionButton(
                        icon: count >= 114
                            ? Icons.check_circle_outline_rounded
                            : Icons.bookmark_added_outlined,
                        label: context.l10n.hifzTitle,
                        c: c,
                        isDark: isDark,
                        trailing: count > 0
                            ? Text(
                                context.l10n.digits('$count/114'),
                                style: UiType.caption(
                                  c.textSecondary,
                                  size: 12.5,
                                ),
                              )
                            : null,
                        onTap: () => _openAfterPop(
                          context,
                          (ctx) => HifzPlanSheet.show(
                            ctx,
                            onPick: widget.onPick,
                            currentSurah: widget.current,
                            currentAyah: widget.currentAyah,
                          ),
                        ),
                      );
                    },
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _BottomActionButton(
                    icon: Icons.telegram,
                    label: context.l10n.communityTitle,
                    trailing: UiMirrorInRtl(
                      child: Icon(
                        Icons.arrow_outward_rounded,
                        size: 15,
                        color: c.muted,
                      ),
                    ),
                    c: c,
                    isDark: isDark,
                    onTap: () => _openAfterPop(context, (_) async {
                      final uri = Uri.parse('https://t.me/Recite_Quraan1');
                      try {
                        await launchUrl(
                          uri,
                          mode: LaunchMode.externalApplication,
                        );
                      } catch (_) {}
                    }),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _BottomActionButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final Widget? trailing;
  final ThemeColors c;
  final bool isDark;
  final VoidCallback onTap;

  const _BottomActionButton({
    required this.icon,
    required this.label,
    required this.c,
    required this.isDark,
    required this.onTap,
    this.trailing,
  });

  @override
  Widget build(BuildContext context) {
    return AppScaleButton(
      onTap: onTap,
      child: Container(
        height: 40,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: UiFill.card(c, isDark),
          borderRadius: BorderRadius.circular(UiRadius.button),
          border: Border.all(color: UiFill.line(c, isDark)),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 18, color: c.primary),
            const SizedBox(width: 6),
            Flexible(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  label,
                  maxLines: 1,
                  style: UiType.rowTitle(c.text).copyWith(fontSize: 13),
                ),
              ),
            ),
            if (trailing != null) ...[const SizedBox(width: 6), trailing!],
          ],
        ),
      ),
    );
  }
}
