/// Backspace and Delete beside typed marks: a folded mark's delimiters are
/// stepped over, and a shown one goes as a pair.
///
/// In live preview a `==highlight==`'s closing `==` is folded away, so a
/// caret after the last highlighted word sits after that hidden `==`.
/// Backspace there used to take a hidden `=` and break the highlight open.
/// With [HomericMarkDeletes]:
///
/// - A delimiter that is folded is never deleted: the key takes the letter
///   it hides behind instead, as if the mark were not there.
/// - A delimiter that shows (the caret in it, or a host that reveals the
///   source) goes with its partner: `==words==` becomes `words`, and an
///   annotation `{{words|note}}` becomes `words`. One undo brings it back.
/// - Deleting a mark's last letter takes the emptied mark with it.
/// - A folded footnote can hold a whole paragraph. The first key selects
///   the marker. A second key deletes the selection as usual.
library;

import 'package:characters/characters.dart';
import 'package:flutter/foundation.dart';

import '../decoration/decoration.dart';
import '../decoration/markdown_mark_visibility.dart';
import '../editing/editor_controller.dart';
import '../model/block.dart';
import '../model/document.dart';
import '../model/position.dart';
import '../model/selection.dart';
import '../transform/transaction.dart';
import '../transform/builders.dart';
import 'note_marks.dart';
import 'syntax_decorations.dart';
import 'wiki_links.dart';
import 'writing_feature.dart';

/// One typed mark's two delimiters in a block, as `[start, end)` offsets:
/// `==` and `==`, or an annotation's `{{` and `|note}}`.
@immutable
final class HomericMarkPair {
  /// A pair whose opening is `[openStart, openEnd)` and closing
  /// `[closeStart, closeEnd)`.
  const HomericMarkPair(
    this.openStart,
    this.openEnd,
    this.closeStart,
    this.closeEnd, {
    this.noteStart,
    this.noteEnd,
  });

  /// Where the opening delimiter starts; the mark's start.
  final int openStart;

  /// Where the opening delimiter ends; the words start.
  final int openEnd;

  /// Where the closing delimiter starts; the words end.
  final int closeStart;

  /// Where the closing delimiter ends; the mark's end.
  final int closeEnd;

  /// An annotation's note, `[noteStart, noteEnd)` inside the closing
  /// `|note}}`: text written in it, not delimiter. Null for other marks.
  final int? noteStart;

  /// See [noteStart].
  final int? noteEnd;

  /// Whether [offset] is a delimiter character of this pair.
  bool isDelimiter(int offset) {
    if (offset >= openStart && offset < openEnd) return true;
    if (offset < closeStart || offset >= closeEnd) return false;
    final from = noteStart;
    final to = noteEnd;
    return from == null || to == null || offset < from || offset >= to;
  }

  @override
  bool operator ==(Object other) =>
      other is HomericMarkPair &&
      other.openStart == openStart &&
      other.openEnd == openEnd &&
      other.closeStart == closeStart &&
      other.closeEnd == closeEnd &&
      other.noteStart == noteStart &&
      other.noteEnd == noteEnd;

  @override
  int get hashCode =>
      Object.hash(openStart, openEnd, closeStart, closeEnd, noteStart, noteEnd);

  @override
  String toString() =>
      'HomericMarkPair([$openStart, $openEnd), [$closeStart, $closeEnd))';
}

