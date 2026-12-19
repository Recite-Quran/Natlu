import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';
import '../core/app_state.dart';
import '../maglis/maglis_controller.dart';
import '../maglis/maglis_core.dart';
import '../core/maglis_link_service.dart';
import 'design/ui_style.dart';
import 'widgets/dialogs/app_guide_dialogs.dart';
import 'widgets/dialogs/dialog_base.dart';

/// Cosmetic, UI-side anchor for the running meeting clock.
///
/// Set when the meeting sheet first shows a live session and cleared when the
/// session ends; nothing in the recitation engine depends on it.
abstract final class MeetingClock {
  static DateTime? _startedAt;

  static void sync(bool inSession) {
    if (inSession && _startedAt == null) _startedAt = DateTime.now();
    if (!inSession) _startedAt = null;
  }

  static DateTime? get startedAt => _startedAt;
}

/// Quran Meeting — one bottom sheet, two states.
///
/// The sheet always occupies the same 65% of the screen and the Mushaf stays
/// visible (and readable) above it, exactly like a WhatsApp or Google Meet
/// join panel: no window switch, no tutorial, nothing to learn.
///  · Lobby — a title row, a single "New meeting" action and a "Join with a
///    code" row. The fastest path from reading to meeting is two taps.
///  · Meeting room — a compact dark stage with participant tiles and a
///    control bar (mic, audio, invite, leave).
///
/// Dismissing the sheet — swipe down, tap the dim area or the down key —
/// only minimises the meeting. The session keeps running and the dock's
/// return key reopens the very same sheet.
class MeetingScreen extends StatefulWidget {
  final String? initialCode;

  const MeetingScreen({super.key, this.initialCode});

  /// The speaker choice outlives the sheet, because the meeting does.
  static bool speakerEnabled = true;

  /// Opens the meeting sheet over the Mushaf.
  ///
  /// Presented through [AppSheets] so it shares the app's single sheet
  /// language: light dim, 65%-style motion, drag to dismiss.
  static Future<void> open(BuildContext context, {String? initialCode}) {
    return AppSheets.show<void>(
      context,
      useRootNavigator: true,
      // Keeps the sheet clear of the on-screen keyboard and centred on
      // tablets, while the Mushaf stays visible above it.
      constraints: const BoxConstraints(maxWidth: 560),
      builder: (_) => MeetingScreen(initialCode: initialCode),
    );
  }

  @override
  State<MeetingScreen> createState() => _MeetingScreenState();
}

class _MeetingScreenState extends State<MeetingScreen> {
  final TextEditingController _codeCtrl = TextEditingController();
  final FocusNode _codeFocus = FocusNode();

  bool _micOn = true;
  bool _speakerOn = true;
  bool _busy = false;
  bool _joining = false;

  /// Short-lived in-sheet message. A real SnackBar would render under the
  /// sheet, so the sheet carries its own lightweight toast.
  String? _toast;
  Timer? _toastTimer;

  /// Tracks the session edge so the "you can minimise me" hint fires exactly
  /// once, the moment a meeting goes live.
  bool _wasInSession = false;

