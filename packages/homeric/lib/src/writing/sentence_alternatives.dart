/// Sentence alternatives: other wordings of a sentence, kept beside it.
///
/// A sentence holds the words that read (the chosen one); each other
/// version is typed right after it as `~[another wording]`, so the words
/// stay plain text a host can store, sync and copy:
///
/// ```text
/// Salt was never counted in sacks.~[Nobody counted salt in sacks.] It…
/// ```
///
/// [HomericSyntax] folds the marks into one small slot
/// ([HomericAlternativeSpec]) until the caret is inside one, and
/// [homericStripMarks] leaves them out, so previews and exports read only
/// the chosen sentence. The helpers here add a version, choose one and
/// drop the rest, each as a plain edit of one block's text.
library;

import 'note_marks.dart' show HomericMarkScan, HomericNoteMarks;
import 'sentences.dart';

/// One sentence and the versions written beside it.
class HomericAlternativeSet {
  /// Creates a set; [marks] run on from [sentenceEnd] without a gap.
  const HomericAlternativeSet({
    required this.sentenceStart,
    required this.sentenceEnd,
    required this.marks,
  });

  /// Where the chosen sentence starts in the block's text.
  final int sentenceStart;

  /// Where the chosen sentence ends, and the first mark starts.
  final int sentenceEnd;

  /// Each `~[version]`, in order, with its words.
  final List<({int start, int end, String words})> marks;

  /// Where the marks start: right after the chosen sentence.
  int get start => sentenceEnd;

  /// Where the last mark ends.
  int get end => marks.last.end;

  /// The chosen sentence's words, from [text].
  String chosen(String text) => text.substring(sentenceStart, sentenceEnd);

  /// The chosen sentence first, then every other version.
  List<String> versions(String text) => [
        chosen(text),
        for (final m in marks) m.words,
      ];
}

/// The pattern of one `~[version]` mark. A `[[link]]` may sit inside the
/// words; a lone bracket may not. A `~` right before (`~~[`) is a
/// strikethrough's, and a backslash (`\~[`) keeps the tilde plain.
final RegExp homericAlternativeMark = RegExp(
  r'(?<!~)(?<=(?:^|[^\\])(?:\\\\)*)~\[((?:\[\[[^\[\]\n]*\]\]|[^\[\]\n])+)\]',
);

/// Every run of `~[version]` marks in [matches] (from one block's [text]),
/// grouped with the sentence they follow.
List<HomericAlternativeSet> homericAlternativeSets(
  String text,
  List<RegExpMatch> matches,
) {
  if (matches.isEmpty) return const [];
  // Runs of marks that touch.
  final runs = <List<RegExpMatch>>[];
  for (final m in matches) {
    if (runs.isNotEmpty && runs.last.last.end == m.start) {
      runs.last.add(m);
    } else {
      runs.add([m]);
    }
  }
  // Sentences are found in the text a reader sees, with every mark gone.
  final (plain, _) = _withoutMarks(text, matches);
  int toSourceStart(int at) => _toSourceAfter(at, matches);
  final sentences = homericSentences(plain);
  final sets = <HomericAlternativeSet>[];
  var previousEnd = 0;
  for (final run in runs) {
    final at = _plainOffset(run.first.start, matches);
    // The sentence that ends where the marks begin, never reaching back
    // past an earlier run in the same sentence.
    var sentenceStart = 0;
    for (final s in sentences) {
      if (s.start < at) sentenceStart = s.start;
    }
    sentenceStart = _skipOpening(plain, sentenceStart, at);
    var start = toSourceStart(sentenceStart);
    if (start < previousEnd) start = previousEnd;
    while (start < run.first.start && text[start].trim().isEmpty) {
      start++;
    }
    // Versions with no words before them (the sentence was deleted)
    // still form a set, with nothing chosen.
    if (start > run.first.start) start = run.first.start;
    previousEnd = run.last.end;
    sets.add(HomericAlternativeSet(
      sentenceStart: start,
      sentenceEnd: run.first.start,
      marks: [
        for (final m in run) (start: m.start, end: m.end, words: m.group(1)!),
      ],
    ));
  }
  return sets;
}

/// The sentence alternatives in one block's [text].
List<HomericAlternativeSet> homericSentenceAlternatives(String text) =>
    homericAlternativeSets(text, _scanMarks(text));