/// The paired marks [syntax] folds in [block]: `**bold**`, `*italic*`,
/// `` `code` ``, `==highlight==` with [HomericSyntax.markdown], and the
/// writing layer's `++asides++`, `~~strikes~~` and `{{annotations}}`.
///
/// With [HomericSyntax.linkWordsOnly], a labelled `[[link]]`'s source around
/// its words is a pair too, but for the link at [openLinkAt].
List<HomericMarkPair> homericMarkPairs(
  HomericSyntax syntax,
  Block block, {
  int? openLinkAt,
}) {
  final text = block.text;
  final pairs = <HomericMarkPair>[];
  void delimited(RegExp pattern, int width) {
    for (final m in pattern.allMatches(text)) {
      pairs.add(
        HomericMarkPair(m.start, m.start + width, m.end - width, m.end),
      );
    }
  }

  if (syntax.markdown) {
    delimited(HomericNoteMarks.highlight, 2);
    delimited(HomericNoteMarks.bold, 2);
    delimited(HomericNoteMarks.italic, 1);
    delimited(HomericNoteMarks.code, 1);
  }
  final scan = HomericMarkScan(text);
  if (syntax.comments) {
    for (final m in scan.asides) {
      pairs.add(HomericMarkPair(m.start, m.start + 2, m.end - 2, m.end));
    }
  }
  if (syntax.strike) {
    for (final m in scan.strikes) {
      pairs.add(HomericMarkPair(m.start, m.start + 2, m.end - 2, m.end));
    }
  }
  if (syntax.annotations) {
    for (final m in scan.annotations) {
      final passageEnd = m.start + 2 + m.group(1)!.length;
      pairs.add(
        HomericMarkPair(
          m.start,
          m.start + 2,
          passageEnd,
          m.end,
          noteStart: m.group(2) == null ? null : passageEnd + 1,
          noteEnd: m.group(2) == null ? null : m.end - 2,
        ),
      );
    }
  }
  return [...pairs, ..._linkPairs(syntax, block, openLinkAt)];
}

/// The `[[target|` and `]]` of each link that shows only its words
/// ([HomericSyntax.linkWordsOnly]).
Iterable<HomericMarkPair> _linkPairs(
    HomericSyntax syntax, Block block, int? openAt) sync* {
  if (!syntax.wikiLinks || !syntax.linkWordsOnly) return;
  for (final m in HomericWikiLinks.allMatches(block.text)) {
    if (m.hasLabel && m.start != openAt) {
      yield HomericMarkPair(m.start, m.labelStart, m.labelEnd, m.end);
    }
  }
}

/// Only the pairs actually folded in live preview at [caret]. Use the
/// syntax's own visibility decisions, including the different closing
/// edges of a highlight and a comment, and any enclosing literal source.
List<HomericMarkPair> homericFoldedMarkPairs(
  HomericSyntax syntax,
  Block block, {
  int? caret,
  int? openLinkAt,
}) {
  final pairs = homericMarkPairs(syntax, block, openLinkAt: openLinkAt);
  if (pairs.isEmpty) return pairs;
  final folded = {
    for (final d in syntax.decorationsFor(
      block,
      caret: caret,
      openLinkAt: openLinkAt,
    ))
      if (isMarkdownMarkHideDecoration(d)) (d.start, d.end),
  };
  return [
    for (final pair in pairs)
      if (folded.contains((pair.openStart, pair.openEnd)) &&
          folded.contains((pair.closeStart, pair.closeEnd)))
        pair,
  ];
}