  @override
  void initState() {
    super.initState();
    final code = widget.initialCode;
    _micOn = !MaglisController.instance.isMicMuted;
    _speakerOn = MeetingScreen.speakerEnabled;
    if (code != null && code.isNotEmpty) {
      _codeCtrl.text = code;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !MaglisController.instance.inSession) _join();
      });
    }
  }

  @override
  void dispose() {
    _toastTimer?.cancel();
    _codeCtrl.dispose();
    _codeFocus.dispose();
    super.dispose();
  }

  bool get _isAr => AppState.instance.isArabic;

  // ── Actions ────────────────────────────────────────────────────────────────

  Future<void> _startNewMeeting() async {
    if (_busy) return;
    setState(() => _busy = true);
    HapticFeedback.mediumImpact();
    final ok = await MaglisController.instance.startSession(isHost: true);
    if (!mounted) return;
    setState(() => _busy = false);
    if (ok) {
      await MaglisController.instance.setMicMuted(!_micOn);
      unawaited(MaglisPlatform.setSpeaker(_speakerOn));
    } else {
      _showSnack(
        _isAr
            ? 'تعذر بدء الاجتماع. تحقق من الصلاحيات والاتصال.'
            : 'Could not start the meeting. Check permissions and connection.',
      );
    }
  }

  Future<void> _join() async {
    if (_busy || _joining) return;
    final code = _codeCtrl.text.trim();
    if (code.length < 5) {
      _showSnack(_isAr ? 'أدخل رمزًا صحيحًا' : 'Enter a valid code');
      return;
    }
    _codeFocus.unfocus();
    setState(() => _joining = true);
    final app = AppState.instance;
    final result = await MaglisController.instance.verifyAndJoinRoom(
      code: code,
      page: app.currentMushafPage.value,
      surah: app.lastSurah,
      ayah: app.lastAyah,
    );
    if (!mounted) return;
    setState(() => _joining = false);
    if (result == MaglisJoinResult.success) {
      HapticFeedback.mediumImpact();
      await MaglisController.instance.setMicMuted(!_micOn);
      unawaited(MaglisPlatform.setSpeaker(_speakerOn));
    } else {
      final String msg = switch (result) {
        MaglisJoinResult.notFound =>
          _isAr ? 'لم يتم العثور على هذه الغرفة' : 'Room not found',
        MaglisJoinResult.full =>
          _isAr ? 'الغرفة ممتلئة (٤ أفراد كحد أقصى)' : 'Room is full (max 4)',
        _ =>
          _isAr
              ? 'تعذر الانضمام. تحقق من الاتصال وحاول مرة أخرى.'
              : 'Could not join. Check your connection and try again.',
      };
      _showSnack(msg);
    }
  }

  /// Ends the meeting for everyone's device and closes the sheet.
  Future<void> _leave() async {
    HapticFeedback.heavyImpact();
    final NavigatorState nav = Navigator.of(context);
    if (nav.canPop()) nav.pop();
    await MaglisController.instance.leaveSession();
  }

  void _invite() {
    final code = MaglisController.instance.roomCode;
    if (code.isEmpty) return;
    SharePlus.instance.share(
      ShareParams(
        text: MaglisLinkService.formatInviteText(code, isArabic: _isAr),
      ),
    );
  }

  void _copyCode() {
    final code = MaglisController.instance.roomCode;
    if (code.isEmpty) return;
    Clipboard.setData(ClipboardData(text: MaglisLinkService.formatUrl(code)));
    HapticFeedback.selectionClick();
    _showSnack(_isAr ? 'تم نسخ رابط الدعوة' : 'Invite link copied');
  }

  void _showSnack(
    String msg, {
    Duration duration = const Duration(milliseconds: 2400),
  }) {
    if (!mounted) return;
    _toastTimer?.cancel();
    setState(() => _toast = msg);
    _toastTimer = Timer(duration, () {
      if (!mounted) return;
      setState(() => _toast = null);
    });
  }

  /// Swipe-down / barrier / down-key: minimise, never end the session.
  void _minimize() {
    final NavigatorState nav = Navigator.of(context);
    if (nav.canPop()) nav.pop();
  }

  // ── Build ──────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      // Session, theme and language: the sheet must repaint the instant any
      // of them changes, exactly like the rest of the app.
      listenable: Listenable.merge([
        MaglisController.instance.sessionListenable,
        AppState.instance.themeNotifier,
        AppState.instance.languageNotifier,
      ]),
      builder: (context, _) {
        final inSession = MaglisController.instance.inSession;
        MeetingClock.sync(inSession);
        final app = AppState.instance;
        final c = app.colors;
        final isDark = app.isDarkMode;

        // The moment a meeting goes live, tell the reader the sheet can be
        // minimised to the Mushaf without ending it. Fired after the frame so
        // it never calls setState during build.
        if (inSession && !_wasInSession) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            _showSnack(
              _isAr
                  ? 'يستمر الاجتماع — اسحب للأسفل أو اضغط ↓ لقراءة المصحف'
                  : 'The meeting keeps running — swipe down or tap ↓ to read the Mushaf',
              duration: const Duration(milliseconds: 4200),
            );
          });
        }
        _wasInSession = inSession;

        return Directionality(
          textDirection: _isAr ? TextDirection.rtl : TextDirection.ltr,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final double screenH = MediaQuery.sizeOf(context).height;
              final double keyboard = MediaQuery.viewInsetsOf(context).bottom;
              final double baseH = constraints.maxHeight.isFinite
                  ? constraints.maxHeight
                  : screenH;
              // The live room takes the app's one sheet height (or the whole
              // space above the keyboard). The lobby wraps its own content,
              // so the sheet never floats over empty space.
              final double sheetH = keyboard > 0
                  ? (screenH - keyboard)
                  : baseH * DialogTokens.sheetHeightFactor;
              final bool hug = !inSession && keyboard <= 0;

              return AnimatedPadding(
                duration: UiMotion.fast,
                curve: Curves.easeOutCubic,
                padding: EdgeInsets.only(bottom: keyboard),
                child: AnimatedSize(
                  duration: UiMotion.normal,
                  curve: Curves.easeOutCubic,
                  // Bottom-aligned so the sheet visibly grows upward out of
                  // the dock instead of snapping between two sizes.
                  alignment: Alignment.bottomCenter,
                  clipBehavior: Clip.hardEdge,
                  child: AnimatedContainer(
                    key: const ValueKey('meeting_sheet'),
                    duration: UiMotion.fast,
                    curve: Curves.easeOutCubic,
                    height: hug ? null : sheetH,
                    width: double.infinity,
                    clipBehavior: Clip.antiAlias,
                    decoration: BoxDecoration(
                      color: inSession ? const Color(0xFF0F1116) : c.surface,
                      borderRadius: const BorderRadius.vertical(
                        top: Radius.circular(UiRadius.sheet),
                      ),
                      border: Border(
                        top: BorderSide(
                          color: inSession
                              ? Colors.white.withValues(alpha: 0.10)
                              : isDark
                              ? Colors.white.withValues(alpha: 0.08)
                              : c.border.withValues(alpha: 0.65),
                        ),
                      ),
                      boxShadow: DialogTokens.sheetShadow(isDark),
                    ),
                    child: Material(
                      color: Colors.transparent,
                      child: SafeArea(
                        top: false,
                        child: Column(
                          mainAxisSize: hug
                              ? MainAxisSize.min
                              : MainAxisSize.max,
                          children: [
                            _SheetGrabber(dark: inSession),
                            if (hug)
                              _buildStage(
                                content: _Lobby(
                                  isAr: _isAr,
                                  codeCtrl: _codeCtrl,
                                  codeFocus: _codeFocus,
                                  busy: _busy,
                                  joining: _joining,
                                  onNewMeeting: _startNewMeeting,
                                  onJoin: _join,
                                  onHelp: _showHelp,
                                  onClose: _minimize,
                                ),
                              )
                            else
                              Expanded(
                                child: _buildStage(
                                  content: inSession
                                      ? _MeetingRoom(
                                          isAr: _isAr,
                                          micOn: !_isMicMuted,
                                          speakerOn: _speakerOn,
                                          onMinimize: _minimize,
                                          onToggleMic: _toggleMic,
                                          onToggleSpeaker: _toggleSpeaker,
                                          onInvite: _invite,
                                          onCopy: _copyCode,
                                          onLeave: _leave,
                                        )
                                      : SingleChildScrollView(
                                          physics:
                                              const ClampingScrollPhysics(),
                                          child: _Lobby(
                                            isAr: _isAr,
                                            codeCtrl: _codeCtrl,
                                            codeFocus: _codeFocus,
                                            busy: _busy,
                                            joining: _joining,
                                            onNewMeeting: _startNewMeeting,
                                            onJoin: _join,
                                            onHelp: _showHelp,
                                            onClose: _minimize,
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
              );
            },
          ),
        );
      },
    );
  }

  /// The sheet body: [content] plus the floating in-sheet toast.
  ///
  /// The toast is [Positioned], so the [Stack] takes its size from the
  /// non-positioned content — which is what lets the lobby hug itself.
  Widget _buildStage({required Widget content}) {
    return Stack(
      children: [
        content,
        Positioned(
          left: 16,
          right: 16,
          top: 4,
          child: IgnorePointer(
            child: AnimatedSwitcher(
              duration: UiMotion.fast,
              transitionBuilder: (child, animation) => FadeTransition(
                opacity: animation,
                child: SlideTransition(
                  position: Tween<Offset>(
                    begin: const Offset(0, -0.35),
                    end: Offset.zero,
                  ).animate(animation),
                  child: child,
                ),
              ),
              child: _toast == null
                  ? const SizedBox.shrink(key: ValueKey('no_toast'))
                  : _ToastPill(key: const ValueKey('toast'), text: _toast!),
            ),
          ),
        ),
      ],
    );
  }

  bool get _isMicMuted => MaglisController.instance.isMicMuted;

  Future<void> _toggleMic() async {
    HapticFeedback.lightImpact();
    await MaglisController.instance.toggleMic();
    if (mounted) setState(() {});
  }

  Future<void> _toggleSpeaker() async {
    HapticFeedback.lightImpact();
    final next = !_speakerOn;
    setState(() {
      _speakerOn = next;
      MeetingScreen.speakerEnabled = next;
    });
    await MaglisPlatform.setSpeaker(next);
  }

  void _showHelp() {
    showDialog(
      context: context,
      builder: (_) => const MaglisExplanationDialog(),
    );
  }
}

// ═════════════════════════════════════════════════════════════════════════════
// SHEET CHROME
// ═════════════════════════════════════════════════════════════════════════════

/// Grab bar at the top of the sheet — the universal "drag me" affordance.
class _SheetGrabber extends StatelessWidget {
  /// Fixed so the sheet can subtract it when sizing the room stage.
  static const double height = 20;

  final bool dark;

  const _SheetGrabber({required this.dark});

  @override
  Widget build(BuildContext context) {
    final c = AppState.instance.colors;
    return SizedBox(
      height: height,
      child: Center(
        child: Container(
          width: 38,
          height: 4,
          decoration: BoxDecoration(
            color: dark
                ? Colors.white.withValues(alpha: 0.24)
                : c.muted.withValues(alpha: 0.34),
            borderRadius: BorderRadius.circular(UiRadius.pill),
          ),
        ),
      ),
    );
  }
}

/// Small round icon key used in the sheet header.
class _SheetIconButton extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  const _SheetIconButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final c = AppState.instance.colors;
    final isDark = AppState.instance.isDarkMode;
    return Tooltip(
      message: tooltip,
      waitDuration: const Duration(milliseconds: 400),
      child: UiPressable(
        onTap: () {
          HapticFeedback.lightImpact();
          onTap();
        },
        scale: 0.92,
        child: Container(
          width: 34,
          height: 34,
          decoration: BoxDecoration(
            color: isDark
                ? Colors.white.withValues(alpha: 0.06)
                : c.surfaceHigh,
            borderRadius: BorderRadius.circular(UiRadius.xs),
            border: Border.all(
              color: isDark
                  ? Colors.white.withValues(alpha: 0.07)
                  : c.border,
            ),
          ),
          alignment: Alignment.center,
          child: Icon(icon, size: 18, color: c.textSecondary),
        ),
      ),
    );
  }
}

/// Lightweight in-sheet toast. Sits over the content so the message is never
/// hidden behind the sheet like a SnackBar would be.
class _ToastPill extends StatelessWidget {
  final String text;

  const _ToastPill({super.key, required this.text});

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.center,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
        decoration: BoxDecoration(
          color: const Color(0xE61C1E24),
          borderRadius: BorderRadius.circular(UiRadius.pill),
          boxShadow: UiShadow.floating(true),
        ),
        child: Text(
          text,
          maxLines: 2,
          textAlign: TextAlign.center,
          style: UiType.display(
            Colors.white,
            size: 12.5,
            weight: FontWeight.w600,
            height: 1.3,
          ),
        ),
      ),
    );
  }
}

