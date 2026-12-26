import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:quran_tarteel/quran_tarteel.dart'
    show AyahSearchMatch, VoiceSearchResult;
import '../../../core/app_state.dart';
import '../../../l10n/l10n.dart';
import '../../design/ui_style.dart';
import '../quran_words.dart';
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

  /// Null when something else than a choice in it closed the window: Back, or a
  /// meeting link.
  static Future<bool?> show(
    BuildContext context, {
    required VoidCallback onStop,
    ValueListenable<bool>? isLoading,
    ValueListenable<VoiceSearchResult?>? searchResultNotifier,
    void Function(int surah, int ayah)? onSelectCandidate,
    ValueChanged<bool>? onHoldChanged,
  }) {
    return showDialog<bool>(
      context: context,
      useRootNavigator: true,
      routeSettings: const RouteSettings(name: routeName),
      barrierDismissible: false,
      barrierColor: DialogTokens.barrierColor,
      // Larger letters would leave no room for the matches on a small phone.
      builder: (_) => MediaQuery.withClampedTextScaling(
        maxScaleFactor: 1.4,
        child: VoiceSearchDialog(
          onStop: onStop,
          isLoading: isLoading,
          searchResultNotifier: searchResultNotifier,
          onSelectCandidate: onSelectCandidate,
          onHoldChanged: onHoldChanged,
        ),
      ),
    );
  }

  @override
  State<VoiceSearchDialog> createState() => _VoiceSearchDialogState();
}