/// What a one-character Backspace or Delete at [caret] in [block] should
/// do instead, given the marks [syntax] folds there: the `[start, end)`
/// ranges to delete (in any order) and where the caret goes after. Null
/// when the key should do what it would anyway.
///
/// [deleted] is the range the key was about to delete. [revealCaret] is
/// the caret the host reveals marks' source by (its own
/// [HomericSyntax.decorationsFor] caret, which can be null while a mark
/// stays drawn); the editor itself shows a delimiter only with the caret
/// inside it.
({List<(int, int)> ranges, int caret})? homericMarkDelete(
  HomericSyntax syntax,
  Block block, {
  required int caret,
  required (int, int) deleted,
  int? revealCaret,
  int? openLinkAt,
}) {
  final text = block.text;
  final (from, to) = deleted;
  if (from >= to || to > text.length) return null;
  final forward = from == caret;
  if (!forward && to != caret) return null;
  // One character beside the caret; a word or line delete goes as asked.
  if ((forward ? _graphemeAfter(text, caret) : _graphemeBefore(text, caret)) !=
      (from, to)) {
    return null;
  }
  final all = homericMarkPairs(syntax, block, openLinkAt: openLinkAt);
  if (all.isEmpty) return null;
  final hides = [
    for (final d in syntax.decorationsFor(
      block,
      caret: revealCaret,
      openLinkAt: openLinkAt,
    ))
      if (isSealedMarkHideDecoration(d) ||
          d.kind == DecorationKind.replace &&
              d.spec == MarkdownMarkHideSpec.instance &&
              // The editor shows a hidden range with the caret in it.
              !(caret >= d.start && caret < d.end))
        (d.start, d.end),
  ];
  bool folded(int start, int end) =>
      hides.any((h) => h.$1 <= start && end <= h.$2);
  // A link that shows as typed is plain text to a key.
  final links = _linkPairs(syntax, block, openLinkAt).toSet();
  final pairs = [
    for (final p in all)
      if (!links.contains(p) || folded(p.openStart, p.openEnd)) p,
  ];
  if (pairs.isEmpty) return null;

  // The delimiter (and its pair) a character at [offset] belongs to.
  (HomericMarkPair, bool)? delimiterAt(int offset) {
    for (final p in pairs) {
      if (!p.isDelimiter(offset)) continue;
      return offset < p.openEnd
          ? (p, folded(p.openStart, p.openEnd))
          : (p, folded(p.closeStart, p.closeEnd));
    }
    return null;
  }

  // A shown delimiter goes with its partner; the words stay.
  final touched = delimiterAt(forward ? from : to - 1);
  if (touched != null && !touched.$2) {
    final p = touched.$1;
    return (
      ranges: [(p.openStart, p.openEnd), (p.closeStart, p.closeEnd)],
      caret: _caretAfterUnwrap(p, caret),
    );
  }

  // Folded delimiters are stepped over: the letter past them goes.
  var at = forward ? from : to;
  var stepped = false;
  // The caret crosses a link's edge with the key, so what is typed next goes
  // where the letter was: in the words, or out of them.
  var crossedLink = false;
  while (true) {
    final next = delimiterAt(forward ? at : at - 1);
    if (next == null || !next.$2) break;
    final p = next.$1;
    final inOpen = (forward ? at : at - 1) < p.openEnd;
    at = forward
        ? (inOpen ? p.openEnd : p.closeEnd)
        : (inOpen ? p.openStart : p.closeStart);
    stepped = true;
    crossedLink = crossedLink || links.contains(p);
  }
  if (!stepped) {
    return _emptying(pairs, (from, to), caret);
  }
  if (forward ? at >= text.length : at <= 0) {
    return (ranges: const [], caret: caret);
  }
  final letter = forward ? _graphemeAfter(text, at) : _graphemeBefore(text, at);
  final shown = delimiterAt(forward ? at : at - 1);
  if (shown != null) {
    // Stepping over one mark onto another's shown delimiter: that one goes.
    final p = shown.$1;
    return (
      ranges: [(p.openStart, p.openEnd), (p.closeStart, p.closeEnd)],
      caret: _caretAfterUnwrap(p, caret),
    );
  }
  final emptied = _emptying(pairs, letter, caret);
  if (emptied != null) return emptied;
  final width = letter.$2 - letter.$1;
  return (
    ranges: [letter],
    caret: crossedLink
        ? (forward ? at : at - width)
        : (forward ? caret : caret - width),
  );
}

/// Deleting [range] empties a mark's words: the whole mark goes, and each
/// mark around it that held nothing else, as in `[[card|**a**]]`.
({List<(int, int)> ranges, int caret})? _emptying(
  List<HomericMarkPair> pairs,
  (int, int) range,
  int caret,
) {
  HomericMarkPair? gone;
  var (from, to) = range;
  while (true) {
    final around =
        pairs.where((p) => from == p.openEnd && to == p.closeStart).firstOrNull;
    if (around == null) break;
    gone = around;
    (from, to) = (around.openStart, around.closeEnd);
  }
  if (gone == null) return null;
  return (
    ranges: [(from, to)],
    caret: caret >= to ? caret - (to - from) : (caret <= from ? caret : from),
  );
}