// ═════════════════════════════════════════════════════════════════════════════
// LOBBY
// ═════════════════════════════════════════════════════════════════════════════
class _Lobby extends StatelessWidget {
  final bool isAr;
  final TextEditingController codeCtrl;
  final FocusNode codeFocus;
  final bool busy;
  final bool joining;
  final VoidCallback onNewMeeting;
  final VoidCallback onJoin;
  final VoidCallback onHelp;
  final VoidCallback onClose;

  const _Lobby({
    required this.isAr,
    required this.codeCtrl,
    required this.codeFocus,
    required this.busy,
    required this.joining,
    required this.onNewMeeting,
    required this.onJoin,
    required this.onHelp,
    required this.onClose,
  });

  @override
  Widget build(BuildContext context) {
    final c = AppState.instance.colors;
    final isDark = AppState.instance.isDarkMode;
    // No scroll view here on purpose: the sheet wraps this column, so the
    // lobby is exactly as tall as its content. The caller adds the scroll
    // wrapper only while the keyboard is open.
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 0, 18, 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Discreet utility keys, top-right — the sheet's only chrome.
          Row(
            children: [
              const Spacer(),
              _SheetIconButton(
                icon: Icons.help_outline_rounded,
                tooltip: isAr ? 'التعليمات' : 'How it works',
                onTap: onHelp,
              ),
              const SizedBox(width: 6),
              _SheetIconButton(
                icon: Icons.close_rounded,
                tooltip: isAr ? 'إغلاق' : 'Close',
                onTap: onClose,
              ),
            ],
          ),
          const SizedBox(height: 4),
          // The join-screen hero: one clear identity, centred, exactly like
          // the pre-join card in Meet and Zoom.
          Center(
            child: Container(
              width: 56,
              height: 56,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    c.primary,
                    Color.lerp(c.primary, c.secondary, 0.55)!,
                  ],
                ),
                boxShadow: UiShadow.glow(
                  c.primary,
                  alpha: isDark ? 0.30 : 0.22,
                ),
              ),
              alignment: Alignment.center,
              child: const Icon(
                Icons.videocam_rounded,
                color: Colors.white,
                size: 26,
              ),
            ),
          ),
          const SizedBox(height: 12),
          Text(
            isAr ? 'اجتماع القرآن' : 'Quran Meeting',
            textAlign: TextAlign.center,
            style: UiType.title(c.text, isAr: isAr, size: 20),
          ),
          const SizedBox(height: 4),
          Text(
            isAr
                ? 'مصحف واحد · صوت مباشر · حتى ٤ أفراد'
                : 'One Mushaf · live voice · up to 4 people',
            textAlign: TextAlign.center,
            style: UiType.caption(c.textSecondary, size: 12.5),
          ),
          const SizedBox(height: 18),
          _PrimaryAction(
            label: isAr ? 'اجتماع جديد' : 'New meeting',
            busy: busy,
            onTap: onNewMeeting,
          ),
          const SizedBox(height: 14),
          _OrDivider(isAr: isAr, c: c),
          const SizedBox(height: 14),
          _JoinCard(
            isAr: isAr,
            codeCtrl: codeCtrl,
            codeFocus: codeFocus,
            joining: joining,
            onJoin: onJoin,
          ),
        ],
      ),
    );
  }
}

