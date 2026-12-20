import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:quran_tarteel/quran_tarteel.dart'
    show AyahSearchMatch, VoiceSearchResult;
import '../../../core/app_state.dart';
import '../../../verse_list/verse_span_builder.dart';
import '../../design/ui_style.dart';
import 'dialog_base.dart';

class VoiceSearchDialog extends StatefulWidget {
  final VoidCallback onStop;
  final ValueListenable<bool>? isLoading;
  final ValueListenable<VoiceSearchResult?>? searchResultNotifier;
  final void Function(int surah, int ayah)? onSelectCandidate;
  final ValueChanged<bool>? onHoldChanged;

  const VoiceSearchDialog({
    super.key,
    required this.onStop,
    this.isLoading,
    this.searchResultNotifier,
    this.onSelectCandidate,
    this.onHoldChanged,
  });

  static const String routeName = 'voice_search_dialog';

  static Future<void> show(
    BuildContext context, {
    required VoidCallback onStop,
    ValueListenable<bool>? isLoading,
    ValueListenable<VoiceSearchResult?>? searchResultNotifier,
    void Function(int surah, int ayah)? onSelectCandidate,
    ValueChanged<bool>? onHoldChanged,
  }) {
    return showDialog<void>(
      context: context,
      useRootNavigator: true,
      routeSettings: const RouteSettings(name: routeName),
      barrierDismissible: false,
      barrierColor: DialogTokens.barrierColor,
      builder: (_) => VoiceSearchDialog(
        onStop: onStop,
        isLoading: isLoading,
        searchResultNotifier: searchResultNotifier,
        onSelectCandidate: onSelectCandidate,
        onHoldChanged: onHoldChanged,
      ),
    );
  }

  @override
  State<VoiceSearchDialog> createState() => _VoiceSearchDialogState();
}