/// The set whose sentence or marks hold [offset] in [text], or null.
HomericAlternativeSet? homericAlternativeAt(String text, int offset) {
  HomericAlternativeSet? found;
  for (final set in homericSentenceAlternatives(text)) {
    if (offset < set.sentenceStart || offset > set.end) continue;
    // Where one set ends right where the next sentence starts, the
    // offset belongs to the sentence that starts there.
    if (offset == set.sentenceStart) return set;
    found ??= set;
  }
  return found;
}

/// [text] with another version of the sentence at [caret] written after
/// it, and where that version's words sit, so a host can select them for
/// the writer to type over. The new version starts as a copy of the
/// sentence. Null when there is no sentence there (an empty line, a caret
/// inside a mark) or when the sentence can't be kept as a version
/// ([homericCanBeAlternative]).
({String text, int start, int end})? homericAddAlternative(
  String text,
  int caret,
) {
  if (caret < 0 || caret > text.length) return null;
  final existing = homericAlternativeAt(text, caret);
  if (existing != null) {
    // Inside a mark: no sentence of its own to vary.
    if (existing.marks.any((m) => caret > m.start && caret < m.end)) {
      return null;
    }
    return _added(
      text,
      existing.chosen(text),
      existing.sentenceStart,
      existing.end,
    );
  }
  final range = homericSentenceRange(text, caret);
  if (range == null) return null;
  // Past a set but still in its sentence (a closing quote after the
  // versions): the new version joins that set.
  for (final set in homericSentenceAlternatives(text)) {
    if (set.sentenceStart >= range.start && set.end <= range.end) {
      return _added(text, set.chosen(text), set.sentenceStart, set.end);
    }
  }
  return _added(
    text,
    text.substring(range.start, range.end),
    range.start,
    range.end,
  );
}

/// [text] with `~[words]` put in at [at] for the sentence from
/// [sentenceStart], if the result reads back as that sentence with one
/// more version; null if it doesn't (the sentence ends inside a strike, a
/// backtick pairs with the copy, and so on).
({String text, int start, int end})? _added(
  String text,
  String words,
  int sentenceStart,
  int at,
) {
  if (!homericCanBeAlternative(words)) return null;
  final next = text.replaceRange(at, at, '~[$words]');
  final ok = homericSentenceAlternatives(next).any(
    (s) =>
        s.sentenceStart == sentenceStart &&
        s.marks.any((m) => m.start == at && m.words == words),
  );
  if (!ok) return null;
  return (text: next, start: at + 2, end: at + 2 + words.length);
}

/// The sentence of [text] around [caret], from its first letter to its
/// last mark of punctuation (spaces after it left out). Null for a caret
/// with no words around it, or one inside a `~[version]`.
({int start, int end})? homericSentenceRange(String text, int caret) {
  final matches = _scanMarks(text);
  for (final m in matches) {
    if (caret > m.start && caret < m.end) return null;
  }
  // Segment the source itself: homericSentences reads each version as
  // a space, so a sentence glued after one (`One.~[Un.]Two.`) stays its
  // own, as sentence focus shows it.
  final sentences = homericSentences(text);
  for (final s in sentences) {
    final last = identical(s, sentences.last);
    if (caret < s.start || (caret >= s.end && !last)) continue;
    var start = s.start;
    // Versions the break moved in front of this sentence aren't its words.
    for (var moved = true; moved;) {
      moved = false;
      while (start < s.end && text[start].trim().isEmpty) {
        start++;
      }
      for (final m in matches) {
        if (m.start == start) {
          start = m.end;
          moved = true;
        }
      }
    }
    start = _skipOpening(text, start, s.end);
    // The end goes just before any marks there: a new version goes
    // first, right after the words.
    var end = s.end;
    for (var moved = true; moved;) {
      moved = false;
      while (end > start && text[end - 1].trim().isEmpty) {
        end--;
      }
      for (final m in matches) {
        if (m.end == end && m.start >= start) {
          end = m.start;
          moved = true;
        }
      }
    }
    if (end <= start) return null;
    return (start: start, end: end);
  }
  return null;
}

