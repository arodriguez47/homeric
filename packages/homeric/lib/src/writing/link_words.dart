/// Typing inside a `[[target|words]]` link that shows only its words.
///
/// With [HomericSyntax.linkWordsOnly] the caret walks through a link's words
/// while `[[target|` and `]]` stay out of sight, so no key may break them:
///
/// - A letter typed in the words changes the words.
/// - A space typed after the last word ends the link, as does one before the
///   first; the space lands beside it.
/// - `[` and `]`, which would break the link open, land beside it when typed
///   at its edge and are dropped from anything typed or pasted in its middle.
/// - Return splits the words: the link keeps those before the caret, and the
///   rest open the next block as plain text. At either edge the link stays
///   whole on its own side.
///
/// Backspace and Delete are [HomericMarkDeletes]'s.
library;

import 'package:flutter/foundation.dart';

import '../editing/editor_controller.dart';
import '../model/block.dart';
import '../model/document.dart';
import '../transform/builders.dart';
import '../transform/transaction.dart';
import 'mark_deletes.dart';
import 'syntax_decorations.dart';
import 'wiki_links.dart';
import 'writing_feature.dart';

/// The links in [block] that show only their words, whatever the caret:
/// those with words of their own, but for the one at [openLinkAt], whose
/// target is being typed.
List<HomericWikiLinkMatch> homericWordsOnlyLinks(
  HomericSyntax syntax,
  Block block, {
  int? openLinkAt,
}) {
  if (!syntax.wikiLinks || !syntax.linkWordsOnly) return const [];
  if (block.type == 'code' || !block.text.contains('[[')) return const [];
  final folded = {
    for (final pair in homericFoldedMarkPairs(
      syntax,
      block,
      openLinkAt: openLinkAt,
    ))
      pair.openEnd,
  };
  return [
    for (final m in HomericWikiLinks.allMatches(block.text))
      if (m.hasLabel && folded.contains(m.labelStart)) m,
  ];
}

/// Keeps typing, pasting and Return from breaking a link whose brackets
/// don't show ([HomericSyntax.linkWordsOnly]).
///
/// Install before features that wrap or replace what is typed, such as
/// `HomericTypedWraps`, so a `[` never reaches them inside a link.
final class HomericLinkWords extends HomericWritingFeature {
  /// Link-safe typing for [syntax], which must be the host's.
  const HomericLinkWords({
    required this.syntax,
    this.isActive,
    this.openLinkAt,
  });

  /// The host's syntax.
  final HomericSyntax syntax;

  /// Read before each edit; `false` (source mode) leaves typing as typed.
  /// Null is on.
  final ValueGetter<bool>? isActive;

  /// Where in a block a link's target is being typed (`[[query|words]]`), as
  /// in [HomericSyntax.decorationsFor]: that link is left alone.
  final int? Function(String blockId)? openLinkAt;

  List<HomericWikiLinkMatch> _links(Block block) => homericWordsOnlyLinks(
        syntax,
        block,
        openLinkAt: openLinkAt?.call(block.id),
      );

  static final RegExp _brackets = RegExp(r'[\[\]]');

  @override
  String get id => 'linkWords';

  @override
  VoidCallback installOn(HomericEditorController controller) {
    final stopTyping = controller.addCommandInterceptor(intercept);
    final stopBreaks = controller.addDocumentNormalizer(normalize);
    return () {
      stopTyping();
      stopBreaks();
    };
  }

