/// Decoration paint layers (U5) — range-driven underlay/overlay painting
/// resolved through U4's [ParagraphGeometry] in the same `paint()` call as
/// the text.
///
/// A [PaintLayer] is `(doc range, opaque paint spec, band)`; [PaintBand]
/// pins the paint order the plan requires (R3): every underlay paints
/// before the paragraph's glyphs and placeholder children, every overlay
/// paints after. [paintLayerBand] — called twice by
/// [RenderHomericParagraph.paint], once per band, with a freshly
/// constructed [ParagraphGeometry] — is what wires that ordering in: it
/// resolves rects **now**, against the live layout, never a rect cached
/// from a prior frame or build (super_text_layout's "same-frame decoration"
/// lesson the plan cites — in-`RenderBox` layers get this for free by
/// construction, no separate compositing pass to lag behind).
///
/// Spec interpretation is a callback contract, not a closed hierarchy
/// ([LayerPainter]), so consumer-specific payloads — Nexus's animated
/// focus-dim amount, a resolved mention color, an annotation's
/// wash-or-underline choice — all fit as [PaintLayer.spec] values without
/// this file knowing about any of them. Two reference painters
/// ([solidWashPainter], [underlinePainter]) cover the common cases and
/// back the playground (U7).
///
/// Changing [RenderHomericParagraph.paintLayers] is paint-only by
/// construction: the setter compares the new list by value (see
/// [PaintLayer]'s equality) and, on a real change, calls only
/// `markNeedsPaint()` — never `markNeedsLayout()` (no `ui.Paragraph`
/// rebuild is even needed; layers paint on the canvas around the existing
/// paragraph) and never `markNeedsSemanticsUpdate()` (a decoration's paint
/// spec, however it animates, is not accessibility content — R9's
/// "paint-only changes never reshape" extended to the U5 band, verified
/// against U6's semantics dirty-tracking in `paint_layers_test.dart`).
library;

import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';

import 'paragraph_geometry.dart';

/// Which side of the paragraph's glyphs (and placeholder children) a
/// [PaintLayer] paints on. The ordering is pinned, not a per-layer choice:
/// every [underlay] layer paints before the text and every [overlay]
/// layer paints after, regardless of layer registration order.
enum PaintBand {
  /// Painted before the paragraph's glyphs and placeholder children —
  /// e.g. a focus-dim scrim, a mention background, an annotation wash.
  underlay,

  /// Painted after the paragraph's glyphs and placeholder children —
  /// e.g. an underline, an annotation mark riding above the text.
  overlay,
}

/// How a [PaintLayer]'s range turns into the rects its painter draws.
enum PaintLayerFit {
  /// Hugs the glyphs on each line ([ParagraphGeometry.inkRectsForRange]):
  /// an underline or wash over a wrapped range stops at the last word of
  /// each line, never at the column edge. The default.
  ink,

  /// The selection shape ([ParagraphGeometry.rectsForRange]): each wrapped
  /// line runs on to the widest line's edge, so a selection reads as one
  /// gapless block.
  line,

  /// Like [ink], but one rect per visual line: the fragments a line breaks
  /// into (a bold word, a bidi run, a slot) are joined, so a painter that
  /// draws a shape with ends, such as a marker stroke, draws it once.
  inkLine,
}

/// Interprets one [PaintLayer]'s opaque [PaintLayer.spec] against a single
/// resolved fragment [rect], drawing on [canvas].
///
/// Called once per fragment rect a layer's document range resolves to
/// (U4's fragment-correct boxes — a range spanning a slot or a bidi
/// boundary never gets one merged rect). [rect] is already in the
/// caller's paint coordinate space (the paragraph's [Offset] origin has
/// been applied).
typedef LayerPainter = void Function(Canvas canvas, Rect rect, Object? spec);

/// One decoration paint layer: a document [range] resolved through U4's
/// [ParagraphGeometry], an opaque [spec] interpreted by [painter], and
/// which [band] it paints in.
///
/// A collapsed [range], or one whose visible content is empty (e.g. it
/// falls entirely inside a hidden delimiter run), resolves to zero rects
/// and paints nothing — a no-op, never an error (see [paintLayerBand]).
///
/// Value-equal on [range], [band], [spec], and [painter] (by identity,
/// like [PaintOnlyStyler] elsewhere in this library) — the equality
/// [RenderHomericParagraph.paintLayers]'s setter uses to detect a real
/// change versus an equivalent re-derivation.
@immutable
final class PaintLayer {
  /// Creates a paint layer over [range], drawn by [painter] in [band],
  /// with the opaque [spec] payload [painter] interprets.
  const PaintLayer({
    required this.range,
    required this.band,
    required this.painter,
    this.spec,
    this.fit = PaintLayerFit.ink,
  });

