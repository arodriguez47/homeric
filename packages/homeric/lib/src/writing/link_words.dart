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
import '../transform/mapping.dart';
import '../transform/step_map.dart';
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
    final stopBreaks = controller.addDocumentNormalizer(
      (before, transaction) => normalize(
        before,
        transaction,
        mapping: controller.normalizedMapping,
      ),
    );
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
  ///
  /// [mapping] leads from [before] to the transaction's document; null is the
  /// transaction's own.
  void normalize(
    Document before,
    Transaction transaction, {
    Mapping? mapping,
  }) {
    if (isActive?.call() == false) return;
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
    final place = _places(before, after, mapping ?? transaction.mapping);
    if (lastBefore == first && lastAfter == first) {
      // [intercept] and the deletes saw to this one, but for a line break
      // and a composition.
      final block = before.blocks[first];
      if (block.id != after.blocks[first].id) return;
      // The last first: the offsets before it then hold.
      for (final link in _links(block).toList().reversed) {
        _mendWritten(transaction, first, block.text, link, place);
      }
      return;
    }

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

  /// Mends a [link] of the text [was] that the edit of block [index] wrote
  /// in: a line break (a
  /// soft-broken quote's Return) leaves the link before it, and what an input
  /// method commits is put as [intercept] puts typing: spaces and brackets at
  /// an edge outside, brackets elsewhere out, a link left with no words undone.
  void _mendWritten(
    Transaction tx,
    int index,
    String was,
    HomericWikiLinkMatch link,
    _PlaceOf place,
  ) {
    final now = tx.doc.blocks[index].text;
    // Where each of the link's characters is now; null if it is gone.
    int? at(int offset) => place(index, offset)?.offset;
    void delete(int start, int end) => tx.deleteRange(
          tx.doc.positionAt(index, start),
          tx.doc.positionAt(index, end),
        );
    void insert(int offset, String text) =>
        tx.insertText(tx.doc.positionAt(index, offset), text);

    final kept = [
      for (var i = link.start; i < link.end; i++)
        if (at(i) case final now?) (old: i, now: now),
    ];
    if (kept.isEmpty ||
        kept.first.old != link.start ||
        kept.last.old != link.end - 1) {
      return;
    }
    for (var i = kept.length - 1; i > 0; i--) {
      final before = kept[i - 1].old + 1;
      final after = kept[i].old;
      final written = now.substring(kept[i - 1].now + 1, kept[i].now);
      if (!written.contains('\n')) continue;
      if (before > link.labelStart) {
        final rest = after > link.labelEnd ? after : link.labelEnd;
        final close =
            link.end - (before > link.labelEnd ? before : link.labelEnd);
        delete(at(rest) ?? kept[i].now, kept.last.now + 1);
        insert(kept[i - 1].now + 1, ']' * close);
      } else {
        // Before the first word: the whole link goes to the new line.
        final opening = now.substring(kept.first.now, kept[i - 1].now + 1);
        insert(kept[i].now, opening);
        delete(kept.first.now, kept[i - 1].now + 1);
      }
      return;
    }

    // From here on only the words were written in.
    bool whole(int from, int to) {
      final first = at(from);
      if (first == null) return false;
      for (var i = from + 1; i < to; i++) {
        if (at(i) != first + i - from) return false;
      }
      return true;
    }

    if (!whole(link.start, link.labelStart) ||
        !whole(link.labelEnd, link.end)) {
      return;
    }
    final start = at(link.labelStart - 1)! + 1;
    final end = at(link.labelEnd)!;
    final own = [
      for (final k in kept)
        if (k.old >= link.labelStart && k.old < link.labelEnd) k,
    ];
    final words = now.substring(start, end);
    if (words == was.substring(link.labelStart, link.labelEnd)) return;
    if (words.replaceAll(_brackets, '').trim().isEmpty) {
      delete(end, kept.last.now + 1);
      delete(kept.first.now, start);
      return;
    }
    // At the front edge a bracket or spaces go before the link, with what
    // was written along.
    final front = own.isNotEmpty && own.first.old == link.labelStart
        ? now.substring(start, own.first.now)
        : '';
    final moved =
        front.isNotEmpty && (front.contains(_brackets) || front.trim().isEmpty);
    // At the back edge the link ends before a bracket, or spaces last.
    final tailStart = own.isEmpty ? start : own.last.now + 1;
    final tail = now.substring(tailStart, end);
    final bracket = tail.indexOf(_brackets);
    final cut = bracket >= 0 ? bracket : tail.trimRight().length;
    final from = moved ? own.first.now : start;
    final closes = cut < tail.length &&
        now.substring(from, tailStart + cut).trim().isNotEmpty;
    if (closes) {
      delete(end, kept.last.now + 1);
      insert(tailStart + cut, ']' * (link.end - link.labelEnd));
    }
    // Elsewhere a bracket goes.
    final ours = {for (final k in own) k.now};
    for (var i = (closes ? tailStart : end) - 1; i >= from; i--) {
      if (!ours.contains(i) && _brackets.hasMatch(now[i])) delete(i, i + 1);
    }
    if (moved) {
      insert(own.first.now, now.substring(kept.first.now, start));
      delete(kept.first.now, start);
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

  /// Where each character of [before] is now, asked of [mapping]: the
  /// very one, not another that reads the same. Letters that repeat on both
  /// sides of a cut would else move into the wrong link.
  static _PlaceOf _places(Document before, Document after, Mapping mapping) {
    return (block, offset) {
      final from = before.positionAt(block, offset);
      // One written over is gone, however alike what replaced it.
      final MapResult(pos: to, :deleted) = mapping.mapResult(from);
      if (deleted || mapping.map(from + 1, assoc: -1) != to + 1) return null;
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
