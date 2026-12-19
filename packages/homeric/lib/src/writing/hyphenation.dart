/// Hyphens at syllable breaks, for a word too wide for its line.
///
/// Flutter breaks a word that overflows on whatever letter fills the line
/// and draws no hyphen, even at a soft hyphen. [homericHyphenBreaks] works
/// out where a block's lines would break inside a word and moves each
/// break back to the nearest syllable break that fits with a hyphen;
/// [homericHyphenDecorations] draws the hyphens there, in the view only.
/// The stored words never change.
///
/// Syllable breaks come from Liang's TeX patterns ([HomericHyphenator]):
/// American English and German (reformed spelling) are built in.
library;

import 'package:flutter/painting.dart' hide Decoration;

import '../decoration/decoration.dart';
import '../model/block.dart';
import '../view/view_text.dart';

part 'hyphenation/de_1996.dart';
part 'hyphenation/en_us.dart';

/// Finds a word's syllable breaks with one language's TeX patterns.
class HomericHyphenator {
  HomericHyphenator._(
    this._patternSource,
    this._exceptionSource, {
    required this.leftMin,
    required this.rightMin,
  });

  /// American English (hyph-en-us): at least 2 letters before a break and
  /// 3 after.
  static final english = HomericHyphenator._(
    _enPatterns,
    _enExceptions,
    leftMin: 2,
    rightMin: 3,
  );

  /// German, reformed spelling (hyph-de-1996): at least 2 letters on each
  /// side.
  static final german = HomericHyphenator._(
    _dePatterns,
    _deExceptions,
    leftMin: 2,
    rightMin: 2,
  );

  /// For a word whose language the host does not know: a break both
  /// English and German agree on first, so a German compound and an
  /// English word both break well; failing that, the breaks of the
  /// language [word] looks like (an umlaut or ß, or clusters such as
  /// "sch" and "ung", say German; "tion" or "ment" say English).
  static final HomericHyphenator agreed = _Agreed();

  static final _german = RegExp('[äöüßÄÖÜẞ]');

  /// Fewest letters kept before a break.
  final int leftMin;

  /// Fewest letters carried after a break.
  final int rightMin;

  final String _patternSource;
  final List<String> _exceptionSource;

  late final Map<String, List<int>> _patterns = _parse(_patternSource);
  late final int _longest = _patterns.keys.fold(
    0,
    (n, k) => k.length > n ? k.length : n,
  );
  late final Map<String, List<int>> _exceptions = {
    for (final e in _exceptionSource)
      e.replaceAll('-', ''): [
        for (var i = 0, n = 0; i < e.length; i++)
          if (e[i] == '-') n else (++n, -1).$2,
      ].where((n) => n >= 0).toList(),
  };

  static Map<String, List<int>> _parse(String source) {
    final out = <String, List<int>>{};
    for (final pattern in source.split(RegExp(r'\s+'))) {
      if (pattern.isEmpty) continue;
      final letters = StringBuffer();
      final values = <int>[0];
      for (final unit in pattern.split('')) {
        final digit = int.tryParse(unit);
        if (digit != null) {
          values[values.length - 1] = digit;
        } else {
          letters.write(unit);
          values.add(0);
        }
      }
      out[letters.toString()] = values;
    }
    return out;
  }

  /// [word]'s breaks in order of preference: a line takes the last break
  /// that fits from the first list holding one.
  List<List<int>> tiers(String word) => [points(word)];

  /// Where [word] may take a hyphen: offsets into [word], each between two
  /// letters. A word holding other characters (a digit, an apostrophe) is
  /// split into its runs of letters, each hyphenated on its own.
  List<int> points(String word) {
    final out = <int>[];
    for (final run in _letterRun.allMatches(word)) {
      for (final p in _runPoints(run.group(0)!)) {
        out.add(run.start + p);
      }
    }
    return out;
  }

  static final _letterRun = RegExp(r'\p{L}+', unicode: true);

  List<int> _runPoints(String letters) {
    if (letters.length < leftMin + rightMin) return const [];
    final lower = letters.toLowerCase();
    // A lowercase that changes the length (İ) would misplace every point.
    if (lower.length != letters.length) return const [];
    final exception = _exceptions[lower];
    if (exception != null) return exception;
    final word = '.$lower.';
    final values = List<int>.filled(word.length + 1, 0);
    for (var i = 0; i < word.length; i++) {
      final stop = i + _longest < word.length ? i + _longest : word.length;
      for (var j = i + 1; j <= stop; j++) {
        final pattern = _patterns[word.substring(i, j)];
        if (pattern == null) continue;
        for (var k = 0; k < pattern.length; k++) {
          if (pattern[k] > values[i + k]) values[i + k] = pattern[k];
        }
      }
    }
    // values[k + 1] sits between letters k - 1 and k of [lower].
    return [
      for (var k = leftMin; k <= lower.length - rightMin; k++)
        if (values[k + 1].isOdd) k,
    ];
  }
}