/// The universal "or" separator between two mutually exclusive actions —
/// the cue people already know from every sign-in and join screen.
class _OrDivider extends StatelessWidget {
  final bool isAr;
  final ThemeColors c;

  const _OrDivider({required this.isAr, required this.c});

  @override
  Widget build(BuildContext context) {
    final Color line = c.border.withValues(alpha: 0.55);
    return Row(
      children: [
        Expanded(child: Container(height: 1, color: line)),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10),
          child: Text(
            isAr ? 'أو' : 'or',
            style: UiType.caption(c.muted, size: 11.5),
          ),
        ),
        Expanded(child: Container(height: 1, color: line)),
      ],
    );
  }
}

class _PrimaryAction extends StatelessWidget {
  final String label;
  final bool busy;
  final VoidCallback onTap;

  const _PrimaryAction({
    required this.label,
    required this.busy,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final c = AppState.instance.colors;
    return SizedBox(
      height: 52,
      child: FilledButton(
        style: FilledButton.styleFrom(
          backgroundColor: c.primary,
          foregroundColor: c.onPrimary,
          disabledBackgroundColor: c.primary.withValues(alpha: 0.6),
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(UiRadius.md),
          ),
          textStyle: const TextStyle(
            fontFamily: UiFont.display,
            fontSize: 15.5,
            fontWeight: FontWeight.w700,
          ),
        ),
        onPressed: busy ? null : onTap,
        child: busy
            ? SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(
                  strokeWidth: 2.4,
                  color: c.onPrimary,
                ),
              )
            : Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const Icon(Icons.videocam_rounded, size: 21),
                  const SizedBox(width: 9),
                  Text(label),
                ],
              ),
      ),
    );
  }
}

class _JoinCard extends StatelessWidget {
  final bool isAr;
  final TextEditingController codeCtrl;
  final FocusNode codeFocus;
  final bool joining;
  final VoidCallback onJoin;

  const _JoinCard({
    required this.isAr,
    required this.codeCtrl,
    required this.codeFocus,
    required this.joining,
    required this.onJoin,
  });

