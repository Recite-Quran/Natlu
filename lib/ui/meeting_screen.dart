import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';

import '../core/app_state.dart';
import '../core/onboarding_coach.dart';
import '../core/maglis_link_service.dart';
import '../core/platform_utils.dart';
import '../maglis/maglis_controller.dart';
import '../maglis/maglis_core.dart';
import 'design/ui_style.dart';
import 'widgets/dialogs/app_guide_dialogs.dart';
import 'widgets/dialogs/dialog_base.dart';
import 'widgets/first_run_hints.dart';

Color _contrastInk(Color bg) =>
    bg.computeLuminance() > 0.45 ? Colors.black : Colors.white;

/// Neutral elevated fill that avoids warm beige/yellow tinting on Light & Sepia
/// while staying crisp on OLED Dark.
Color _subtleFill(ThemeColors c, bool isDark) => isDark
    ? Colors.white.withValues(alpha: 0.08)
    : c.text.withValues(alpha: 0.055);

/// Ultra-subtle neutral border hairline.
Color _hairlineBorder(ThemeColors c, bool isDark) => isDark
    ? Colors.white.withValues(alpha: 0.10)
    : c.text.withValues(alpha: 0.09);

/// Quran Meeting Entry & Live Session Sheet — built directly on [AppBottomSheet].
class MeetingScreen extends StatefulWidget {
  final String? initialCode;

  const MeetingScreen({super.key, this.initialCode});

  /// Mirrors [MaglisPlatform.isSpeakerOn] for backward compatibility.
  static bool get speakerEnabled => MaglisPlatform.isSpeakerOn;
  static set speakerEnabled(bool value) {
    unawaited(MaglisPlatform.setUserSpeaker(value));
  }

