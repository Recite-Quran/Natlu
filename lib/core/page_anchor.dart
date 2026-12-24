import 'dart:math' show max, min;
import 'dart:typed_data';

/// Coordinate resolved when hands-free page discovery locks onto a verse on
/// the visible Mushaf page. [wordInAyah] is 0-based.
typedef PageAnchorCoord = ({int surah, int ayah, int wordInAyah});

/// Event emitted when hands-free page discovery anchors onto a verse on the
/// visible Mushaf page.
typedef PageAnchorEvent = PageAnchorCoord;

/// One word of a page, spelled in the sounds of the engine that listens.
typedef PageWord = ({int surah, int ayah, int wordInAyah, String phonemes});

/// Immutable scope of `(surah, ayah)` coordinates visible on a Mushaf page.
class PageAnchorScope {
  final int pageNumber;

  /// In reading order.
  final Set<(int surah, int ayah)> ayahs;

  const PageAnchorScope({required this.pageNumber, required this.ayahs});

  bool get isEmpty => ayahs.isEmpty;
  bool contains(int surah, int ayah) => ayahs.contains((surah, ayah));

  /// A spoken Basmalah opens the recitation, except where it is an ayah itself.
  bool get stripBasmalahPrefix => !contains(1, 1);

  /// Builds a deduplicated [PageAnchorScope] from visible `(surah, ayah)` pairs.
  factory PageAnchorScope.fromAyahs({
    required int pageNumber,
    required Iterable<({int surah, int ayah})> coords,
  }) => PageAnchorScope(
    pageNumber: pageNumber,
    ayahs: {
      for (final c in coords)
        if (c.surah > 0 && c.ayah > 0) (c.surah, c.ayah),
    },
  );
}

/// Finds where on one page a piece of recitation belongs.
///
/// Both sides are folded first: sounds an engine writes twice count once, and a
/// long vowel (`aa`) stays different from a short one.
class PageMatcher {
  /// Fewer sounds than this never select an ayah.
  static const int minSounds = 6;

  /// From here on a clear match is certain at once. A shorter one must hold for
  /// a second transcript, or be all that was said before a pause.
  static const int sureSounds = 14;

  final bool Function(int codeUnit) _isSound;
  final List<PageWord> _words;
  late final String _text;

  /// The word each sound of [_text] belongs to, and where each word begins.
  final List<int> _wordAt = [];
  final List<int> _wordStart = [];

  PageMatcher(Iterable<PageWord> words, {required bool Function(int) isSound})
    : _isSound = isSound,
      _words = words.toList(growable: false) {
    final all = StringBuffer();
    final owner = <int>[];
    for (final (i, word) in _words.indexed) {
      all.write(word.phonemes);
      owner.addAll(List.filled(word.phonemes.length, i));
    }
    final (text, source) = fold(all.toString());
    _text = text;
    for (final (i, at) in source.indexed) {
      final word = owner[at];
      _wordAt.add(word);
      while (_wordStart.length <= word) {
        _wordStart.add(i);
      }
    }
    while (_wordStart.length <= _words.length) {
      _wordStart.add(_text.length);
    }
  }

  static bool _isVowel(int code) =>
      code == 0x61 || code == 0x69 || code == 0x75; // a, i, u

  /// [text] as it is compared, and the index in [text] of each of its sounds.
  (String folded, List<int> source) fold(String text) {
    final out = StringBuffer();
    final source = <int>[];
    int last = -1, run = 0;
    for (int i = 0; i < text.length; i++) {
      final code = text.codeUnitAt(i);
      if (!_isSound(code)) continue;
      run = code == last ? run + 1 : 1;
      last = code;
      if (run > (_isVowel(code) ? 2 : 1)) continue;
      out.writeCharCode(code);
      source.add(i);
    }
    return (out.toString(), source);
  }

