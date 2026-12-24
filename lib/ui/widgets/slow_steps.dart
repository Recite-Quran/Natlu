import 'dart:async';

import 'package:flutter/material.dart';

/// Rebuilds [builder] ten times a second, for what keeps moving while a page is
/// open. Every frame draws the whole Mushaf page again, so moving at the full
/// rate would keep a processor core busy for one small icon.
class SlowSteps extends StatefulWidget {
  static const Duration every = Duration(milliseconds: 100);

  final Widget Function(BuildContext context, int step) builder;

  const SlowSteps({super.key, required this.builder});

  @override
  State<SlowSteps> createState() => _SlowStepsState();
}

class _SlowStepsState extends State<SlowSteps> {
  late final Timer _timer;
  int _step = 0;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(SlowSteps.every, (_) {
      // Rests while a sheet or a dialog covers it.
      if (ModalRoute.isCurrentOf(context) ?? true) setState(() => _step++);
    });
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _step);
}