  /// Interceptor for text typed or pasted in a link's words.
  HomericCommandInterception intercept(HomericEditorCommand command) {
    const ignored = HomericCommandInterception.ignored;
    final edits = command.edits;
    final blockId = command.blockId;
    if (command.kind != HomericCommandKind.preInsert ||
        isActive?.call() == false ||
        blockId == null ||
        edits == null ||
        edits.length != 1 ||
        // An input method owns its text until it commits.
        command.replacementComposing != null ||
        command.controller.composing != null) {
      return ignored;
    }
    final document = command.controller.document;
    final index = document.indexOfBlockId(blockId);
    if (index == null) return ignored;
    final block = document.blocks[index];
    final edit = edits.single;
    if (edit.text.isEmpty) return ignored;
    final link = _links(block).where((m) => _within(m, edit)).firstOrNull;
    if (link == null) return ignored;

    // The hidden source has no places of its own: they are the words' edges.
    final from = edit.start.clamp(link.labelStart, link.labelEnd);
    final to = edit.end.clamp(link.labelStart, link.labelEnd);
    final typed = edit.text;
    final atStart = from == link.labelStart;
    final atEnd = to == link.labelEnd;

    HomericCommandInterception put(int start, int end, String text, int caret) {
      return command.controller.applyBlockEditBatch(
        blockId: blockId,
        edits: [
          CanonicalTextEdit(start, end, text, attributes: edit.attributes),
        ],
        selection: BlockTextSelection.collapsed(caret),
      )
          ? HomericCommandInterception.handled
          : HomericCommandInterception.rejected(#linkEditUnavailable);
    }

    if (from == to &&
        (atStart || atEnd) &&
        (typed.contains(_brackets) || typed.trim().isEmpty)) {
      final at = atEnd ? link.end : link.start;
      return put(at, at, typed, at + typed.length);
    }
    final words = typed.replaceAll(_brackets, '');
    if (words.isEmpty) {
      return HomericCommandInterception.rejected(#linkBrackets);
    }
    if (atStart && atEnd && words.trim().isEmpty) {
      // No words left to link.
      return put(link.start, link.end, words, link.start + words.length);
    }
    // Spaces at an edge go outside, so what is typed next is plain text.
    final tail = atEnd ? words.length - words.trimRight().length : 0;
    if (tail > 0) {
      final kept = words.substring(0, words.length - tail);
      return put(
        from,
        link.end,
        '$kept]]${words.substring(words.length - tail)}',
        from + kept.length + 2 + tail,
      );
    }
    if (words == typed && from == edit.start && to == edit.end) return ignored;
    return put(from, to, words, from + words.length);
  }

  /// Whether [edit] only touches [m]'s words, or puts text in its hidden
  /// source.
  static bool _within(HomericWikiLinkMatch m, CanonicalTextEdit edit) =>
      edit.start == edit.end
          ? edit.start > m.start && edit.start < m.end
          : edit.start >= m.labelStart && edit.end <= m.labelEnd;

  /// Document normalizer that mends a link cut in two by a paragraph break,
  /// or by a selection reaching over several blocks.
  ///
  /// It runs after the edit, so whatever else a break does (the next list
  /// marker, a quote's `> `, an indent) is left to the features that do it.
  void normalize(Document before, Transaction transaction) {
    if (isActive?.call() == false) return;
    final after = transaction.doc;
    // The blocks the edit touched: [first, lastBefore] became
    // [first, lastAfter]. One it left alone is the very same object, where
    // one that only reads the same may be made of two.
    final tracked = identical(transaction.before, before);
    bool untouched(Block a, Block b) =>
        tracked ? identical(a, b) : a.text == b.text;
    final shorter = before.blockCount < after.blockCount
        ? before.blockCount
        : after.blockCount;
    var first = 0;
    while (first < shorter &&
        untouched(before.blocks[first], after.blocks[first])) {
      first++;
    }
    if (first >= shorter) return;
    var lastBefore = before.blockCount - 1;
    var lastAfter = after.blockCount - 1;
    while (lastBefore > first &&
        lastAfter > first &&
        untouched(before.blocks[lastBefore], after.blocks[lastAfter])) {
      lastBefore--;
      lastAfter--;
    }
    // An edit within one block is [intercept]'s and the deletes'.
    if (lastBefore == first && lastAfter == first) return;
    if (before.blocks[first].id != after.blocks[first].id) return;

    // The end first, so the start's offsets hold when both are one block.
    final joined = lastAfter == first
        ? _keptStart(before, first, transaction, first)
        : null;
    _mendEnd(transaction, before, lastBefore, lastAfter, joined: joined);
    _mendStart(transaction, before, first);
  }

  /// Closes, or takes away, the front half of a link that block [index] of
  /// [before] had and still holds.
  void _mendStart(Transaction tx, Document before, int index) {
    final source = before.blocks[index];
    final now = tx.doc.blocks[index].text;
    final kept = _keptStart(before, index, tx, index);
    for (final m in _links(source)) {
      if (kept <= m.start || kept >= m.end) continue;
      if (HomericWikiLinks.allMatches(now)
          .any((link) => link.start == m.start)) {
        return;
      }
      if (kept > m.labelStart) {
        final missing = kept > m.labelEnd ? m.end - kept : 2;
        tx.insertText(tx.doc.positionAt(index, kept), ']' * missing);
      } else {
        tx.deleteRange(
          tx.doc.positionAt(index, m.start),
          tx.doc.positionAt(index, kept),
        );
      }
      return;
    }
  }

  /// Opens, or takes away, the back half of a link that block [was] of
  /// [before] had and block [index] still holds. When it was joined to
  /// another block, [joined] is where that one's words end: a link reaching
  /// over it is two halves.
  void _mendEnd(
    Transaction tx,
    Document before,
    int was,
    int index, {
    int? joined,
  }) {
    final source = before.blocks[was];
    final now = tx.doc.blocks[index].text;
    final text = source.text;
    final kept = _keptEnd(before, was, tx, index);
    // From an offset in [source] to the same place in the block now.
    final shift = now.length - text.length;
    final from = text.length - kept;
    for (final m in _links(source)) {
      if (from <= m.start || from >= m.end) continue;
      if (HomericWikiLinks.allMatches(now).any((link) =>
          link.end == m.end + shift &&
          (joined == null || joined <= link.start || joined >= link.end))) {
        return;
      }
      if (from > m.labelStart) {
        final close = from > m.labelEnd ? from : m.labelEnd;
        tx.deleteRange(
          tx.doc.positionAt(index, close + shift),
          tx.doc.positionAt(index, m.end + shift),
        );
      } else {
        tx.insertText(
          tx.doc.positionAt(index, from + shift),
          text.substring(m.start, from),
        );
      }
      return;
    }
  }

  /// How many characters at the start of block [was] of [before] still
  /// start block [index].
  static int _keptStart(Document before, int was, Transaction tx, int index) {
    final a = before.blocks[was].text;
    final shared = _sharedStart(a, tx.doc.blocks[index].text);
    final survives = _survival(before, was, tx, index);
    if (survives == null) return shared;
    var n = 0;
    while (n < shared && survives(n, n)) {
      n++;
    }
    return n;
  }

  /// How many characters at the end of block [was] of [before] still end
  /// block [index].
  static int _keptEnd(Document before, int was, Transaction tx, int index) {
    final a = before.blocks[was].text;
    final b = tx.doc.blocks[index].text;
    final shared = _sharedEnd(a, b);
    final survives = _survival(before, was, tx, index);
    if (survives == null) return shared;
    var n = 0;
    while (n < shared && survives(a.length - 1 - n, b.length - 1 - n)) {
      n++;
    }
    return n;
  }

  /// Whether the character at an offset of block [was] is the very one now at
  /// an offset of block [index], not another that reads the same: letters
  /// that repeat on both sides of a cut would else move into the wrong link.
  /// Null when [tx] did not start from [before], so can't say.
  static bool Function(int from, int to)? _survival(
    Document before,
    int was,
    Transaction tx,
    int index,
  ) {
    if (!identical(tx.before, before)) return null;
    final from = before.positionAt(was, 0);
    final to = tx.doc.positionAt(index, 0);
    return (a, b) =>
        tx.mapping.map(from + a, assoc: 1) == to + b &&
        tx.mapping.map(from + a + 1, assoc: -1) == to + b + 1;
  }

  static int _sharedStart(String a, String b) {
    var n = 0;
    while (n < a.length && n < b.length && a[n] == b[n]) {
      n++;
    }
    return n;
  }

  static int _sharedEnd(String a, String b) {
    var n = 0;
    while (n < a.length &&
        n < b.length &&
        a[a.length - 1 - n] == b[b.length - 1 - n]) {
      n++;
    }
    return n;
  }
}
