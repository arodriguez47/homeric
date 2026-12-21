# DESIGN.md — the writing

Homeric decides how words behave and how the marks drawn over them look.
Everything else on screen belongs to the app: each app keeps its own design
system in its own repository, and only there.

- tayar: [`arodriguez47/sprintnotes` DESIGN.md](https://github.com/arodriguez47/sprintnotes/blob/main/DESIGN.md)
- Histos: [`arodriguez47/nexus` DESIGN.md](https://github.com/arodriguez47/nexus/blob/main/DESIGN.md)

This file has no tokens and generates nothing. It is the line between the
two, so a change lands in the right repository the first time.

## What Homeric decides

These are the same in every app. Change them here, then re-pin each app.

- **Marker highlights** (`writing/marker_stroke.dart`): one felt-marker
  stroke per line, a little wider than the words, wavering edges, chisel
  ends. The shape comes from a seed and the distance along the stroke,
  never from position or the clock, so it holds still while the page
  scrolls. Drawn with `PaintLayerFit.inkLine`, the glyphs' ink box.
- **Washes** (`render/paint_layers.dart`, `SolidWashSpec`): a wash stays
  inside the line's box and never reaches under the next line. An ink-only
  wash tints the glyphs, not the ground, so paper grain shows through.
- **Text selection** (`render/paragraph_geometry.dart`): a word ends at
  its last letter. A selected space keeps its own width. Wrapped lines meet
  vertically, and a selected blank paragraph marks one space. A superscript
  stays visible when selected and takes one arrow press to cross.
- **Focus dimming** (`writing/focus_dim.dart`): section, paragraph, line or
  sentence stays bright; the rest fades as a paint-only wash. The words
  never move when dimming turns on or off.
- **Hyphenation** (`writing/hyphenation.dart`): a word too wide for its line
  breaks at a syllable with a drawn hyphen, never on whatever letter fills
  the line. View only; the stored words never change. English and German
  patterns are built in.
- **List lines** (`writing/list_hang.dart`): the marker hangs in a gutter
  and wrapped lines start under the first line's words, not under the
  bullet.
- **Marks while writing** (`writing/syntax_decorations.dart`): hidden bold
  and italic marks show while the caret is in the word; `==highlight==`,
  `[[links]]` and the rest of the shared syntax read the same in both apps.
  A host using visible-text navigation keeps folded delimiters closed
  during arrow travel and selection. Explicitly opened source stays
  editable. Deleting toward a folded footnote first selects its marker.
- **OpenType features** (`writing/typography.dart`, `HomericTypography`):
  which ligatures, figures and kerning a writing surface asks for.
- **Measure** (`writing/writing_width.dart`): Narrow 520, Standard 640,
  Wide 800, Full window. The app keeps the choice.

## What each app passes in

Homeric takes these as arguments and has no opinion on them. They live in
the app's DESIGN.md.

- **Faces and sizes**: body and heading `TextStyle`s, the type scale, line
  height.
- **Inks**: text colour, the highlight ink (`MarkerStrokeSpec.color`), the
  dim level, link ink. Contrast rules (3:1, 4.5:1) are the app's to test.
- **Block rhythm**: space between paragraphs, list items and headings. tayar
  sets it in its own block padding; Homeric lays out what it is given.
- **Which features are on**: the app picks its `HomericWritingKit`
  features, and hooks such as which block counts as a heading.
- **Everything around the words**: toolbars, menus, sheets, top bars,
  icons, toasts, buttons.

## Where a change goes

- It changes how a mark, a wash, a hyphen or a list line looks in every
  app: here, with a learning mirrored to Nexus per AGENTS.md.
- It changes a colour, a size, a font or spacing in one app: that app's
  DESIGN.md, never a default here.
- Not sure: if both apps would want it identical, it belongs here.