final class _Agreed extends HomericHyphenator {
  _Agreed() : super._('', const [], leftMin: 2, rightMin: 3);

  /// German or English by the letters a word is made of: an umlaut or ß
  /// settles it; otherwise clusters each language favours are counted.
  HomericHyphenator _likely(String word) {
    if (HomericHyphenator._german.hasMatch(word)) {
      return HomericHyphenator.german;
    }
    final lower = word.toLowerCase();
    int count(List<String> marks) => marks.fold(
          0,
          (n, m) => n + m.allMatches(lower).length,
        );
    final german = count(_germanMarks);
    final english = count(_englishMarks);
    return german > english
        ? HomericHyphenator.german
        : HomericHyphenator.english;
  }

  static const _germanMarks = [
    'sch',
    'tz',
    'ung',
    'pf',
    'chen',
    'lich',
    'keit',
    'heit',
    'schaft',
    'ei',
    'ie',
    'zw',
    'aa',
    'ck',
  ];
  static const _englishMarks = [
    'tion',
    'ment',
    'ism',
    'ing',
    'th',
    'ous',
    'ness',
    'ship',
    'able',
    'wh',
    'ee',
    'oo',
    'ary',
    'ly',
  ];

  @override
  List<int> points(String word) => _likely(word).points(word);

  @override
  List<List<int>> tiers(String word) {
    final de = HomericHyphenator.german.points(word).toSet();
    return [
      [
        for (final p in HomericHyphenator.english.points(word))
          if (de.contains(p)) p,
      ],
      points(word),
    ];
  }
}

/// What a hyphen drawn at a syllable break shows in place of the letter
/// before it: that letter, a hyphen, and a line break. A break
/// opportunity alone is not enough: Flutter fills a line with the letters
/// of a word too long for any line rather than move it down.
final class HomericHyphenSpec implements ReplacementContent {
  const HomericHyphenSpec(this.letter);

  /// The letter the break follows, drawn as written.
  final String letter;

  @override
  String get text => '$letter-\n';

  @override
  bool operator ==(Object other) =>
      other is HomericHyphenSpec && other.letter == letter;

  @override
  int get hashCode => letter.hashCode;
}

