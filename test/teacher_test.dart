import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:the_great_quran/teacher/teacher.dart';

/// Writes down all that happens, in order.
class _Lesson extends TeacherVoice implements TeacherHost {
  final List<String> log = [];
  bool hasSound = true;
  bool isBroken = false;
  Completer<void>? talking;

  @override
  TeacherWord? nextWord = (surah: 2, ayah: 5, word: 3);

  static String _name(TeacherWord w) => '${w.surah}:${w.ayah}:${w.word}';

  @override
  Future<void> play(AudioSource sound) async {
    log.add('says ${(sound as UriAudioSource).tag}');
    await talking?.future;
  }

  @override
  Future<void> stop() async {
    if (talking case final t? when !t.isCompleted) t.complete();
  }

  @override
  Future<AudioSource?> soundOf(TeacherWord word, int count) async {
    if (isBroken) throw StateError('no timing');
    if (!hasSound) return null;
    return AudioSource.uri(
      Uri.parse('word:x'),
      tag: '${_name(word)}${count == 1 ? '' : ' x$count'}',
    );
  }

  @override
  void mark(TeacherWord word) => log.add('mark');
  @override
  void listenFrom(TeacherWord word, {bool after = false}) =>
      log.add('from ${after ? 'after ' : ''}${_name(word)}');
}

void main() {
  const TeacherWord before = (surah: 2, ayah: 5, word: 2);
  const TeacherWord word = (surah: 2, ayah: 5, word: 3);
  const TeacherWord later = (surah: 2, ayah: 7, word: 0);
  late _Lesson lesson;
  late Teacher teacher;

  /// What happened since the last look, after [ms].
  Future<String> after(WidgetTester tester, [int ms = 300]) async {
    await tester.pump();
    await tester.pump(Duration(milliseconds: ms));
    final said = lesson.log.join(', ');
    lesson.log.clear();
    return said;
  }

  /// The engine answers for [ms]: it wrote [letters] and hears a voice or not.
  Future<String> hears(
    WidgetTester tester,
    int letters,
    int ms, {
    bool isVoice = false,
  }) async {
    for (int t = 0; t < ms; t += 100) {
      teacher.heard(letters, isVoice: isVoice, isFinal: false);
      await tester.pump(const Duration(milliseconds: 100));
    }
    return after(tester, 0);
  }

  /// A lesson in which the reciter has already said a word.
  void lessonTest(String name, Future<void> Function(WidgetTester) body) =>
      testWidgets(name, (tester) async {
        lesson = _Lesson();
        teacher = Teacher(lesson, lesson);
        teacher.begin();
        expect(await after(tester), '', reason: 'he begins without a word');
        teacher.judged(before);
        await body(tester);
        teacher.stop();
      });

  lessonTest('a wrong word is said right, twice, then let go', (tester) async {
    teacher.judged(word, isWrong: true);
    expect(await after(tester), 'from 2:5:3, says 2:5:3');
    teacher.judged(word, isWrong: true);
    expect(await after(tester), 'from 2:5:3, says 2:5:3');
    teacher.judged(word, isWrong: true);
    expect(await after(tester), '');

    teacher.judged(later);
    teacher.judged(word, isWrong: true);
    expect(await after(tester), contains('says'), reason: 'a new try');
  });

  lessonTest('what comes late while he talks is ignored', (tester) async {
    teacher.judged(word, isWrong: true);
    teacher.judged(later, isWrong: true);
    teacher.jumped(word, later);
    teacher.heard(40, isVoice: false, isFinal: false);
    expect(await after(tester), isNot(contains('2:7')));
    expect(await hears(tester, 0, 2000), '', reason: 'nor counted later');
  });

  lessonTest('a missed part', (tester) async {
    teacher.judged(word);
    const TeacherWord next = (surah: 2, ayah: 5, word: 4);
    teacher.jumped(next, later);
    expect(await after(tester), 'from 2:5:4, says 2:5:4 x3');
    teacher.jumped(next, before);
    expect(await after(tester), '', reason: 'reading again is no mistake');
  });

  lessonTest('a word that never matches is corrected in the silence after it', (
    tester,
  ) async {
    expect(await hears(tester, 12, 1000, isVoice: true), '');
    // A long vowel: nothing new is written, but the voice is still there.
    expect(await hears(tester, 12, 3000, isVoice: true), '');
    expect(
      await hears(tester, 12, 900),
      'from 2:5:3, mark, says 2:5:3',
    );
    await after(tester);
    expect(await hears(tester, 12, 1500), '', reason: 'more patient now');
    expect(await hears(tester, 12, 300), contains('says'));
    await after(tester);
    expect(await hears(tester, 12, 2600), 'from after 2:5:3');
    await after(tester);
  });

  lessonTest('an engine that is behind is waited for', (tester) async {
    await hears(tester, 12, 300, isVoice: true);
    // It answers nothing for a while, then writes the end of the word.
    expect(await after(tester, 3000), '');
    await hears(tester, 16, 300, isVoice: true);
    teacher.judged(word);
    expect(await hears(tester, 16, 3000), '');
  });

  lessonTest('who forgot hears the next word, twice at most', (tester) async {
    await hears(tester, 3, 100, isVoice: true); // a noise
    expect(await hears(tester, 3, 8700), '');
    expect(await hears(tester, 3, 300), 'from 2:5:3, says 2:5:3');
    expect(await hears(tester, 0, 11000), 'from 2:5:3, says 2:5:3');
    expect(await hears(tester, 0, 60000), '');
  });

  lessonTest('no help while none is wanted', (tester) async {
    lesson.nextWord = null;
    await hears(tester, 40, 100, isVoice: true);
    expect(await hears(tester, 40, 60000), '');
  });

  lessonTest('without sound the page alone shows the word', (tester) async {
    lesson.hasSound = false;
    teacher.judged(word, isWrong: true);
    expect(await after(tester), 'from 2:5:3');
    lesson.isBroken = true;
    teacher.judged(word, isWrong: true);
    expect(await after(tester), 'from 2:5:3');
    expect(teacher.isTalking, isFalse, reason: 'or nobody would listen');
  });

  lessonTest('before the first word nothing is a mistake', (tester) async {
    teacher.restart();
    await hears(tester, 60, 100, isVoice: true); // the Isti'adhah
    expect(await hears(tester, 60, 60000), '');
    teacher.jumped(word, later); // starts elsewhere
    expect(await after(tester), '');
  });

  lessonTest('stopping breaks him off', (
    tester,
  ) async {
    lesson.talking = Completer();
    teacher.judged(word, isWrong: true);
    await tester.pump();
    teacher.stop();
    expect(await after(tester), 'from 2:5:3, says 2:5:3');
    teacher.judged(word, isWrong: true);
    expect(await hears(tester, 40, 60000), '');
  });

  lessonTest('after a finished surah he is silent', (tester) async {
    teacher.judged(word, isWrong: true, isLast: true);
    expect(await after(tester), contains('says'), reason: 'not finished yet');
    teacher.judged(word, isLast: true);
    expect(await hears(tester, 40, 60000), '');
  });

  test('the folder knows nothing of the app', () {
    for (final file in Directory('lib/teacher').listSync().cast<File>()) {
      expect(file.readAsStringSync(), isNot(contains("import '../")));
    }
  });
}
