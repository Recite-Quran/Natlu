import 'dart:convert';
import 'dart:ffi' show DynamicLibrary;
import 'dart:io';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quran_tarteel/quran_tarteel.dart' show QuranRepository;
import 'package:recite_quran/recite_quran.dart' as rq;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:the_great_quran/core/page_anchor.dart';
import 'package:the_great_quran/mushaf/mushaf_provider.dart';

const _istiadha = 'ءaعuuذuبiلaaهiمiنaشaيطaaنiرaجiiم';

String _root(String package) {
  final file = File('.dart_tool/package_config.json').absolute;
  final config = jsonDecode(
    file.readAsStringSync(),
  ) as Map<String, dynamic>;
  final p = (config['packages'] as List)
      .cast<Map<String, dynamic>>()
      .firstWhere((p) => p['name'] == package);
  // A package beside this one has a path that starts at the file.
  return Directory.fromUri(file.uri.resolve(p['rootUri'] as String)).path;
}

typedef _Words = List<String> Function(int surah, int ayah);

/// Hands-free discovery on real pages, spelled by either engine, with the slips
/// a speech model makes. Prints what it measures.
/// Every how many pages: `--dart-define=step=5` measures twice as many.
const _step = int.fromEnvironment('step', defaultValue: 10);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final pages = <int, List<(int, int)>>{};
  late QuranRepository primary;
  late rq.QuranRepository fallback;

  setUpAll(() async {
    // Elsewhere QVP_LIB names it, as in .github/workflows/deploy.yml.
    if (Platform.isWindows) {
      DynamicLibrary.open('${_root('qvp_flutter')}/windows/qvp_ffi.dll');
    }
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (_) async => '${Directory.current.path}/build/test_support',
    );
    await MushafProvider.instance.loadData();
    primary = QuranRepository()
      ..loadJsonString(
        File('${_root('quran_tarteel')}/assets/words_phonemes.json')
            .readAsStringSync(),
      );
    fallback = rq.QuranRepository(
      rq.QuranMetadataService(
        phonemeJsonString: File(
          '${_root('recite_quran')}/assets/model/ordered_quran_phonemes.json',
        ).readAsStringSync(),
      ),
    );
    await fallback.loadSurahAsync(1);
    for (var s = 1; s <= 114; s++) {
      for (var a = 1; a <= primary.getSurah(s).length; a++) {
        final page = MushafProvider.instance.getPageForAyah(s, a)!;
        (pages[page] ??= []).add((s, a));
      }
    }
  });

  bool fallbackSound(int c) =>
      rq.PhoneticSearch.normalizeQuery(String.fromCharCode(c)).isNotEmpty;

  void measure(
    String name,
    _Words words,
    bool Function(int) isSound,
    String istiadha,
    String letters,
    double noise, {
    required double maxWrong,
    required double maxMissed,
    required double maxFalse,
  }) {
    final random = Random(7);
    final sound = <int, bool>{};
    String slip(String text) {
      final out = StringBuffer();
      for (final c in text.split('')) {
        if (random.nextDouble() >= noise) {
          out.write(c);
          continue;
        }
        final other = letters[random.nextInt(letters.length)];
        switch (random.nextInt(3)) {
          case 0:
            out.write(other);
          case 1:
            out.write('$c$other');
        }
      }
      return out.toString();
    }

    PageAnchorCoordinator<int> coordinator(int page) => PageAnchorCoordinator(
          wordsOf: (scope) => [
            for (final (s, a) in scope.ayahs) // the Basmalah is asked for too
              for (final (i, w) in words(s, a).indexed)
                (surah: s, ayah: a, wordInAyah: i, phonemes: w),
          ],
          isSound: (c) => sound[c] ??= isSound(c),
          istiadha: istiadha,
        )..arm(PageAnchorScope(pageNumber: page, ayahs: pages[page]!.toSet()));

    /// Streams [text]; the answer and how many characters it took.
    (PageAnchorCoord, int)? hear(int page, String text, {String talk = ''}) {
      final c = coordinator(page);
      if (talk.isNotEmpty) {
        final r = c.evaluate(0, epoch: 0, phonemes: talk, isFinal: true);
        if (r != null) return (r.target, 0);
      }
      for (var n = 3; n < text.length + 3; n += 3) {
        final done = n >= text.length;
        final r = c.evaluate(
          n,
          epoch: 1,
          phonemes: text.substring(0, min(n, text.length)),
          isFinal: done,
        );
        if (r != null) return (r.target, n);
      }
      return null;
    }

    var total = 0, wrongAyah = 0, wrongWord = 0, missed = 0, chars = 0;
    var talked = 0, talkedMissed = 0, talkedWrong = 0;
    var foreign = 0, falseLocks = 0, babble = 0, babbleLocks = 0;
    final examples = <String>[];
    for (var page = 1; page <= 604; page += _step) {
      final ayahs = pages[page]!;
      for (final (i, (s, a)) in ayahs.indexed) {
        // Goes on into the next ayah of the page, as a reciter does.
        final text = slip([
          for (final (s, a) in ayahs.skip(i).take(2)) ...words(s, a),
        ].join());
        total++;
        final heard = hear(page, text);
        if (heard == null) {
          missed++;
          if (examples.length < 12) examples.add('missed $s:$a p$page');
        } else {
          chars += heard.$2;
          if (heard.$1.surah != s || heard.$1.ayah != a) {
            wrongAyah++;
            if (examples.length < 12) {
              examples.add('$s:$a -> ${heard.$1} after ${heard.$2}');
            }
          } else if (heard.$1.wordInAyah != 0) {
            wrongWord++;
          }
        }
        if (i % 3 == 0) {
          // The same after a few seconds of talk.
          final other = pages[(page + 300) % 604 + 1]!.first;
          final talk = slip(words(other.$1, other.$2).join());
          talked++;
          final after = hear(
            page,
            text,
            talk: talk.substring(0, min(30, talk.length)),
          );
          if (after == null) {
            talkedMissed++;
          } else if (after.$1.surah != s || after.$1.ayah != a) {
            talkedWrong++;
          }
          final away = pages[(page + 97 + i) % 604 + 1]!;
          final (fs, fa) = away[random.nextInt(away.length)];
          foreign++;
          if (hear(page, slip(words(fs, fa).join())) != null) falseLocks++;
          babble++;
          final noiseText = String.fromCharCodes([
            for (var k = 0; k < 60; k++)
              letters.codeUnitAt(random.nextInt(letters.length)),
          ]);
          if (hear(page, noiseText) != null) babbleLocks++;
        }
      }
    }
    String pct(int n, int of) => '${(100 * n / of).toStringAsFixed(1)}%';
    // ignore: avoid_print
    print('$name noise $noise: $total ayahs, wrong ayah ${pct(wrongAyah, total)}, '
        'later word ${pct(wrongWord, total)}, missed ${pct(missed, total)}, '
        'after ${(chars / (total - missed)).toStringAsFixed(1)} chars | '
        'after talk: missed ${pct(talkedMissed, talked)}, wrong '
        '${pct(talkedWrong, talked)} | another page locks '
        '${pct(falseLocks, foreign)} | babble locks ${pct(babbleLocks, babble)}'
        '\n   ${examples.join('\n   ')}');
    expect(wrongAyah / total, lessThanOrEqualTo(maxWrong));
    expect(missed / total, lessThanOrEqualTo(maxMissed));
    expect(babbleLocks, 0);
    expect(falseLocks / foreign, lessThanOrEqualTo(maxFalse));
  }

  for (final (noise, wrong, missed) in [
    (0.0, 0.0, 0.005),
    (0.08, 0.006, 0.015),
    (0.15, 0.015, 0.07),
  ]) {
    test('Primary finds the recited ayah, noise $noise', () {
      measure(
        'Primary',
        (s, a) => primary.getVerse(s, a).phonemeWords,
        (_) => true,
        _istiadha,
        'aiuءبتجحدرسعفقكلمنهوي',
        noise,
        maxWrong: wrong,
        maxMissed: missed,
        maxFalse: 0.05,
      );
    });
    test('Fallback finds the recited ayah, noise $noise', () {
      List<String> words(int s, int a) => fallback.getVerse(s, a)!.phonemeWords;
      measure(
        'Fallback',
        words,
        fallbackSound,
        'ءعۥذبلاهمنشيطانرجۦم',
        'ءبتجحدرسعفقكلمنهويَُِ',
        noise,
        maxWrong: wrong,
        maxMissed: missed,
        maxFalse: 0.05,
      );
    });
  }

  group('what comes before the recitation', () {
    PageAnchorCoordinator<int> arm(int page) => PageAnchorCoordinator(
          wordsOf: (scope) => [
            for (final (s, a) in scope.ayahs)
              for (final (i, w)
                  in primary.getVerse(s, a).phonemeWords.indexed)
                (surah: s, ayah: a, wordInAyah: i, phonemes: w),
          ],
          isSound: (_) => true,
          istiadha: _istiadha,
        )..arm(PageAnchorScope(pageNumber: page, ayahs: pages[page]!.toSet()));
    String say(int s, int a) => primary.getVerse(s, a).phonemeWords.join();
    PageAnchorResolution<int>? hear(PageAnchorCoordinator<int> c, String text) {
      for (var n = 1; n <= text.length; n++) {
        final r = c.evaluate(
          n,
          epoch: 1,
          phonemes: text.substring(0, n),
          isFinal: false,
        );
        if (r != null) return r;
      }
      return null;
    }

    test('Isti\'adha and Basmalah select nothing, on any page', () {
      for (var page = 2; page <= 604; page += 7) {
        final opening = '$_istiadha${say(1, 1)}';
        final c = arm(page);
        expect(hear(c, opening), isNull, reason: 'page $page');
        expect(c.isArmed, isTrue);
        final c2 = arm(page);
        expect(hear(c2, say(1, 1)), isNull, reason: 'page $page');
        final (s, a) = pages[page]!.last;
        final ambiguous = hear(arm(page), say(s, a)) == null;
        final r = hear(arm(page), '$opening${say(s, a)}');
        if (ambiguous) continue;
        expect((r?.target.surah, r?.target.ayah), (s, a));
        expect(r!.livePrefix, opening);
      }
    });

    test('on the first page the Basmalah is an ayah', () {
      expect(
        hear(arm(1), '$_istiadha${say(1, 1)}')?.target,
        (surah: 1, ayah: 1, wordInAyah: 0),
      );
    });

    test('recitation may start in the middle of an ayah', () {
      final words = primary.getVerse(2, 255).phonemeWords;
      expect(
        hear(arm(42), words.skip(20).join())?.target,
        (surah: 2, ayah: 255, wordInAyah: 20),
      );
    });
  });
}