  /// Where the recitation at the end of [heard] (folded) begins: its first word
  /// and that word's first sound in [heard]. Only what follows [from] decides
  /// which place it is; the recitation may then turn out to begin as early as
  /// [floor]. Null while it is not clear: it may be something else, or fit more
  /// than one place on the page.
  ({PageAnchorCoord target, int start})? locate(
    String heard, {
    int from = 0,
    int? floor,
  }) {
    final query = heard.substring(from);
    final int n = query.length, m = _text.length;
    if (n < minSounds || m == 0) return null;

    // Sellers' algorithm: the fewest edits that turn the query into a piece of
    // the page, for every place such a piece can end, with where it starts.
    var cost = Int32List(n + 1), start = Int32List(n + 1);
    var nextCost = Int32List(n + 1), nextStart = Int32List(n + 1);
    for (int i = 0; i <= n; i++) {
      cost[i] = i;
    }
    final endCost = Int32List(m + 1), endStart = Int32List(m + 1);
    int best = n + 1, bestEnd = 0;
    endCost[0] = n;
    for (int j = 1; j <= m; j++) {
      final code = _text.codeUnitAt(j - 1);
      nextCost[0] = 0;
      nextStart[0] = j;
      for (int i = 1; i <= n; i++) {
        int c = cost[i - 1] + (query.codeUnitAt(i - 1) == code ? 0 : 1);
        int s = start[i - 1];
        if (cost[i] + 1 < c) {
          c = cost[i] + 1;
          s = start[i];
        }
        if (nextCost[i - 1] + 1 < c) {
          c = nextCost[i - 1] + 1;
          s = nextStart[i - 1];
        }
        nextCost[i] = c;
        nextStart[i] = s;
      }
      endCost[j] = nextCost[n];
      endStart[j] = nextStart[n];
      if (endCost[j] < best) {
        best = endCost[j];
        bestEnd = j;
      }
      (cost, nextCost) = (nextCost, cost);
      (start, nextStart) = (nextStart, start);
    }
    if (best > maxErrors(n)) return null;

    final int bestStart = endStart[bestEnd];
    int rival = n;
    for (int j = 1; j <= m; j++) {
      final bool overlaps = endStart[j] < bestEnd && j > bestStart;
      if (!overlaps && endCost[j] < rival) rival = endCost[j];
    }
    if (rival - best < minLead(n)) return null;

    var (int at, int page) = _traceBack(heard, floor ?? from, bestEnd);
    int word = _wordAt[page];
    final int begin = _wordStart[word], end = _wordStart[word + 1];
    if ((end - page) * 2 < end - begin &&
        word + 1 < _words.length &&
        end < bestEnd) {
      // Only the end of this word was heard: it starts at the next.
      word++;
      at = min(at + end - page, heard.length - 1);
    } else if (page > begin &&
        at >= page - begin &&
        heard.startsWith(_text.substring(begin, page), at - (page - begin))) {
      at -= page - begin; // what came before was taken to be a little longer
    }
    final w = _words[word];
    return (
      target: (surah: w.surah, ayah: w.ayah, wordInAyah: w.wordInAyah),
      start: at,
    );
  }

  /// Follows [heard] back from its end, which is at [pageEnd], for as long as
  /// it is this page that is recited. Returns the first sound of both. The
  /// beginning of an ayah, of a word and of speech are likely places to begin.
  (int heard, int page) _traceBack(String heard, int floor, int pageEnd) {
    const int miss = -2, likely = 3;
    final int n = heard.length - floor;
    final int m = min(pageEnd, n + maxErrors(n) + 2);
    var above = Int32List(m + 1), row = Int32List(m + 1);
    for (int j = 0; j <= m; j++) {
      above[j] = j * miss;
    }
    int best = -1 << 30;
    (int, int) start = (heard.length - 1, pageEnd - 1);
    for (int i = 1; i <= n; i++) {
      final code = heard.codeUnitAt(heard.length - i);
      row[0] = i * miss;
      for (int j = 1; j <= m; j++) {
        final int page = pageEnd - j;
        final bool same = _text.codeUnitAt(page) == code;
        final int score = max(
          above[j - 1] + (same ? 1 : miss),
          max(above[j], row[j - 1]) + miss,
        );
        row[j] = score;
        final int total =
            score +
            (_wordStart[_wordAt[page]] != page
                ? 0
                : _words[_wordAt[page]].wordInAyah == 0
                ? 2 * likely
                : likely) +
            (i == n ? likely : 0);
        if (total > best) {
          best = total;
          start = (heard.length - i, page);
        }
      }
      (above, row) = (row, above);
    }
    return start;
  }

