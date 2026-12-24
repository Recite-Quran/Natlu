import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:the_great_quran/app/hands_free_mode.dart';
import 'package:the_great_quran/core/highlighting_controller.dart';
import 'package:the_great_quran/engine/recitation_engine.dart';

class _Engine implements RecitationEngine {
  PageAnchorScope? scope;
  final armed = <int>[];
  final targets = <(int, int?)>[];

  @override
  bool get isPageAnchorArmed => scope != null;
  @override
  void armPageAnchor(PageAnchorScope scope) {
    this.scope = scope;
    armed.add(scope.pageNumber);
  }

  @override
  void setTarget({required int surah, int? ayah, int wordInAyah = 0}) {
    scope = null;
    targets.add((surah, ayah));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Pages of ten ayahs of surah 2: page 1 has 1-10, page 2 has 11-20.
void main() {
  late HighlightingController ctrl;
  late _Engine engine;
  late ValueNotifier<int> page;
  late ValueNotifier<bool> mushaf;
  late bool recording;
  late HandsFreeMode mode;
  late List<(int, int)> chosen;

  setUp(() {
    ctrl = HighlightingController(initialSurah: 2);
    engine = _Engine();
    page = ValueNotifier(1);
    mushaf = ValueNotifier(true);
    recording = false;
    chosen = [];
    ctrl.onCoordinateSelected = (
      surah,
      ayah, {
      bool preserveOtherSurahStates = false,
      bool clearTargetSurah = true,
    }) {
      if (ayah != null) engine.setTarget(surah: surah, ayah: ayah);
    };
    mode = HandsFreeMode(
      controller: ctrl,
      engine: engine,
      page: page,
      isMushaf: mushaf,
      isRecording: () => recording,
      ayahsOn: (p) => [for (var a = p * 10 - 9; a <= p * 10; a++) (2, a)],
      onChosen: (s, a) => chosen.add((s, a)),
    );
  });
  tearDown(() {
    mode.dispose();
    ctrl.dispose();
  });

  void record() {
    recording = true;
    mode.sync();
  }

  /// As the engine reports it: it has stopped waiting and follows the ayah.
  void recognize(int ayah) {
    engine.scope = null;
    mode.apply(selects: true, () {
      ctrl.setRemoteReciting(false);
      ctrl.applyPageAnchor(surah: 2, ayah: ayah, wordInAyah: 0);
    });
  }

  void turnTo(int p) {
    page.value = p;
    ctrl.clearSelection(surah: 2); // as the Mushaf does once it is at rest
  }

  test('waits only while recording with no ayah selected', () {
    ctrl.clearSelection(surah: 2);
    page.value = 2;
    expect(engine.armed, isEmpty);
    record();
    expect(engine.armed, [2]);
    expect(engine.scope!.ayahs.first, (2, 11));
    expect(mode.isWaiting, isTrue);
  });

  test('an ayah selected before recording leaves nothing to wait for', () {
    ctrl.selectCoordinate(2, 5);
    record();
    expect(engine.armed, isEmpty);
    expect(mode.isWaiting, isFalse);
  });

  test('a tap after pressing record ends the wait', () {
    record();
    ctrl.selectCoordinate(2, 4);
    expect(mode.isWaiting, isFalse);
    expect(engine.targets, [(2, 4)], reason: 'started once, not twice');
    expect(chosen, [(2, 4)]);
  });

  test('a recited ayah ends the wait and is not started again', () {
    record();
    recognize(7);
    expect(ctrl.selectedAyah, (2, 7));
    expect(mode.isWaiting, isFalse);
    expect(engine.targets, isEmpty);
    expect(engine.armed, [1]);
    expect(chosen, isEmpty);
  });

  test('does not wait again until the page is turned by hand', () {
    record();
    recognize(7);
    for (final (ayah, word) in [(7, 0), (7, 1), (8, 0), (9, 3)]) {
      ctrl.applyWordPlacement(
        WordPlaced(surah: 2, ayah: ayah, wordInAyah: word),
        ayahWordCount: 9,
      );
    }
    ctrl.applyAutoReanchored(
      const CursorReanchored(
        surah: 2, ayah: 10, wordInAyah: 0, isBackward: false,
      ),
    );
    // The recitation itself goes on to the next page.
    ctrl.applyWordPlacement(
      const WordPlaced(surah: 2, ayah: 11, wordInAyah: 0),
      ayahWordCount: 9,
    );
    page.value = 2;
    expect(engine.armed, [1]);
    turnTo(1);
    expect(engine.armed, [1, 1]);
    expect(mode.isWaiting, isTrue);
    recognize(3);
    expect(mode.isWaiting, isFalse);
  });

  test('turning pages while waiting moves the wait along', () {
    record();
    page.value = 2;
    page.value = 3;
    expect(engine.armed, [1, 2, 3]);
    ctrl.setRemoteReciting(false);
    ctrl.clearAudio();
    expect(engine.armed, [1, 2, 3], reason: 'nothing changed');
  });

  test('playing an ayah selects it', () {
    record();
    ctrl.applyPacket(
      const HighlightPacket(
        source: HighlightSource.audio,
        surah: 2,
        ayah: 6,
        isAudioPlaying: true,
        updateCoordinate: true,
      ),
    );
    expect(mode.isWaiting, isFalse);
    expect(engine.targets, [(2, 6)]);
  });

  test('the cursor of another reciter selects nothing here', () {
    record();
    ctrl.applyPacket(
      const HighlightPacket(
        source: HighlightSource.maglis,
        surah: 2,
        ayah: 6,
        isActive: true,
        updateCoordinate: true,
      ),
    );
    expect(ctrl.selectedAyah, isNull);
    expect(mode.isWaiting, isTrue);
    recognize(2);
    expect(ctrl.selectedAyah, (2, 2));
    expect(engine.armed, [1]);
  });

  test('the next take starts from the state it finds', () {
    record();
    recording = false;
    engine.scope = null;
    record();
    expect(engine.armed, [1, 1]);
  });
}