class _VoiceSearchDialogState extends State<VoiceSearchDialog>
    with TickerProviderStateMixin {
  late final AnimationController _pulseCtrl;
  late final AnimationController _countdownCtrl;
  late final ValueNotifier<int> _countdownSeconds;

  VoiceSearchResult? _currentResult;
  bool _hasSelected = false;
  bool _isCountdownPaused = false;
  int _activeGraceSeconds = 4;
  bool _reduceMotion = false;

  int _calculateGraceSeconds(int count) {
    if (count <= 1) return 3;
    if (count == 2) return 4;
    if (count == 3) return 5;
    if (count == 4) return 6;
    return 7;
  }

  @override
  void initState() {
    super.initState();

    _pulseCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1400),
    );

    _activeGraceSeconds = _calculateGraceSeconds(
      widget.searchResultNotifier?.value?.candidates.length ?? 2,
    );
    _countdownSeconds = ValueNotifier<int>(_activeGraceSeconds);

    _countdownCtrl = AnimationController(
      vsync: this,
      duration: Duration(seconds: _activeGraceSeconds),
    )
      ..addListener(_syncCountdownSeconds)
      ..addStatusListener((status) {
        if (status == AnimationStatus.completed) {
          _autoNavigateToTopMatch();
        }
      });

    _currentResult = widget.searchResultNotifier?.value;
    widget.searchResultNotifier?.addListener(_onSearchResultChanged);
    widget.isLoading?.addListener(_syncPulse);

    if (_currentResult != null && _currentResult!.candidates.isNotEmpty) {
      if (_currentResult!.isUnique && _currentResult!.topMatch != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && !_hasSelected) {
            _selectCandidate(
              _currentResult!.topMatch!.surah,
              _currentResult!.topMatch!.ayah,
            );
          }
        });
      } else {
        _startCountdown();
      }
    }
  }

  void _syncPulse() {
    final bool isLoading = widget.isLoading?.value ?? false;
    final bool shouldRun = !_reduceMotion && !_isCountdownPaused && !isLoading;
    if (shouldRun) {
      if (!_pulseCtrl.isAnimating) _pulseCtrl.repeat(reverse: true);
    } else if (_pulseCtrl.isAnimating) {
      _pulseCtrl.stop();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    _syncPulse();
  }

  void _syncCountdownSeconds() {
    final int secRemaining =
        ((1.0 - _countdownCtrl.value) * _activeGraceSeconds)
            .ceil()
            .clamp(1, _activeGraceSeconds);
    if (_countdownSeconds.value != secRemaining) {
      _countdownSeconds.value = secRemaining;
    }
  }

  @override
  void dispose() {
    widget.isLoading?.removeListener(_syncPulse);
    widget.searchResultNotifier?.removeListener(_onSearchResultChanged);
    _pulseCtrl.dispose();
    _countdownCtrl.dispose();
    _countdownSeconds.dispose();
    super.dispose();
  }

  bool _sameResult(VoiceSearchResult? a, VoiceSearchResult? b) {
    if (identical(a, b)) return true;
    if (a == null || b == null) return false;
    if (a.isUnique != b.isUnique ||
        a.candidates.length != b.candidates.length) {
      return false;
    }
    for (var i = 0; i < a.candidates.length; i++) {
      final x = a.candidates[i];
      final y = b.candidates[i];
      if (x.surah != y.surah ||
          x.ayah != y.ayah ||
          x.startAyah != y.startAyah ||
          x.endAyah != y.endAyah ||
          x.startWordIdx != y.startWordIdx ||
          x.endWordIdx != y.endWordIdx) {
        return false;
      }
    }
    return true;
  }

  void _onSearchResultChanged() {
    if (!mounted || _hasSelected || _isCountdownPaused) return;
    final res = widget.searchResultNotifier?.value;
    if (_sameResult(res, _currentResult)) return;
    setState(() => _currentResult = res);

    if (res != null && res.candidates.isNotEmpty) {
      if (res.isUnique && res.topMatch != null && !_isCountdownPaused) {
        _selectCandidate(res.topMatch!.surah, res.topMatch!.ayah);
        return;
      }
      if (!_isCountdownPaused) {
        _startCountdown();
      }
    } else {
      _countdownCtrl.stop();
      _countdownCtrl.reset();
      _isCountdownPaused = false;
    }
  }

  void _startCountdown() {
    if (_isCountdownPaused) return;

    final int count = _currentResult?.candidates.length ?? 1;
    final int targetSeconds = _calculateGraceSeconds(count);

    if (_countdownCtrl.isAnimating) {
      if (targetSeconds > _activeGraceSeconds) {
        _activeGraceSeconds = targetSeconds;
        _countdownCtrl.duration = Duration(seconds: targetSeconds);
        _syncCountdownSeconds();
      }
      return;
    }

    _activeGraceSeconds = targetSeconds;
    _countdownSeconds.value = targetSeconds;
    _countdownCtrl.duration = Duration(seconds: targetSeconds);
    _countdownCtrl.forward(from: 0.0);
  }

  void _togglePauseCountdown() {
    if (!mounted || _hasSelected) return;
    bool jumpNow = false;
    setState(() {
      _isCountdownPaused = !_isCountdownPaused;
      if (_isCountdownPaused) {
        _countdownCtrl.stop();
      } else if (_countdownCtrl.value < 1.0) {
        _countdownCtrl.forward();
      } else {
        jumpNow = true;
      }
    });
    _syncPulse();
    if (jumpNow) _autoNavigateToTopMatch();
    widget.onHoldChanged?.call(_isCountdownPaused);
  }

  void _autoNavigateToTopMatch() {
    if (!mounted || _hasSelected || _isCountdownPaused) return;
    final top =
        _currentResult?.topMatch ?? _currentResult?.candidates.firstOrNull;
    if (top != null) {
      _selectCandidate(top.surah, top.ayah);
    }
  }

  void _selectCandidate(int surah, int ayah) {
    if (_hasSelected) return;
    _hasSelected = true;
    _countdownCtrl.stop();
    if (Navigator.of(context, rootNavigator: true).canPop()) {
      Navigator.of(context, rootNavigator: true).pop();
    }
    widget.onSelectCandidate?.call(surah, ayah);
  }

  void _cancelSearch() {
    if (_hasSelected) return;
    _hasSelected = true;
    _countdownCtrl.stop();
    if (Navigator.of(context, rootNavigator: true).canPop()) {
      Navigator.of(context, rootNavigator: true).pop();
    }
    widget.onStop();
  }

  @override
  Widget build(BuildContext context) {
    final app = AppState.instance;
    final size = MediaQuery.sizeOf(context);

    return ListenableBuilder(
      listenable: app.themeAndLanguageListenable,
      builder: (context, _) {
        final c = app.colors;
        final isAr = app.isArabic;
        final isDark = app.isDarkMode;

        return CallbackShortcuts(
          bindings: <ShortcutActivator, VoidCallback>{
            const SingleActivator(LogicalKeyboardKey.escape): _cancelSearch,
          },
          child: Focus(
            autofocus: true,
            child: RepaintBoundary(
              child: Dialog(
                backgroundColor: Colors.transparent,
                elevation: 0,
                insetPadding: DialogTokens.dialogInsetPadding,
                child: Container(
                  constraints: BoxConstraints(
                    maxWidth: 460,
                    maxHeight: size.height * 0.82,
                  ),
                  decoration: BoxDecoration(
                    color: c.surface,
                    borderRadius:
                        BorderRadius.circular(DialogTokens.dialogRadius),
                    border: isDark
                        ? Border.all(
                            color: Colors.white.withValues(alpha: 0.07),
                            width: 1,
                          )
                        : null,
                    boxShadow: DialogTokens.dialogShadow(isDark),
                  ),
                  child: Directionality(
                    textDirection: isAr ? TextDirection.rtl : TextDirection.ltr,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                          vertical: 14, horizontal: 18),
                      child: widget.isLoading != null
                          ? ValueListenableBuilder<bool>(
                              valueListenable: widget.isLoading!,
                              builder: (_, loading, _) => loading
                                  ? _buildLoadingState(c, isAr)
                                  : _buildContent(c, isAr),
                            )
                          : _buildContent(c, isAr),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildLoadingState(ThemeColors c, bool isAr) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          AppDialogHeroIcon(
            icon: Icons.graphic_eq_rounded,
            color: c.primary,
            iconSize: 26,
            padding: 13,
          ),
          const SizedBox(height: 16),
          Text(
            isAr ? 'جاري تجهيز البحث الصوتي...' : 'Preparing voice search...',
            textAlign: TextAlign.center,
            style: UiType.title(c.text, isAr: isAr, size: 16.5),
          ),
          const SizedBox(height: 14),
          SizedBox(
            width: 140,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(UiRadius.hair),
              child: LinearProgressIndicator(
                minHeight: 4,
                backgroundColor: c.primary.withValues(alpha: 0.12),
                valueColor: AlwaysStoppedAnimation<Color>(c.primary),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildContent(ThemeColors c, bool isAr) {
    final bool hasCandidates =
        _currentResult != null && _currentResult!.candidates.isNotEmpty;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!hasCandidates) ...[
          const SizedBox(height: 4),
          Flexible(
            child: SingleChildScrollView(
              physics: const ClampingScrollPhysics(),
              child: _buildHeroListening(c, isAr),
            ),
          ),
          const SizedBox(height: 6),
        ] else ...[
          _buildCompactHeader(c, isAr),
          const SizedBox(height: 8),
          _buildCountdownGraceBanner(c, isAr),
          const SizedBox(height: 8),
          _buildCandidatesList(c, isAr),
          const SizedBox(height: 4),
        ],
      ],
    );
  }

  Widget _buildHeroListening(ThemeColors c, bool isAr) {
    final isDark = AppState.instance.isDarkMode;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          isAr ? 'ابحث بصوتك' : 'Search by voice',
          textAlign: TextAlign.center,
          style: UiType.title(c.text, isAr: isAr, size: isAr ? 21 : 19),
        ),
        const SizedBox(height: 6),
        Text(
          isAr
              ? 'اتلُ أي آية وسننتقل إليها فوراً'
              : 'Recite any verse and we will jump straight to it',
          textAlign: TextAlign.center,
          style: UiType.caption(c.textSecondary, size: 13),
        ),
        const SizedBox(height: 24),
        RepaintBoundary(
          child: SizedBox(
            width: 128,
            height: 128,
            child: Center(
              child: AnimatedBuilder(
                animation: _pulseCtrl,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    Container(
                      width: 88,
                      height: 88,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: c.primary.withValues(alpha: 0.09),
                      ),
                    ),
                    Container(
                      width: 70,
                      height: 70,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        gradient: LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          colors: [
                            c.primary,
                            Color.lerp(c.primary, c.secondary, 0.65)!,
                          ],
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: c.primary.withValues(
                              alpha: isDark ? 0.34 : 0.24,
                            ),
                            blurRadius: 16,
                            offset: const Offset(0, 8),
                          ),
                        ],
                      ),
                      child: Icon(
                        Icons.mic_rounded,
                        color: c.onPrimary,
                        size: 32,
                      ),
                    ),
                  ],
                ),
                builder: (_, staticCenter) {
                  final val = _pulseCtrl.value;
                  return Stack(
                    alignment: Alignment.center,
                    children: [
                      Container(
                        width: 96 + (val * 26),
                        height: 96 + (val * 26),
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: c.primary.withValues(
                              alpha: 0.22 * (1.0 - val),
                            ),
                            width: 1.5,
                          ),
                        ),
                      ),
                      staticCenter!,
                    ],
                  );
                },
              ),
            ),
          ),
        ),
        const SizedBox(height: 16),
        _buildWaveBars(count: 7, baseHeight: 8, maxHeight: 26, c: c),
        const SizedBox(height: 16),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
          decoration: BoxDecoration(
            color: isDark
                ? Colors.white.withValues(alpha: 0.05)
                : c.surfaceHigh,
            borderRadius: BorderRadius.circular(UiRadius.pill),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(
                  color: c.primary,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  isAr ? 'في انتظار تلاوتك...' : 'Listening...',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: UiType.chip(c.primary, size: 12),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 18),
        FilledButton.icon(
          onPressed: _cancelSearch,
          style: FilledButton.styleFrom(
            backgroundColor: c.primary,
            foregroundColor: c.onPrimary,
            elevation: 0,
            minimumSize: const Size(0, 48),
            padding: const EdgeInsets.symmetric(horizontal: 22),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(UiRadius.pill),
            ),
          ),
          icon: Icon(Icons.stop_rounded, size: 18, color: c.onPrimary),
          label: Text(
            isAr ? 'إيقاف البحث' : 'Stop search',
            maxLines: 1,
            style: UiType.button(c.onPrimary, size: 14),
          ),
        ),
      ],
    );
  }

  Widget _buildCompactHeader(ThemeColors c, bool isAr) {
    return Row(
      children: [
        Expanded(
          child: Text(
            isAr ? 'الآيات المتطابقة' : 'Matching verses',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: UiType.title(c.text, isAr: isAr, size: 16),
          ),
        ),
        _buildWaveBars(count: 4, baseHeight: 5, maxHeight: 13, c: c),
      ],
    );
  }

  Widget _buildWaveBars({
    required int count,
    required double baseHeight,
    required double maxHeight,
    required ThemeColors c,
  }) {
    final double width = count * 7.0;
    return RepaintBoundary(
      child: SizedBox(
        width: width,
        height: maxHeight,
        child: CustomPaint(
          painter: _VoiceWaveBarsPainter(
            count: count,
            baseHeight: baseHeight,
            maxHeight: maxHeight,
            animation: _pulseCtrl,
            color: c.primary.withValues(alpha: 0.7),
          ),
        ),
      ),
    );
  }

  Widget _buildCountdownGraceBanner(ThemeColors c, bool isAr) {
    final isDark = AppState.instance.isDarkMode;
    final Color pausedInk = _isCountdownPaused ? c.onPrimary : c.textSecondary;

    return Container(
      decoration: BoxDecoration(
        color: _isCountdownPaused
            ? (isDark ? Colors.white.withValues(alpha: 0.05) : c.surfaceHigh)
            : c.primary.withValues(alpha: isDark ? 0.13 : 0.08),
        borderRadius: BorderRadius.circular(UiRadius.md),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(
              children: [
                Icon(
                  _isCountdownPaused
                      ? Icons.pause_circle_outline_rounded
                      : Icons.timer_outlined,
                  size: 15,
                  color: _isCountdownPaused ? c.muted : c.primary,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: _isCountdownPaused
                      ? Text(
                          isAr ? 'موقوف' : 'Paused',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: UiType.chip(c.textSecondary, size: 12),
                        )
                      : ValueListenableBuilder<int>(
                          valueListenable: _countdownSeconds,
                          builder: (_, secRemaining, _) => Text(
                            isAr
                                ? 'الانتقال تلقائياً خلال ${QuranTypography.toArabicDigits(secRemaining)} ث'
                                : 'Jumping automatically in ${secRemaining}s',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: UiType.chip(c.primary, size: 12),
                          ),
                        ),
                ),
                const SizedBox(width: 8),
                Material(
                  color: _isCountdownPaused ? c.green : c.surface,
                  borderRadius: BorderRadius.circular(UiRadius.pill),
                  child: InkWell(
                    onTap: _togglePauseCountdown,
                    borderRadius: BorderRadius.circular(UiRadius.pill),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 11,
                        vertical: 5,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            _isCountdownPaused
                                ? Icons.play_arrow_rounded
                                : Icons.pause_rounded,
                            size: 14,
                            color: pausedInk,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            _isCountdownPaused
                                ? (isAr ? 'استئناف' : 'Resume')
                                : (isAr ? 'إيقاف' : 'Hold'),
                            style: UiType.chip(pausedInk, size: 11.5),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          AnimatedBuilder(
            animation: _countdownCtrl,
            builder: (_, _) {
              return LinearProgressIndicator(
                value: (1.0 - _countdownCtrl.value).clamp(0.0, 1.0),
                minHeight: 2.5,
                backgroundColor: _isCountdownPaused
                    ? c.border.withValues(alpha: 0.20)
                    : c.primary.withValues(alpha: 0.12),
                valueColor: AlwaysStoppedAnimation<Color>(
                  _isCountdownPaused ? c.muted : c.primary,
                ),
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _buildCandidatesList(ThemeColors c, bool isAr) {
    final candidates = _currentResult!.candidates;

    return Flexible(
      child: ListView.separated(
        physics: const BouncingScrollPhysics(),
        shrinkWrap: true,
        itemCount: candidates.length,
        separatorBuilder: (_, _) => const SizedBox(height: 8),
        itemBuilder: (context, index) {
          final match = candidates[index];
          return _buildCandidateCard(
            context,
            match: match,
            isTop: index == 0,
            c: c,
            isAr: isAr,
          );
        },
      ),
    );
  }

  Widget _buildCandidateCard(
    BuildContext context, {
    required AyahSearchMatch match,
    required bool isTop,
    required ThemeColors c,
    required bool isAr,
  }) {
    final isDark = AppState.instance.isDarkMode;
    final rawTitle = isAr
        ? QuranMetadata.getSurahNameArabic(match.surah)
        : QuranMetadata.getSurahNameEnglish(match.surah);
    final surahTitle = rawTitle.isNotEmpty ? rawTitle : '${match.surah}';

    return Material(
      color: isTop
          ? c.primary.withValues(alpha: isDark ? 0.13 : 0.07)
          : (isDark
              ? Colors.white.withValues(alpha: 0.04)
              : c.surfaceHigh.withValues(alpha: 0.65)),
      borderRadius: BorderRadius.circular(UiRadius.md),
      child: InkWell(
        onTap: () => _selectCandidate(match.surah, match.ayah),
        borderRadius: BorderRadius.circular(UiRadius.md),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 11),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(UiRadius.md),
            border: isTop
                ? Border.all(color: c.primary.withValues(alpha: 0.35), width: 1.2)
                : Border.all(
                    color: c.border.withValues(alpha: isDark ? 0.25 : 0.35),
                  ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  if (isTop) ...[
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: c.primary,
                        borderRadius: BorderRadius.circular(UiRadius.pill),
                      ),
                      child: Text(
                        isAr ? 'الأقرب' : 'Best match',
                        maxLines: 1,
                        style: UiType.chip(c.onPrimary, size: 10),
                      ),
                    ),
                    const SizedBox(width: 6),
                  ],
                  Expanded(
                    child: Directionality(
                      textDirection:
                          isAr ? TextDirection.rtl : TextDirection.ltr,
                      child: Text(
                        surahTitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: UiType.rowTitle(
                          isTop ? c.primary : c.text,
                          isAr: isAr,
                        ).copyWith(fontSize: 14),
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 2.5),
                    decoration: BoxDecoration(
                      color: c.primary.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(UiRadius.pill),
                    ),
                    child: Text(
                      isAr
                          ? 'آية ${QuranTypography.toArabicDigits(match.ayah)}'
                          : 'Ayah ${match.ayah}',
                      maxLines: 1,
                      style: UiType.chip(c.primary, size: 10.5),
                    ),
                  ),
                ],
              ),
              if (match.textPhoneme != null &&
                  match.textPhoneme!.isNotEmpty) ...[
                const SizedBox(height: 6),
                Builder(
                  builder: (_) {
                    final preview = VerseSpanBuilder.buildPreviewSpec(
                      rawText: match.textPhoneme!,
                      startWord: match.startWordIdx,
                      endWord: match.endWordIdx,
                      startAyah: match.startAyah,
                      endAyah: match.endAyah,
                      currentAyah: match.ayah,
                      defaultColor: c.text.withValues(alpha: 0.75),
                      highlightColor: c.green,
                    );
                    return Text.rich(
                      TextSpan(children: preview.spans),
                      maxLines: preview.maxLines,
                      overflow: TextOverflow.ellipsis,
                      textDirection: TextDirection.rtl,
                      textAlign: TextAlign.right,
                    );
                  },
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _VoiceWaveBarsPainter extends CustomPainter {
  static final Paint _barPaint = Paint()..style = PaintingStyle.fill;

  final int count;
  final double baseHeight;
  final double maxHeight;
  final Animation<double> animation;
  final Color color;

  _VoiceWaveBarsPainter({
    required this.count,
    required this.baseHeight,
    required this.maxHeight,
    required this.animation,
    required this.color,
  }) : super(repaint: animation);

  @override
  void paint(Canvas canvas, Size size) {
    _barPaint.color = color;
    final double animationValue = animation.value;

    const double barWidth = 3.0;
    const double margin = 2.0;
    const double step = barWidth + (margin * 2);
    final double totalWidth = count * step;
    double startX = (size.width - totalWidth) / 2 + margin;
    final double centerY = size.height / 2;
    const rrectRadius = Radius.circular(UiRadius.pill);

    for (int i = 0; i < count; i++) {
      final double h = (baseHeight +
              (maxHeight - baseHeight) *
                  math.sin((animationValue * math.pi) + (i * 0.7)).abs())
          .clamp(baseHeight, maxHeight);

      final rect = RRect.fromRectAndRadius(
        Rect.fromLTWH(startX, centerY - (h / 2), barWidth, h),
        rrectRadius,
      );
      canvas.drawRRect(rect, _barPaint);
      startX += step;
    }
  }

  @override
  bool shouldRepaint(covariant _VoiceWaveBarsPainter oldDelegate) {
    return oldDelegate.animation != animation ||
        oldDelegate.color != color ||
        oldDelegate.count != count ||
        oldDelegate.baseHeight != baseHeight ||
        oldDelegate.maxHeight != maxHeight;
  }
}
