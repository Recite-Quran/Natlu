import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/app_state.dart';
import '../../l10n/l10n.dart';
import '../design/ui_style.dart';
import 'slow_steps.dart';

/// Shown above the bottom bar while the engine that follows a recitation gets
/// ready: how much of its model is downloaded, or how far opening it is.
class EngineLoadingBar extends StatelessWidget {
  const EngineLoadingBar({super.key});

  /// Opening a model takes up to 8 s on a slow phone and reports nothing. So the
  /// bar goes by time: 90% after 8 s, then ever slower, and never quite full.
  static double _expected(double seconds) => 1 - math.exp(-seconds / 3.5);

  /// An engine that opens at once needs no bar.
  static const int _hiddenSteps = 3;

  @override
  Widget build(BuildContext context) =>
      ValueListenableBuilder<ModelDownloadProgress>(
        valueListenable: AppState.instance.modelDownloadNotifier,
        builder: (context, download, _) {
          final l10n = context.l10n;
          if (download.isDownloading) {
            final int done = download.loadedMB.toInt();
            final int total = download.totalMB.toInt();
            return _Bar(
              label: l10n.downloadRunning,
              detail: l10n.digits(total > 0 ? '$done / $total MB' : '$done MB'),
              value: download.progress,
            );
          }
          return SlowSteps(
            builder: (_, step) => step < _hiddenSteps
                ? const SizedBox.shrink()
                : _Bar(
                    label: l10n.enginePreparing,
                    value: _expected(
                      step * SlowSteps.every.inMilliseconds / 1000,
                    ),
                  ),
          );
        },
      );
}

class _Bar extends StatelessWidget {
  final String label;
  final String? detail;
  final double? value;

  const _Bar({required this.label, this.detail, required this.value});

  @override
  Widget build(BuildContext context) {
    final app = AppState.instance;
    final c = app.colors;
    return Container(
      constraints: const BoxConstraints(maxWidth: 340),
      padding: const EdgeInsets.fromLTRB(16, 11, 16, 14),
      decoration: UiFill.note(c, app.isDarkMode),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(label, style: UiType.display(c.text, size: 13.5)),
              ),
              if (detail case final detail?)
                Text(
                  detail,
                  textDirection: TextDirection.ltr,
                  style: UiType.number(c.primary, size: 13, letterSpacing: 0),
                ),
            ],
          ),
          const SizedBox(height: 10),
          LinearProgressIndicator(
            value: value,
            minHeight: 5,
            borderRadius: BorderRadius.circular(UiRadius.pill),
            color: c.primary,
            backgroundColor: c.primary.withValues(alpha: 0.18),
          ),
        ],
      ),
    );
  }
}