  /// The document range this layer paints over.
  final DocRange range;

  /// Which paint band this layer belongs to.
  final PaintBand band;

  /// Interprets [spec] against each resolved fragment rect.
  final LayerPainter painter;

  /// The opaque payload [painter] interprets — a color, an animated
  /// amount, a richer value object. This file never inspects it.
  ///
  /// Compared by **value** (`==`), deliberately unlike [Decoration.spec]'s
  /// and [BlockParagraphSpec]'s identity-equality convention elsewhere in
  /// this library: a widget rebuild that constructs a fresh-but-equal spec
  /// (e.g. a new `SolidWashSpec` with the same color) should not read as a
  /// changed layer and force an unnecessary repaint.
  final Object? spec;

  /// Whether [range] resolves to rects that hug its glyphs or to the
  /// selection shape.
  final PaintLayerFit fit;

  @override
  bool operator ==(Object other) =>
      other is PaintLayer &&
      other.range == range &&
      other.band == band &&
      identical(other.painter, painter) &&
      other.spec == spec &&
      other.fit == fit;

  @override
  int get hashCode =>
      Object.hash(range, band, identityHashCode(painter), spec, fit);

  @override
  String toString() => 'PaintLayer(${band.name}, $range'
      '${fit == PaintLayerFit.ink ? '' : ', fit: ${fit.name}'}'
      '${spec == null ? '' : ', spec: $spec'})';
}

/// Paints every layer in [layers] whose [PaintLayer.band] is [band],
/// resolving each one's rects through [geometry] right now.
///
/// [geometry] must be constructed fresh by the caller for this paint —
/// never held across frames or builds — so every rect reflects the
/// paragraph's current layout generation (R9). Each layer's document
/// range becomes zero or more fragment rects via
/// [ParagraphGeometry.inkRectsForRange], or [ParagraphGeometry.rectsForRange]
/// for a [PaintLayerFit.line] layer (bidi runs and slot placeholders
/// never merge into a neighboring fragment: a range spanning a slot
/// paints the surrounding text fragments correctly without ever washing
/// the slot itself unless the range explicitly includes it), each shifted
/// by [origin] into the caller's paint coordinates and handed to the
/// layer's [PaintLayer.painter] with its [PaintLayer.spec].
///
/// A layer whose range is collapsed, or whose visible content is empty
/// (e.g. entirely inside a hidden delimiter run), contributes no rects
/// and is silently skipped.
void paintLayerBand(
  Canvas canvas,
  Offset origin,
  ParagraphGeometry geometry,
  List<PaintLayer> layers,
  PaintBand band,
) {
  for (final layer in layers) {
    if (layer.band != band || layer.range.isCollapsed) {
      continue;
    }
    final boxes = switch (layer.fit) {
      PaintLayerFit.ink => geometry.inkRectsForRange(layer.range).value,
      PaintLayerFit.line => geometry.rectsForRange(layer.range).value,
      PaintLayerFit.inkLine =>
        joinLineBoxes(geometry.inkRectsForRange(layer.range).value),
    };
    for (final box in boxes) {
      layer.painter(canvas, box.toRect().shift(origin), layer.spec);
    }
  }
}

/// [boxes] with each run of touching boxes on one visual line joined into
/// one box spanning them. Two boxes share a line when each one's vertical
/// middle lies inside the other; they touch when no more than a pixel lies
/// between them. Boxes with other text between them (a bidi run reordered
/// into the middle of a range) stay apart.
@visibleForTesting
List<TextBox> joinLineBoxes(List<TextBox> boxes) {
  if (boxes.length < 2) return boxes;
  final joined = <TextBox>[];
  for (final box in boxes) {
    var current = box;
    // Joining can make a box touch one joined earlier: keep folding.
    for (var i = joined.length - 1; i >= 0; i--) {
      final other = joined[i];
      if (!_sameLine(other, current) || !_touch(other, current)) continue;
      current = TextBox.fromLTRBD(
        math.min(other.left, current.left),
        math.min(other.top, current.top),
        math.max(other.right, current.right),
        math.max(other.bottom, current.bottom),
        other.direction,
      );
      joined.removeAt(i);
    }
    joined.add(current);
  }
  return joined;
}

bool _sameLine(TextBox a, TextBox b) {
  final aMid = (a.top + a.bottom) / 2;
  final bMid = (b.top + b.bottom) / 2;
  return aMid > b.top && aMid < b.bottom && bMid > a.top && bMid < a.bottom;
}

bool _touch(TextBox a, TextBox b) =>
    a.left <= b.right + 1 && b.left <= a.right + 1;