  @override
  Widget build(BuildContext context) {
    final c = AppState.instance.colors;
    final isDark = AppState.instance.isDarkMode;
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
      decoration: BoxDecoration(
        color: isDark
            ? Colors.white.withValues(alpha: 0.045)
            : c.surfaceHigh,
        borderRadius: BorderRadius.circular(UiRadius.lg),
        border: Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: 0.07)
              : c.border.withValues(alpha: 0.7),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                Icons.dialpad_rounded,
                size: 16,
                color: c.textSecondary.withValues(alpha: 0.85),
              ),
              const SizedBox(width: 7),
              Text(
                isAr ? 'الانضمام برمز' : 'Join with a code',
                style: UiType.rowTitle(c.textSecondary, isAr: isAr),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: SizedBox(
                  height: 48,
                  child: TextField(
                    controller: codeCtrl,
                    focusNode: codeFocus,
                    keyboardType: TextInputType.number,
                    maxLength: 5,
                    textInputAction: TextInputAction.done,
                    inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                    textAlign: TextAlign.center,
                    onSubmitted: (_) => onJoin(),
                    style: UiType.display(
                      c.text,
                      size: 18,
                      weight: FontWeight.w800,
                      letterSpacing: 6,
                    ),
                    decoration: InputDecoration(
                      counterText: '',
                      hintText: '•••••',
                      hintStyle: UiType.display(
                        c.muted.withValues(alpha: 0.45),
                        size: 18,
                        weight: FontWeight.w800,
                        letterSpacing: 6,
                      ),
                      filled: true,
                      fillColor: isDark
                          ? Colors.white.withValues(alpha: 0.05)
                          : c.surface,
                      contentPadding: const EdgeInsets.symmetric(vertical: 12),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(UiRadius.md),
                        borderSide: BorderSide.none,
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(UiRadius.md),
                        borderSide: BorderSide.none,
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(UiRadius.md),
                        borderSide: BorderSide(color: c.primary, width: 1.6),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 9),
              SizedBox(
                height: 48,
                child: FilledButton(
                  style: FilledButton.styleFrom(
                    backgroundColor: c.primary.withValues(
                      alpha: joining ? 0.6 : 1,
                    ),
                    foregroundColor: c.onPrimary,
                    elevation: 0,
                    padding: const EdgeInsets.symmetric(horizontal: 18),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(UiRadius.md),
                    ),
                    textStyle: const TextStyle(
                      fontFamily: UiFont.display,
                      fontSize: 14.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  onPressed: joining ? null : onJoin,
                  child: joining
                      ? SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: c.onPrimary,
                          ),
                        )
                      : Text(isAr ? 'انضم' : 'Join'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// ═════════════════════════════════════════════════════════════════════════════
// MEETING ROOM
// ═════════════════════════════════════════════════════════════════════════════
class _MeetingRoom extends StatelessWidget {
  final bool isAr;
  final bool micOn;
  final bool speakerOn;
  final VoidCallback onMinimize;
  final VoidCallback onToggleMic;
  final VoidCallback onToggleSpeaker;
  final VoidCallback onInvite;
  final VoidCallback onCopy;
  final VoidCallback onLeave;

  const _MeetingRoom({
    required this.isAr,
    required this.micOn,
    required this.speakerOn,
    required this.onMinimize,
    required this.onToggleMic,
    required this.onToggleSpeaker,
    required this.onInvite,
    required this.onCopy,
    required this.onLeave,
  });

  @override
  Widget build(BuildContext context) {
    final maglis = MaglisController.instance;
    final int remotes = (maglis.participantCount - 1).clamp(0, 3);
    final bool someoneRemoteReciting = maglis.isRemoteReciting;
    // Alone? Meet, Zoom and Telegram all explain the room code at this exact
    // moment, because "what do I do now" is the first question a host asks.
    final bool isAlone = maglis.participantCount <= 1;

    return Column(
      children: [
        _RoomTopBar(
          isAr: isAr,
          code: maglis.roomCode,
          peerCount: maglis.participantCount,
          onMinimize: onMinimize,
          onCopy: onCopy,
        ),
        const SizedBox(height: 8),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: _ParticipantGrid(
              isAr: isAr,
              remoteCount: remotes,
              localReciting: maglis.isLocalReciting,
              remoteReciting: someoneRemoteReciting,
              micOn: micOn,
            ),
          ),
        ),
        // While someone is reciting, surface the shared Mushaf position — the
        // one thing that makes this a Quran meeting rather than a voice call.
        if (someoneRemoteReciting) ...[
          _MushafSyncStrip(
            isAr: isAr,
            surah: maglis.remoteSurah,
            page: maglis.remotePage,
          ),
          const SizedBox(height: 8),
        ],
        if (isAlone) ...[
          _AloneStrip(
            isAr: isAr,
            code: maglis.roomCode,
            onCopy: onCopy,
          ),
          const SizedBox(height: 8),
        ],
        _ControlBar(
          isAr: isAr,
          micOn: micOn,
          speakerOn: speakerOn,
          onToggleMic: onToggleMic,
          onToggleSpeaker: onToggleSpeaker,
          onInvite: onInvite,
          onLeave: onLeave,
        ),
      ],
    );
  }
}

class _RoomTopBar extends StatelessWidget {
  final bool isAr;
  final String code;
  final int peerCount;
  final VoidCallback onMinimize;
  final VoidCallback onCopy;

  const _RoomTopBar({
    required this.isAr,
    required this.code,
    required this.peerCount,
    required this.onMinimize,
    required this.onCopy,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 2, 12, 0),
      child: Row(
        children: [
          _RoomIconButton(
            // Minimising always points down — the sheet slides back down
            // toward the Mushaf beneath it, in both languages. The tooltip
            // names the destination, not the gesture, so readers know the
            // meeting survives the trip.
            icon: Icons.keyboard_arrow_down_rounded,
            tooltip: isAr ? 'العودة للمصحف' : 'Back to Mushaf',
            onTap: onMinimize,
          ),
          const SizedBox(width: 8),
          // Room identity on the left: the code, one tap from being copied.
          _CodeChip(code: code, onCopy: onCopy),
          const Spacer(),
          // Live status on the right: elapsed time, then who is here.
          _ElapsedChip(startedAt: MeetingClock.startedAt),
          const SizedBox(width: 6),
          _CountChip(
            icon: Icons.people_alt_rounded,
            label: '$peerCount',
            tooltip: isAr
                ? (peerCount == 1 ? 'مشارك واحد' : '$peerCount مشاركين')
                : (peerCount == 1 ? '1 person' : '$peerCount people'),
          ),
        ],
      ),
    );
  }
}

/// The room code as a tappable pill — tapping copies the invite link.
class _CodeChip extends StatelessWidget {
  final String code;
  final VoidCallback onCopy;

  const _CodeChip({required this.code, required this.onCopy});

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: 'Copy',
      waitDuration: const Duration(milliseconds: 400),
      child: GestureDetector(
        onTap: onCopy,
        child: Container(
          height: 32,
          padding: const EdgeInsets.symmetric(horizontal: 11),
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.07),
            borderRadius: BorderRadius.circular(UiRadius.pill),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.tag_rounded,
                size: 13,
                color: Colors.white.withValues(alpha: 0.6),
              ),
              const SizedBox(width: 6),
              Text(
                code.isEmpty ? '-----' : code,
                style: UiType.display(
                  Colors.white,
                  size: 12.5,
                  letterSpacing: 2,
                ),
              ),
              const SizedBox(width: 6),
              Icon(
                Icons.copy_rounded,
                size: 12,
                color: Colors.white.withValues(alpha: 0.5),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Small dark pill used for the room's status chips.
class _CountChip extends StatelessWidget {
  final IconData icon;
  final String label;
  final String tooltip;

  const _CountChip({
    required this.icon,
    required this.label,
    required this.tooltip,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      waitDuration: const Duration(milliseconds: 400),
      child: Container(
        height: 32,
        padding: const EdgeInsets.symmetric(horizontal: 9),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.07),
          borderRadius: BorderRadius.circular(UiRadius.pill),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 14, color: Colors.white.withValues(alpha: 0.75)),
            const SizedBox(width: 5),
            Text(
              label,
              style: UiType.display(
                Colors.white.withValues(alpha: 0.8),
                size: 11.5,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The shared Mushaf position while someone is reciting. This is the one
/// element that tells the room apart from an ordinary voice call: the page
/// you are all following, live.
class _MushafSyncStrip extends StatelessWidget {
  final bool isAr;
  final int surah;
  final int page;

  const _MushafSyncStrip({
    required this.isAr,
    required this.surah,
    required this.page,
  });

  @override
  Widget build(BuildContext context) {
    const Color live = Color(0xFF3DDC84);
    final String surahName = isAr
        ? QuranMetadata.getSurahNameArabic(surah)
        : QuranMetadata.getSurahNameEnglish(surah);
    final String pageText =
        isAr ? QuranTypography.toArabicDigits(page) : '$page';

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.06),
          borderRadius: BorderRadius.circular(UiRadius.md),
          border: Border.all(color: live.withValues(alpha: 0.25)),
        ),
        child: Row(
          children: [
            const Icon(Icons.menu_book_rounded, size: 16, color: live),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                isAr
                    ? '$surahName · صفحة $pageText'
                    : '$surahName · page $pageText',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: UiType.display(
                  Colors.white.withValues(alpha: 0.88),
                  size: 12,
                  weight: FontWeight.w600,
                ),
              ),
            ),
            const SizedBox(width: 6),
            Text(
              isAr ? 'متزامن' : 'synced',
              style: UiType.display(
                live.withValues(alpha: 0.85),
                size: 10.5,
                weight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The "you are the only one here" prompt. Shown while the host waits, it
/// turns the room code from a mystery number into an obvious next action —
/// the same cue Meet, Zoom and Telegram show before the first guest arrives.
class _AloneStrip extends StatelessWidget {
  final bool isAr;
  final String code;
  final VoidCallback onCopy;

  const _AloneStrip({
    required this.isAr,
    required this.code,
    required this.onCopy,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: GestureDetector(
        onTap: onCopy,
        behavior: HitTestBehavior.opaque,
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.06),
            borderRadius: BorderRadius.circular(UiRadius.md),
            border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.people_alt_rounded,
                    size: 15,
                    color: Colors.white.withValues(alpha: 0.75),
                  ),
                  const SizedBox(width: 7),
                  Flexible(
                    child: Text(
                      isAr
                          ? 'شارك الرمز لينضم الآخرون'
                          : 'Share the code so others can join',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: UiType.display(
                        Colors.white.withValues(alpha: 0.82),
                        size: 11.5,
                        weight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    code,
                    style: UiType.display(
                      Colors.white,
                      size: 16,
                      weight: FontWeight.w800,
                      letterSpacing: 3,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Icon(
                    Icons.copy_rounded,
                    size: 14,
                    color: Colors.white.withValues(alpha: 0.6),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ── Participant tiles ────────────────────────────────────────────────────────
class _ParticipantGrid extends StatelessWidget {
  final bool isAr;
  final int remoteCount;
  final bool localReciting;
  final bool remoteReciting;
  final bool micOn;

  const _ParticipantGrid({
    required this.isAr,
    required this.remoteCount,
    required this.localReciting,
    required this.remoteReciting,
    required this.micOn,
  });

  @override
  Widget build(BuildContext context) {
    final tiles = <Widget>[
      _ParticipantTile(
        name: isAr ? 'أنت' : 'You',
        reciting: localReciting,
        muted: !micOn,
        isLocal: true,
        isAr: isAr,
      ),
      for (int i = 0; i < remoteCount; i++)
        _ParticipantTile(
          name: isAr ? 'مشارك ${i + 1}' : 'Guest ${i + 1}',
          reciting: remoteReciting,
          muted: false,
          isLocal: false,
          isAr: isAr,
        ),
    ];

    // Explicit rows of Expanded tiles instead of a Wrap with computed sizes:
    // the grid fills the stage at any width/height and can never spill into a
    // surprise extra run from rounding.
    return LayoutBuilder(
      builder: (context, box) {
        final int columns = tiles.length <= 1 ? 1 : 2;
        final int rows = (tiles.length / columns).ceil();
        const double gap = 10;
        return Column(
          children: [
            for (int r = 0; r < rows; r++) ...[
              if (r > 0) const SizedBox(height: gap),
              Expanded(
                child: Row(
                  children: [
                    for (int col = 0; col < columns; col++) ...[
                      if (col > 0) const SizedBox(width: gap),
                      Expanded(
                        child: () {
                          final int i = r * columns + col;
                          return i < tiles.length
                              ? tiles[i]
                              : const SizedBox.shrink();
                        }(),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ],
        );
      },
    );
  }
}

class _ParticipantTile extends StatelessWidget {
  final String name;
  final bool reciting;
  final bool muted;
  final bool isLocal;
  final bool isAr;

  const _ParticipantTile({
    required this.name,
    required this.reciting,
    required this.muted,
    required this.isLocal,
    required this.isAr,
  });

  @override
  Widget build(BuildContext context) {
    const Color speaking = Color(0xFF3DDC84);
    return LayoutBuilder(builder: (context, box) {
      final bool compact = box.maxHeight < 138;
      final double avatarSize = compact ? 40 : 52;
      return AnimatedContainer(
        duration: UiMotion.fast,
        curve: Curves.easeOutCubic,
        decoration: BoxDecoration(
          // A soft tonal lift instead of a flat slab — the reciter's tile
          // warms to green, exactly the cue Meet uses for the active speaker.
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: reciting
                ? const [Color(0xFF1B2A21), Color(0xFF131A16)]
                : const [Color(0xFF21252D), Color(0xFF15181D)],
          ),
          borderRadius: BorderRadius.circular(UiRadius.lg),
          border: Border.all(
            color: reciting
                ? speaking.withValues(alpha: 0.85)
                : Colors.white.withValues(alpha: 0.08),
            width: reciting ? 1.6 : 1,
          ),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Stack(
              clipBehavior: Clip.none,
              children: [
                UiPulseRing(
                  color: speaking,
                  size: avatarSize,
                  enabled: reciting,
                  maxScale: 1.30,
                  child: AnimatedContainer(
                    duration: UiMotion.fast,
                    curve: Curves.easeOutCubic,
                    width: avatarSize,
                    height: avatarSize,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: reciting
                          ? speaking.withValues(alpha: 0.20)
                          : Colors.white.withValues(alpha: 0.08),
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      name.isEmpty
                          ? '?'
                          : String.fromCharCode(name.runes.first),
                      style: UiType.display(
                        Colors.white,
                        size: compact ? 16 : 19,
                      ),
                    ),
                  ),
                ),
                Positioned(
                  bottom: -2,
                  right: -2,
                  child: Container(
                    width: compact ? 18 : 20,
                    height: compact ? 18 : 20,
                    decoration: BoxDecoration(
                      color: const Color(0xFF12141A),
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: const Color(0xFF1A1D23),
                        width: 2,
                      ),
                    ),
                    alignment: Alignment.center,
                    child: Icon(
                      muted ? Icons.mic_off_rounded : Icons.mic_rounded,
                      size: compact ? 9 : 10,
                      color: muted
                          ? const Color(0xFFFF6B6B)
                          : Colors.white.withValues(alpha: 0.7),
                    ),
                  ),
                ),
              ],
            ),
            SizedBox(height: compact ? 7 : 9),
            // Frosted name pill; a green dot marks the current reciter.
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3.5),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.28),
                borderRadius: BorderRadius.circular(UiRadius.pill),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (reciting) ...[
                    Container(
                      width: 6,
                      height: 6,
                      decoration: const BoxDecoration(
                        color: speaking,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 5),
                  ],
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 112),
                    child: Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: UiType.display(
                        Colors.white,
                        size: compact ? 11 : 12,
                        weight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            if (!compact) ...[
              const SizedBox(height: 5),
              AnimatedOpacity(
                duration: UiMotion.fast,
                opacity: reciting ? 1 : 0,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                  decoration: BoxDecoration(
                    color: speaking.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(UiRadius.xs),
                  ),
                  child: Text(
                    isAr ? 'يتلو الآن' : 'Reciting',
                    style: UiType.display(
                      speaking,
                      size: 10.5,
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      );
    });
  }
}

// ── Control bar ─────────────────────────────────────────────────────────────
class _ControlBar extends StatelessWidget {
  final bool isAr;
  final bool micOn;
  final bool speakerOn;
  final VoidCallback onToggleMic;
  final VoidCallback onToggleSpeaker;
  final VoidCallback onInvite;
  final VoidCallback onLeave;

  const _ControlBar({
    required this.isAr,
    required this.micOn,
    required this.speakerOn,
    required this.onToggleMic,
    required this.onToggleSpeaker,
    required this.onInvite,
    required this.onLeave,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
        decoration: BoxDecoration(
          color: const Color(0xFF1B1D22),
          borderRadius: BorderRadius.circular(UiRadius.lg),
          border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
        ),
        child: Row(
          children: [
            Expanded(
              child: _ControlButton(
                icon: micOn ? Icons.mic_rounded : Icons.mic_off_rounded,
                label: isAr ? 'ميكروفون' : 'Mic',
                active: micOn,
                onTap: onToggleMic,
              ),
            ),
            Expanded(
              child: _ControlButton(
                icon: speakerOn
                    ? Icons.volume_up_rounded
                    : Icons.volume_off_rounded,
                label: isAr ? 'الصوت' : 'Audio',
                active: speakerOn,
                onTap: onToggleSpeaker,
              ),
            ),
            Expanded(
              child: _ControlButton(
                icon: Icons.person_add_alt_1_rounded,
                label: isAr ? 'دعوة' : 'Invite',
                active: true,
                onTap: onInvite,
              ),
            ),
            Expanded(
              child: _LeaveButton(
                label: isAr ? 'مغادرة' : 'Leave',
                onTap: onLeave,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ControlButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool active;
  final VoidCallback onTap;

  const _ControlButton({
    required this.icon,
    required this.label,
    required this.active,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    // Circular tonal key, the Meet / Telegram shape. Muted turns the whole
    // key red so "you are not being heard" is impossible to miss.
    const Color danger = Color(0xFFFF6B6B);
    final Color fg = active ? Colors.white : danger;
    final Color bg = active
        ? Colors.white.withValues(alpha: 0.10)
        : danger.withValues(alpha: 0.18);
    return Tooltip(
      message: label,
      waitDuration: const Duration(milliseconds: 400),
      child: UiPressable(
        onTap: () {
          HapticFeedback.lightImpact();
          onTap();
        },
        scale: 0.92,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(color: bg, shape: BoxShape.circle),
                alignment: Alignment.center,
                child: Icon(icon, size: 20, color: fg),
              ),
              const SizedBox(height: 4),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: UiType.display(
                  Colors.white.withValues(alpha: 0.72),
                  size: 10,
                  weight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _LeaveButton extends StatelessWidget {
  final String label;
  final VoidCallback onTap;

  const _LeaveButton({required this.label, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: label,
      waitDuration: const Duration(milliseconds: 400),
      child: UiPressable(
        onTap: () {
          HapticFeedback.heavyImpact();
          onTap();
        },
        scale: 0.92,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 42,
                height: 42,
                decoration: const BoxDecoration(
                  color: Color(0xFFE5484D),
                  shape: BoxShape.circle,
                ),
                alignment: Alignment.center,
                child: const Icon(
                  Icons.call_end_rounded,
                  size: 20,
                  color: Colors.white,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: UiType.display(
                  Colors.white.withValues(alpha: 0.72),
                  size: 10,
                  weight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ── Small pieces ────────────────────────────────────────────────────────────
class _RoomIconButton extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  const _RoomIconButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      waitDuration: const Duration(milliseconds: 400),
      child: UiPressable(
        onTap: () {
          HapticFeedback.lightImpact();
          onTap();
        },
        scale: 0.92,
        child: Container(
          width: 38,
          height: 38,
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.07),
            borderRadius: BorderRadius.circular(UiRadius.sm),
          ),
          alignment: Alignment.center,
          child: Icon(icon, size: 21, color: Colors.white),
        ),
      ),
    );
  }
}

class _ElapsedChip extends StatefulWidget {
  final DateTime? startedAt;

  const _ElapsedChip({required this.startedAt});

  @override
  State<_ElapsedChip> createState() => _ElapsedChipState();
}

class _ElapsedChipState extends State<_ElapsedChip> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _sync();
  }

  @override
  void didUpdateWidget(covariant _ElapsedChip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.startedAt != oldWidget.startedAt) _sync();
  }

  void _sync() {
    _timer?.cancel();
    _timer = null;
    if (widget.startedAt != null) {
      _timer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() {});
      });
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  String get _elapsed {
    final started = widget.startedAt;
    if (started == null) return '';
    final d = DateTime.now().difference(started);
    final h = d.inHours;
    final m = d.inMinutes.remainder(60);
    final s = d.inSeconds.remainder(60);
    final two = (int v) => v.toString().padLeft(2, '0');
    return h > 0 ? '${two(h)}:${two(m)}:${two(s)}' : '${two(m)}:${two(s)}';
  }

  @override
  Widget build(BuildContext context) {
    final started = widget.startedAt;
    return Container(
      height: 32,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.07),
        borderRadius: BorderRadius.circular(UiRadius.pill),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(
              color: started == null
                  ? Colors.white.withValues(alpha: 0.4)
                  : const Color(0xFF3DDC84),
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 6),
          Text(
            started == null ? '--:--' : _elapsed,
            style: UiType.display(
              Colors.white.withValues(alpha: 0.72),
              size: 11,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}
