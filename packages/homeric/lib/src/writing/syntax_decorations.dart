/// Live preview for typed syntax: the decorations that fold markdown and
/// the writing layer away until the caret reaches them.
///
/// [HomericSyntax] reads one block's text and returns [Decoration]s whose
/// specs are the types in this file: [HomericMarkSpec] for styled runs,
/// and slot payloads ([HomericFootnoteSpec], [HomericWikiLinkSpec],
/// [HomericChecklistSpec] and the rest) for what the host draws in place.
/// The host keeps its look: it maps a [HomericMarkKind] to a text style in
/// its run style resolver and builds each slot in its slot builder. Each
/// form can be switched off.
library;

import 'package:flutter/foundation.dart' show immutable;
import 'package:flutter/painting.dart' hide Decoration;

import '../decoration/decoration.dart';
import '../decoration/markdown_mark_visibility.dart';
import '../editing/markdown_inline.dart';
import '../editing/markdown_list_indent.dart';
import '../editing/spell_check.dart' show HomericSpelledSlot;
import '../model/block.dart';
import '../render/homeric_paragraph.dart' show HomericGluedSlot;
import '../render/paint_layers.dart';
import '../render/paragraph_geometry.dart';
import '../view/view_text.dart' show ReplacementContent;
import 'block_indent.dart' show HomericBlockIndent, HomericIndentFilter;
import 'checklists.dart';
import 'divider.dart';
import 'list_glyphs.dart';
import 'list_hang.dart';
import 'marker_stroke.dart';
import 'note_marks.dart';
import 'sentence_alternatives.dart' show homericAlternativeSets;
import 'tags.dart';
import 'wiki_links.dart';

/// What a styled run is.
enum HomericMarkKind {
  /// `**bold**` or a bold attribute.
  bold,

  /// `*italic*` or an italic attribute.
  italic,

  /// `` `code` `` or a code attribute.
  code,

  /// A markdown `[label](url)` link, or the words of a `[[link]]` being
  /// edited.
  link,

  /// The passage of a `{{passage|note}}` annotation.
  annotation,

  /// `==highlight==`.
  highlight,

  /// An ATX heading's text; [HomericMarkSpec.headingLevel] says which.
  heading,

  /// An inline `#tag`.
  tag,

  /// `++aside++`: the writer's second voice, muted in place.
  comment,

  /// The words of a `%% line`: a note to self, kept out of the text. Hosts
  /// set it apart from prose and from a [quote].
  commentLine,

  /// The words of a `> ` line: someone else's words, quoted.
  quote,

  /// `~~struck~~`, and a ticked to-do's words.
  strike,

  /// The note of a `[^id]: note` line.
  footnote,

  /// The first letter of a `^^` paragraph, set as a large initial.
  dropCap,
}

/// The spec of a styled run.
@immutable
class HomericMarkSpec {
  /// Creates a spec of [kind].
  const HomericMarkSpec(this.kind, {this.href, this.headingLevel});

  /// What the run is.
  final HomericMarkKind kind;

  /// A link's destination.
  final String? href;

  /// A heading's level, 1 to 6.
  final int? headingLevel;

  @override
  bool operator ==(Object other) =>
      other is HomericMarkSpec &&
      other.kind == kind &&
      other.href == href &&
      other.headingLevel == headingLevel;

  @override
  int get hashCode => Object.hash(kind, href, headingLevel);
}

/// The spec of a run of source that live preview folds away or draws as
/// something else (`**`, `## `, `[[link]]`, `^[note]`, a `- ` drawn as a
/// bullet), shown as typed in source mode
/// ([HomericSyntax.decorationsFor] with `source`). The host sets it apart
/// in its run style resolver, so every mark in a block can be read at
/// once.
@immutable
final class HomericSourceMarkSpec {
  const HomericSourceMarkSpec._();

  /// The one spec every source run carries.
  static const instance = HomericSourceMarkSpec._();
}

final RegExp _plusPair = RegExp(r'\+\+');

/// `++` as source mode draws it: a word joiner between its two `+`, so the
/// line never breaks inside the mark.
final class _HomericSourceJoin implements ReplacementContent {
  const _HomericSourceJoin._();

  static const instance = _HomericSourceJoin._();

  @override
  String get text => '+\u2060';
}

/// Which syntax a host reads, and the decorations for a block.
@immutable
final class HomericSyntax {
  /// Creates a reader with every form on unless switched off.
  const HomericSyntax({
    this.markdown = true,
    this.wikiLinks = true,
    this.linkWordsOnly = false,
    this.tags = true,
    this.checklists = true,
    this.dividers = true,
    this.comments = true,
    this.annotations = true,
    this.footnotes = true,
    this.strike = true,
    this.dropCaps = true,
    this.images = true,
    this.alternatives = true,
    this.listGlyphs = true,
    this.hangingLists = false,
    this.hangingTodos = false,
    this.hangingIndents = false,
  });

  /// Every form.
  static const all = HomericSyntax();

  /// A quote line's marker: `> ` at the start of a line, or a lone `>`
  /// that keeps a blank line inside a quote.
  static final RegExp quoteLine = RegExp(r'^>(?: |$)');

  /// Whether every line of [text] is quoted, so a host can draw the
  /// paragraph as a block quote.
  static bool isQuote(String text) =>
      text.isNotEmpty && text.split('\n').every(quoteLine.hasMatch);

  /// Whether every line of [text] is a `%%` comment, so a host can set the
  /// paragraph apart as a note to self.
  static bool isCommentLines(String text) =>
      text.isNotEmpty &&
      text.split('\n').every(HomericNoteMarks.commentLine.hasMatch);

  /// Markdown: `**bold**`, `*italic*`, `` `code` ``, `# headings`, `> `
  /// quotes, `==highlight==`, `[label](url)` links, list markers, and
  /// styles carried as run attributes.
  final bool markdown;

  /// `[[links]]`, folded to a slot ([HomericWikiLinkSpec]).
  final bool wikiLinks;

  /// A `[[target|words]]` link shows only its words, also with the caret in
  /// it: the words are edited in place, and the target shows in source mode
  /// alone. A link without words of its own still opens as typed, as its
  /// target is all there is to edit. Pair with `HomericLinkWords`, which
  /// keeps typing from breaking the brackets no one sees. Off, a link
  /// holding the caret shows its whole source.
  final bool linkWordsOnly;

  /// Inline `#tags`.
  final bool tags;

  /// To-do lines, with a box slot ([HomericChecklistSpec]).
  final bool checklists;

  /// `---` alone in a paragraph, drawn as a rule ([HomericDividerSpec]).
  final bool dividers;

  /// `++aside++` and `%% line` comments.
  final bool comments;

