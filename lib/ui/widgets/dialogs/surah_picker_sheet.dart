import 'package:flutter/material.dart';
import '../../../core/app_state.dart';
import '../../design/ui_style.dart';
import 'dialog_base.dart';

// ══════════════════════════════════════════════════════════════════════════════
// 1. SURAH LIST TILE (lightweight, 120 FPS)
// ══════════════════════════════════════════════════════════════════════════════

/// Metadata for displaying a Surah row in UI pickers.
class SurahUiEntry {
  final int number;
  final String surahName;
  final String surahNameEn;

  const SurahUiEntry({
    required this.number,
    required this.surahName,
    required this.surahNameEn,
  });
}

/// Lightweight single interactive row tile for a Surah.
/// Fixed 67px extent (row + hairline divider) so the list lays out with
/// [ListView.itemExtent] and never measures children.
class SurahListTile extends StatelessWidget {
  final int surahNumber;
  final SurahUiEntry surahMeta;
  final bool isSelected;
  final bool isLast;
  final VoidCallback onTap;
  final bool isArabic;
  final ThemeColors colors;
  final String arabicDigits;

  const SurahListTile({
    super.key,
    required this.surahNumber,
    required this.surahMeta,
    required this.isSelected,
    this.isLast = false,
    required this.onTap,
    required this.isArabic,
    required this.colors,
    required this.arabicDigits,
  });

