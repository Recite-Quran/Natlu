import 'dart:async';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/app_state.dart';
import '../design/ui_style.dart';

/// One-time, non-blocking orientation for new readers.
///
/// Natlu has no home screen and no tutorial video, so the very first launch
/// gets two brief, self-dismissing hints instead: a legend that maps the dock
/// icons, then a single line about the Mushaf. Both are remembered in
/// SharedPreferences, so they never come back — a returning reader never sees
/// them again.
///
/// Placement is the caller's job: position this above the dock.
class FirstRunHints extends StatefulWidget {
  const FirstRunHints({super.key});

  @override
  State<FirstRunHints> createState() => _FirstRunHintsState();
}

class _FirstRunHintsState extends State<FirstRunHints> {
  static const String _legendKey = 'natlu_dock_legend_seen';
  static const String _mushafKey = 'natlu_mushaf_hint_seen';

  /// How long each hint stays on screen before it retires itself.
  static const Duration _legendDwell = Duration(seconds: 6);
  static const Duration _mushafDwell = Duration(seconds: 5);

  bool _showLegend = false;
  bool _showMushaf = false;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _start();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _start() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    final bool legendSeen = prefs.getBool(_legendKey) ?? false;
    if (!legendSeen) {
      // Marked the moment it appears, so an interrupted first launch never
      // shows the legend twice.
      _markSeen(_legendKey);
      setState(() => _showLegend = true);
      _timer = Timer(_legendDwell, _hideLegend);
      return;
    }
    final bool mushafSeen = prefs.getBool(_mushafKey) ?? false;
    if (!mushafSeen) {
      _timer = Timer(const Duration(milliseconds: 400), _showMushafHint);
    }
  }

  void _hideLegend() {
    _timer?.cancel();
    if (!mounted) return;
    setState(() => _showLegend = false);
    _scheduleMushaf();
  }

  Future<void> _scheduleMushaf() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    if (prefs.getBool(_mushafKey) ?? false) return;
    _timer = Timer(const Duration(milliseconds: 300), _showMushafHint);
  }

  void _showMushafHint() {
    if (!mounted) return;
    _markSeen(_mushafKey);
    setState(() => _showMushaf = true);
    _timer = Timer(_mushafDwell, _hideMushaf);
  }

  void _hideMushaf() {
    _timer?.cancel();
    if (!mounted) return;
    setState(() => _showMushaf = false);
  }

  void _markSeen(String key) {
    SharedPreferences.getInstance().then((p) => p.setBool(key, true));
  }

  @override
  Widget build(BuildContext context) {
    final isAr = AppState.instance.isArabic;

    // AnimatedSwitcher gives both hints a soft fade in *and* out, so neither
    // pops onto the screen nor vanishes abruptly.
    return AnimatedSwitcher(
      duration: UiMotion.normal,
      switchInCurve: UiMotion.curve,
      switchOutCurve: UiMotion.accelerate,
      child: _showLegend
          ? _DockLegend(
              key: const ValueKey('legend'),
              isAr: isAr,
              onTap: _hideLegend,
            )
          : _showMushaf
          ? _MushafHint(
              key: const ValueKey('mushaf'),
              isAr: isAr,
              onTap: _hideMushaf,
            )
          : const SizedBox.shrink(key: ValueKey('none')),
    );
  }
}

/// Shared dark "tooltip" surface: readable over any Mushaf theme, and clearly
/// a hint rather than a control.
class _HintShell extends StatelessWidget {
  final Widget child;
  final VoidCallback onTap;

  const _HintShell({required this.child, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: const Color(0xF2202329),
          borderRadius: BorderRadius.circular(UiRadius.lg),
          border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
          boxShadow: UiShadow.floating(true),
        ),
        child: child,
      ),
    );
  }
}

/// The first-run "what is this app" moment: one line of purpose, then the
/// dock legend. Google apps introduce a product in a single sentence before
/// showing its controls; this does the same in one card.
class _DockLegend extends StatelessWidget {
  final bool isAr;
  final VoidCallback onTap;

  const _DockLegend({
    super.key,
    required this.isAr,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final items = <(IconData, String)>[
      (Icons.settings_rounded, isAr ? 'الإعدادات' : 'Settings'),
      (Icons.videocam_rounded, isAr ? 'اجتماع' : 'Meeting'),
      (Icons.menu_book_rounded, isAr ? 'سورة' : 'Surah'),
      (Icons.mic_rounded, isAr ? 'تلُ' : 'Recite'),
    ];

    return Align(
      alignment: Alignment.center,
      child: _HintShell(
        onTap: onTap,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              isAr
                  ? 'اقرأ مع المصحف — يتبعك كلمة كلمة'
                  : 'Recite along — the Mushaf follows every word',
              textAlign: TextAlign.center,
              style: UiType.display(
                Colors.white,
                size: 13,
                weight: FontWeight.w700,
                height: 1.3,
              ),
            ),
            const SizedBox(height: 10),
            Wrap(
              alignment: WrapAlignment.center,
              spacing: 16,
              runSpacing: 8,
              children: [
                for (final (IconData icon, String label) in items)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(icon, size: 15, color: Colors.white),
                      const SizedBox(width: 6),
                      Text(
                        label,
                        style: UiType.display(
                          Colors.white.withValues(alpha: 0.85),
                          size: 12,
                          height: 1.1,
                        ),
                      ),
                    ],
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// One line about the Mushaf itself: it is interactive, not just a page.
class _MushafHint extends StatelessWidget {
  final bool isAr;
  final VoidCallback onTap;

  const _MushafHint({
    super.key,
    required this.isAr,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.center,
      child: _HintShell(
        onTap: onTap,
        child: Text(
          isAr
              ? 'اضغط أي كلمة لتختارها · واضغطها مرة أخرى لتسمعها'
              : 'Tap a word to select it · tap again to hear it',
          textAlign: TextAlign.center,
          style: UiType.display(
            Colors.white.withValues(alpha: 0.92),
            size: 12.5,
            weight: FontWeight.w600,
            height: 1.3,
          ),
        ),
      ),
    );
  }
}
