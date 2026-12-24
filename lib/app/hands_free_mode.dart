import 'package:flutter/foundation.dart';

import '../core/highlighting_controller.dart';
import '../engine/recitation_engine.dart';

/// Hands-free mode follows one rule: while the user records on a Mushaf page
/// and no ayah is selected, the engine waits for a recitation from that page.
///
/// It is not switched on and off by the actions that select or drop an ayah.
/// Every change of the selection, the page or the layout leads to [sync], which
/// compares what should be with what is.
class HandsFreeMode {
  final HighlightingController controller;
  final RecitationEngine engine;
  final ValueListenable<int> page;
  final ValueListenable<bool> isMushaf;
  final bool Function() isRecording;

  /// The ayahs of a page, or null while they are not known.
  final Iterable<(int surah, int ayah)>? Function(int page) ayahsOn;

  /// The user chose an ayah instead of reciting one.
  final void Function(int surah, int ayah) onChosen;

  int? _waitingOn;
  bool _held = false;

  HandsFreeMode({
    required this.controller,
    required this.engine,
    required this.page,
    required this.isMushaf,
    required this.isRecording,
    required this.ayahsOn,
    required this.onChosen,
  }) {
    for (final source in _sources) {
      source.addListener(sync);
    }
  }

  List<Listenable> get _sources => [controller, page, isMushaf];

  /// Whether the next recitation selects the ayah. Until then nothing an engine
  /// still reports about the last one may move the cursor.
  bool get isWaiting => isRecording() && engine.isPageAnchorArmed;

  void sync() {
    if (_held) return;
    if (!isRecording()) {
      _waitingOn = null;
      return;
    }
    final selected = controller.selectedAyah;
    if (selected != null) {
      if (_waitingOn == null) return;
      _waitingOn = null;
      final (surah, ayah) = selected;
      if (engine.isPageAnchorArmed) engine.setTarget(surah: surah, ayah: ayah);
      onChosen(surah, ayah);
      return;
    }
    // The verse list has no page of its own: a wait that began goes on.
    if (!isMushaf.value) return;
    if (engine.isPageAnchorArmed && _waitingOn == page.value) return;
    final ayahs = ayahsOn(page.value);
    if (ayahs == null || ayahs.isEmpty) return;
    _waitingOn = page.value;
    engine.armPageAnchor(
      PageAnchorScope(pageNumber: page.value, ayahs: ayahs.toSet()),
    );
  }

  /// Runs [change], which takes several steps, and looks only at its result.
  /// With [selects] the engine already follows the ayah it selects.
  void apply(void Function() change, {bool selects = false}) {
    final bool wasHeld = _held;
    _held = true;
    try {
      change();
    } finally {
      _held = wasHeld;
      if (selects && controller.selectedAyah != null) _waitingOn = null;
      sync();
    }
  }

  void dispose() {
    for (final source in _sources) {
      source.removeListener(sync);
    }
  }
}