  /// `{{passage}}` and `{{passage|note}}`.
  final bool annotations;

  /// `^[note]`, `[^id]` and `[^id]: note`, as numbered markers
  /// ([HomericFootnoteSpec]).
  final bool footnotes;

  /// `~~struck~~`.
  final bool strike;

  /// `^^` drop caps.
  final bool dropCaps;

  /// `(img src|caption)` pictures ([HomericImageSpec]).
  final bool images;

  /// `~[another wording]` after a sentence: its other versions, folded
  /// into one [HomericAlternativeSpec] slot until the caret is inside
  /// one (see `sentence_alternatives.dart`).
  final bool alternatives;

  /// List markers by depth ([HomericListGlyphs]): ● ◯ □ and 1 / a / I.
  /// Off, a bullet shows as • and a number as typed.
  final bool listGlyphs;

  /// List lines with a hanging indent ([HomericListHang]): the marker is
  /// folded out of the line for the host to draw in a gutter with
  /// [HomericListLine], so wrapped lines start under the words. Off, the
  /// marker shows in the line. A host that turns this on lays list lines
  /// out with [HomericListLine], or their markers go missing.
  final bool hangingLists;

  /// With [hangingLists], a to-do line hangs too: its marker is folded out
  /// of the line, [HomericListLine] draws its box in the gutter with the
  /// host's `todoMark`, and a wrapped line starts under the words, not
  /// under the box. Off, the box is a slot in the line
  /// ([HomericChecklistSpec]) and wrapped lines run back under it.
  final bool hangingTodos;

  /// Indented paragraphs ([HomericBlockIndent]): a paragraph's leading
  /// indent (two spaces or a tab a level) is folded out of the line and
  /// [listHangFor] gives it a [HomericListHang.indent], which
  /// [HomericListLine] lays out with an empty gutter, so every wrapped line
  /// keeps to the indent. Off, leading spaces show as typed.
  final bool hangingIndents;

  /// The decorations for [block].
  ///
  /// A `[[link]]`, `{{annotation}}`, `++aside++` or `~~strike~~` holding
  /// [caret] (a caret offset in this block), or just after it, shows its
  /// whole source so it can be edited. So do `**bold**`, `*italic*`,
  /// `` `code` `` and `==highlight==`: both delimiters at once, from just
  /// before the opening one to just before the closing one ends.
  /// [noteMarkers] puts the small mark after an annotated passage; off
  /// when its note is shown as a sidenote instead.
  ///
  /// With [dropCap], a `^^` initial is sunk into the first two lines
  /// instead of raised above the first. [indentFilter] and [indentTypes]
  /// as for [listHangFor].
  ///
  /// With [source], nothing is folded: every mark shows as typed at once,
  /// whatever the caret, and what live preview would fold carries a
  /// [HomericSourceMarkSpec] for the host to set apart ([asSource]).
  ///
  /// With [linkWordsOnly], [openLinkAt] is the offset of the `[[` of a link
  /// whose target is still being typed (`[[query|words]]`, as a wrap leaves
  /// it): that one shows as typed until it is done.
  ///
  /// [alternativeMarks] puts a [HomericAlternativeSpec] slot after a
  /// sentence with other versions; off, a reading view shows only the
  /// chosen sentence, with no sign of the rest.
  Iterable<Decoration> decorationsFor(
    Block block, {
    int? caret,
    bool noteMarkers = true,
    bool alternativeMarks = true,
    HomericDropCapLayout? dropCap,
    HomericIndentFilter? indentFilter,
    Set<String> indentTypes = HomericBlockIndent.defaultTypes,
    int? openLinkAt,
    bool source = false,
  }) {
    if (source) {
      return [
        ...asSource(_livePreview(
          block,
          noteMarkers: false,
          hangs: false,
          masksFolds: false,
          indentFilter: indentFilter,
          indentTypes: indentTypes,
        )),
        // `++` may break between its two `+` at a line's end (each may
        // start a line); joined, an aside's mark stays whole. Only the
        // first `+` is replaced (by `+` and a word joiner), so the caret
        // still stops between the two.
        for (final m in _plusPair.allMatches(block.text))
          Decoration.replace(
            block.id,
            m.start,
            m.start + 1,
            replacementLength: _HomericSourceJoin.instance.text.length,
            spec: _HomericSourceJoin.instance,
          ),
      ];
    }
    return _livePreview(
      block,
      caret: caret,
      noteMarkers: noteMarkers,
      alternativeMarks: alternativeMarks,
      dropCap: dropCap,
      hangs: true,
      indentFilter: indentFilter,
      indentTypes: indentTypes,
      openLinkAt: openLinkAt,
    );
  }

  /// [decorations] as source mode shows them: nothing folded, nothing put
  /// in a slot. A `replace` becomes an inline [HomericSourceMarkSpec] run
  /// over the source it would have folded (a `**`, a `[[link]]`, a `- `
  /// drawn as a bullet), a widget slot (a footnote number, a picture, a
  /// drop cap's letter) goes, and a drop cap's raised initial is set as
  /// the rest of its line. Every other style stays, so bold still reads
  /// bold between its marks. For hosts that add decorations of their own.
  static List<Decoration> asSource(Iterable<Decoration> decorations) => [
        for (final d in decorations)
          if (d.spec is _HomericSourceJoin)
            d
          else if (d.kind == DecorationKind.replace)
            if (d.end > d.start)
              Decoration.inline(
                d.blockId,
                d.start,
                d.end,
                spec: HomericSourceMarkSpec.instance,
              )
            else
              ...const <Decoration>[]
          else if (d.kind == DecorationKind.inline &&
              !(d.spec is HomericMarkSpec &&
                  (d.spec as HomericMarkSpec).kind == HomericMarkKind.dropCap))
            d,
      ];