  /// The index in [raw] where the first sound of [target] begins, given that
  /// the folded sound at [at] does. Folding joins it with an equal sound before
  /// it, as in `rahiim-maalik`, and only the word itself says what is its own.
  int cut(String raw, int at, PageAnchorCoord target) {
    final word = _words
        .firstWhere(
          (w) =>
              w.surah == target.surah &&
              w.ayah == target.ayah &&
              w.wordInAyah == target.wordInAyah,
        )
        .phonemes;
    if (word.isEmpty) return at;
    final first = word.codeUnitAt(0);
    int own = 1;
    while (own < word.length && word.codeUnitAt(own) == first) {
      own++;
    }
    int end = at;
    while (end < raw.length && raw.codeUnitAt(end) == first) {
      end++;
    }
    int start = end;
    while (start > 0 && end - start < own && raw.codeUnitAt(start - 1) == first) {
      start--;
    }
    return start;
  }

  /// How many edits [sounds] sounds may be away from the page.
  static int maxErrors(int sounds) => (sounds * 0.2).floor();

  /// How many edits the second best place must be behind.
  static int minLead(int sounds) => (sounds * 0.2).ceil().clamp(2, 6);
}

/// Result produced by [PageAnchorCoordinator] once a verse on the active Mushaf
/// page is identified.
class PageAnchorResolution<T> {
  final PageAnchorCoord target;

  /// What was heard while waiting, oldest first, to be scored now. Its first
  /// [stripLeadingChars] phonemes come before the recitation.
  final List<T> replayTranscripts;
  final int stripLeadingChars;

  /// The part of [stripLeadingChars] at the start of the last transcript, which
  /// the ones that continue it still begin with.
  final String livePrefix;

  const PageAnchorResolution({
    required this.target,
    required this.stripLeadingChars,
    required this.replayTranscripts,
    this.livePrefix = '',
  });
}

/// Waits for a recitation from the visible page and says where it began.
///
/// Knows nothing of an engine but how it spells: [T] is its transcript, and
/// [wordsOf] gives the words of a page, or null while they are not loaded.
class PageAnchorCoordinator<T> {
  static const int _maxPendingEpochs = 5;
  static const int _maxPendingChars = 120;

  /// More than this is never compared as a whole.
  static const int _maxSounds = 90;

  /// How much of the newest speech is tried alone, after talk or noise.
  static const List<int> _tails = [56, 28];

  static const PageAnchorScope _basmalah = PageAnchorScope(
    pageNumber: 1,
    ayahs: {(1, 1)},
  );

  final Iterable<PageWord>? Function(PageAnchorScope scope) wordsOf;
  final bool Function(int codeUnit) isSound;

  /// What a reciter may say before the Basmalah.
  final String istiadha;

  final List<({int epoch, T transcript, String phonemes})> _pending = [];
  PageAnchorScope? _scope;
  PageMatcher? _matcher;

  /// What may come before the recitation, in order.
  List<String> _openings = const [];
  PageAnchorCoord? _unconfirmed;

  PageAnchorCoordinator({
    required this.wordsOf,
    required this.isSound,
    required this.istiadha,
  });

  bool get isArmed => _scope != null;

  /// Arms one-shot hands-free discovery scoped strictly to [scope].
  void arm(PageAnchorScope scope) {
    disarm();
    if (!scope.isEmpty) _scope = scope;
  }

  /// Clears armed discovery and active scope completely.
  void disarm() {
    resetBuffers();
    _scope = null;
    _matcher = null;
  }

  /// Clears buffered transcripts while preserving armed state and scope.
  void resetBuffers() {
    _pending.clear();
    _unconfirmed = null;
  }

