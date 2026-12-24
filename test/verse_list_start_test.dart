import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quran_tarteel/quran_tarteel.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:the_great_quran/core/app_state.dart';
import 'package:the_great_quran/core/highlighting_controller.dart';
import 'package:the_great_quran/verse_list/verse_list_view.dart';
import 'package:the_great_quran/verse_list/verse_row.dart';

void main() {
  testWidgets('the verse list opens at its ayah before the text is loaded', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final repository = QuranRepository();
    final controller = HighlightingController(initialSurah: 2, initialAyah: 200)
      ..selectCoordinate(2, 200);
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: VerseListView(
            controller: controller,
            repository: repository,
            isRecording: false,
            onToggleRecord: () {},
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 500));
    expect(tester.takeException(), isNull);
    expect(find.byType(VerseRow), findsNothing);

    // The list loads the text by itself and must then show it.
    for (int i = 0; i < 100 && !repository.isLoaded; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pump();
    }
    expect(repository.isLoaded, isTrue);
    for (int i = 0; i < 30; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('verse_2_200')), findsOneWidget);

    // Where the reader scrolls to is where the list opens next time.
    await tester.timedDrag(
      find.byType(VerseListView),
      const Offset(0, -2000),
      const Duration(milliseconds: 600),
    );
    for (int i = 0; i < 50; i++) {
      await tester.pump(const Duration(milliseconds: 100)); // It rolls on.
    }
    final app = AppState.instance;
    expect(app.lastSurah, 2);
    expect(app.lastAyah, greaterThan(200));
    expect(find.byKey(ValueKey('verse_2_${app.lastAyah}')), findsOneWidget);
  });
}