// --- Reference painters --------------------------------------------------

/// Reference spec for [solidWashPainter]: fill the rect with [color].
@immutable
final class SolidWashSpec {
  /// Creates a wash spec painting solid [color].
  const SolidWashSpec(this.color, {this.inkOnly = false, this.reach = 0});

  /// The fill color. Callers that animate a dim amount fold it into this
  /// color (e.g. `baseColor.withOpacity(amount)`) — the spec itself is
  /// just the color to paint this frame.
  final Color color;

  /// Whether the wash lands on the glyphs alone, leaving the ground
  /// between and around them untouched.
  ///
  /// A wash in an overlay band that fades words toward the page colour
  /// (focus dimming) needs this: drawn as a plain fill it also covers the
  /// ground around the letters, and on a page that isn't one flat colour
  /// (paper grain, a gradient) that fill shows as a box behind each line.
  /// The paragraph draws its glyphs into their own layer and the wash is
  /// composited onto them ([BlendMode.srcATop]).
  final bool inkOnly;

  /// How far below its fragment the wash reaches. The paragraph sets it
  /// ([kInkWashUnderReach]) for the pass that fades the marks drawn under
  /// the words, which run in a layer of their own so the reach never
  /// touches the next line's glyphs.
  final double reach;

  /// This spec with [reach] set.
  SolidWashSpec withReach(double reach) =>
      SolidWashSpec(color, inkOnly: inkOnly, reach: reach);

  @override
  bool operator ==(Object other) =>
      other is SolidWashSpec &&
      other.color == color &&
      other.inkOnly == inkOnly &&
      other.reach == reach;

  @override
  int get hashCode => Object.hash(color, inkOnly, reach);

  @override
  String toString() => 'SolidWashSpec($color'
      '${inkOnly ? ', inkOnly' : ''}${reach != 0 ? ', reach: $reach' : ''})';
}

/// How far below its fragment an [SolidWashSpec.inkOnly] wash reaches
/// when it fades the overlay marks under its words: room for a reference
/// underline's gap and stroke (and a heavier one).
const double kInkWashUnderReach = 4.0;

/// Whether any of [layers] is an [SolidWashSpec.inkOnly] wash: the
/// paragraph then draws its glyphs into a layer of their own, so the wash
/// composites onto them alone.
bool needsInkLayer(Iterable<PaintLayer> layers) => layers.any(
      (layer) => layer.spec is SolidWashSpec &&
          (layer.spec! as SolidWashSpec).inkOnly,
    );

/// A reference [LayerPainter]: fills [rect] with [SolidWashSpec.color] —
/// the background-wash case (focus dim, mention highlight, annotation
/// wash all fit this shape; only the color, possibly animated frame to
/// frame, differs). [spec] must be a [SolidWashSpec].
///
/// [SolidWashSpec.reach] extends the fill below the fragment.
void solidWashPainter(Canvas canvas, Rect rect, Object? spec) {
  final wash = spec! as SolidWashSpec;
  canvas.drawRect(
    wash.reach == 0
        ? rect
        : Rect.fromLTRB(
            rect.left, rect.top, rect.right, rect.bottom + wash.reach),
    Paint()
      ..color = wash.color
      ..blendMode = wash.inkOnly ? BlendMode.srcATop : BlendMode.srcOver,
  );
}

/// Reference spec for [underlinePainter]: a line of [color], [thickness]
/// thick, [gap] below the fragment's bottom edge.
@immutable
final class UnderlineSpec {
  /// Creates an underline spec.
  const UnderlineSpec(this.color, {this.thickness = 1.0, this.gap = 1.0});

  /// The line color.
  final Color color;

  /// The stroke width.
  final double thickness;

  /// Vertical offset below the fragment rect's bottom edge.
  final double gap;

  @override
  bool operator ==(Object other) =>
      other is UnderlineSpec &&
      other.color == color &&
      other.thickness == thickness &&
      other.gap == gap;

  @override
  int get hashCode => Object.hash(color, thickness, gap);

  @override
  String toString() =>
      'UnderlineSpec($color, thickness: $thickness, gap: $gap)';
}

/// A reference [LayerPainter]: draws a horizontal line spanning [rect]'s
/// width, [UnderlineSpec.gap] below its bottom edge — the annotation-
/// underline case. [spec] must be an [UnderlineSpec].
void underlinePainter(Canvas canvas, Rect rect, Object? spec) {
  final underline = spec! as UnderlineSpec;
  final y = rect.bottom + underline.gap;
  canvas.drawLine(
    Offset(rect.left, y),
    Offset(rect.right, y),
    Paint()
      ..color = underline.color
      ..strokeWidth = underline.thickness,
  );
}