/// The caret after [p]'s delimiters go, from [caret] where it was.
int _caretAfterUnwrap(HomericMarkPair p, int caret) {
  final open = p.openEnd - p.openStart;
  final close = p.closeEnd - p.closeStart;
  if (caret <= p.openStart) return caret;
  if (caret <= p.openEnd) return p.openStart;
  if (caret <= p.closeStart) return caret - open;
  if (caret <= p.closeEnd) return p.closeStart - open;
  return caret - open - close;
}

(int, int) _graphemeBefore(String text, int at) {
  final last = text.substring(0, at).characters.last;
  return (at - last.length, at);
}

(int, int) _graphemeAfter(String text, int at) {
  final first = text.substring(at).characters.first;
  return (at, at + first.length);
}

/// Block [index] joined to the one before it (or with [forward], the one
/// after), the caret kept beside the same letters; null when they can't
/// be joined (the first or last block, or a neighbour that isn't text).
HomericPreparedCommand? _join(
  Document document,
  int index,
  int caret, {
  required bool forward,
}) {
  final second = forward ? index + 1 : index;
  if (second <= 0 || second >= document.blockCount) return null;
  final before = document.blocks[second - 1];
  if (before.type == 'code' || document.blocks[second].type == 'code') {
    return null;
  }
  final shift = forward ? 0 : before.contentLength;
  try {
    final transaction = Transaction(document)
      ..joinBlocks(document.positionBeforeBlock(second));
    return HomericPreparedCommand(
      stages: <Transaction>[transaction],
      selection: HomericSelection.collapsed(
        transaction.doc.positionAt(second - 1, shift + caret),
      ),
    );
  } on ArgumentError {
    return null;
  } on StepFailedError {
    return null;
  }
}

final HomericPreparedCommand _nothing = HomericPreparedCommand(
  stages: const <Transaction>[],
  selection: null,
);

/// Backspace and Delete beside typed marks ([homericMarkDelete]): folded
/// delimiters are stepped over, shown ones go as a pair.
///
/// [syntax] must be the host's, so the marks it folds are the ones drawn.
/// [revealCaret] is the caret offset in a block the host reveals source
/// by; null uses the selection's.
final class HomericMarkDeletes extends HomericWritingFeature {
  /// Mark-aware deletes for [syntax].
  const HomericMarkDeletes({
    required this.syntax,
    this.revealCaret,
    this.noteMarkers,
    this.isActive,
    this.openLinkAt,
  });

  /// The host's syntax.
  final HomericSyntax syntax;

  /// Read before each key; `false` lets Backspace and Delete take one
  /// character as anywhere else, as a host showing every mark as typed
  /// (source mode) wants. Null is on.
  final ValueGetter<bool>? isActive;

  /// The host's reveal caret in a block, which may differ from the
  /// selection while a mark stays drawn.
  final int? Function(String blockId)? revealCaret;

  /// Where in a block a link's target is being typed, as in
  /// [HomericSyntax.decorationsFor].
  final int? Function(String blockId)? openLinkAt;

  /// Whether annotations have inline markers, as in
  /// [HomericSyntax.decorationsFor]. Defaults to true.
  final ValueGetter<bool>? noteMarkers;

  @override
  String get id => 'markDeletes';

  @override
  VoidCallback installOn(HomericEditorController controller) =>
      controller.addCommandInterceptor(intercept);