/// [text] with version [index] of [set] made the chosen sentence: its
/// words take the sentence's place, and the sentence becomes a version
/// in its slot, so nothing is lost. Index 0 is the chosen one already.
/// [text] comes back as it was when the swap wouldn't read back the same
/// (the sentence can't be kept as a version, or a version of two
/// sentences would split): [homericCanChooseAlternative] says so first.
String homericChooseAlternative(
  String text,
  HomericAlternativeSet set,
  int index,
) {
  if (index <= 0 || index > set.marks.length) return text;
  final versions = set.versions(text);
  final chosen = versions[index];
  final rest = [
    // Nothing chosen (its words were deleted): nothing to keep.
    if (versions[0].trim().isNotEmpty) versions[0],
    for (var i = 1; i < versions.length; i++)
      if (i != index) versions[i],
  ];
  // The sentence that reads now becomes a version: it must be one.
  if (!rest.every(homericCanBeAlternative)) return text;
  final next = text.replaceRange(
    set.sentenceStart,
    set.end,
    '$chosen${rest.map((v) => '~[$v]').join()}',
  );
  // It must read back the same way: one set, the new words chosen, the
  // rest as its versions (a version of two sentences would split).
  if (rest.isEmpty) return next;
  final back = homericSentenceAlternatives(next)
      .where((s) => s.sentenceStart == set.sentenceStart)
      .firstOrNull;
  if (back == null ||
      back.chosen(next) != chosen ||
      back.marks.length != rest.length ||
      !Iterable<int>.generate(rest.length)
          .every((i) => back.marks[i].words == rest[i])) {
    return text;
  }
  return next;
}

/// Whether choosing version [index] of [set] in [text] works.
bool homericCanChooseAlternative(
  String text,
  HomericAlternativeSet set,
  int index,
) =>
    homericChooseAlternative(text, set, index) != text;

/// Whether [words] can be written as a `~[version]` and read back whole:
/// one line, no lone bracket (a `[[link]]` is fine), no code span.
bool homericCanBeAlternative(String words) {
  if (words.trim().isEmpty) return false;
  final mark = '~[$words]';
  final m = homericAlternativeMark.matchAsPrefix(mark);
  if (m == null || m.end != mark.length) return false;
  return !HomericNoteMarks.code.hasMatch(words);
}

/// [text] with every version of [set] dropped but the chosen sentence.
String homericKeepChosenAlternative(String text, HomericAlternativeSet set) =>
    text.replaceRange(set.start, set.end, '');

/// [text] with version [index] (1 and up) of [set] dropped.
String homericDropAlternative(
  String text,
  HomericAlternativeSet set,
  int index,
) {
  if (index <= 0 || index > set.marks.length) return text;
  final m = set.marks[index - 1];
  return text.replaceRange(m.start, m.end, '');
}

/// [text] with every `~[version]` taken out: what a reader sees.
String homericStripAlternatives(String text) {
  final matches = _scanMarks(text);
  if (matches.isEmpty) return text;
  return _withoutMarks(text, matches).$1;
}

/// The marks the writing layer reads in [text]: [HomericMarkScan] settles
/// them against code spans and `%%` lines, where a mark stays literal.
List<RegExpMatch> _scanMarks(String text) => HomericMarkScan(text).alternatives;

/// [text] with [matches] removed, and a map from an offset in that text
/// back to [text]: an offset at a removed mark maps to the mark's start.
(String, int Function(int)) _withoutMarks(
  String text,
  List<RegExpMatch> matches,
) {
  final out = StringBuffer();
  var from = 0;
  for (final m in matches) {
    out.write(text.substring(from, m.start));
    from = m.end;
  }
  out.write(text.substring(from));
  int toSource(int plain) {
    var shift = 0;
    for (final m in matches) {
      if (m.start - shift < plain) {
        shift += m.end - m.start;
      } else {
        break;
      }
    }
    return plain + shift;
  }

  return (out.toString(), toSource);
}

/// [source] (an offset in the text with marks) as an offset in the text
/// without them.
int _plainOffset(int source, List<RegExpMatch> matches) {
  var plain = source;
  for (final m in matches) {
    if (m.end <= source) {
      plain -= m.end - m.start;
    } else if (m.start < source) {
      plain -= source - m.start;
    }
  }
  return plain;
}

/// [plain] in the source text, after (not before) any marks removed
/// there: where a sentence that follows them starts.
int _toSourceAfter(int plain, List<RegExpMatch> matches) {
  var shift = 0;
  for (final m in matches) {
    if (m.start - shift <= plain) {
      shift += m.end - m.start;
    } else {
      break;
    }
  }
  return plain + shift;
}

/// Line openings that are not a sentence's words: spaces, a heading's
/// `#`, a quote's `>`, a list or to-do marker, a drop cap's `^^`.
final _opening = RegExp(
  r'^(?:\s+|#{1,6} |> ?|[-*+] (?:\[[ xX]\] )?|\d+[.)] |\[[ xX]\] |\^\^)+',
);

int _skipOpening(String plain, int start, int limit) {
  final m = _opening.firstMatch(plain.substring(start, limit));
  return m == null ? start : start + m.end;
}