  Iterable<Decoration> _livePreview(
    Block block, {
    int? caret,
    required bool noteMarkers,
    bool alternativeMarks = true,
    HomericDropCapLayout? dropCap,
    required bool hangs,
    bool masksFolds = true,
    HomericIndentFilter? indentFilter,
    required Set<String> indentTypes,
    int? openLinkAt,
  }) {
    // `---` alone: a divider in place of its source, which shows with the
    // caret on the line.
    if (dividers &&
        caret == null &&
        block.type == 'paragraph' &&
        HomericDivider.isLine(block.text)) {
      return [
        markdownMarkHideReplacement(block.id, 0, block.text.length),
        Decoration.widget(block.id, 0, spec: const HomericDividerSpec()),
      ];
    }
    final scan = HomericMarkScan(block.text);
    final hang = hangs && (hangingLists || hangingIndents)
        ? listHangFor(
            block,
            caret: caret,
            indentFilter: indentFilter,
            indentTypes: indentTypes,
          )
        : null;
    final layer = _layerDecorations(
      this,
      block,
      scan,
      caret: caret,
      noteMarkers: noteMarkers,
      alternativeMarks: alternativeMarks,
      dropCap: dropCap,
    ).toList();
    final rest = <Decoration>[
      if (markdown) ...[
        ..._attributeMarkDecorations(block),
        ..._markdownBlockDecorations(block, caret: caret),
        ..._markdownMarkDecorations(block, caret: caret),
        ..._listMarkDecorations(
          block,
          glyphs: listGlyphs,
          hang: hang,
          caret: hangingLists ? caret : null,
        ),
        ..._linkMarkDecorations(block),
      ],
      if (markdown || strike)
        ..._markEscapeDecorations(
          block,
          caret: caret,
          markdown: markdown,
          strike: strike,
        ),
      if (wikiLinks)
        ..._wikiLinkMarkDecorations(
          block,
          caret: caret,
          wordsOnly: linkWordsOnly,
          openAt: openLinkAt,
        ),
      if (tags) ..._tagMarkDecorations(block),
      if (checklists)
        ..._checklistDecorations(
          block,
          caret: caret,
          hung: hang?.checklist != null,
        ),
    ];
    // In source mode nothing folds: marks inside a note keep their style.
    final folded = [
      if (masksFolds && (annotations || footnotes)) ...scan.foldedSpans,
      // An image's source is folded into its picture.
      if (masksFolds && images)
        for (final m in scan.images) (m.start, m.end),
      // Another version's words are folded until the caret is in them.
      if (masksFolds && alternatives)
        for (final m in scan.alternatives)
          if (!_insideAlternative(caret, m.start, m.end)) (m.start, m.end),
    ];
    final all = [
      ...layer,
      // A footnote's or annotation's note is folded out of the line; marks
      // written inside it must not paint or open slots there.
      if (folded.isEmpty)
        ...rest
      else
        for (final d in rest) ..._outsideFolded(d, folded),
    ];
    if (masksFolds) return _withoutOverlappingHides(all);
    // Source mode: nothing is hidden, so styles inside a fold stay; only
    // the hides themselves are pruned, to one source run per span.
    final hides = _withoutOverlappingHides([
      for (final d in all)
        if (d.kind == DecorationKind.replace) d,
    ]);
    return [
      ...hides,
      for (final d in all)
        if (d.kind != DecorationKind.replace) d,
    ];
  }

  /// The hanging-indent layout for [block] when [hangingLists] is on and
  /// [block] is a list line whose marker does not hold [caret], or when
  /// [hangingIndents] is on and [block] is an indented paragraph; null
  /// otherwise. The host passes it to [HomericListLine].
  ///
  /// [indentFilter] leaves out paragraphs the host doesn't indent (code in
  /// a fence), as [HomericBlockIndent.accepts] does; [indentTypes] are the
  /// block types indented as paragraphs, as [HomericBlockIndent.types].
  ///
  /// In [source] mode nothing hangs: markers show as typed, in the line.
  HomericListHang? listHangFor(
    Block block, {
    int? caret,
    HomericIndentFilter? indentFilter,
    Set<String> indentTypes = HomericBlockIndent.defaultTypes,
    bool source = false,
  }) {
    if (source || !markdown || !(hangingLists || hangingIndents)) return null;
    final hang = HomericListHang.of(
      block,
      caret: caret,
      glyphs: listGlyphs,
      todos: hangingTodos && checklists,
      indents: hangingIndents,
      indentTypes: indentTypes,
      indentFilter: indentFilter,
    );
    if (hang != null && !hang.indent && !hangingLists) return null;
    return hang;
  }

  /// Homeric refuses a paragraph whose hidden ranges overlap, so where two
  /// marks claim the same characters (`[[a **b]] c**`) the outer, earlier
  /// one wins and the other's hides, slots and styles inside it are
  /// dropped. For hosts that add decorations of their own.
  static List<Decoration> withoutOverlappingHides(
    List<Decoration> decorations,
  ) =>
      _withoutOverlappingHides(decorations);

