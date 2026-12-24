import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:recite_quran/recite_quran.dart';
import 'package:the_great_quran/engine/offline_engine.dart';
import 'package:the_great_quran/engine/word_aligner.dart';

class _Text extends QuranMetadataService {
  _Text(this.rawJson);

  @override
  final Map<String, dynamic> rawJson;

  @override
  Future<void> loadData() async {}
}

QuranRepository _loadQuran() {
  final packages = jsonDecode(
      File('.dart_tool/package_config.json').readAsStringSync())['packages'];
  final root = (packages as List)
      .firstWhere((p) => p['name'] == 'recite_quran')['rootUri'] as String;
  return QuranRepository(_Text(jsonDecode(
      File.fromUri(Uri.parse('$root/assets/model/ordered_quran_phonemes.json'))
          .readAsStringSync()) as Map<String, dynamic>));
}

final _sound = RegExp('(.)\\1*[\u064B-\u0652]*');

/// Hears every ayah of [surah] word for word, [step] sounds at a time, and
/// returns the words that end up marked as skipped. [leaveOut] is not recited.
Future<List<String>> _wronglySkipped(PhonemeAlignmentIsolate aligner,
    QuranRepository quran, int surah, int step,
    {String? leaveOut}) async {
  await quran.loadSurahAsync(surah);
  final words = quran.getSurahWords(surah);
  final sounds = [for (final w in words) w.phoneme.replaceAll(' ', '')];
  String name(int i) =>
      '$surah:${words[i].ayah}:${words[i].wordInAyah + 1}';
  final skipped = <int>{};
  final sub = aligner.wordStream.listen(
      (e) => e.isRed ? skipped.add(e.wordId) : skipped.remove(e.wordId));
  aligner
    ..updateConfig(LegacyRecitationEngine.defaultConfig)
    ..setSurahReference(
        sounds.join(), LegacyRecitationEngine.calculateBoundaries(sounds),
        surahNumber: surah, forceClear: true);
  for (int from = 0, to = 0; from < words.length; from = to) {
    while (to < words.length && words[to].ayah == words[from].ayah) {
      to++;
    }
    aligner.jumpToWord(from);
    final heard = _sound.allMatches([
      for (int i = from; i < to; i++)
        if (name(i) != leaveOut) sounds[i],
    ].join()).toList();
    for (int i = step; i < heard.length + step; i += step) {
      final text = heard.take(i).map((m) => m[0]).join();
      aligner.syncStream(text, List.filled(text.length, .1), i == step);
    }
  }
  await pumpEventQueue();
  await sub.cancel();
  return [for (final i in skipped) name(i)];
}

void main() {
  test('Al-Baqarah recited without a mistake shows none', () async {
    final quran = _loadQuran();
    for (final step in [1, 2, 3]) {
      expect(await _wronglySkipped(WordAligner(), quran, 2, step), isEmpty,
          reason: '$step sounds at a time');
    }
  });

  test('a word that was left out still counts as skipped', () async {
    final quran = _loadQuran();
    final skipped =
        await _wronglySkipped(WordAligner(), quran, 2, 1, leaveOut: '2:5:7');
    expect(skipped, ['2:5:7']);
  });
}
