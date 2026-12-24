import 'package:flutter_test/flutter_test.dart';
import 'package:quran_tarteel/quran_tarteel.dart';
import 'package:the_great_quran/core/highlighting_controller.dart';
import 'package:the_great_quran/engine/recitation_engine.dart';

void main() {
  group('HighlightingController', () {
    test('setCoordinate updates surah, ayah, and leadWord atomically', () {
      final ctrl = HighlightingController();
      ctrl.setCoordinate(1, 5, notifyCoordinator: false);

      final seen = <(int, int?, int?)>[];
      ctrl.activeAyah.addListener(() {
        seen.add((
          ctrl.targetSurah,
          ctrl.activeAyah.value,
          ctrl.getLeadWordIndex(
            surah: ctrl.targetSurah,
            ayah: ctrl.activeAyah.value ?? 0,
            totalWords: 10,
            isRecording: true,
          ),
        ));
      });

      int? notifiedSurah;
      int? notifiedAyah;
      ctrl.onCoordinateSelected = (
        s,
        a, {
        bool preserveOtherSurahStates = false,
        bool clearTargetSurah = true,
      }) {
        notifiedSurah = s;
        notifiedAyah = a;
      };

      ctrl.setCoordinate(
        18,
        3,
        leadWord: 2,
        preserveOtherSurahStates: true,
        clearTargetSurah: false,
      );

      expect(seen, equals([(18, 3, 2)]));
      expect(notifiedSurah, 18);
      expect(notifiedAyah, 3);
      ctrl.dispose();
    });

    test('ASR word completion advances activeAyah and leadWord to next ayah', () {
      final ctrl = HighlightingController();
      ctrl.setCoordinate(2, 1, notifyCoordinator: false);

      ctrl.applyPacket(
        const HighlightPacket(
          source: HighlightSource.asr,
          surah: 2,
          ayah: 1,
          cursorSurah: 2,
          cursorAyah: 2,
          leadWord: 0,
          words: [
            WordJudged(
              surah: 2,
              ayah: 1,
              wordInAyah: 2,
              verdict: WordEvaluationVerdict.correct,
            ),
          ],
          markAyahCompleted: true,
          updateCoordinate: true,
        ),
      );

      expect(ctrl.targetSurah, 2);
      expect(ctrl.activeAyah.value, 2);
      expect(ctrl.wordVerdict(2, 1, 2), WordEvaluationVerdict.correct);
      expect(ctrl.completedAyahsFor(2), contains(1));
      expect(
        ctrl.getLeadWordIndex(
          surah: 2,
          ayah: 2,
          totalWords: 5,
          isRecording: true,
        ),
        0,
      );
      ctrl.dispose();
    });

    test('getLeadWordIndex respects ASR reanchor, audio, and Majlis packets', () {
      final ctrl = HighlightingController();
      ctrl.setCoordinate(2, 10, notifyCoordinator: false);

      // Default unread scan when no explicit lead word is set.
      expect(
        ctrl.getLeadWordIndex(
          surah: 2,
          ayah: 10,
          totalWords: 5,
          isRecording: true,
        ),
        0,
      );

      // Explicit ASR reanchor positions lead word mid-ayah.
      ctrl.applyPacket(
        const HighlightPacket(
          source: HighlightSource.asr,
          cursorSurah: 2,
          cursorAyah: 11,
          leadWord: 3,
          updateCoordinate: true,
        ),
      );
      expect(
        ctrl.getLeadWordIndex(
          surah: 2,
          ayah: 11,
          totalWords: 6,
          isRecording: true,
        ),
        3,
      );

      // Audio playback uses the same lead word cursor.
      ctrl.applyPacket(
        const HighlightPacket(
          source: HighlightSource.audio,
          surah: 2,
          ayah: 11,
          leadWord: 4,
          isAudioPlaying: true,
        ),
      );
      expect(
        ctrl.getLeadWordIndex(surah: 2, ayah: 11, totalWords: 6),
        4,
      );

      // Remote Majlis playback uses the same lead word cursor.
      ctrl.clearAudio();
      ctrl.setRemoteReciting(true);
      ctrl.applyPacket(
        const HighlightPacket(
          source: HighlightSource.maglis,
          surah: 2,
          ayah: 12,
          leadWord: 1,
        ),
      );
      expect(
        ctrl.getLeadWordIndex(surah: 2, ayah: 12, totalWords: 6),
        1,
      );
      ctrl.dispose();
    });

    test('direct quran_tarteel events map red/green/yellow verdicts and cursor', () {
      final ctrl = HighlightingController();
      ctrl.startRecordingAt(1, 1);

      ctrl.applyWordPlacement(
        const WordPlaced(
          surah: 1,
          ayah: 1,
          wordInAyah: 0,
        ),
        ayahWordCount: 4,
        nextAyah: (1, 2),
      );
      ctrl.applyWordVerdict(
        const WordJudged(
          surah: 1,
          ayah: 1,
          wordInAyah: 0,
          verdict: WordEvaluationVerdict.correct,
        ),
      );
      ctrl.applyWordPlacement(
        const WordPlaced(
          surah: 1,
          ayah: 1,
          wordInAyah: 1,
        ),
        ayahWordCount: 4,
        nextAyah: (1, 2),
      );
      ctrl.applyWordVerdict(
        const WordJudged(
          surah: 1,
          ayah: 1,
          wordInAyah: 1,
          verdict: WordEvaluationVerdict.skipped,
        ),
      );
      ctrl.applyWordPlacement(
        const WordPlaced(
          surah: 1,
          ayah: 1,
          wordInAyah: 2,
        ),
        ayahWordCount: 4,
        nextAyah: (1, 2),
      );
      ctrl.applyWordVerdict(
        const WordJudged(
          surah: 1,
          ayah: 1,
          wordInAyah: 2,
          verdict: WordEvaluationVerdict.tajweedWarning,
        ),
      );

      expect(ctrl.wordVerdict(1, 1, 0), WordEvaluationVerdict.correct);
      expect(ctrl.wordVerdict(1, 1, 1), WordEvaluationVerdict.skipped);
      expect(ctrl.wordVerdict(1, 1, 2), WordEvaluationVerdict.tajweedWarning);
      expect(ctrl.isWordYellow(1, 2, surah: 1), isTrue);
      expect(
        ctrl.getLeadWordIndex(surah: 1, ayah: 1, isRecording: true),
        3,
      );

      ctrl.applyAutoReanchored(
        const CursorReanchored(
          surah: 1,
          ayah: 2,
          wordInAyah: 1,
          isBackward: false,
        ),
      );
      expect(ctrl.activeAyahCoordinate, (1, 2));
      expect(
        ctrl.getLeadWordIndex(surah: 1, ayah: 2, isRecording: true),
        1,
      );

      // Backward rewind clears forward verdicts from (surah, ayah, wordInAyah)
      // while preserving earlier words.
      ctrl.applyWordVerdict(
        const WordJudged(
          surah: 1,
          ayah: 2,
          wordInAyah: 0,
          verdict: WordEvaluationVerdict.correct,
        ),
      );
      ctrl.applyAutoReanchored(
        const CursorReanchored(
          surah: 1,
          ayah: 1,
          wordInAyah: 1,
          isBackward: true,
        ),
      );
      expect(ctrl.activeAyahCoordinate, (1, 1));
      expect(
        ctrl.getLeadWordIndex(surah: 1, ayah: 1, isRecording: true),
        1,
      );
      expect(ctrl.wordVerdict(1, 1, 0), WordEvaluationVerdict.correct);
      expect(ctrl.wordVerdict(1, 1, 1), isNull);
      expect(ctrl.wordVerdict(1, 1, 2), isNull);
      expect(ctrl.wordVerdict(1, 2, 0), isNull);
      expect(ctrl.hasAyahHighlights(1, 2), isFalse);

      ctrl.applyPageAnchor(
        surah: 1,
        ayah: 1,
        wordInAyah: 0,
        clearForward: true,
      );
      expect(ctrl.activeAyahCoordinate, (1, 1));
      expect(ctrl.wordVerdict(1, 1, 0), isNull);
      ctrl.dispose();
    });

    test('PageAnchorScope detects conditional Basmalah prefix stripping', () {
      final scope = PageAnchorScope.fromAyahs(
        pageNumber: 582,
        coords: const [
          (surah: 78, ayah: 1),
          (surah: 78, ayah: 2),
        ],
      );
      expect(scope.contains(78, 1), isTrue);
      expect(scope.contains(78, 3), isFalse);
      expect(scope.stripBasmalahPrefix, isTrue);

      final tawbahScope = PageAnchorScope.fromAyahs(
        pageNumber: 187,
        coords: const [(surah: 9, ayah: 1)],
      );
      expect(tawbahScope.stripBasmalahPrefix, isTrue);
      expect(
        const PageAnchorScope(pageNumber: 1, ayahs: {(1, 1)})
            .stripBasmalahPrefix,
        isFalse,
      );
    });

    test('verdictRevision increments on verdict changes and stays flat on lead-word ticks', () {
      final ctrl = HighlightingController(initialSurah: 1, initialAyah: 1);
      final int initialVerdictRev = ctrl.verdictRevision;
      final int initialGlobalRev = ctrl.globalRevision.value;

      // Audio word ticks advance globalRevision without touching verdictRevision.
      ctrl.applyPacket(
        const HighlightPacket(
          source: HighlightSource.audio,
          surah: 1,
          ayah: 1,
          leadWord: 0,
          isAudioPlaying: true,
        ),
      );
      ctrl.applyPacket(
        const HighlightPacket(
          source: HighlightSource.audio,
          surah: 1,
          ayah: 1,
          leadWord: 1,
          isAudioPlaying: true,
        ),
      );
      expect(ctrl.globalRevision.value, greaterThan(initialGlobalRev));
      expect(ctrl.verdictRevision, initialVerdictRev);

      // Auto-reanchor moves cursor only, leaving verdictRevision unchanged.
      ctrl.clearAudio();
      ctrl.applyAutoReanchored(
        const CursorReanchored(
          surah: 1,
          ayah: 2,
          wordInAyah: 1,
          isBackward: false,
        ),
      );
      expect(ctrl.verdictRevision, initialVerdictRev);

      // Word evaluation changes verdict -> verdictRevision increments.
      ctrl.applyWordVerdict(
        const WordJudged(
          surah: 1,
          ayah: 2,
          wordInAyah: 0,
          verdict: WordEvaluationVerdict.correct,
        ),
      );
      expect(ctrl.verdictRevision, initialVerdictRev + 1);
      expect(ctrl.hasAyahHighlights(1, 2), isTrue);

      // Clearing forward removes verdicts and bumps verdictRevision.
      final int beforeClear = ctrl.verdictRevision;
      ctrl.clearHighlightsForwardFrom(1, 2);
      expect(ctrl.hasAyahHighlights(1, 2), isFalse);
      expect(ctrl.verdictRevision, greaterThan(beforeClear));
      ctrl.dispose();
    });

    test('clearHighlightsForwardFrom preserves earlier ayahs and clears >= startAyah', () {
      final ctrl = HighlightingController(initialSurah: 1, initialAyah: 1);
      ctrl.applyWordVerdict(
        const WordJudged(
          surah: 1,
          ayah: 1,
          wordInAyah: 0,
          verdict: WordEvaluationVerdict.correct,
        ),
      );
      ctrl.applyWordVerdict(
        const WordJudged(
          surah: 1,
          ayah: 2,
          wordInAyah: 0,
          verdict: WordEvaluationVerdict.tajweedWarning,
        ),
      );
      ctrl.applyWordVerdict(
        const WordJudged(
          surah: 2,
          ayah: 1,
          wordInAyah: 0,
          verdict: WordEvaluationVerdict.skipped,
        ),
      );

      ctrl.clearHighlightsForwardFrom(1, 2);
      expect(ctrl.hasAyahHighlights(1, 1), isTrue);
      expect(ctrl.hasAyahHighlights(1, 2), isFalse);
      expect(ctrl.hasAyahHighlights(2, 1), isFalse);
      ctrl.dispose();
    });

    test('remote Maglis recitation prevents local audio from hijacking coordinates', () {
      final ctrl = HighlightingController(initialSurah: 2, initialAyah: 1);
      ctrl.applyPacket(
        const HighlightPacket(
          source: HighlightSource.maglis,
          surah: 2,
          ayah: 10,
          leadWord: 2,
          isActive: true,
        ),
      );
      expect(ctrl.isRemoteReciting, isTrue);
      expect(ctrl.activeAyahCoordinate, (2, 10));

      // Local audio tick must not move activeAyahCoordinate while remote peer recites.
      ctrl.applyPacket(
        const HighlightPacket(
          source: HighlightSource.audio,
          surah: 1,
          ayah: 1,
          leadWord: 0,
          isAudioPlaying: true,
        ),
      );
      expect(ctrl.activeAyahCoordinate, (2, 10));
      ctrl.dispose();
    });
  });
}
