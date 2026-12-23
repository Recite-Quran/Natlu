import 'package:flutter/material.dart';

import '../../core/app_state.dart';
import '../../l10n/l10n.dart';
import '../design/ui_style.dart';

/// The tiny "Tap here" drawn under a yellow word, laid out once for each
/// language and color.
abstract final class TapHereLabel {
  static TextPainter? _cached;
  static (AppLanguage, Color)? _cachedFor;

  static TextPainter of(Color ink) {
    final AppLanguage lang = AppState.instance.lang;
    if (_cached case final cached? when _cachedFor == (lang, ink)) {
      return cached;
    }
    final painter = TextPainter(
      text: TextSpan(
        text: appL10n.tapHere,
        style: TextStyle(
          color: ink,
          // The smallest legible size; bold would smudge the letters.
          fontSize: 7,
          fontWeight: FontWeight.w600,
          fontFamily: UiFont.display,
          fontFamilyFallback: UiFont.fallback,
        ),
      ),
      textAlign: TextAlign.center,
      textDirection: lang.direction,
    )..layout();
    final double width = (painter.width + 8).roundToDouble();
    painter.layout(minWidth: width, maxWidth: width);
    _cachedFor = (lang, ink);
    return _cached = painter;
  }
}