  @override
  Widget build(BuildContext context) {
    final c = colors;
    final isDark = AppState.instance.isDarkMode;

    return Material(
      color: isSelected
          ? c.primary.withValues(alpha: isDark ? 0.14 : 0.08)
          : Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: SizedBox(
          height: 67.0,
          child: Column(
            children: [
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16.0),
                  child: Row(
                    children: [
                      Container(
                        width: 38.0,
                        height: 38.0,
                        decoration: BoxDecoration(
                          color: isSelected
                              ? c.primary
                              : c.primary
                                  .withValues(alpha: isDark ? 0.16 : 0.09),
                          shape: BoxShape.circle,
                        ),
                        alignment: Alignment.center,
                        child: isSelected
                            ? Icon(Icons.check_rounded,
                                color: c.onPrimary, size: 18.0)
                            : FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text(
                                  isArabic ? arabicDigits : '$surahNumber',
                                  style: UiType.number(
                                    c.primary,
                                    size: isArabic ? 12.5 : 12,
                                    letterSpacing: 0,
                                  ),
                                ),
                              ),
                      ),
                      const SizedBox(width: 12.0),
                      Expanded(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              surahMeta.surahName,
                              textDirection: TextDirection.rtl,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: UiType.rowTitle(
                                isSelected ? c.primary : c.text,
                                isAr: true,
                              ),
                            ),
                            const SizedBox(height: 1.5),
                            Text(
                              surahMeta.surahNameEn,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: UiType.caption(c.textSecondary, size: 12),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              if (!isLast)
                Container(
                  height: 1,
                  margin: const EdgeInsetsDirectional.only(start: 66, end: 16),
                  color: isDark
                      ? Colors.white.withValues(alpha: 0.05)
                      : c.border.withValues(alpha: 0.45),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

// ══════════════════════════════════════════════════════════════════════════════
// 2. SURAH BROWSER
// ══════════════════════════════════════════════════════════════════════════════

/// Searchable 114-surah list. Reusable both as a full tab (Library) and as a
/// modal bottom sheet (picker while reading).
class SurahBrowser extends StatefulWidget {
  final int current;
  final void Function(int surah) onPick;
  final bool showLayoutToggle;
  final VoidCallback onVoiceSearchToggle;
  final int initialScrollIndex;

  const SurahBrowser({
    super.key,
    required this.current,
    required this.onPick,
    this.showLayoutToggle = true,
    required this.onVoiceSearchToggle,
    this.initialScrollIndex = 0,
  });

  @override
  State<SurahBrowser> createState() => _SurahBrowserState();
}

class _SurahBrowserState extends State<SurahBrowser> {
  static const double _itemExtent = 67.0;

  static final List<SurahUiEntry> _allSurahs = List.generate(
    114,
    (i) => SurahUiEntry(
      number: i + 1,
      surahName: QuranMetadata.getSurahNameArabic(i + 1),
      surahNameEn: QuranMetadata.getSurahNameEnglish(i + 1),
    ),
    growable: false,
  );

  static final List<int> _allIndices =
      List<int>.generate(114, (i) => i, growable: false);

  static final List<String> _arabicDigits = List<String>.generate(
      114, (i) => QuranTypography.toArabicDigits(i + 1),
      growable: false);

  static List<String>? _cachedNormalizedAr;
  static List<String>? _cachedLowerEn;

  final ValueNotifier<String> _queryNotifier = ValueNotifier('');
  final TextEditingController _searchCtrl = TextEditingController();
  late final ScrollController _scrollCtrl;

  @override
  void initState() {
    super.initState();
    final int targetIdx = widget.initialScrollIndex.clamp(0, 113);
    final double initialOffset =
        (targetIdx > 0 ? (targetIdx - 1) * _itemExtent : 0.0);
    _scrollCtrl = ScrollController(initialScrollOffset: initialOffset);
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    _queryNotifier.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  void _ensureSearchCache() {
    if (_cachedNormalizedAr == null ||
        _cachedNormalizedAr!.length != _allSurahs.length) {
      final norm = List<String>.filled(_allSurahs.length, '');
      final lower = List<String>.filled(_allSurahs.length, '');
      for (int i = 0; i < _allSurahs.length; i++) {
        norm[i] = _normalizeArabicFast(_allSurahs[i].surahName);
        lower[i] = _allSurahs[i].surahNameEn.toLowerCase();
      }
      _cachedNormalizedAr = norm;
      _cachedLowerEn = lower;
    }
  }

  List<int> _filteredIndices(String trimmedQuery) {
    _ensureSearchCache();
    final normQuery = _normalizeArabicFast(trimmedQuery);
    final lowerQuery = trimmedQuery.toLowerCase();
    final filtered = <int>[];
    for (int i = 0; i < _allSurahs.length; i++) {
      final sNum = i + 1;
      if (_cachedNormalizedAr![i].contains(normQuery) ||
          _cachedLowerEn![i].contains(lowerQuery) ||
          '$sNum'.contains(trimmedQuery) ||
          _arabicDigits[i].contains(trimmedQuery)) {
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
          sb.write('ه');
          break;
        case 0x0649:
          sb.write('ي');
          break;
        default:
          sb.writeCharCode(code);
      }
    }
    return sb.toString();
  }

  @override
  Widget build(BuildContext context) {
    // Repaint the moment the theme or language changes: this sheet is handed
    // to AppBottomSheet as a fixed `child`, so it owns its own listener.
    return ListenableBuilder(
      listenable: Listenable.merge([
        AppState.instance.themeNotifier,
        AppState.instance.languageNotifier,
        AppState.instance.mushafModeNotifier,
      ]),
      builder: (context, _) => _buildBody(context),
    );
  }

  Widget _buildBody(BuildContext context) {
    final app = AppState.instance;
    final c = app.colors;
    final isAr = app.isArabic;
    final isDark = app.isDarkMode;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.showLayoutToggle)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
            child: AppSegmentedPillSelector(
              icons: const [
                Icons.format_list_bulleted_rounded,
                Icons.auto_stories_rounded,
              ],
              labels: isAr
                  ? const ['قائمة الآيات', 'المصحف']
                  : const ['List view', 'Mushaf'],
              selected: app.isMushafMode ? 1 : 0,
              c: c,
              onSelected: (i) {
                final enableMushaf = (i == 1);
                if (app.isMushafMode != enableMushaf) {
                  app.setMushafMode(enableMushaf);
                  setState(() {});
                }
              },
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Row(
            children: [
              Expanded(
                child: Container(
                  height: 46,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  decoration: BoxDecoration(
                    color: isDark
                        ? Colors.white.withValues(alpha: 0.06)
                        : c.surfaceHigh,
                    borderRadius: BorderRadius.circular(UiRadius.md),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.search_rounded, color: c.muted, size: 20),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: _searchCtrl,
                          onChanged: (v) => _queryNotifier.value = v,
                          style: UiType.body(
                            c.text,
                            size: 13.5,
                            weight: FontWeight.w500,
                          ),
                          cursorColor: c.primary,
                          decoration: InputDecoration(
                            hintText: isAr
                                ? 'ابحث باسم السورة أو رقمها'
                                : 'Search by name or number',
                            hintStyle: UiType.body(c.textSecondary, size: 13.5),
                            border: InputBorder.none,
                            filled: false,
                            isDense: true,
                            contentPadding:
                                const EdgeInsets.symmetric(vertical: 12),
                          ),
                        ),
                      ),
                      ValueListenableBuilder<String>(
                        valueListenable: _queryNotifier,
                        builder: (_, q, __) => q.isNotEmpty
                            ? IconButton(
                                visualDensity: VisualDensity.compact,
                                icon: const Icon(Icons.close_rounded, size: 18),
                                color: c.textSecondary,
                                onPressed: () {
                                  _searchCtrl.clear();
                                  _queryNotifier.value = '';
                                },
                              )
                            : const SizedBox.shrink(),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 8),
              AppScaleButton(
                onTap: widget.onVoiceSearchToggle,
                child: Container(
                  height: 46,
                  padding: const EdgeInsets.symmetric(horizontal: 13),
                  decoration: BoxDecoration(
                    color: c.primary,
                    borderRadius: BorderRadius.circular(UiRadius.md),
                    boxShadow: UiShadow.glow(c.primary, alpha: 0.22),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.mic_rounded, color: c.onPrimary, size: 19),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          isAr ? 'البحث الصوتي' : 'Voice Search',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: UiType.button(c.onPrimary, size: 12.5),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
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
                        UiIconBadge(
                          icon: Icons.search_off_rounded,
                          color: c.primary,
                          size: 54,
                          iconSize: 24,
                          circle: true,
                        ),
                        const SizedBox(height: 12),
                        Text(
                          isAr ? 'لم يتم العثور على سور' : 'No surahs found',
                          textAlign: TextAlign.center,
                          style: UiType.rowTitle(c.textSecondary, isAr: isAr),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          isAr
                              ? 'جرّب اسماً آخر أو استخدم البحث الصوتي'
                              : 'Try another name or use voice search',
                          textAlign: TextAlign.center,
                          style: UiType.caption(c.textSecondary, size: 12.5),
                        ),
                      ],
                    ),
                  ),
                );
              }
              // Single-extent builder list: no separators, no per-child layout,
              // no keep-alives. The divider lives inside each fixed-extent row.
              return ListView.builder(
                controller: _scrollCtrl,
                physics: const BouncingScrollPhysics(),
                padding: const EdgeInsets.only(bottom: 12, top: 2),
                itemCount: items.length,
                itemExtent: _itemExtent,
                addAutomaticKeepAlives: false,
                addRepaintBoundaries: true,
                itemBuilder: (context, i) {
                  final int idx = items[i];
                  final int sNum = idx + 1;
                  final bool isSel = widget.current == sNum;
                  final SurahUiEntry surahMeta = _allSurahs[idx];

                  return SurahListTile(
                    surahNumber: sNum,
                    surahMeta: surahMeta,
                    isSelected: isSel,
                    isLast: i == items.length - 1,
                    isArabic: isAr,
                    colors: c,
                    arabicDigits: _arabicDigits[idx],
                    onTap: () => widget.onPick(sNum),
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

// ══════════════════════════════════════════════════════════════════════════════
// 3. SURAH PICKER MODAL BOTTOM SHEET
// ══════════════════════════════════════════════════════════════════════════════

/// Modal picker wrapping [SurahBrowser] while reading.
/// No header: the drag handle closes it, the list starts right away.
class SurahPickerSheet extends StatelessWidget {
  final int current;
  final void Function(int surah, {int? ayah}) onPick;
  final bool isRecording;
  final bool isVoiceSearching;
  final bool showLayoutToggle;
  final VoidCallback onToggleRecord;
  final VoidCallback onVoiceSearchToggle;

  const SurahPickerSheet({
    super.key,
    required this.current,
    required this.onPick,
    required this.isRecording,
    required this.isVoiceSearching,
    this.showLayoutToggle = true,
    required this.onToggleRecord,
    required this.onVoiceSearchToggle,
  });

  @override
  Widget build(BuildContext context) {
    return AppBottomSheet(
      maxHeightFactor: 0.65,
      isFixed: true,
      child: SurahBrowser(
        current: current,
        showLayoutToggle: showLayoutToggle,
        initialScrollIndex: (current - 1).clamp(0, 113),
        onPick: onPick,
        onVoiceSearchToggle: () {
          if (Navigator.of(context).canPop()) {
            Navigator.pop(context);
          }
          onVoiceSearchToggle();
        },
      ),
    );
  }
}
