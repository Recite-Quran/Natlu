import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:the_great_quran/core/app_state.dart';

double contrast(Color a, Color b) {
  final x = a.computeLuminance() + 0.05, y = b.computeLuminance() + 0.05;
  return math.max(x, y) / math.min(x, y);
}

/// Distance between two colours as the eye sees it (OKLab, times 100).
double distance(Color p, Color q) {
  List<double> lab(Color c) {
    double lin(double v) => v <= 0.04045
        ? v / 12.92
        : math.pow((v + 0.055) / 1.055, 2.4).toDouble();
    final r = lin(c.r), g = lin(c.g), b = lin(c.b);
    double cube(double v) => math.pow(v, 1 / 3).toDouble();
    final l = cube(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b);
    final m = cube(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b);
    final s = cube(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b);
    return [
      0.2104542553 * l + 0.793617785 * m - 0.0040720468 * s,
      1.9779984951 * l - 2.428592205 * m + 0.4505937099 * s,
      0.0259040371 * l + 0.7827717662 * m - 0.808675766 * s,
    ];
  }

  final a = lab(p), b = lab(q);
  return 100 *
      math.sqrt([
        for (int i = 0; i < 3; i++) math.pow(a[i] - b[i], 2).toDouble(),
      ].reduce((x, y) => x + y));
}

void main() {
  for (final theme in AppTheme.values) {
    final c = AppState.colorsOf(theme);
    final p = QuranHighlightPalette.fromTheme(
      colors: c,
      isDark: theme == AppTheme.black,
    );
    final ayah = Color.alphaBlend(p.activeAyahBand, c.bg);
    final word = Color.alphaBlend(p.leadWordBand, c.bg);
    final verdicts = {'green': c.green, 'amber': c.warning, 'red': c.red};

    test('${theme.name}: ink is readable and never harsh', () {
      for (final ink in [
        c.text, c.textSecondary, c.muted, c.primary, c.secondary, c.gold,
        c.info, c.indigo, ...verdicts.values,
      ]) {
        for (final paper in [c.bg, c.surface, c.surfaceHigh]) {
          expect(contrast(ink, paper), greaterThanOrEqualTo(4.5), reason: '$ink');
        }
      }
      expect(contrast(c.onPrimary, c.primary), greaterThanOrEqualTo(4.5));
      expect(contrast(c.text, c.bg), inInclusiveRange(9.5, 12.5));
    });

    test('${theme.name}: verdicts read on the verse and differ', () {
      for (final MapEntry(:key, value: ink) in verdicts.entries) {
        expect(contrast(ink, ayah), greaterThanOrEqualTo(4.5), reason: key);
        expect(contrast(ink, word), greaterThanOrEqualTo(3.7), reason: key);
        expect(distance(ink, c.text), greaterThan(12), reason: key);
      }
      expect(distance(c.green, c.warning), greaterThan(12));
      expect(distance(c.warning, c.red), greaterThan(12));
      expect(distance(c.green, c.red), greaterThan(12));
      for (final band in [p.greenBand, p.yellowBand, p.redBand]) {
        expect(
          contrast(c.text, Color.alphaBlend(band, c.bg)),
          greaterThanOrEqualTo(7),
        );
      }
    });

    test('${theme.name}: verse is a quiet shade, current word stands out', () {
      expect(distance(ayah, c.bg), inInclusiveRange(3, 6));
      expect(distance(word, ayah), greaterThan(5.5));
    });
  }
}