/// Where [text], set in [style] at [width], should break with a hyphen:
/// offsets into [text], each a syllable break inside a word that would
/// otherwise be cut on whatever letter fills the line.
///
/// Lines are laid out as Flutter lays them out; each line that ends inside
/// a word ends instead at the last syllable break that still fits with its
/// hyphen. A word with no break that fits keeps Flutter's cut.
/// [hyphenatorFor] picks the patterns per word (null leaves the word
/// alone); by default [HomericHyphenator.agreed].
List<int> homericHyphenBreaks(
  String text, {
  required TextStyle style,
  required double width,
  TextScaler textScaler = TextScaler.noScaling,
  TextDirection textDirection = TextDirection.ltr,
  HomericHyphenator? Function(String word)? hyphenatorFor,
}) {
  if (!width.isFinite || width <= 0 || text.trim().isEmpty) return const [];
  final pick = hyphenatorFor ?? (_) => HomericHyphenator.agreed;
  const insert = '-\n';
  final breaks = <int>[];
  int toSource(int view) {
    var shift = 0;
    for (final b in breaks) {
      if (b + shift * insert.length < view) shift++;
    }
    return view - shift * insert.length;
  }

  int toView(int source) =>
      source + breaks.where((b) => b < source).length * insert.length;

  final measure = TextPainter(
    textDirection: textDirection,
    textScaler: textScaler,
    maxLines: 1,
  );
  double wide(String s) {
    measure
      ..text = TextSpan(text: s, style: style)
      ..layout();
    return measure.width;
  }

  bool isSpace(String c) => c.trim().isEmpty || c == '';
  try {
    // Each pass settles the first line that ends inside a word.
    for (var pass = 0; pass < 64; pass++) {
      var view = text;
      for (final b in breaks.reversed) {
        view = view.replaceRange(b, b, insert);
      }
      // A fresh painter each pass: a reused one can answer line
      // boundaries from its last text.
      final painter = TextPainter(
        text: TextSpan(text: view, style: style),
        textDirection: textDirection,
        textScaler: textScaler,
      )..layout(maxWidth: width);
      final ends = <int>[];
      for (var at = 0; at < view.length;) {
        final line = painter.getLineBoundary(TextPosition(offset: at));
        if (line.end <= at) break;
        ends.add(line.end);
        at = line.end < view.length && view[line.end] == '\n'
            ? line.end + 1
            : line.end;
      }
      painter.dispose();
      var lineStart = 0;
      int? found;
      for (final end in ends) {
        if (end >= view.length) break;
        final cutInside = !isSpace(view[end - 1]) &&
            !isSpace(view[end]) &&
            view[end - 1] != '-';
        if (cutInside) {
          // The word as written, so its breaks come from the whole word
          // and not from what an earlier hyphen left of it.
          final cut = toSource(end);
          var wordStart = cut;
          while (wordStart > 0 && !isSpace(text[wordStart - 1])) {
            wordStart--;
          }
          var wordEnd = cut;
          while (wordEnd < text.length && !isSpace(text[wordEnd])) {
            wordEnd++;
          }
          final word = text.substring(wordStart, wordEnd);
          final hyphenator = pick(word);
          if (hyphenator != null) {
            // Each tier's last break that fits. A preferred tier's break
            // is taken when it fills at least half the line; otherwise
            // the break that fills the line most, from any tier.
            int? fullest;
            var fullestWidth = 0.0;
            for (final points in hyphenator.tiers(word)) {
              for (final p in points.reversed) {
                final at = wordStart + p;
                if (breaks.contains(at)) continue;
                final viewAt = toView(at);
                if (viewAt > end || viewAt <= lineStart) continue;
                final head = view.substring(lineStart, viewAt).trimLeft();
                final w = wide('$head-');
                if (w > width) continue;
                if (w >= width / 2) found = at;
                if (w > fullestWidth) {
                  fullest = at;
                  fullestWidth = w;
                }
                break;
              }
              if (found != null) break;
            }
            found ??= fullest;
          }
          if (found != null) break;
        }
        // A hard break ends its line before itself: the next line starts
        // past it.
        lineStart = view[end] == '\n' ? end + 1 : end;
      }
      if (found == null) break;
      breaks
        ..add(found)
        ..sort();
    }
  } finally {
    measure.dispose();
  }
  return breaks;
}

/// The view-only hyphens for [breaks] (from [homericHyphenBreaks]) in
/// block [blockId] of [text]: each replaces the letter before its break
/// with that letter and a hyphen.
List<Decoration> homericHyphenDecorations(
  String blockId,
  String text,
  List<int> breaks,
) =>
    [
      for (final b in breaks)
        if (b > 0 && b <= text.length)
          Decoration.replace(
            blockId,
            b - 1,
            b,
            replacementLength: 3,
            spec: HomericHyphenSpec(text[b - 1]),
          ),
    ];

/// The view-only hyphens for [block] as it reads with [decorations]
/// (its marks folded, its links shown as words), set in [style] at
/// [width]: [homericHyphenBreaks] over the words a reader sees, mapped back
/// to the block's text. A break that would land inside a folded or
/// replaced span is skipped.
List<Decoration> homericHyphenDecorationsFor(
  Block block,
  Iterable<Decoration> decorations, {
  required TextStyle style,
  required double width,
  TextScaler textScaler = TextScaler.noScaling,
  HomericHyphenator? Function(String word)? hyphenatorFor,
}) {
  final text = block.text;
  if (text.isEmpty) return const [];
  final DerivedViewText view;
  try {
    view = deriveViewText(block, decorations);
  } on ArgumentError {
    return const [];
  }
  final breaks = homericHyphenBreaks(
    view.viewText,
    style: style,
    width: width,
    textScaler: textScaler,
    hyphenatorFor: hyphenatorFor,
  );
  if (breaks.isEmpty) return const [];
  final map = view.viewMap;
  final source = <int>[];
  for (final b in breaks) {
    final letter = map.viewToDoc(b - 1);
    if (letter < 0 || letter >= text.length) continue;
    if (map.isInsideReplacedSpan(letter) ||
        map.isInsideReplacedSpan(letter + 1)) {
      continue;
    }
    // The letter before the break and the one after it read in the view
    // exactly as written, side by side.
    if (map.docToView(letter) != b - 1 ||
        map.docToView(letter + 1, assoc: -1) != b ||
        text[letter] != view.viewText[b - 1]) {
      continue;
    }
    source.add(letter + 1);
  }
  return homericHyphenDecorations(block.id, text, source);
}
