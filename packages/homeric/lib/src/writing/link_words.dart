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
import '../model/position.dart';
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
  /// marker, a quote's `> `, an indent) is left to the features that do it,
  /// before or after this one.
  void normalize(Document before, Transaction transaction) {
    if (isActive?.call() == false) return;
    // A prepared command and a composition bring no mapping from [before].
    // The one moves whole blocks or, like the other, writes in one block.
    if (!identical(transaction.before, before)) {
      _mendWritten(before, transaction);
      return;
    }
    final after = transaction.doc;
    // The blocks the edit touched: [first, lastBefore] became
    // [first, lastAfter]. One it left alone is the very same object, where
    // one that only reads the same may be made of two.
    final shorter = before.blockCount < after.blockCount
        ? before.blockCount
        : after.blockCount;
    var first = 0;
    while (first < shorter &&
        identical(before.blocks[first], after.blocks[first])) {
      first++;
    }
    if (first >= shorter) return;
    var lastBefore = before.blockCount - 1;
    var lastAfter = after.blockCount - 1;
    while (lastBefore > first &&
        lastAfter > first &&
        identical(before.blocks[lastBefore], after.blocks[lastAfter])) {
      lastBefore--;
      lastAfter--;
    }
    if (lastBefore == first && lastAfter == first) {
      // [intercept] and the deletes saw to this one, but for a composition.
      _mendWritten(before, transaction);
      return;
    }

    final place = _places(before, transaction);
    final fronts = <_HalfLink>[];
    final backs = <_HalfLink>[];
    for (var i = first; i <= lastBefore; i++) {
      final block = before.blocks[i];
      for (final m in _links(block)) {
        final start = place(i, m.start);
        final end = place(i, m.end - 1);
        // Whole, or edited, in one block; or all gone.
        if (start?.block == end?.block) continue;
        if (start != null) {
          var kept = 1;
          while (place(i, m.start + kept) == start.plus(kept)) {
            kept++;
          }
          fronts.add(_HalfLink(block.text, m, start, m.start + kept));
        }
        if (end != null) {
          var kept = 1;
          while (place(i, m.end - 1 - kept) == end.plus(-kept)) {
            kept++;
          }
          backs.add(_HalfLink(block.text, m, end, m.end - kept));
        }
      }
    }
    // The end first, last first: the offsets before it then hold.
    for (final half in backs.reversed) {
      _mendBack(transaction, half, fronts);
    }
    for (final half in fronts.reversed) {
      _mendFront(transaction, half);
    }
  }

  /// Mends the link one block's edit wrote in: a line break (a soft-broken
  /// quote's Return) leaves the link before it, and what an input method
  /// commits is put as [intercept] puts typing: spaces and brackets at an
  /// edge outside, brackets elsewhere out, a link left with no words undone.
  void _mendWritten(Document before, Transaction tx) {
    if (before.blockCount != tx.doc.blockCount) return;
    var index = 0;
    while (index < before.blockCount &&
        identical(before.blocks[index], tx.doc.blocks[index])) {
      index++;
    }
    if (index == before.blockCount) return;
    final block = before.blocks[index];
    final text = block.text;
    final now = tx.doc.blocks[index].text;
    if (block.id != tx.doc.blocks[index].id || text == now) return;
    // [at, to) became [at, end).
    var at = 0;
    while (at < text.length && at < now.length && text[at] == now[at]) {
      at++;
    }
    var to = text.length;
    var end = now.length;
    while (to > at && end > at && text[to - 1] == now[end - 1]) {
      to--;
      end--;
    }
    final shift = now.length - text.length;
    final link = _links(block)
        .where((m) => at > m.start && at < m.end && to <= m.end)
        .firstOrNull;
    if (link == null) return;
    final written = now.substring(at, end);
    void delete(int start, int end) => tx.deleteRange(
          tx.doc.positionAt(index, start),
          tx.doc.positionAt(index, end),
        );
    void insert(int offset, String text) =>
        tx.insertText(tx.doc.positionAt(index, offset), text);

    if (written.contains('\n')) {
      if (to != at) return;
      if (at > link.labelStart) {
        final close = at > link.labelEnd ? at : link.labelEnd;
        delete(close + shift, link.end + shift);
        insert(at, ']' * (at > link.labelEnd ? link.end - at : 2));
      } else {
        // Before the first word: the whole link goes to the new line.
        insert(end, text.substring(link.start, at));
        delete(link.start, at);
      }
      return;
    }
    if (at < link.labelStart || to > link.labelEnd) return;
    final wordsEnd = link.labelEnd + shift;
    final words = now.substring(link.labelStart, wordsEnd);
    if (words.replaceAll(_brackets, '').trim().isEmpty) {
      delete(wordsEnd, link.end + shift);
      delete(link.start, link.labelStart);
      return;
    }
    if (at == link.labelStart &&
        to == at &&
        written.replaceAll(_brackets, '').trim().isEmpty) {
      // At the front edge: before the link.
      insert(end, text.substring(link.start, at));
      delete(link.start, at);
      return;
    }
    // At the back edge the link ends before a bracket, or spaces last.
    final bracket = written.indexOf(_brackets);
    final cut = bracket >= 0 ? bracket : written.trimRight().length;
    if (to == link.labelEnd &&
        cut < written.length &&
        at + cut > link.labelStart) {
      delete(wordsEnd, link.end + shift);
      insert(at + cut, ']]');
    } else {
      for (final m in _brackets.allMatches(written).toList().reversed) {
        delete(at + m.start, at + m.end);
      }
    }
  }

  /// Closes, or takes away, the front half of a link.
  static void _mendFront(Transaction tx, _HalfLink half) {
    final _HalfLink(link: m, :at, :cut) = half;
    final now = tx.doc.blocks[at.block].text;
    // What was written over the rest may have closed it again.
    if (HomericWikiLinks.allMatches(now).any((l) => l.start == at.offset)) {
      return;
    }
    final end = tx.doc.positionAt(at.block, at.offset + cut - m.start);
    if (cut > m.labelStart) {
      tx.insertText(end, ']' * (cut > m.labelEnd ? m.end - cut : 2));
    } else {
      tx.deleteRange(tx.doc.positionAt(at.block, at.offset), end);
    }
  }

  /// Opens, or takes away, the back half of a link. One that now reads as
  /// the end of another's half in [fronts] is no whole link.
  static void _mendBack(
    Transaction tx,
    _HalfLink half,
    List<_HalfLink> fronts,
  ) {
    final _HalfLink(:text, link: m, :at, :cut) = half;
    final now = tx.doc.blocks[at.block].text;
    if (HomericWikiLinks.allMatches(now).any((l) =>
        l.end == at.offset + 1 &&
        !fronts.any((f) => f.at == (block: at.block, offset: l.start)))) {
      return;
    }
    int position(int offset) =>
        tx.doc.positionAt(at.block, at.offset + 1 - (m.end - offset));
    if (cut > m.labelStart) {
      tx.deleteRange(
        position(cut > m.labelEnd ? cut : m.labelEnd),
        position(m.end),
      );
    } else {
      tx.insertText(position(cut), text.substring(m.start, cut));
    }
  }

  /// Where each character of [before] is now, asked of [tx]'s mapping: the
  /// very one, not another that reads the same. Letters that repeat on both
  /// sides of a cut would else move into the wrong link.
  static _PlaceOf _places(Document before, Transaction tx) {
    final after = tx.doc;
    return (block, offset) {
      final from = before.positionAt(block, offset);
      final to = tx.mapping.map(from, assoc: 1);
      if (tx.mapping.map(from + 1, assoc: -1) != to + 1) return null;
      final at = after.resolve(to);
      return at is InlinePosition
          ? (block: at.blockIndex, offset: at.offset)
          : null;
    };
  }
}

/// A character's block and offset in it.
typedef _Place = ({int block, int offset});

/// Where the character at an offset of a block is now; null if it is gone.
typedef _PlaceOf = _Place? Function(int block, int offset);

extension on _Place {
  _Place plus(int by) => (block: block, offset: offset + by);
}

/// One half of [link], as it was in [text], that an edit cut off from the
/// other.
final class _HalfLink {
  const _HalfLink(this.text, this.link, this.at, this.cut);

  final String text;
  final HomericWikiLinkMatch link;

  /// Where the link's first character is now, or its last for a back half.
  final _Place at;

  /// The offset in [text] the half reaches to, or from for a back half.
  final int cut;
}