  /// The marker [spec] points at in [text], ticked or unticked. Null when
  /// [text] no longer holds that marker.
  static String? toggledChecklistMarker(
    String text,
    HomericChecklistSpec spec,
  ) {
    if (spec.markerEnd > text.length) return null;
    return HomericChecklists.toggled(
      text.substring(spec.markerStart, spec.markerEnd),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is HomericSyntax &&
      other.markdown == markdown &&
      other.wikiLinks == wikiLinks &&
      other.linkWordsOnly == linkWordsOnly &&
      other.tags == tags &&
      other.checklists == checklists &&
      other.dividers == dividers &&
      other.comments == comments &&
      other.annotations == annotations &&
      other.footnotes == footnotes &&
      other.strike == strike &&
      other.dropCaps == dropCaps &&
      other.images == images &&
      other.alternatives == alternatives &&
      other.listGlyphs == listGlyphs &&
      other.hangingLists == hangingLists &&
      other.hangingTodos == hangingTodos &&
      other.hangingIndents == hangingIndents;

  @override
  int get hashCode => Object.hash(
        markdown,
        wikiLinks,
        linkWordsOnly,
        tags,
        checklists,
        dividers,
        comments,
        annotations,
        footnotes,
        strike,
        dropCaps,
        images,
        alternatives,
        listGlyphs,
        hangingLists,
        hangingTodos,
        hangingIndents,
      );
}

/// Colours for the paint layers under and over styled runs.
@immutable
final class HomericSyntaxPaint {
  /// Creates the paint with these colours.
  const HomericSyntaxPaint({
    this.annotationUnderline = const Color(0x992F6F66),
    this.tagWash = const Color(0x2E5FA89C),
    this.highlightWash = const Color(0x55E8C547),
    this.commentWash,
    this.commentWashFill = 1,
  });

  /// The soft underline under an annotated passage.
  final Color annotationUnderline;

  /// The pill behind an inline `#tag`.
  final Color tagWash;

  /// The marker ink behind `==highlight==`, drawn as a hand-drawn stroke
  /// ([markerStrokePainter]) rather than a flat box.
  final Color highlightWash;

  /// The wash behind an aside ([HomericMarkKind.comment]: `++aside++`, and
  /// an open `{{passage|note}}`'s note), hugging its letters on each line.
  /// A host whose aside sets a taller line than its letters (so a wrapped
  /// note keeps the prose's pitch) paints its wash here rather than with a
  /// `backgroundColor`, which would fill the whole line. Null draws none.
  final Color? commentWash;

  /// How much of the aside's line box, centred on it, [commentWash]
  /// covers: under 1 when the aside's line is taller than its letters.
  final double commentWashFill;

  /// Annotation underlines, tag pills and highlight strokes for the
  /// [HomericMarkSpec] runs in [decorations].
  List<PaintLayer> layersFor(Iterable<Decoration> decorations) {
    final layers = <PaintLayer>[];
    final all = decorations.toList();
    // Hidden text: a highlight split around a folded note continues the
    // same mark when only hidden text lies between its pieces.
    final hidden = [
      for (final d in all)
        if (d.kind == DecorationKind.replace) (d.start, d.end),
    ]..sort((a, b) => a.$1.compareTo(b.$1));
    var highlights = -1;
    int? lastHighlightEnd;
    for (final decoration in all) {
      final spec = decoration.spec;
      if (spec is! HomericMarkSpec) continue;
      final range = DocRange(
        DocOffset(decoration.start),
        DocOffset(decoration.end),
      );
      switch (spec.kind) {
        case HomericMarkKind.annotation:
          // Quiet: a soft underline, no wash.
          layers.add(
            PaintLayer(
              range: range,
              band: PaintBand.overlay,
              painter: underlinePainter,
              spec: UnderlineSpec(annotationUnderline),
            ),
          );
        case HomericMarkKind.tag:
          layers.add(
            PaintLayer(
              range: range,
              band: PaintBand.underlay,
              painter: tagPillPainter,
              spec: SolidWashSpec(tagWash),
            ),
          );
        case HomericMarkKind.highlight:
          final last = lastHighlightEnd;
          if (last == null || !_allHidden(last, decoration.start, hidden)) {
            highlights++;
          }
          lastHighlightEnd = decoration.end;
          layers.add(
            PaintLayer(
              range: range,
              band: PaintBand.underlay,
              painter: markerStrokePainter,
              fit: PaintLayerFit.inkLine,
              // Each highlight in a block keeps its own stroke while its
              // words are edited: the seed is which one it is, not what
              // it says.
              spec: MarkerStrokeSpec(
                highlightWash,
                seed: _stableHash(decoration.blockId) + 7919 * highlights,
              ),
            ),
          );
        case HomericMarkKind.comment:
          final wash = commentWash;
          if (wash == null) break;
          layers.add(
            PaintLayer(
              range: range,
              band: PaintBand.underlay,
              painter: commentWashPainter,
              fit: PaintLayerFit.inkLine,
              spec: CommentWashSpec(wash, fill: commentWashFill),
            ),
          );
        default:
          break;
      }
    }
    return layers;
  }

  /// A flat wash over an aside's letters on one line: the middle
  /// [CommentWashSpec.fill] of its line box.
  static void commentWashPainter(Canvas canvas, Rect rect, Object? spec) {
    final wash = spec is CommentWashSpec
        ? spec
        : const CommentWashSpec(Color(0x14000000));
    final height = rect.height * wash.fill.clamp(0.0, 1.0);
    canvas.drawRect(
      Rect.fromCenter(center: rect.center, width: rect.width, height: height),
      Paint()..color = wash.color,
    );
  }

  /// A rounded wash a little wider than a tag's text.
  static void tagPillPainter(Canvas canvas, Rect rect, Object? spec) {
    final color = spec is SolidWashSpec ? spec.color : const Color(0x2E5FA89C);
    final pill = Rect.fromLTRB(
      rect.left - 3,
      rect.top + rect.height * 0.12,
      rect.right + 3,
      rect.bottom - rect.height * 0.08,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(pill, Radius.circular(pill.height / 2.4)),
      Paint()..color = color,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is HomericSyntaxPaint &&
      other.annotationUnderline == annotationUnderline &&
      other.tagWash == tagWash &&
      other.highlightWash == highlightWash &&
      other.commentWash == commentWash &&
      other.commentWashFill == commentWashFill;

  @override
  int get hashCode => Object.hash(
        annotationUnderline,
        tagWash,
        highlightWash,
        commentWash,
        commentWashFill,
      );
}

/// [HomericSyntaxPaint.commentWashPainter]'s colour and how much of the
/// line box it covers.
@immutable
final class CommentWashSpec {
  /// A wash of [color] over the middle [fill] of the line box.
  const CommentWashSpec(this.color, {this.fill = 1});

  /// The wash's colour.
  final Color color;

  /// The share of the line box's height it covers, centred.
  final double fill;

  @override
  bool operator ==(Object other) =>
      other is CommentWashSpec && other.color == color && other.fill == fill;

  @override
  int get hashCode => Object.hash(color, fill);
}

/// Whether every offset from [start] to [end] lies inside one of the
/// sorted [hidden] ranges.
bool _allHidden(int start, int end, List<(int, int)> hidden) {
  var at = start;
  for (final (from, to) in hidden) {
    if (at >= end) break;
    if (from > at) return false;
    if (to > at) at = to;
  }
  return at >= end;
}

/// [text] hashed the same way on every run and platform (FNV-1a).
int _stableHash(String text) {
  var h = 0x811c9dc5;
  for (final unit in text.codeUnits) {
    h = ((h ^ unit) * 0x01000193) & 0x7fffffff;
  }
  return h;
}

/// [d] with the folded spans taken out. A style that runs across a fold,
/// such as a heading's, keeps the text either side; a hide or a slot
/// inside one goes.
Iterable<Decoration> _outsideFolded(
  Decoration d,
  List<(int, int)> folded,
) sync* {
  final hits = [
    for (final r in folded)
      if (d.end > r.$1 && d.start < r.$2) r,
  ];
  if (hits.isEmpty) {
    yield d;
    return;
  }
  if (d.kind != DecorationKind.inline) return;
  hits.sort((a, b) => a.$1.compareTo(b.$1));
  var from = d.start;
  for (final (start, end) in hits) {
    if (start > from) {
      yield Decoration.inline(d.blockId, from, start, spec: d.spec);
    }
    if (end > from) from = end;
  }
  if (from < d.end) {
    yield Decoration.inline(d.blockId, from, d.end, spec: d.spec);
  }
}

/// Homeric refuses a paragraph whose hidden ranges overlap, so where two
/// marks claim the same characters (`[[a **b]] c**`) the outer, earlier
/// one wins and the other's hides, slots and styles inside it are dropped.
List<Decoration> _withoutOverlappingHides(List<Decoration> decorations) {
  final replaces =
      decorations.where((d) => d.kind == DecorationKind.replace).toList()
        ..sort(
          (a, b) => a.start != b.start
              ? a.start.compareTo(b.start)
              : b.end.compareTo(a.end),
        );
  final kept = <Decoration>[];
  for (final d in replaces) {
    if (kept.isEmpty || d.start >= kept.last.end) kept.add(d);
  }
  if (kept.length == replaces.length) return decorations;
  final keptSet = kept.toSet();
  return [
    for (final d in decorations)
      if (d.kind == DecorationKind.replace)
        if (keptSet.contains(d)) d else ...const <Decoration>[]
      else if (!kept.any(
        (h) => d.kind == DecorationKind.widget
            ? d.start > h.start && d.start < h.end
            : d.start >= h.start && d.end <= h.end && d.end > d.start,
      ))
        d,
  ];
}

/// Whether [caret] is inside a run of `~[version]` marks from [start] to
/// [end]: past the first `~`, before the last `]`.
bool _insideAlternative(int? caret, int start, int end) =>
    caret != null && caret > start && caret < end;

/// Inline spec over a run of `~[version]` marks being written: the host
/// sets the versions apart from the sentence that reads (quieter ink, say)
/// in its run style resolver. A host that doesn't know it shows them as
/// plain text.
@immutable
final class HomericAlternativeWordsSpec {
  const HomericAlternativeWordsSpec();

  @override
  bool operator ==(Object other) => other is HomericAlternativeWordsSpec;

  @override
  int get hashCode => (HomericAlternativeWordsSpec).hashCode;
}

/// Widget-slot payload for the mark after a sentence with other versions
/// written beside it. The host draws something small (the chosen words
/// stay the ones that read) and can offer the versions from it; [start]
/// is where the marks begin in [blockId]'s text, and [count] how many
/// other versions there are.
@immutable
class HomericAlternativeSpec implements HomericGluedSlot {
  const HomericAlternativeSpec({
    required this.blockId,
    required this.start,
    required this.count,
  });

  final String blockId;
  final int start;
  final int count;

  @override
  bool operator ==(Object other) =>
      other is HomericAlternativeSpec &&
      other.blockId == blockId &&
      other.start == start &&
      other.count == count;

  @override
  int get hashCode => Object.hash(blockId, start, count);
}

/// Widget-slot payload for a footnote marker; the host looks its number up
/// by [key] so markers renumber as footnotes come and go elsewhere.
class HomericFootnoteSpec implements HomericGluedSlot {
  const HomericFootnoteSpec(this.key, {this.definition = false});
  final String key;

  /// The marker that opens a `[^id]: note` line rather than a reference.
  final bool definition;

  @override
  bool operator ==(Object other) =>
      other is HomericFootnoteSpec &&
      other.key == key &&
      other.definition == definition;

  @override
  int get hashCode => Object.hash(key, definition);
}

/// Widget-slot payload for an annotation's note, shown beside its passage.
class HomericAnnotationNoteSpec implements HomericGluedSlot {
  const HomericAnnotationNoteSpec(this.note);
  final String note;

  @override
  bool operator ==(Object other) =>
      other is HomericAnnotationNoteSpec && other.note == note;

  @override
  int get hashCode => note.hashCode;
}

/// Where a sunk initial sits in its paragraph, measured from the laid-out
/// text: the line-two offset gets an indent the letter's width, and
/// [fill] tops up line one so that indent can't ride up onto it.
@immutable
class HomericDropCapLayout {
  const HomericDropCapLayout({
    required this.indent,
    double? indentTwo,
    this.lineTwo,
    this.fill = 0,
  }) : indentTwo = indentTwo ?? indent;

  /// Line one's room for the letter: its width there plus a gap.
  final double indent;

  /// Line two's room, which differs where the letter's shape does.
  final double indentTwo;

  /// Where the second line starts, once the text has been laid out.
  final int? lineTwo;
  final double fill;

  @override
  bool operator ==(Object other) =>
      other is HomericDropCapLayout &&
      other.indent == indent &&
      other.indentTwo == indentTwo &&
      other.lineTwo == lineTwo &&
      other.fill == fill;

  @override
  int get hashCode => Object.hash(indent, indentTwo, lineTwo, fill);
}

/// Widget-slot payload for a `---` divider line.
@immutable
class HomericDividerSpec {
  const HomericDividerSpec();

  @override
  bool operator ==(Object other) => other is HomericDividerSpec;

  @override
  int get hashCode => (HomericDividerSpec).hashCode;
}

/// An empty slot [width] wide: room beside a sunk initial.
///
/// The gap where a sunk initial sits is [spelledAs] that letter, so
/// spelling reads the first word whole.
@immutable
class HomericGapSpec implements HomericSpelledSlot, BlankSlot {
  const HomericGapSpec(this.width, {this.spelledAs});
  final double width;

  @override
  final String? spelledAs;

  @override
  bool operator ==(Object other) =>
      other is HomericGapSpec &&
      other.width == width &&
      other.spelledAs == spelledAs;

  @override
  int get hashCode => Object.hash(width, spelledAs);
}

/// Widget-slot payload for an `(img src|caption)` mark: the picture, shown
/// large when it has its paragraph to itself and small inside a line.
@immutable
class HomericImageSpec {
  const HomericImageSpec({
    required this.blockId,
    required this.start,
    required this.end,
    required this.src,
    this.caption,
    this.alone = false,
  });
  final String blockId;

  /// The mark's source range in its block, so the host can rewrite it.
  final int start;
  final int end;
  final String src;
  final String? caption;
  final bool alone;

  @override
  bool operator ==(Object other) =>
      other is HomericImageSpec &&
      other.blockId == blockId &&
      other.start == start &&
      other.end == end &&
      other.src == src &&
      other.caption == caption &&
      other.alone == alone;

  @override
  int get hashCode => Object.hash(blockId, start, end, src, caption, alone);
}

/// Where the word holding [offset] starts in [text], so a drop cap's
/// line-two slots never split a word: a slot is a break opportunity, and
/// a measure that once found line two mid-word would otherwise keep the
/// break there (`V` / `oted`). Folded marks (`==`, `**`) count as the
/// word's letters. A word that starts before [floor] (one longer than the
/// line, broken by the engine itself) keeps [offset].
int? _wordStart(String text, int? offset, int floor) {
  if (offset == null || offset <= 0 || offset > text.length) return offset;
  var start = offset;
  while (start > floor && text[start - 1].trim().isNotEmpty) {
    start--;
  }
  return start > floor ? start : offset;
}

/// The writing layer ([homericStripMarks] lists the forms). Each form
/// folds its syntax away in live preview; the caret reveals it.
Iterable<Decoration> _layerDecorations(
  HomericSyntax on,
  Block block,
  HomericMarkScan scan, {
  int? caret,
  required bool noteMarkers,
  bool alternativeMarks = true,
  HomericDropCapLayout? dropCap,
}) sync* {
  final id = block.id;
  // A mark folded in two places (its opening and its close) would only
  // reveal the half the caret touches; with the caret in it, it shows all.
  bool editing(RegExpMatch m) =>
      caret != null && caret >= m.start && caret <= m.end;

  // `%% line`: the whole line is comment.
  for (final line in on.comments ? scan.commentLines : const <Never>[]) {
    yield markdownMarkHideReplacement(id, line.start, line.bodyStart);
    if (line.bodyStart < line.end) {
      yield Decoration.inline(
        id,
        line.bodyStart,
        line.end,
        spec: const HomericMarkSpec(HomericMarkKind.commentLine),
      );
    }
  }

  // `^^` opening a paragraph: its first letter as a large initial. Sunk,
  // the letter is drawn beside the text and its source folds away; with
  // the caret on it, it rises above the first line to be edited.
  for (final m in on.dropCaps ? scan.dropCaps : const <Never>[]) {
    final onInitial = caret != null && caret >= m.start && caret <= m.letterEnd;
    if (dropCap != null && !onInitial) {
      yield markdownMarkHideReplacement(id, m.start, m.letterEnd);
      yield Decoration.widget(id, m.start,
          spec: HomericGapSpec(
            dropCap.indent,
            spelledAs: block.text.substring(m.end, m.letterEnd),
          ));
      final lineTwo = _wordStart(block.text, dropCap.lineTwo, m.letterEnd);
      // The layout is measured after each frame, so right after an edit
      // it can name an offset the shortened text no longer has.
      if (lineTwo != null &&
          lineTwo > m.letterEnd &&
          lineTwo < block.text.length) {
        if (dropCap.fill > 0) {
          yield Decoration.widget(id, lineTwo,
              spec: HomericGapSpec(dropCap.fill));
        }
        yield Decoration.widget(
          id,
          lineTwo,
          spec: HomericGapSpec(dropCap.indentTwo),
        );
      }
      continue;
    }
    if (!onInitial) {
      yield markdownMarkHideReplacement(id, m.start, m.end);
    }
    yield Decoration.inline(
      id,
      m.end,
      m.letterEnd,
      spec: const HomericMarkSpec(HomericMarkKind.dropCap),
    );
  }

  // `++aside++` and `~~struck~~`.
  for (final (matches, kind) in [
    if (on.comments) (scan.asides, HomericMarkKind.comment),
    if (on.strike) (scan.strikes, HomericMarkKind.strike),
  ]) {
    for (final m in matches) {
      if (!editing(m)) {
        yield markdownMarkHideReplacement(id, m.start, m.start + 2);
        yield markdownMarkHideReplacement(id, m.end - 2, m.end);
      }
      yield Decoration.inline(
        id,
        m.start + 2,
        m.end - 2,
        spec: HomericMarkSpec(kind),
      );
    }
  }

  // `{{passage}}` / `{{passage|note}}`.
  for (final m in on.annotations ? scan.annotations : const <Never>[]) {
    final passageEnd = m.start + 2 + m.group(1)!.length;
    final open = editing(m);
    if (!open) {
      yield markdownMarkHideReplacement(id, m.start, m.start + 2);
      yield markdownMarkHideReplacement(id, passageEnd, m.end);
    }
    yield Decoration.inline(
      id,
      m.start + 2,
      passageEnd,
      spec: const HomericMarkSpec(HomericMarkKind.annotation),
    );
    if (open && passageEnd < m.end - 2) {
      // The `|note` reads quieter than the passage.
      yield Decoration.inline(
        id,
        passageEnd,
        m.end - 2,
        spec: const HomericMarkSpec(HomericMarkKind.comment),
      );
    }
    final note = m.group(2)?.trim() ?? '';
    if (noteMarkers && !open && note.isNotEmpty) {
      yield Decoration.widget(
        id,
        passageEnd,
        spec: HomericAnnotationNoteSpec(note),
      );
    }
  }

  // `(img src|caption)`: the picture in place of its source, which is
  // edited from the picture itself.
  for (final m in on.images ? scan.images : const <Never>[]) {
    yield markdownMarkHideReplacement(id, m.start, m.end);
    final caption = m.group(2)?.trim();
    yield Decoration.widget(
      id,
      m.start,
      spec: HomericImageSpec(
        blockId: id,
        start: m.start,
        end: m.end,
        src: m.group(1)!,
        caption: caption == null || caption.isEmpty ? null : caption,
        alone: block.text.trim() == m.group(0),
      ),
    );
  }

  // `~[another wording]`: one slot after the sentence for all its other
  // versions. With the caret in one, the run shows as typed, set apart by
  // [HomericAlternativeWordsSpec] for the host to style.
  if (on.alternatives) {
    for (final set in homericAlternativeSets(block.text, scan.alternatives)) {
      if (_insideAlternative(caret, set.start, set.end)) {
        yield Decoration.inline(
          id,
          set.start,
          set.end,
          spec: const HomericAlternativeWordsSpec(),
        );
        continue;
      }
      yield markdownMarkHideReplacement(id, set.start, set.end);
      if (alternativeMarks) {
        yield Decoration.widget(
          id,
          set.start,
          spec: HomericAlternativeSpec(
            blockId: id,
            start: set.start,
            count: set.marks.length,
          ),
        );
      }
    }
  }

  // `[^id]: note` — the footnote's own line.
  for (final d in on.footnotes ? scan.definitions : const <Never>[]) {
    yield markdownMarkHideReplacement(id, d.start, d.noteStart);
    yield Decoration.widget(
      id,
      d.start,
      spec: HomericFootnoteSpec(homericFootnoteRefKey(d.id), definition: true),
    );
    if (d.noteStart < d.end) {
      yield Decoration.inline(
        id,
        d.noteStart,
        d.end,
        spec: const HomericMarkSpec(HomericMarkKind.footnote),
      );
    }
  }

  // `^[note]` and `[^id]` markers.
  for (final m in on.footnotes ? scan.inlineFootnotes : const <Never>[]) {
    yield markdownMarkHideReplacement(id, m.start, m.end);
    yield Decoration.widget(
      id,
      m.start,
      spec: HomericFootnoteSpec(homericInlineFootnoteKey(id, m.start)),
    );
  }
  for (final m in on.footnotes ? scan.references : const <Never>[]) {
    yield markdownMarkHideReplacement(id, m.start, m.end);
    yield Decoration.widget(
      id,
      m.start,
      spec: HomericFootnoteSpec(homericFootnoteRefKey(m.group(1)!)),
    );
  }
}

/// `#tags` written inline, recognised as you type with the same rule that
/// files them as the note's tags.
Iterable<Decoration> _tagMarkDecorations(Block block) sync* {
  final text = block.text;
  // A heading's own `#` is followed by a space, so it never matches.
  for (final m in HomericTags.pattern.allMatches(text)) {
    final start = m.end - m.group(1)!.length - 1;
    yield Decoration.inline(
      block.id,
      start,
      m.end,
      spec: const HomericMarkSpec(HomericMarkKind.tag),
    );
  }
}

/// Whether [caret] is in a paired mark's span `[start, end)`, so both its
/// delimiters show at once: the writer sees where the mark starts and
/// ends, and a caret just inside the opening `**` never looks as if it
/// stood at the line's start. A caret just after the closing delimiter is
/// out of the mark, so a mark folds the moment it is closed and Backspace
/// there takes its last letter ([HomericMarkDeletes]).
bool _showsPair(int? caret, int start, int end) =>
    caret != null && caret >= start && caret < end;

/// ATX headings, blockquotes, `==highlight==`.
Iterable<Decoration> _markdownBlockDecorations(
  Block block, {
  int? caret,
}) sync* {
  final text = block.text;

  final headingMatch = RegExp(r'^(#{1,6}) ').firstMatch(text);
  if (headingMatch != null) {
    final level = headingMatch.group(1)!.length;
    yield markdownMarkHideReplacement(block.id, 0, headingMatch.end);
    if (headingMatch.end < text.length) {
      yield Decoration.inline(
        block.id,
        headingMatch.end,
        text.length,
        spec: HomericMarkSpec(HomericMarkKind.heading, headingLevel: level),
      );
    }
  }

  // `> ` lines: each line of a soft-broken quote carries its own marker.
  for (final line in homericLines(text)) {
    final quote = HomericSyntax.quoteLine.firstMatch(line.text);
    if (quote == null) continue;
    final bodyStart = line.start + quote.end;
    final end = line.start + line.text.length;
    yield markdownLineMarkHideReplacement(block.id, line.start, bodyStart);
    if (bodyStart < end) {
      yield Decoration.inline(
        block.id,
        bodyStart,
        end,
        spec: const HomericMarkSpec(HomericMarkKind.quote),
      );
    }
  }

  for (final m in HomericNoteMarks.highlight.allMatches(text)) {
    if (!_showsPair(caret, m.start, m.end)) {
      yield markdownMarkHideReplacement(block.id, m.start, m.start + 2);
      yield markdownMarkHideReplacement(block.id, m.end - 2, m.end);
    }
    yield Decoration.inline(
      block.id,
      m.start + 2,
      m.end - 2,
      spec: const HomericMarkSpec(HomericMarkKind.highlight),
    );
  }
}

Iterable<Decoration> _attributeMarkDecorations(Block block) sync* {
  var offset = 0;
  for (final run in block.runs) {
    final start = offset;
    final end = offset + run.length;
    offset = end;
    if (run.length == 0) continue;
    final attrs = run.attributes;
    if (attrs['bold'] == true) {
      yield Decoration.inline(
        block.id,
        start,
        end,
        spec: const HomericMarkSpec(HomericMarkKind.bold),
      );
    }
    if (attrs['italic'] == true) {
      yield Decoration.inline(
        block.id,
        start,
        end,
        spec: const HomericMarkSpec(HomericMarkKind.italic),
      );
    }
    if (attrs['code'] == true) {
      yield Decoration.inline(
        block.id,
        start,
        end,
        spec: const HomericMarkSpec(HomericMarkKind.code),
      );
    }
    if (attrs['aside'] == true) {
      yield Decoration.inline(
        block.id,
        start,
        end,
        spec: const HomericMarkSpec(HomericMarkKind.comment),
      );
    }
    if (attrs['annotation'] == true) {
      yield Decoration.inline(
        block.id,
        start,
        end,
        spec: const HomericMarkSpec(HomericMarkKind.annotation),
      );
    }
    final href = attrs['href'] ?? attrs['link'];
    if (href is String && href.isNotEmpty) {
      yield Decoration.inline(
        block.id,
        start,
        end,
        spec: HomericMarkSpec(HomericMarkKind.link, href: href),
      );
    }
  }
}

/// `**bold**`, `*italic*`, `` `code` `` — hide delimiters + style content.
Iterable<Decoration> _markdownMarkDecorations(Block block, {int? caret}) sync* {
  final text = block.text;
  // Bold **...**
  for (final m in HomericNoteMarks.bold.allMatches(text)) {
    if (!_showsPair(caret, m.start, m.end)) {
      yield markdownMarkHideReplacement(block.id, m.start, m.start + 2);
      yield markdownMarkHideReplacement(block.id, m.end - 2, m.end);
    }
    yield Decoration.inline(
      block.id,
      m.start + 2,
      m.end - 2,
      spec: const HomericMarkSpec(HomericMarkKind.bold),
    );
  }
  // Italic *...* (not part of **)
  for (final m in HomericNoteMarks.italic.allMatches(text)) {
    if (!_showsPair(caret, m.start, m.end)) {
      yield markdownMarkHideReplacement(block.id, m.start, m.start + 1);
      yield markdownMarkHideReplacement(block.id, m.end - 1, m.end);
    }
    yield Decoration.inline(
      block.id,
      m.start + 1,
      m.end - 1,
      spec: const HomericMarkSpec(HomericMarkKind.italic),
    );
  }
  // Code `...`
  for (final m in HomericNoteMarks.code.allMatches(text)) {
    if (!_showsPair(caret, m.start, m.end)) {
      yield markdownMarkHideReplacement(block.id, m.start, m.start + 1);
      yield markdownMarkHideReplacement(block.id, m.end - 1, m.end);
    }
    yield Decoration.inline(
      block.id,
      m.start + 1,
      m.end - 1,
      spec: const HomericMarkSpec(HomericMarkKind.code),
    );
  }
}

/// `\*` reads as a plain star: the backslash folds away like a mark,
/// and shows while the caret is beside it. Strike alone folds `\~`.
Iterable<Decoration> _markEscapeDecorations(
  Block block, {
  int? caret,
  required bool markdown,
  required bool strike,
}) sync* {
  final escapes = homericMarkEscapes(
    block.text,
    markdown: markdown,
    strike: strike,
  );
  for (final at in escapes) {
    if (_showsPair(caret, at, at + 2)) continue;
    yield markdownMarkHideReplacement(block.id, at, at + 1);
  }
}

Iterable<Decoration> _listMarkDecorations(
  Block block, {
  required bool glyphs,
  HomericListHang? hang,
  int? caret,
}) sync* {
  if (hang != null) {
    // The marker is drawn in the gutter beside the line.
    yield hang.hide;
    return;
  }
  final match = HomericMarkdownListPrefix.match(block.text);
  if (match == null) return;
  // Hung lines: a marker holding the caret shows exactly as typed.
  if (caret != null && caret < match.prefixEnd) return;
  final mark = glyphs ? _listGlyph(block.text, match) : match.visibleMark;
  // The marker shows as a bullet or number; the space after it stays.
  yield Decoration.replace(
    block.id,
    match.markerStart,
    match.markerEnd,
    replacementLength: mark.length,
    spec: _ListMarkSpec(mark),
  );
}

/// The marker of a list line nested [HomericMarkdownListMatch.indentLength]
/// deep: a tab or two spaces per level.
String _listGlyph(String text, HomericMarkdownListMatch match) {
  final depth = HomericListHang.depthOf(text.substring(0, match.indentLength));
  return switch (match.kind) {
    HomericMarkdownListKind.bullet => HomericListGlyphs.bullet(depth),
    HomericMarkdownListKind.ordered =>
      '${HomericListGlyphs.number(int.tryParse(match.orderedDigits) ?? 1, depth)}.',
  };
}

class _ListMarkSpec implements ReplacementContent, HomericHeldUnderSelection {
  const _ListMarkSpec(this.mark);
  final String mark;
  @override
  String get text => mark;
}

Iterable<Decoration> _linkMarkDecorations(Block block) sync* {
  for (final m in HomericMarkdownLink.allMatches(block.text)) {
    // Hide `[` `](url)` chrome; style label as link.
    yield markdownMarkHideReplacement(block.id, m.start, m.start + 1);
    yield markdownMarkHideReplacement(block.id, m.labelEnd, m.end);
    yield Decoration.inline(
      block.id,
      m.start + 1,
      m.labelEnd,
      spec: HomericMarkSpec(HomericMarkKind.link, href: m.url),
    );
  }
}

/// Widget-slot payload for a to-do line's box: where its marker sits in
/// the block, so the host can tick it, and whether it is ticked.
class HomericChecklistSpec {
  const HomericChecklistSpec({
    required this.blockId,
    required this.markerStart,
    required this.markerEnd,
    required this.done,
  });
  final String blockId;

  /// The marker (`[ ]`, `- [x]`, `☐`), without the space after it.
  final int markerStart;
  final int markerEnd;
  final bool done;

  @override
  bool operator ==(Object other) =>
      other is HomericChecklistSpec &&
      other.blockId == blockId &&
      other.markerStart == markerStart &&
      other.markerEnd == markerEnd &&
      other.done == done;

  @override
  int get hashCode => Object.hash(blockId, markerStart, markerEnd, done);
}

/// `[ ] task` / `- [x] done` / `☐ task` lines: the marker becomes a box
/// that ticks on click, and a done line reads struck through. With the
/// caret on the marker it shows as typed, so it can be edited. A [hung]
/// first line's box is drawn in the gutter, and its marker folded with the
/// hang, so only its strike is left here.
Iterable<Decoration> _checklistDecorations(
  Block block, {
  int? caret,
  bool hung = false,
}) sync* {
  final text = block.text;
  var lineStart = 0;
  for (final (index, line) in text.split('\n').indexed) {
    final m = HomericChecklists.line.firstMatch(line);
    if (m != null) {
      final body = m.group(3) ?? '';
      final bodyStart = lineStart + line.length - body.length;
      final markerStart = lineStart + line.length - line.trimLeft().length;
      final markerEnd = text.lastIndexOf(RegExp(r'\S'), bodyStart - 1) + 1;
      final editing = caret != null && caret >= lineStart && caret < bodyStart;
      final done = HomericChecklists.isDone(line, m);
      if (!editing && markerEnd > markerStart && !(hung && index == 0)) {
        // The box opens the hidden marker rather than following it: the
        // two fold into one span, so the caret at the start of the words
        // draws after the box, where typed text goes. A slot right after
        // a hidden span would catch that caret on its near side.
        yield Decoration.widget(
          block.id,
          markerStart,
          spec: HomericChecklistSpec(
            blockId: block.id,
            markerStart: markerStart,
            markerEnd: markerEnd,
            done: done,
          ),
        );
        yield markdownLineMarkHideReplacement(block.id, markerStart, bodyStart);
      }
      if (done && body.isNotEmpty) {
        yield Decoration.inline(
          block.id,
          bodyStart,
          bodyStart + body.length,
          spec: const HomericMarkSpec(HomericMarkKind.strike),
        );
      }
    }
    lineStart += line.length + 1;
  }
}

/// Widget-slot payload for a `[[note link]]`: the host paints a preview
/// card of the linked note in `slotBuilder`.
class HomericWikiLinkSpec {
  const HomericWikiLinkSpec(this.target, {this.label});
  final String target;
  final String? label;

  @override
  bool operator ==(Object other) =>
      other is HomericWikiLinkSpec &&
      other.target == target &&
      other.label == label;

  @override
  int get hashCode => Object.hash(target, label);
}

/// `[[Note]]` / `[[Note|label]]` — hide the source, show a slot for the
/// host's link. With [wordsOnly], a labelled link's target and brackets stay
/// hidden while the caret is in its words, but for the link at [openAt].
Iterable<Decoration> _wikiLinkMarkDecorations(
  Block block, {
  int? caret,
  bool wordsOnly = false,
  int? openAt,
}) sync* {
  final text = block.text;
  for (final m in HomericWikiLinks.allMatches(text)) {
    final hasLabel = m.hasLabel;
    final sealed = wordsOnly && hasLabel && m.start != openAt;
    final hide =
        sealed ? markdownSealedHideReplacement : markdownMarkHideReplacement;
    // Right after it counts too, so the caret can step back into it.
    if (caret != null && caret > m.start && caret <= m.end) {
      // Being edited: the source shows, the target quieter than the words.
      if (sealed) {
        yield hide(block.id, m.start, m.labelStart);
        yield hide(block.id, m.labelEnd, m.end);
      } else if (hasLabel) {
        yield Decoration.inline(
          block.id,
          m.start + 2,
          m.labelStart,
          spec: const HomericMarkSpec(HomericMarkKind.comment),
        );
      }
      yield Decoration.inline(
        block.id,
        m.labelStart,
        m.labelEnd,
        spec: const HomericMarkSpec(HomericMarkKind.link),
      );
      continue;
    }
    yield hide(block.id, m.start, m.labelStart);
    yield markdownMarkHideReplacement(block.id, m.labelStart, m.labelEnd);
    yield hide(block.id, m.labelEnd, m.end);
    yield Decoration.widget(
      block.id,
      m.labelStart,
      spec: HomericWikiLinkSpec(
        m.target,
        label: hasLabel ? text.substring(m.labelStart, m.labelEnd) : null,
      ),
    );
  }
}