class _VoiceSearchDialogState extends State<VoiceSearchDialog>
    with TickerProviderStateMixin {
  /// Listening and its matches share one height, so nothing jumps.
  double get _height => MediaQuery.textScalerOf(context).scale(434);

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
      duration: const Duration(milliseconds: 2400),
    );

    _activeGraceSeconds = _calculateGraceSeconds(
      widget.searchResultNotifier?.value?.candidates.length ?? 2,
    );
    _countdownSeconds = ValueNotifier<int>(_activeGraceSeconds);

    _countdownCtrl =
        AnimationController(
            vsync: this,
            duration: Duration(seconds: _activeGraceSeconds),
            // This is time to choose, not decoration: it must last as long
            // when the device removes animations.
            animationBehavior: AnimationBehavior.preserve,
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
      if (!_pulseCtrl.isAnimating) _pulseCtrl.repeat();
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
        ((1.0 - _countdownCtrl.value) * _activeGraceSeconds).ceil().clamp(
          1,
          _activeGraceSeconds,
        );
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
      Navigator.of(context, rootNavigator: true).pop(true);
    }
    widget.onSelectCandidate?.call(surah, ayah);
  }

  void _cancelSearch() {
    if (_hasSelected) return;
    _hasSelected = true;
    _countdownCtrl.stop();
    if (Navigator.of(context, rootNavigator: true).canPop()) {
      Navigator.of(context, rootNavigator: true).pop(true);
    }
    widget.onStop();
  }

  @override
  Widget build(BuildContext context) {
    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.escape): _cancelSearch,
      },
      child: Focus(
        autofocus: true,
        child: ListenableBuilder(
          listenable: Listenable.merge([
            AppState.instance.themeAndLanguageListenable,
            widget.isLoading,
          ]),
          builder: (context, _) {
            final c = AppState.instance.colors;
            final l10n = context.l10n;
            if (widget.isLoading?.value ?? false) {
              return _buildListening(c, l10n, isLoading: true);
            }
            final candidates = _currentResult?.candidates ?? const [];
            return candidates.isEmpty
                ? _buildListening(c, l10n, isLoading: false)
                : _buildMatches(candidates, c, l10n);
          },
        ),
      ),
    );
  }

  Widget _buildListening(ThemeColors c, AppLocalizations l10n, {required bool isLoading}) {
    final bool isShort = DialogTokens.isShort(context);
    return AppDialog(
      pinned: true,
      height: _height,
      title: l10n.voiceSearchTitle,
      subtitle: l10n.voiceSearchBody,
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: RepaintBoundary(
              child: CustomPaint(
                painter: _RipplePainter(
                  _pulseCtrl,
                  c,
                  isStill: isLoading || _reduceMotion,
                ),
                child: Center(
                  child: SizedBox(
                    width: 60,
                    height: 44,
                    child: isLoading
                        ? Center(
                            child: CircularProgressIndicator(
                              color: c.onPrimary,
                              strokeWidth: 3,
                            ),
                          )
                        : CustomPaint(
                            painter: _VoiceWaveBarsPainter(
                              count: 5,
                              baseHeight: 10,
                              maxHeight: 40,
                              animation: _pulseCtrl,
                              color: c.onPrimary,
                            ),
                          ),
                  ),
                ),
              ),
            ),
          ),
          if (!isShort || isLoading)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: Text(
                isLoading
                    ? l10n.voiceSearchPreparing
                    : l10n.voiceSearchListening,
                textAlign: TextAlign.center,
                style: UiType.title(c.text, size: 17),
              ),
            ),
        ],
      ),
      customActions: AppTextButton(
        label: l10n.voiceSearchStop,
        isDestructive: true,
        onPressed: _cancelSearch,
      ),
    );
  }

  Widget _buildMatches(
    List<AyahSearchMatch> candidates,
    ThemeColors c,
    AppLocalizations l10n,
  ) {
    return AppDialog(
      pinned: true,
      height: _height,
      title: l10n.voiceSearchMatches,
      trailing: _buildHoldButton(c, l10n),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: ValueListenableBuilder<int>(
              valueListenable: _countdownSeconds,
              builder: (_, seconds, _) => Text(
                _isCountdownPaused
                    ? l10n.voiceSearchChoose
                    : l10n.digits(l10n.voiceSearchCountdown(seconds)),
                style: UiType.body(c.textSecondary, size: 14.5),
              ),
            ),
          ),
          const SizedBox(height: 12),
          Expanded(
            // Whoever scrolls is choosing: the first match must not open then.
            child: NotificationListener<UserScrollNotification>(
              onNotification: (_) {
                if (!_isCountdownPaused) _togglePauseCountdown();
                return false;
              },
              child: _MatchList(
                count: candidates.length,
                builder: (_, i) =>
                    _buildMatch(candidates[i], isTop: i == 0, c: c, l10n: l10n),
              ),
            ),
          ),
        ],
      ),
      customActions: AppTextButton(
        label: l10n.cancel,
        onPressed: _cancelSearch,
      ),
    );
  }

  /// The time left as a ring; a tap holds the list open.
  Widget _buildHoldButton(ThemeColors c, AppLocalizations l10n) {
    return TextButton.icon(
      onPressed: _togglePauseCountdown,
      style: TextButton.styleFrom(
        foregroundColor: c.primary,
        minimumSize: const Size(0, 40),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      icon: SizedBox.square(
        dimension: 26,
        child: Stack(
          alignment: Alignment.center,
          children: [
            AnimatedBuilder(
              animation: _countdownCtrl,
              builder: (_, _) => CircularProgressIndicator(
                value: 1.0 - _countdownCtrl.value,
                strokeWidth: 2.6,
                color: c.primary,
                backgroundColor: c.primary.withValues(alpha: 0.18),
              ),
            ),
            Icon(
              _isCountdownPaused
                  ? Icons.play_arrow_rounded
                  : Icons.pause_rounded,
              size: 15,
              color: c.primary,
            ),
          ],
        ),
      ),
      label: Text(
        _isCountdownPaused
            ? l10n.resume
            : l10n.voiceSearchHold,
        style: UiType.button(c.primary, size: 14),
      ),
    );
  }

  Widget _buildMatch(
    AyahSearchMatch match, {
    required bool isTop,
    required ThemeColors c,
    required AppLocalizations l10n,
  }) {
    final name = l10n.surahName(match.surah);
    final title = name.isNotEmpty ? name : '${match.surah}';
    final verse = l10n.digits(l10n.verseNumber(match.ayah));
    final label = UiType.caption(
      isTop ? c.primary : c.textSecondary,
      size: 13.5,
      weight: FontWeight.w600,
    );
    final radius = BorderRadius.circular(UiRadius.md);
    // What was recited may begin in the verse before or end in the next one.
    final int first = match.startAyah < match.ayah ? 0 : match.startWordIdx;
    final int last = match.endAyah > match.ayah ? 999 : match.endWordIdx;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Material(
        color: isTop
            ? c.primary.withValues(alpha: 0.10)
            : UiFill.quiet(c, AppState.instance.isDarkMode),
        borderRadius: radius,
        child: InkWell(
          borderRadius: radius,
          onTap: () => _selectCandidate(match.surah, match.ayah),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Row(
                        children: [
                          // A long name gives way; the verse number never does.
                          Flexible(
                            child: Text(
                              title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: label,
                            ),
                          ),
                          Text(' · $verse', maxLines: 1, style: label),
                        ],
                      ),
                    ),
                    if (isTop && !DialogTokens.isTight(context))
                      Text(
                        l10n.voiceSearchBest,
                        style: UiType.caption(c.primary, size: 13),
                      ),
                  ],
                ),
                const SizedBox(height: 2),
                QuranWords(
                  match.surah,
                  match.ayah,
                  size: 20,
                  color: c.text,
                  colorOf: (word) =>
                      word >= first && word <= last ? c.green : null,
                  focus: (first, last),
                  maxLines: 3,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The matches, with a scroll bar that stays and a last card that fades out at
/// the edge, so it is clear that more follow.
class _MatchList extends StatefulWidget {
  final int count;
  final IndexedWidgetBuilder builder;

  const _MatchList({required this.count, required this.builder});

  @override
  State<_MatchList> createState() => _MatchListState();
}

class _MatchListState extends State<_MatchList> {
  static const double _fade = 28;
  final ScrollController _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final app = AppState.instance;
    final Color back = app.isDarkMode
        ? app.colors.surfaceHigh
        : app.colors.surface;
    return Scrollbar(
      controller: _scroll,
      thumbVisibility: true,
      child: Stack(
        children: [
          ListView.separated(
            controller: _scroll,
            // The end of the list clears the fade.
            padding: const EdgeInsets.only(bottom: _fade),
            itemCount: widget.count,
            separatorBuilder: (_, _) => const SizedBox(height: 8),
            itemBuilder: widget.builder,
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height: _fade,
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.bottomCenter,
                    end: Alignment.topCenter,
                    colors: [back, back.withValues(alpha: 0)],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Solid disc with sound waves spreading out of it.
class _RipplePainter extends CustomPainter {
  final Animation<double> animation;
  final ThemeColors colors;
  final bool isStill;

  _RipplePainter(this.animation, this.colors, {required this.isStill})
    : super(repaint: animation);

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final double core = math.min(46, size.shortestSide / 2);
    final double reach = size.height / 2 - core;
    for (int i = 0; i < 3; i++) {
      final double t = isStill ? (i + 1) / 3 : (animation.value + i / 3) % 1;
      canvas.drawCircle(
        center,
        core + reach * t,
        Paint()..color = colors.primary.withValues(alpha: 0.14 * (1 - t)),
      );
    }
    canvas.drawCircle(
      center,
      core,
      Paint()..color = colors.primary,
    );
  }

  @override
  bool shouldRepaint(_RipplePainter old) =>
      old.colors != colors || old.isStill != isStill;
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

    const double barWidth = 5.0;
    const double margin = 2.5;
    const double step = barWidth + (margin * 2);
    final double totalWidth = count * step;
    double startX = (size.width - totalWidth) / 2 + margin;
    final double centerY = size.height / 2;
    const rrectRadius = Radius.circular(UiRadius.pill);

    for (int i = 0; i < count; i++) {
      final double h =
          (baseHeight +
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