  /// Interceptor that applies [prepare]'s command; a key with nothing left
  /// to take (only folded marks before the caret) does nothing.
  HomericCommandInterception intercept(HomericEditorCommand command) {
    if (command.kind == HomericCommandKind.preInsert ||
        command.kind == HomericCommandKind.preDelete) {
      final result = _replaceAcrossMarks(command);
      if (result != null) return result;
    }
    final prepared = prepare(command);
    if (prepared == null) return HomericCommandInterception.ignored;
    if (identical(prepared, _nothing)) {
      return HomericCommandInterception.rejected(#markDeletesNothing);
    }
    if (prepared.stageCount == 0) {
      return command.controller.setSelection(prepared.selection)
          ? HomericCommandInterception.handled
          : HomericCommandInterception.rejected(#markSelectionUnavailable);
    }
    return command.controller.applyPreparedCommand(prepared)
        ? HomericCommandInterception.handled
        : HomericCommandInterception.ignored;
  }

  // A word or line shortcut may reach across a folded note in one step.
  // Show what the next delete would take before losing the draft.
  bool _containsMarker(Block block, CanonicalTextEdit edit, int? caret) {
    if (!syntax.footnotes && !syntax.annotations) return false;
    return syntax
        .decorationsFor(block,
            caret: caret, noteMarkers: noteMarkers?.call() ?? true)
        .any(
          (d) =>
              (d.spec is HomericFootnoteSpec ||
                  d.spec is HomericAnnotationNoteSpec) &&
              d.start >= edit.start &&
              d.start < edit.end,
        );
  }

  // A range crossing one folded edge should leave the unselected words
  // marked. Keep the closing delimiter on the left of the replacement and
  // the opening delimiter on the right. Apply one edit so undo, attributes
  // and the platform text input session see the same change.
  HomericCommandInterception? _replaceAcrossMarks(
      HomericEditorCommand command) {
    final controller = command.controller;
    final selection = command.selection;
    final edits = command.edits;
    if (!controller.navigateVisibleText ||
        selection == null ||
        edits == null ||
        edits.length != 1 ||
        command.replacementComposing != null ||
        controller.composing != null ||
        isActive?.call() == false) {
      return null;
    }
    final edit = edits.single;
    if (selection.isCollapsed &&
        (edit.text.isNotEmpty || edit.end - edit.start <= 1)) {
      return null;
    }
    final start = controller.document.resolve(selection.start);
    final end = controller.document.resolve(selection.end);
    if (start is! InlinePosition ||
        end is! InlinePosition ||
        start.blockIndex != end.blockIndex ||
        start.block.type == 'code' ||
        start.block.id != command.blockId) {
      return null;
    }

    final block = start.block;
    final caret = revealCaret == null
        ? (selection.isCollapsed ? start.offset : null)
        : revealCaret!(block.id);
    if (selection.isCollapsed) {
      if (start.offset != edit.start && start.offset != edit.end) return null;
      if (_containsMarker(block, edit, caret)) {
        final other = start.offset == edit.start ? edit.end : edit.start;
        return controller.setSelection(
                HomericSelection(
                  anchor: selection.head,
                  head: controller.document.positionAt(start.blockIndex, other),
                ),
                navigation: true)
            ? HomericCommandInterception.handled
            : HomericCommandInterception.rejected(#markSelectionUnavailable);
      }
    } else if (edit.start != start.offset || edit.end != end.offset) {
      return null;
    }

    final text = block.text;
    var from = edit.start;
    var to = edit.end;
    var inserted = edit.text;
    var before = '';
    var after = '';
    // Keep exposed spaces separate until all enclosing marks are restored.
    // A space between ++ and ** would reveal the outer comment delimiters.
    var leftSpaces = '';
    var rightSpaces = '';
    if (syntax.comments && text.startsWith('%%', from)) {
      for (final line in HomericMarkScan(text).commentLines) {
        if (line.start == from && to >= line.bodyStart && to < line.end) {
          from = line.bodyStart;
          break;
        }
      }
    }

    // Work inside out. Closing an empty inner mark may also empty its
    // parent, as when all the words in a bold annotation are deleted.
    final pairs = homericFoldedMarkPairs(
      syntax,
      block,
      caret: caret,
      openLinkAt: openLinkAt?.call(block.id),
    )..sort((a, b) =>
        (a.closeEnd - a.openStart).compareTo(b.closeEnd - b.openStart));
    for (final pair in pairs) {
      if (to <= pair.openStart || from >= pair.closeEnd) continue;
      // An aside or strike cannot start or end with whitespace. Keep
      // pasted words inside the mark and put their outer spaces outside.
      if (inserted.isNotEmpty &&
          from >= pair.openEnd &&
          to <= pair.closeStart &&
          (from == pair.openEnd || to == pair.closeStart) &&
          (text.startsWith('++', pair.openStart) ||
              text.startsWith('~~', pair.openStart))) {
        if (inserted.trim().isNotEmpty) {
          if (from == pair.openEnd) {
            final n = inserted.length - inserted.trimLeft().length;
            if (n > 0) {
              from = pair.openStart;
              inserted = inserted.replaceRange(
                  n, n, text.substring(from, pair.openEnd));
            }
          }
          if (to == pair.closeStart) {
            final n = inserted.trimRight().length;
            if (n < inserted.length) {
              to = pair.closeEnd;
              inserted = inserted.replaceRange(
                  n, n, text.substring(pair.closeStart, to));
            }
          }
          continue;
        }
        // A replacement made entirely of spaces has the same exposed
        // edges as deleting the words. Reopen any remaining text below.
        if (from == pair.openEnd) from = pair.openStart;
        if (to == pair.closeStart) to = pair.closeEnd;
      }
      if (from <= pair.openEnd && to >= pair.closeStart) {
        if (from == pair.openEnd &&
            to == pair.closeStart &&
            edit.text.isNotEmpty) {
          continue;
        }
        if (from > pair.openStart) from = pair.openStart;
        if (to < pair.closeEnd) to = pair.closeEnd;
        continue;
      }
      // Move exposed spaces outside the pair. A comment or strike
      // in particular would stop parsing with a space at either end.
      if (from <= pair.openEnd && to >= pair.openEnd) {
        final tail = text.substring(to, pair.closeStart);
        final spaces = tail.length - tail.trimLeft().length;
        if (from > pair.openStart &&
            (from != pair.openEnd ||
                (spaces == 0 && rightSpaces.isEmpty) ||
                edit.text.isNotEmpty)) {
          continue;
        }
        if (from == pair.openEnd) from = pair.openStart;
        rightSpaces += tail.substring(0, spaces);
        after = text.substring(pair.openStart, pair.openEnd) + after;
        to += spaces;
      } else if (to >= pair.closeStart && from <= pair.closeStart) {
        // Space before an unselected note belongs on its original side
        // of the marker. Moving it would move the marker too.
        if (to == pair.closeStart && pair.noteStart != null) continue;
        final head = text.substring(pair.openEnd, from);
        final spaces = head.substring(head.trimRight().length);
        if (to < pair.closeEnd &&
            (to != pair.closeStart ||
                (spaces.isEmpty && leftSpaces.isEmpty) ||
                edit.text.isNotEmpty)) {
          continue;
        }
        // Clearing an inline note leaves its passage marked, like saving
        // an empty draft. A note shown in a margin was never selected.
        final clearNote = to >= pair.closeEnd &&
            pair.noteStart != null &&
            (noteMarkers?.call() ?? true);
        if (to == pair.closeStart) to = pair.closeEnd;
        before +=
            clearNote ? '}}' : text.substring(pair.closeStart, pair.closeEnd);
        leftSpaces = spaces + leftSpaces;
        from -= spaces.length;
      }
    }
    before += leftSpaces;
    after = rightSpaces + after;
    if (from == edit.start &&
        to == edit.end &&
        before.isEmpty &&
        after.isEmpty) {
      return null;
    }
    final changed = controller.applyBlockEditBatch(
      blockId: block.id,
      edits: [
        CanonicalTextEdit(from, to, '$before$inserted$after',
            attributes: edit.attributes)
      ],
      selection:
          BlockTextSelection.collapsed(from + before.length + inserted.length),
    );
    return changed
        ? HomericCommandInterception.handled
        : HomericCommandInterception.rejected(#markEditUnavailable);
  }

  /// The command one Backspace or Delete beside a mark becomes, or null
  /// when it goes ahead as it would. A selection-only command has zero
  /// stages and a non-null selection.
  HomericPreparedCommand? prepare(HomericEditorCommand command) {
    if (command.kind != HomericCommandKind.preDelete) return null;
    if (isActive?.call() == false) return null;
    final controller = command.controller;
    if (controller.composing != null || command.replacementComposing != null) {
      return null;
    }
    final selection = command.selection;
    final edits = command.edits;
    if (selection == null ||
        !selection.isCollapsed ||
        edits == null ||
        edits.length != 1 ||
        edits.single.text.isNotEmpty) {
      return null;
    }
    final document = controller.document;
    final head = document.resolve(selection.head);
    if (head is! InlinePosition ||
        (command.blockId != null && head.block.id != command.blockId)) {
      return null;
    }
    final block = head.block;
    if (block.type == 'code') return null;
    final edit = edits.single;
    // Only a single deletion directed into the marker. Leave word deletes,
    // the contents of an open note and literal brackets alone.
    if (syntax.footnotes && edit.end == edit.start + 1) {
      final text = block.text;
      final forward = head.offset == edit.start;
      if (forward
          ? text.startsWith('^[', head.offset) ||
              text.startsWith('[^', head.offset)
          : head.offset == edit.end && text[edit.start] == ']') {
        final scan = HomericMarkScan(text);
        for (final m in [...scan.inlineFootnotes, ...scan.references]) {
          if (head.offset != (forward ? m.start : m.end)) continue;
          final opposite =
              document.positionAt(head.blockIndex, forward ? m.end : m.start);
          return HomericPreparedCommand(
            stages: const [],
            selection: HomericSelection(anchor: selection.head, head: opposite),
          );
        }
      }
    }
    // A visible passage-note marker is its own stop. Protect the draft
    // like a footnote, but leave typing in open source and notes beside
    // the text alone.
    if (controller.navigationOrigin != null &&
        syntax.annotations &&
        edit.end == edit.start + 1 &&
        (noteMarkers?.call() ?? true) &&
        (block.text[edit.start] == '|' || block.text[edit.start] == '}')) {
      final forward = head.offset == edit.start;
      final revealed =
          revealCaret == null ? head.offset : revealCaret!(block.id);
      for (final mark in HomericMarkScan(block.text).annotations) {
        if ((mark.group(2)?.trim() ?? '').isEmpty ||
            revealed != null &&
                revealed >= mark.start &&
                revealed <= mark.end) {
          continue;
        }
        final edge = mark.start + 2 + mark.group(1)!.length;
        if (head.offset != (forward ? edge : mark.end)) continue;
        final opposite =
            document.positionAt(head.blockIndex, forward ? mark.end : edge);
        return HomericPreparedCommand(
          stages: const [],
          selection: HomericSelection(anchor: selection.head, head: opposite),
        );
      }
    }
    final plan = homericMarkDelete(
      syntax,
      block,
      caret: head.offset,
      deleted: (edit.start, edit.end),
      revealCaret: revealCaret == null ? head.offset : revealCaret!(block.id),
      openLinkAt: openLinkAt?.call(block.id),
    );
    if (plan == null) return null;
    final index = head.blockIndex;
    if (plan.ranges.isEmpty) {
      // Only folded marks between the caret and the block's edge: the
      // marks are not there, so the key joins the blocks as it would at
      // the edge, and the marks go along whole.
      return _join(
            document,
            index,
            head.offset,
            forward: edit.start == head.offset,
          ) ??
          _nothing;
    }
    final transaction = Transaction(document);
    final ranges = [...plan.ranges]..sort((a, b) => b.$1.compareTo(a.$1));
    try {
      for (final (start, end) in ranges) {
        transaction.deleteRange(
          transaction.doc.positionAt(index, start),
          transaction.doc.positionAt(index, end),
        );
      }
    } on ArgumentError {
      return null;
    } on StepFailedError {
      return null;
    }
    return HomericPreparedCommand(
      stages: <Transaction>[transaction],
      selection: HomericSelection.collapsed(
        transaction.doc.positionAt(index, plan.caret),
      ),
    );
  }
}