  /// Takes the newest transcript of [epoch], which replaces the last one of the
  /// same epoch. Disarms and answers once the recited ayah is certain.
  PageAnchorResolution<T>? evaluate(
    T transcript, {
    required int epoch,
    required String phonemes,
    required bool isFinal,
  }) {
    final scope = _scope;
    if (scope == null || phonemes.isEmpty) return null;
    _record(epoch, transcript, phonemes);
    final matcher = _matcher ??= _prepare(scope);
    if (matcher == null) return null;

    final heard = [for (final e in _pending) e.phonemes].join();
    final int lastEpoch = heard.length - phonemes.length;
    final (sounds, source) = matcher.fold(heard);
    final int opening = _openingEnd(sounds, 0);
    if (opening >= sounds.length) {
      if (isFinal) resetBuffers();
      return null;
    }
    if (_mayStillOpen(sounds.substring(opening))) return null;

    // Everything heard, then what followed the last pause, then only the newest
    // sounds: talk before a recitation must not hide it.
    final int pause = source.indexWhere((at) => at >= lastEpoch);
    final int reopening = pause > opening ? _openingEnd(sounds, pause) : pause;
    final starts = <({int from, int floor})>{
      (from: opening, floor: opening),
      if (pause > opening)
        (from: reopening, floor: reopening > pause ? reopening : opening),
      for (final tail in _tails)
        if (sounds.length - opening > tail + 8)
          (from: sounds.length - tail, floor: opening),
    };
    for (final (:from, :floor) in starts) {
      final int length = sounds.length - from;
      if (length > _maxSounds) continue;
      final found = matcher.locate(sounds, from: from, floor: floor);
      if (found == null) continue;
      final target = found.target;
      if (!isFinal &&
          length < PageMatcher.sureSounds &&
          _unconfirmed != target) {
        _unconfirmed = target;
        return null;
      }
      final int strip = found.start == 0
          ? 0
          : matcher.cut(heard, source[found.start], target);
      final resolution = PageAnchorResolution<T>(
        target: target,
        stripLeadingChars: strip,
        replayTranscripts: [for (final e in _pending) e.transcript],
        livePrefix: strip > lastEpoch ? heard.substring(lastEpoch, strip) : '',
      );
      disarm();
      return resolution;
    }
    _unconfirmed = null;
    return null;
  }

  PageMatcher? _prepare(PageAnchorScope scope) {
    final words = wordsOf(scope);
    final basmalah = wordsOf(_basmalah);
    if (words == null || basmalah == null) return null;
    final matcher = PageMatcher(words, isSound: isSound);
    _openings = [
      matcher.fold(istiadha).$1,
      if (scope.stripBasmalahPrefix)
        matcher.fold([for (final w in basmalah) w.phonemes].join()).$1,
    ];
    return matcher;
  }

  void _record(int epoch, T transcript, String phonemes) {
    if (_pending.isNotEmpty && _pending.last.epoch == epoch) {
      _pending.removeLast();
    }
    _pending.add((epoch: epoch, transcript: transcript, phonemes: phonemes));
    int total = _pending.fold(0, (sum, e) => sum + e.phonemes.length);
    while (_pending.length > 1 &&
        (_pending.length > _maxPendingEpochs || total > _maxPendingChars)) {
      total -= _pending.removeAt(0).phonemes.length;
    }
  }

  /// Where the Isti'adha and Basmalah that may stand at [start] end.
  int _openingEnd(String sounds, int start) {
    int end = start;
    for (final words in _openings) {
      end = _matchPrefixEnd(sounds, end, words);
    }
    return end;
  }

  /// Whether [sounds] may be the beginning of an Isti'adha or Basmalah.
  bool _mayStillOpen(String sounds) => _openings.any(
    (words) =>
        sounds.length < words.length && _matchPrefixEnd(words, 0, sounds) > 0,
  );

  static int _matchPrefixEnd(String text, int start, String prefix) {
    final int avail = text.length - start;
    if (prefix.isEmpty || avail <= 0) return start;
    if (text.startsWith(prefix, start)) return start + prefix.length;
    if (avail < (prefix.length * 0.78).floor()) return start;

    final int maxDist = max(1, (prefix.length * 0.20).floor());
    final int win = min(avail, prefix.length + maxDist);
    var prev = Int32List(win + 1);
    for (var j = 0; j <= win; j++) {
      prev[j] = j;
    }
    var curr = Int32List(win + 1);
    for (var i = 1; i <= prefix.length; i++) {
      curr[0] = i;
      final pc = prefix.codeUnitAt(i - 1);
      for (var j = 1; j <= win; j++) {
        final cost = pc == text.codeUnitAt(start + j - 1) ? 0 : 1;
        curr[j] = min(min(prev[j] + 1, curr[j - 1] + 1), prev[j - 1] + cost);
      }
      final tmp = prev;
      prev = curr;
      curr = tmp;
    }
    int bestDist = maxDist + 1;
    int bestLen = 0;
    for (var j = 1; j <= win; j++) {
      if (prev[j] <= bestDist) {
        bestDist = prev[j];
        bestLen = j;
      }
    }
    return bestDist <= maxDist ? start + bestLen : start;
  }
}