  /// Opens the meeting entry sheet over the Mushaf.
  static Future<void> open(BuildContext context, {String? initialCode}) {
    return AppSheets.show<void>(
      context,
      useRootNavigator: true,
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

  bool _busy = false;
  bool _joining = false;
  bool _hadFiveDigits = false;

  String? _toast;
  Timer? _toastTimer;

  @override
  void initState() {
    super.initState();
    _codeCtrl.addListener(_onCodeChanged);

    final code = widget.initialCode;
    if (code != null && code.isNotEmpty) {
      final extracted = _extractRoomCode(code) ?? '';
      _codeCtrl.text = extracted;
      _hadFiveDigits = extracted.length == 5;
      if (extracted.length == 5) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          final maglis = MaglisController.instance;
          if (!maglis.inSession) {
            if (!PlatformCapabilities.isWeb) {
              // On Web, browsers block WebRTC mic capture & remote audio autoplay
              // until a real user gesture; pre-fill the code and let the user tap Join.
              _join();
            }
          } else if (maglis.roomCode != extracted) {
            _showToast(
              _isAr
                  ? 'أنت بالفعل في اجتماع آخر'
                  : 'You are already in another meeting',
            );
          }
        });
      }
    }
  }

  void _onCodeChanged() {
    final bool isFive = _codeCtrl.text.trim().length == 5;
    if (isFive && !_hadFiveDigits) {
      HapticFeedback.selectionClick();
    }
    _hadFiveDigits = isFive;
  }

  @override
  void dispose() {
    _toastTimer?.cancel();
    _codeCtrl.removeListener(_onCodeChanged);
    _codeCtrl.dispose();
    _codeFocus.dispose();
    super.dispose();
  }

  bool get _isAr => AppState.instance.isArabic;

  bool get _isLocked =>
      _busy || _joining || MaglisController.instance.isLeaving;

  // ── Actions ────────────────────────────────────────────────────────────────

  Future<void> _startNewMeeting() async {
    if (_isLocked) return;
    _codeFocus.unfocus();
    unawaited(OnboardingCoach.instance.markSeen(CoachTipId.meetingEntry));
    setState(() => _busy = true);
    unawaited(HapticFeedback.mediumImpact());
    final app = AppState.instance;
    final ok = await MaglisController.instance.startSession(
      isHost: true,
      page: app.currentMushafPage.value,
      surah: app.lastSurah,
      ayah: app.lastAyah,
    );
    if (!mounted) return;
    setState(() => _busy = false);
    if (ok) {
      unawaited(MaglisPlatform.applyPreferredSpeaker());
    } else {
      _showToast(
        _isAr
            ? 'تعذر بدء الاجتماع. تحقق من الصلاحيات والاتصال.'
            : 'Could not start meeting. Check permissions and connection.',
      );
    }
  }

  Future<void> _join() async {
    if (_isLocked) return;
    final code = _extractRoomCode(_codeCtrl.text) ?? _codeCtrl.text.trim();
    if (code.length != 5) {
      _codeFocus.requestFocus();
      _showToast(_isAr ? 'أدخل رمزاً من ٥ أرقام' : 'Enter a 5-digit code');
      return;
    }
    if (_codeCtrl.text != code) {
      _codeCtrl.text = code;
    }
    _codeFocus.unfocus();
    unawaited(OnboardingCoach.instance.markSeen(CoachTipId.meetingEntry));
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
      unawaited(HapticFeedback.mediumImpact());
      unawaited(MaglisPlatform.applyPreferredSpeaker());
    } else {
      final String msg = switch (result) {
        MaglisJoinResult.notFound =>
          _isAr ? 'لم يتم العثور على هذا الاجتماع' : 'Meeting not found',
        MaglisJoinResult.full =>
          _isAr ? 'الاجتماع ممتلئ (٤ كحد أقصى)' : 'Meeting is full (max 4)',
        _ =>
          _isAr
              ? 'تعذر الانضمام. تحقق من الاتصال وحاول مجدداً.'
              : 'Could not join. Check connection and try again.',
      };
      _showToast(msg);
    }
  }

  Future<void> _pasteCode() async {
    try {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      final code = _extractRoomCode(data?.text ?? '');
      if (code != null) {
        unawaited(HapticFeedback.selectionClick());
        _codeCtrl.value = TextEditingValue(
          text: code,
          selection: TextSelection.collapsed(offset: code.length),
        );
      } else {
        _showToast(
          _isAr
              ? 'لا يوجد رمز اجتماع في الحافظة'
              : 'No meeting code found in clipboard',
        );
      }
    } catch (_) {
      _showToast(
        _isAr ? 'تعذر القراءة من الحافظة' : 'Could not read clipboard',
      );
    }
  }

  void _showToast(
    String msg, {
    Duration duration = const Duration(milliseconds: 2000),
  }) {
    if (!mounted) return;
    _toastTimer?.cancel();
    setState(() => _toast = msg);
    _toastTimer = Timer(duration, () {
      if (!mounted) return;
      setState(() => _toast = null);
    });
  }

  void _close() {
    final NavigatorState nav = Navigator.of(context);
    if (nav.canPop()) nav.pop();
  }

  void _showHelp() {
    showDialog<void>(
      context: context,
      barrierColor: DialogTokens.barrierColor,
      builder: (_) => const MaglisExplanationDialog(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final maglis = MaglisController.instance;
    return AppBottomSheet(
      isFixed: false,
      extraListenable: maglis,
      builder: (context, c, isAr, isDark) {
        return Stack(
          clipBehavior: Clip.none,
          children: [
            SingleChildScrollView(
              physics: const ClampingScrollPhysics(),
              child: maglis.inSession
                  ? _CallSessionSheet(
                      onHide: _close,
                      onLeave: () async {
                        final nav = Navigator.of(context);
                        if (nav.canPop()) nav.pop();
                        await MaglisController.instance.leaveSession();
                      },
                    )
                  : _MeetingEntryBody(
                      c: c,
                      isDark: isDark,
                      isAr: isAr,
                      codeCtrl: _codeCtrl,
                      codeFocus: _codeFocus,
                      busy: _busy,
                      joining: _joining,
                      onNewMeeting: _startNewMeeting,
                      onJoin: _join,
                      onPaste: _pasteCode,
                      onHelp: _showHelp,
                      onClose: _close,
                    ),
            ),
            _ToastPillOverlay(toast: _toast, c: c, topOffset: 4),
          ],
        );
      },
    );
  }
}

// ══════════════════════════════════════════════════════════════════════════════
// 1. ENTRY SHEET — DIRECT, MODERN, ZERO FLUFF
// ══════════════════════════════════════════════════════════════════════════════

class _MeetingEntryBody extends StatelessWidget {
  final ThemeColors c;
  final bool isDark;
  final bool isAr;
  final TextEditingController codeCtrl;
  final FocusNode codeFocus;
  final bool busy;
  final bool joining;
  final VoidCallback onNewMeeting;
  final VoidCallback onJoin;
  final VoidCallback onPaste;
  final VoidCallback onHelp;
  final VoidCallback onClose;

  const _MeetingEntryBody({
    required this.c,
    required this.isDark,
    required this.isAr,
    required this.codeCtrl,
    required this.codeFocus,
    required this.busy,
    required this.joining,
    required this.onNewMeeting,
    required this.onJoin,
    required this.onPaste,
    required this.onHelp,
    required this.onClose,
  });

  @override
  Widget build(BuildContext context) {
    final Color fieldFill = _subtleFill(c, isDark);
    final Color line = _hairlineBorder(c, isDark);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 2, 12, 6),
          child: Row(
            children: [
              _HeaderCircleAction(
                icon: Icons.help_outline_rounded,
                c: c,
                isDark: isDark,
                onTap: onHelp,
              ),
              Expanded(
                child: Text(
                  isAr ? 'الاجتماع' : 'Meeting',
                  textAlign: TextAlign.center,
                  style: UiType.title(c.text, isAr: isAr, size: 17),
                ),
              ),
              _HeaderCircleAction(
                icon: Icons.close_rounded,
                c: c,
                isDark: isDark,
                onTap: onClose,
              ),
            ],
          ),
        ),

        // Non-blocking first-time inline tip (managed by OnboardingCoach)
        const ContextualInlineTip(
          tipId: CoachTipId.meetingEntry,
          textAr: 'أنشئ غرفة وشارك رمزها، أو أدخل رمزاً من ٥ أرقام للانضمام.',
          textEn:
              'Create a room and share its code, or enter a 5-digit code to join.',
          padding: EdgeInsets.fromLTRB(18, 4, 18, 2),
        ),

        // 1. Primary "New meeting" button
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 10, 18, 0),
          child: SizedBox(
            height: 50,
            child: FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: c.primary,
                foregroundColor: c.onPrimary,
                disabledBackgroundColor: c.primary.withValues(alpha: 0.45),
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
              onPressed: (busy || joining) ? null : onNewMeeting,
              child: busy
                  ? SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(
                        strokeWidth: 2.2,
                        color: c.onPrimary,
                      ),
                    )
                  : Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        MeetingLogoIcon(
                          size: 20,
                          color: c.onPrimary,
                          lensColor: c.onPrimary,
                        ),
                        const SizedBox(width: 9),
                        Text(
                          isAr ? 'اجتماع جديد' : 'New meeting',
                          style: UiType.button(c.onPrimary, size: 15),
                        ),
                      ],
                    ),
            ),
          ),
        ),

        // Clean "or" separator
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
          child: Row(
            children: [
              Expanded(child: Container(height: 1, color: line)),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                child: Text(
                  isAr ? 'أو' : 'or',
                  style: UiType.caption(c.muted, size: 12),
                ),
              ),
              Expanded(child: Container(height: 1, color: line)),
            ],
          ),
        ),

        // 2. Join with room code
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 0, 18, 20),
          child: ValueListenableBuilder<TextEditingValue>(
            valueListenable: codeCtrl,
            builder: (context, value, _) {
              final String trimmed = value.text.trim();
              final bool ready = trimmed.length == 5;
              final bool hasText = trimmed.isNotEmpty;

              return Row(
                children: [
                  Expanded(
                    child: SizedBox(
                      height: 50,
                      child: TextField(
                        controller: codeCtrl,
                        focusNode: codeFocus,
                        keyboardType: TextInputType.number,
                        textInputAction: TextInputAction.done,
                        textDirection: hasText
                            ? TextDirection.ltr
                            : (isAr ? TextDirection.rtl : TextDirection.ltr),
                        inputFormatters: const [_MeetingCodeInputFormatter()],
                        onSubmitted: (_) {
                          if (ready) onJoin();
                        },
                        style: UiType.display(
                          c.text,
                          size: 16,
                          weight: FontWeight.w700,
                          letterSpacing: hasText ? 3.0 : 0,
                        ),
                        decoration: InputDecoration(
                          hintText: isAr ? 'رمز الاجتماع' : 'Meeting ID',
                          hintTextDirection: isAr
                              ? TextDirection.rtl
                              : TextDirection.ltr,
                          hintStyle: UiType.caption(c.muted, size: 14),
                          filled: true,
                          fillColor: fieldFill,
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 13,
                          ),
                          prefixIcon: Icon(
                            Icons.dialpad_rounded,
                            size: 19,
                            color: ready ? c.primary : c.muted,
                          ),
                          suffixIcon: hasText
                              ? IconButton(
                                  icon: Icon(
                                    Icons.cancel_rounded,
                                    size: 18,
                                    color: c.muted,
                                  ),
                                  onPressed: () {
                                    HapticFeedback.selectionClick();
                                    codeCtrl.clear();
                                  },
                                )
                              : TextButton(
                                  onPressed: onPaste,
                                  style: TextButton.styleFrom(
                                    foregroundColor: c.primary,
                                    minimumSize: const Size(48, 40),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                    ),
                                  ),
                                  child: Text(
                                    isAr ? 'لصق' : 'Paste',
                                    style: UiType.display(
                                      c.primary,
                                      size: 13,
                                      weight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(14),
                            borderSide: BorderSide(color: line, width: 1),
                          ),
                          enabledBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(14),
                            borderSide: BorderSide(color: line, width: 1),
                          ),
                          focusedBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(14),
                            borderSide: BorderSide(
                              color: c.primary,
                              width: 1.5,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  SizedBox(
                    height: 50,
                    child: FilledButton(
                      style: FilledButton.styleFrom(
                        backgroundColor: c.primary,
                        foregroundColor: c.onPrimary,
                        disabledBackgroundColor: fieldFill,
                        disabledForegroundColor: c.muted,
                        elevation: 0,
                        padding: const EdgeInsets.symmetric(horizontal: 20),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                      onPressed: (!ready || busy || joining) ? null : onJoin,
                      child: joining
                          ? SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2.2,
                                color: c.onPrimary,
                              ),
                            )
                          : Text(
                              isAr ? 'انضمام' : 'Join',
                              style: UiType.button(
                                ready ? c.onPrimary : c.muted,
                                size: 14.5,
                              ),
                            ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ],
    );
  }
}

class _HeaderCircleAction extends StatelessWidget {
  final IconData icon;
  final ThemeColors c;
  final bool isDark;
  final VoidCallback onTap;

  const _HeaderCircleAction({
    required this.icon,
    required this.c,
    required this.isDark,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: _subtleFill(c, isDark),
      shape: const CircleBorder(),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: SizedBox(
          width: 34,
          height: 34,
          child: Icon(icon, size: 19, color: c.textSecondary),
        ),
      ),
    );
  }
}

// ══════════════════════════════════════════════════════════════════════════════
// 2. COMPACT 2-ROW LIVE SESSION SHEET
//    Row 1: Hide pill · Live room count · Tappable room code (zero overflow)
//    Row 2: 4 aligned eye-comfort controls (Audio · Mute · Invite · End/Leave)
// ══════════════════════════════════════════════════════════════════════════════

class _CallSessionSheet extends StatefulWidget {
  final VoidCallback onHide;
  final Future<void> Function() onLeave;

  const _CallSessionSheet({required this.onHide, required this.onLeave});

  @override
  State<_CallSessionSheet> createState() => _CallSessionSheetState();
}

class _CallSessionSheetState extends State<_CallSessionSheet> {
  final GlobalKey _inviteAnchorKey = GlobalKey();
  bool _justCopied = false;
  String? _toast;
  Timer? _toastTimer;
  Timer? _copyTimer;

  bool get _isAr => AppState.instance.isArabic;

  @override
  void dispose() {
    _toastTimer?.cancel();
    _copyTimer?.cancel();
    super.dispose();
  }

  void _showToast(
    String msg, {
    Duration duration = const Duration(milliseconds: 1800),
  }) {
    if (!mounted) return;
    _toastTimer?.cancel();
    setState(() => _toast = msg);
    _toastTimer = Timer(duration, () {
      if (!mounted) return;
      setState(() => _toast = null);
    });
  }

  void _copyCode() {
    final code = MaglisController.instance.roomCode;
    if (code.isEmpty) return;
    OnboardingCoach.instance.markSeen(CoachTipId.meetingRoom);
    Clipboard.setData(ClipboardData(text: MaglisLinkService.formatUrl(code)));
    HapticFeedback.selectionClick();
    _copyTimer?.cancel();
    setState(() => _justCopied = true);
    _copyTimer = Timer(const Duration(milliseconds: 1800), () {
      if (mounted) setState(() => _justCopied = false);
    });
    _showToast(_isAr ? 'تم نسخ رابط الاجتماع' : 'Meeting link copied');
  }

  Rect? _shareOrigin() {
    final ctx = _inviteAnchorKey.currentContext ?? context;
    final render = ctx.findRenderObject();
    if (render is RenderBox && render.hasSize) {
      final offset = render.localToGlobal(Offset.zero);
      if (render.size.width > 0 && render.size.height > 0) {
        return offset & render.size;
      }
    }
    return null;
  }

  Future<void> _invite() async {
    final maglis = MaglisController.instance;
    if (maglis.participantCount >= 4) {
      unawaited(HapticFeedback.selectionClick());
      _showToast(_isAr ? 'الاجتماع ممتلئ (٤/٤)' : 'Meeting is full (4/4)');
      return;
    }
    final code = maglis.roomCode;
    if (code.isEmpty) return;
    unawaited(HapticFeedback.lightImpact());
    unawaited(OnboardingCoach.instance.markSeen(CoachTipId.meetingRoom));
    final text = MaglisLinkService.formatInviteText(code, isArabic: _isAr);
    try {
      await SharePlus.instance.share(
        ShareParams(text: text, sharePositionOrigin: _shareOrigin()),
      );
    } catch (_) {
      if (mounted) _copyCode();
    }
  }

  Future<void> _toggleMic() async {
    unawaited(HapticFeedback.lightImpact());
    await MaglisController.instance.toggleMic();
    if (mounted) setState(() {});
  }

  Future<void> _toggleSpeaker() async {
    unawaited(HapticFeedback.lightImpact());
    final next = !MaglisPlatform.isSpeakerOn;
    await MaglisPlatform.setUserSpeaker(next);
    if (!mounted) return;
    _showToast(
      next
          ? (_isAr ? 'مكبر الصوت مفعّل' : 'Speaker on')
          : (PlatformCapabilities.isMobile
                ? (_isAr ? 'سماعة الأذن' : 'Earpiece')
                : (_isAr ? 'تم كتم الصوت الوارد' : 'Audio muted')),
      duration: const Duration(milliseconds: 1500),
    );
  }

  Future<void> _retryConnections() async {
    unawaited(HapticFeedback.lightImpact());
    _showToast(_isAr ? 'جاري إعادة الاتصال...' : 'Reconnecting...');
    await MaglisController.instance.retryConnections();
  }

  Future<void> _leave() async {
    if (MaglisController.instance.isLeaving) return;
    unawaited(HapticFeedback.heavyImpact());
    await widget.onLeave();
  }

  String _formatMemberCount(int count, bool isAr) {
    final int clamped = count.clamp(1, 4);
    return isAr ? '${QuranTypography.toArabicDigits(clamped)}/٤' : '$clamped/4';
  }

  late final Listenable _liveSessionListenable = Listenable.merge([
    AppState.instance.themeAndLanguageListenable,
    MaglisController.instance,
    MaglisPlatform.speakerNotifier,
  ]);

  @override
  Widget build(BuildContext context) {
    final app = AppState.instance;
    final maglis = MaglisController.instance;

    return ListenableBuilder(
      listenable: _liveSessionListenable,
      builder: (context, _) {
        final ThemeColors c = app.colors;
        final bool isDark = app.isDarkMode;
        final bool isAr = app.isArabic;
        final bool isMobile = PlatformCapabilities.isMobile;
        final bool micOn = !maglis.isMicMuted;
        final bool speakerOn = MaglisPlatform.isSpeakerOn;
        final int count =
            (maglis.participantCount > 0 ? maglis.participantCount : 1).clamp(
              1,
              4,
            );
        final bool isFull = maglis.participantCount >= 4;
        final double tintAlpha = isDark ? 0.20 : 0.12;
        final String displayCode = maglis.roomCode.isEmpty
            ? '-----'
            : formatMaglisCode(maglis.roomCode, isArabic: isAr);
        final String countLabel = _formatMemberCount(count, isAr);
        final Color chipBg = _subtleFill(c, isDark);

        return Stack(
          clipBehavior: Clip.none,
          children: [
            Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // 1. Clean borderless typographic header (zero pills / zero grey boxes)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      return FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.center,
                        child: ConstrainedBox(
                          constraints: BoxConstraints(
                            minWidth: constraints.maxWidth,
                          ),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            crossAxisAlignment: CrossAxisAlignment.center,
                            children: [
                              // Start: Zoom meeting badge · Room ID (tap to copy) | Live count
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Container(
                                    width: 24,
                                    height: 24,
                                    decoration: BoxDecoration(
                                      color: c.primary,
                                      borderRadius: BorderRadius.circular(7),
                                    ),
                                    alignment: Alignment.center,
                                    child: MeetingLogoIcon(
                                      size: 14,
                                      color: c.onPrimary,
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  InkWell(
                                    onTap: _copyCode,
                                    borderRadius: BorderRadius.circular(8),
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 4,
                                        vertical: 4,
                                      ),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Directionality(
                                            textDirection: TextDirection.ltr,
                                            child: Text(
                                              displayCode,
                                              style: UiType.display(
                                                _justCopied
                                                    ? c.primary
                                                    : c.text,
                                                size: 16,
                                                weight: FontWeight.w700,
                                                letterSpacing: 1.0,
                                              ),
                                            ),
                                          ),
                                          const SizedBox(width: 5),
                                          Icon(
                                            _justCopied
                                                ? Icons.check_rounded
                                                : Icons.copy_rounded,
                                            size: 14,
                                            color: _justCopied
                                                ? c.primary
                                                : c.muted,
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                  Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                    ),
                                    child: Container(
                                      width: 1,
                                      height: 14,
                                      color: _hairlineBorder(c, isDark),
                                    ),
                                  ),
                                  Semantics(
                                    label: isAr
                                        ? 'المشاركون في الغرفة: $count من 4'
                                        : 'Participants in room: $count of 4',
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Container(
                                          width: 6,
                                          height: 6,
                                          decoration: BoxDecoration(
                                            color: c.green,
                                            shape: BoxShape.circle,
                                          ),
                                        ),
                                        const SizedBox(width: 6),
                                        Icon(
                                          Icons.people_outline_rounded,
                                          size: 16,
                                          color: c.textSecondary,
                                        ),
                                        const SizedBox(width: 4),
                                        Directionality(
                                          textDirection: TextDirection.ltr,
                                          child: AnimatedSwitcher(
                                            duration: UiMotion.fast,
                                            child: Text(
                                              countLabel,
                                              key: ValueKey(countLabel),
                                              style: UiType.display(
                                                c.textSecondary,
                                                size: 13.5,
                                                weight: FontWeight.w600,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(width: 12),

                              // End: Clean borderless Hide button
                              InkWell(
                                onTap: widget.onHide,
                                borderRadius: BorderRadius.circular(8),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 4,
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text(
                                        isAr ? 'إخفاء' : 'Hide',
                                        style: UiType.display(
                                          c.textSecondary,
                                          size: 13.5,
                                          weight: FontWeight.w600,
                                        ),
                                      ),
                                      const SizedBox(width: 2),
                                      Icon(
                                        Icons.keyboard_arrow_down_rounded,
                                        size: 18,
                                        color: c.textSecondary,
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
                Divider(
                  height: 1,
                  thickness: 0.7,
                  color: _hairlineBorder(c, isDark),
                ),
                const SizedBox(height: 12),

                if (maglis.natFailedPeer != null)
                  _ReconnectBar(
                    c: c,
                    isDark: isDark,
                    isAr: isAr,
                    onRetry: _retryConnections,
                  ),

                const ContextualInlineTip(
                  tipId: CoachTipId.meetingRoom,
                  textAr:
                      'شارك الرمز لدعوة حتى ٤ أفراد، واضغط إخفاء لمتابعة المصحف.',
                  textEn:
                      'Share the code to invite up to 4 people — tap Hide to read the Mushaf.',
                  padding: EdgeInsets.fromLTRB(14, 0, 14, 10),
                ),

                // 2. Compact 4-button dock: Audio · Mute · Invite · End/Leave
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
                  child: Row(
                    children: [
                      Expanded(
                        child: _CallDockButton(
                          icon: speakerOn
                              ? Icons.volume_up_outlined
                              : (isMobile
                                    ? Icons.hearing_rounded
                                    : Icons.volume_off_outlined),
                          label: speakerOn
                              ? (isAr ? 'مكبر الصوت' : 'Audio')
                              : (isMobile
                                    ? (isAr ? 'سماعة الأذن' : 'Earpiece')
                                    : (isAr ? 'مكتوم' : 'Off')),
                          bg: speakerOn
                              ? c.primary.withValues(alpha: tintAlpha)
                              : chipBg,
                          fg: speakerOn ? c.primary : c.textSecondary,
                          labelColor: speakerOn ? c.primary : c.textSecondary,
                          onTap: _toggleSpeaker,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: _CallDockButton(
                          icon: micOn
                              ? Icons.mic_none_rounded
                              : Icons.mic_off_rounded,
                          label: micOn
                              ? (isAr ? 'كتم' : 'Mute')
                              : (isAr ? 'إلغاء الكتم' : 'Unmute'),
                          bg: micOn
                              ? chipBg
                              : c.error.withValues(alpha: tintAlpha),
                          fg: micOn ? c.text : c.error,
                          labelColor: micOn ? c.textSecondary : c.error,
                          onTap: _toggleMic,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: KeyedSubtree(
                          key: _inviteAnchorKey,
                          child: _CallDockButton(
                            icon: isFull
                                ? Icons.group_outlined
                                : Icons.ios_share_rounded,
                            label: isFull
                                ? (isAr ? 'ممتلئ' : 'Full')
                                : (isAr ? 'دعوة' : 'Invite'),
                            bg: chipBg,
                            fg: isFull ? c.muted : c.text,
                            labelColor: c.textSecondary,
                            onTap: _invite,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: _CallDockButton(
                          icon: Icons.call_end_rounded,
                          label: isAr ? 'مغادرة' : 'Leave',
                          bg: c.error,
                          fg: _contrastInk(c.error),
                          labelColor: c.error,
                          onTap: _leave,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            _ToastPillOverlay(toast: _toast, c: c, topOffset: 4),
          ],
        );
      },
    );
  }
}

class _CallDockButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color bg;
  final Color fg;
  final Color labelColor;
  final VoidCallback onTap;

  const _CallDockButton({
    required this.icon,
    required this.label,
    required this.bg,
    required this.fg,
    required this.labelColor,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(13),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            AnimatedContainer(
              duration: UiMotion.fast,
              width: double.infinity,
              height: 42,
              decoration: BoxDecoration(
                color: bg,
                borderRadius: BorderRadius.circular(13),
              ),
              alignment: Alignment.center,
              child: Icon(icon, size: 20, color: fg),
            ),
            const SizedBox(height: 4),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: UiType.display(
                labelColor,
                size: 11,
                weight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ReconnectBar extends StatelessWidget {
  final ThemeColors c;
  final bool isDark;
  final bool isAr;
  final VoidCallback onRetry;

  const _ReconnectBar({
    required this.c,
    required this.isDark,
    required this.isAr,
    required this.onRetry,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
      child: Material(
        color: _subtleFill(c, isDark),
        borderRadius: BorderRadius.circular(UiRadius.xs),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onRetry,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            child: Row(
              children: [
                Icon(Icons.wifi_off_rounded, size: 14, color: c.warning),
                const SizedBox(width: 7),
                Expanded(
                  child: Text(
                    isAr
                        ? 'الاتصال ضعيف مع أحد المشاركين'
                        : 'Weak connection with a participant',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: UiType.display(
                      c.text,
                      size: 11.5,
                      weight: FontWeight.w500,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  isAr ? 'إعادة' : 'Retry',
                  style: UiType.display(
                    c.warning,
                    size: 11.5,
                    weight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ToastPillOverlay extends StatelessWidget {
  final String? toast;
  final ThemeColors c;
  final double topOffset;

  const _ToastPillOverlay({
    required this.toast,
    required this.c,
    required this.topOffset,
  });

  @override
  Widget build(BuildContext context) {
    return Positioned(
      left: 16,
      right: 16,
      top: topOffset,
      child: IgnorePointer(
        child: AnimatedSwitcher(
          duration: UiMotion.fast,
          child: toast == null
              ? const SizedBox.shrink(key: ValueKey('no_toast'))
              : Align(
                  key: const ValueKey('toast'),
                  alignment: Alignment.center,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: c.text,
                      borderRadius: BorderRadius.circular(UiRadius.pill),
                    ),
                    child: Text(
                      toast!,
                      maxLines: 2,
                      textAlign: TextAlign.center,
                      style: UiType.display(
                        c.surface,
                        size: 12,
                        weight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
        ),
      ),
    );
  }
}

// ══════════════════════════════════════════════════════════════════════════════
// INPUT HELPERS
// ══════════════════════════════════════════════════════════════════════════════

String _normalizeAllDigits(String input) {
  String out = normalizeArabicDigits(input);
  const String persian = '۰۱۲۳۴۵۶۷۸۹';
  for (int i = 0; i < persian.length; i++) {
    out = out.replaceAll(persian[i], '$i');
  }
  return out;
}

final RegExp _meetingUriPattern = RegExp(r'(?:https?://|natlu://)\S+');
final RegExp _exactFiveDigitsPattern = RegExp(r'(?<!\d)(\d{5})(?!\d)');
final RegExp _nonDigitPattern = RegExp(r'\D');

String? _extractRoomCode(String raw) {
  final normalized = _normalizeAllDigits(raw).trim();
  if (normalized.isEmpty) return null;

  final uriMatch = _meetingUriPattern.firstMatch(normalized);
  if (uriMatch != null) {
    final uri = Uri.tryParse(uriMatch.group(0)!);
    if (uri != null) {
      final fromUri = MaglisLinkService.extractRoomCode(uri);
      if (fromUri != null) return fromUri;
    }
  }

  final exactFive = _exactFiveDigitsPattern.firstMatch(normalized);
  if (exactFive != null) return exactFive.group(1);

  final digitsOnly = normalized.replaceAll(_nonDigitPattern, '');
  if (digitsOnly.length == 5) return digitsOnly;
  return null;
}

class _MeetingCodeInputFormatter extends TextInputFormatter {
  const _MeetingCodeInputFormatter();

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    final raw = newValue.text;
    final extracted = _extractRoomCode(raw);
    if (extracted != null && raw.length > 5) {
      return TextEditingValue(
        text: extracted,
        selection: TextSelection.collapsed(offset: extracted.length),
      );
    }
    final normalized =
        _normalizeAllDigits(raw).replaceAll(_nonDigitPattern, '');
    final clamped = normalized.length > 5
        ? normalized.substring(0, 5)
        : normalized;
    return TextEditingValue(
      text: clamped,
      selection: TextSelection.collapsed(offset: clamped.length),
    );
  }
}
