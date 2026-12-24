import 'dart:math' as math;

/// One thing on a line of the page that can be tapped, in screen pixels.
class TapTarget {
  /// Position in the page's words, or in its decorations for an ayah number.
  final int index;
  final bool isNumber;
  final double left, right;

  /// Whether it may take a little room from its neighbours: an ayah number, or
  /// a yellow word.
  final bool isEased;

  const TapTarget({
    required this.index,
    required this.isNumber,
    required this.left,
    required this.right,
    required this.isEased,
  });

  double get width => right - left;
}

/// Shares a line of the page between its words and ayah numbers.
///
/// Ayah numbers and yellow words are easier to hit than they look: a small one
/// reaches out until it is as wide as a finger, a wide one hardly at all. What
/// it takes comes from the space around it, then from the edge of a long
/// neighbour. A short neighbour gives nothing and stays as easy to tap.
abstract final class TapZones {
  /// A comfortable width for a finger.
  static const double comfortable = 44;

  /// What even a wide target reaches out on each side.
  static const double minReach = 4;

  /// A neighbour always keeps this much of its own width...
  static const double keep = 30;

  /// ...and never gives more than this on one side.
  static const double maxGive = 8;

  /// The target for a tap at [x], where [hit] is the one the page found by
  /// itself. [line] holds every target of that line, in any order.
  static TapTarget resolve(double x, TapTarget hit, List<TapTarget> line) {
    final sorted = [...line]
      ..sort((a, b) => (a.left + a.right).compareTo(b.left + b.right));
    for (int i = 0; i < sorted.length; i++) {
      if (!sorted[i].isEased) continue;
      final (left, right) = zone(sorted, i);
      if (x >= left && x < right) return sorted[i];
    }
    if (!hit.isEased) return hit;
    // Beside the zone of the target the page found: it belongs to the neighbour.
    final at = sorted.indexWhere(
      (t) => t.index == hit.index && t.isNumber == hit.isNumber,
    );
    if (at < 0) return hit;
    final next = x < (hit.left + hit.right) / 2 ? at - 1 : at + 1;
    return next >= 0 && next < sorted.length ? sorted[next] : hit;
  }

  /// Where an eased target starts and ends. At the end of a line it is open: how
  /// far from the text a tap still counts is up to the page.
  static (double, double) zone(List<TapTarget> sorted, int i) => (
    i == 0
        ? double.negativeInfinity
        : sorted[i].left -
              _reach(
                sorted[i],
                sorted[i - 1],
                sorted[i].left - sorted[i - 1].right,
              ),
    i == sorted.length - 1
        ? double.infinity
        : sorted[i].right +
              _reach(
                sorted[i],
                sorted[i + 1],
                sorted[i + 1].left - sorted[i].right,
              ),
  );

  /// How far [target] reaches towards [neighbour], [gap] pixels away. Boxes of
  /// joined letters can overlap, which makes the gap negative.
  static double _reach(TapTarget target, TapTarget neighbour, double gap) {
    if (neighbour.isEased) return gap / 2;
    final wanted = math.max(minReach, (comfortable - target.width) / 2);
    final give = ((neighbour.width - keep) / 2).clamp(0.0, maxGive);
    return math.max(gap / 2, math.min(wanted, gap + give));
  }
}
