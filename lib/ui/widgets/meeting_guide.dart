import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/app_state.dart';
import '../../l10n/l10n.dart';
import '../design/ui_style.dart';
import 'quran_words.dart';

/// Plays [steps] moments of a demo, then stays on the last one. With animations
/// turned off on the device, only the last one is shown.
class PlayOnce extends StatefulWidget {
  final int steps;
  final Widget Function(int step) builder;

  const PlayOnce({super.key, required this.steps, required this.builder});

  @override
  State<PlayOnce> createState() => _PlayOnceState();
}

class _PlayOnceState extends State<PlayOnce> {
  int _step = 0;

  /// Rebuilds once a step, not on every frame.
  late final Timer _timer = Timer.periodic(const Duration(milliseconds: 650), (
    timer,
  ) {
    setState(() => _step++);
    if (_step >= widget.steps) timer.cancel();
  });

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_timer.isActive && MediaQuery.disableAnimationsOf(context)) {
      _timer.cancel();
      _step = widget.steps;
    }
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(_step);
}

/// What a meeting is, in one picture: two people under the same code. One
/// recites and the same words are coloured for both, then they swap.
class MeetingDemo extends StatelessWidget {
  const MeetingDemo({super.key});

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return ExcludeSemantics(
      child: PlayOnce(
        steps: 8,
        builder: (step) {
          // Four words, a pause while the turn passes, then two more.
          final int done = step <= 4
              ? step
              : step <= 6
              ? 4
              : step - 2;
          final bool isSecondsTurn = step >= 6;
          return Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 9,
                ),
                decoration: BoxDecoration(
                  gradient: UiFill.accent(c.primary),
                  borderRadius: BorderRadius.circular(UiRadius.pill),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  textDirection: TextDirection.ltr,
                  children: [
                    MeetingLogoIcon(size: 19, color: c.onPrimary),
                    const SizedBox(width: 8),
                    Text(
                      context.l10n.digits('49882'),
                      textDirection: TextDirection.ltr,
                      style: UiType.number(
                        c.onPrimary,
                        size: 17,
                        letterSpacing: 2,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _Participant(
                    color: c.primary,
                    isReciting: !isSecondsTurn,
                    wordsDone: done,
                  ),
                  const SizedBox(width: 14),
                  _Participant(
                    color: c.cyan,
                    isReciting: isSecondsTurn,
                    wordsDone: done,
                  ),
                ],
              ),
            ],
          );
        },
      ),
    );
  }
}

/// One person of the [MeetingDemo] and the Mushaf on their phone.
class _Participant extends StatelessWidget {
  final Color color;
  final bool isReciting;
  final int wordsDone;

  const _Participant({
    required this.color,
    required this.isReciting,
    required this.wordsDone,
  });

  @override
  Widget build(BuildContext context) {
    final app = AppState.instance;
    final c = app.colors;
    final l10n = context.l10n;
    return Container(
      width: 166,
      padding: const EdgeInsets.fromLTRB(10, 16, 10, 14),
      decoration: BoxDecoration(
        color: app.isDarkMode ? c.surfaceHigh : c.surface,
        borderRadius: BorderRadius.circular(UiRadius.sheet),
        boxShadow: UiShadow.floating(app.isDarkMode),
      ),
      child: Column(
        children: [
          AnimatedContainer(
            duration: UiMotion.slow,
            padding: const EdgeInsets.all(3),
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(
                color: c.green.withValues(alpha: isReciting ? 1 : 0),
                width: 2.4,
              ),
            ),
            child: CircleAvatar(
              radius: 21,
              backgroundColor: color,
              child: Icon(
                Icons.person_rounded,
                color: UiStyleInk.on(color),
                size: 26,
              ),
            ),
          ),
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                isReciting ? Icons.mic_rounded : Icons.headphones_rounded,
                size: 16,
                color: isReciting ? c.green : c.textSecondary,
              ),
              const SizedBox(width: 5),
              Flexible(
                child: Text(
                  isReciting ? l10n.dockRecite : l10n.notesListen,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: UiType.display(
                    isReciting ? c.green : c.textSecondary,
                    size: 13.5,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          for (final (ayah, before) in const [(1, 0), (2, 4)])
            QuranWords(
              112,
              ayah,
              size: 27,
              color: c.text,
              align: TextAlign.center,
              colorOf: (i) => before + i < wordsDone ? c.green : null,
            ),
        ],
      ),
    );
  }
}

/// How a meeting goes, step by step, in the order the reader does it.
class MeetingSteps extends StatelessWidget {
  /// Only the headings, without how to do each step.
  final bool isBrief;

  const MeetingSteps({super.key, this.isBrief = false});

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final l10n = context.l10n;
    final steps = [
      (l10n.hintStartOrJoinTitle, l10n.meetingGuideStartBody),
      (l10n.hintInRoomTitle, l10n.meetingGuideShareBody),
      if (!isBrief) (l10n.meetingGuideHideTitle, l10n.meetingGuideHideBody),
      (l10n.meetingGuideReciteTitle, l10n.meetingGuideReciteBody),
    ];
    final double number = isBrief ? 30 : 34;
    return Column(
      children: [
        for (final (i, (title, body)) in steps.indexed)
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Column(
                  children: [
                    UiNumber(l10n.digits(i + 1), filled: true, size: number),
                    if (!isBrief && i < steps.length - 1)
                      Expanded(
                        child: Container(
                          width: 2,
                          margin: const EdgeInsets.symmetric(vertical: 4),
                          color: c.primary.withValues(alpha: 0.22),
                        ),
                      ),
                  ],
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Padding(
                    padding: EdgeInsets.only(
                      top: isBrief ? 5 : 6,
                      bottom: i == steps.length - 1 ? 0 : (isBrief ? 14 : 12),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(title, style: UiType.display(c.text, size: 15.5)),
                        if (!isBrief) ...[
                          const SizedBox(height: 3),
                          Text(
                            body,
                            style: UiType.body(
                              c.textSecondary,
                              size: 14,
                              height: 1.5,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}
