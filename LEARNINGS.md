# Learnings

## editor-architect — 2026-09-16 — Typewriter focus scrolls from global caret geometry

**What:** Homeric's opt-in `typewriterFocus` centers the collapsed caret line
when the available scroll extent allows it. Near document edges, clamping can
leave the caret outside the middle third. Block-level `Scrollable.ensureVisible`
centers the block row, so it is not the typewriter scroll source of truth.
Homeric uses global caret geometry, reschedules on capability, controller,
scroll-controller, padding, or layout-revision changes, and waits for scroll idle.

**Current limitation:** A height-only viewport resize with unchanged selection
and content revision does not itself reschedule typewriter focus. The caret can
remain at its old screen position until another scheduling trigger occurs;
viewport-resize support is not established by this learning.

**Rule going forward:** Prefer Homeric's global caret geometry over a second
host scroll owner. Preserve the existing force-scheduling triggers, and require
an explicit resize trigger plus regression coverage before claiming viewport
resize support. Mirror selection-geometry and editor-architecture learnings in
Homeric and Nexus in the same change.

## editor-architect — 2026-09-16 — Profile traces must not Finder-walk reorderable slivers

Walking `find.byType(...).evaluate()` on every scroll step of a HOM-6 profile
trace walks the `SliverReorderableList` element tree while rows recycle. That
can stall the harness (hit-test finder diagnostic) and leave the driver
attached on repeat runs. Expose O(1) mounted-row bookkeeping on editable
document state and read it through a `GlobalKey` instead. Keep stage-labeled
timeouts, and on timeout cancel the in-flight trace and await settlement
before unmounting so `jumpTo` / mounted-row reads cannot hit disposed state.

## editor-architect — 2026-09-16 — Italic live-preview reuses the mark-agnostic hide path

**What:** Journal live-preview for `*italic*` / `_italic_` is the same host
contract as bold, links, lists, and inline code: keep literal source, emit
`markdownMarkHideReplacement` on the delimiters and an inline style decoration
on the inner range via live `deriveDecorations`, and paint italic through a
`paintStyler` side channel while `resolveStyle` stays layout-only.
`ParagraphSource.build` folds any zero-length markdown hide regardless of
delimiter width; selection reveal uses half-open `_touches` so a trailing-space
caret after leave does not re-reveal (HOM-35 class). HOM-38's tests pin this
without library changes.

**Why it mattered:** Treating italic as a special case would invent a second
emphasis path. The library already hides and paints; the remaining work is host
wiring (bold-safe `*`/`_` regex and `'italic'` → `FontStyle.italic` in the paint
map), not a new Homeric mark engine.

**Rule going forward:** Prove new markdown marks against the existing
hide/reveal/paint contract before adding library surface. Mirror editor-
architecture learnings in Homeric and Nexus in the same change.

## editor-architect — 2026-09-09 — Selection deletion need not join privacy boundaries

An ordinary-to-private selection must not join the surviving private suffix
into public prose, but rejecting the entire deletion is not the only safe
choice. Trim the selected endpoint text separately and remove fully selected
middle blocks in one transaction, preserving endpoint ownership and metadata.
Test real upward mouse drags, both Delete keys, partial and complete endpoints,
and exact one-step Undo/Redo; downward-only coverage misses this boundary.

## editor-architect — 2026-09-08 — Browser vertical keys need document routing

Browser default shortcuts delegate plain Up/Down to a paragraph-local native
field, bypassing the document movement action. Bind document-hosted vertical
keys explicitly to the existing guarded intent; preserve modified chords and
standalone paragraph behavior. Run physical-key navigation tests in Chrome,
not only native widget tests, and retain Shift-selection anchor assertions.
Use canonical const shortcut activators so consumer bindings can override the
same keys. An ignored consumer command must preserve the fallback action's
enabled state and key disposition, especially during text composition.

## editor-layout — 2026-09-08 — Grabber geometry is not hit-target geometry

Keep the reorder hit target at 44px without centering its dots at 22px for
every consumer. Journal first-line height and top padding differ by block and
text scale. Share the paragraph's style/spacing calculation with the grabber
center resolver; wrapped blocks stay aligned to their first line. Move the
target down for centers beyond 22px so enlarged heading grabbers remain inside
their hit area. Geometry tests compare against the rendered first caret line,
not the resolver's own formula. Optical alignment still needs a real-font check.
Resolver changes must invalidate off-screen row heights as well as mounted
measurements. Use stable consumer callbacks and the existing layout revision
for captured font/scale changes, so ordinary rebuilds retain useful heights.

## editor-architect — 2026-09-08 — First-comment deletion needs a public survivor

Test private-comment deletion with the comment at document index zero, not only
after an ordinary paragraph. Generic range replacement retains the first block,
which leaves an empty private wrapper when its visible text is fully selected.
For a complete initial private group selected into public prose, retain the
public endpoint and remove selected preceding blocks atomically. Preserve its
unselected suffix and attributes; never migrate deleted private sidecars into
public prose. Assert exact wire types and one-step Undo/Redo, not only empty text.
Physical browser shortcuts need separate coverage from direct history calls.

## editor-architect — 2026-09-08 — Native text fields cannot delete document boundaries

Flutter's browser text-input shortcuts delegate deletion to a native field that
contains only the active paragraph. Backspace on an empty paragraph emits no
delta, so document-level unwrapping and joining never run. Explicit document-host
Backspace/Delete bindings must use the existing composition/read-only-gated
controller actions, including pending-row handling. Desktop widget tests alone
miss this: run the regression under `flutter test --platform chrome`.

Reflection: the focused keyboard change retains canonical ownership and undo;
Histos additionally permits discarding fully consumed private wrappers, never
moving surviving private suffixes. Ordinary-survivor normalization must apply
only to selections ending in ordinary text. Test preceding ordinary paragraphs,
legacy blocks without saved IDs, and unselected children in the final wrapper.
Independent review found no blocking issue; real AppKit one-key/one-edit
validation remains required before release. Two unrelated browser arrow-key
tests also fail with the keyboard fix disabled; do not call that suite green.

Editor-layer learnings, mirrored with Nexus per the compounding rule in [`AGENTS.md`](AGENTS.md): a learning about text layout, offset mapping, selection geometry, or editor architecture is written to **both** repos in the same change.

## editor-architect — 2026-08-25 — Pending-row hosts must keep boundary Backspace live

**What:** After Enter, Homeric retargets the platform connection to a pending-row
delegate and advances `activeBlockId` before the trailing row mounts. Enter stays
live through `acceptsPendingRowStructuralKey`, but `DeleteCharacterIntent` was
gated only on the mounted active block. Hardware Backspace on the still-focused
leading row therefore became a no-op at the start of the new block (HOM-27).

**Why it mattered:** The common "Enter then immediately Backspace" undo gesture
failed during the settlement window. Controller `deleteBackward()` already joined
correctly; the miss was command enablement and the pending-row delegate, not the
join transaction.

**Rule going forward:** Any structural key that remains valid while a trailing
row is not yet mounted must share Enter's pending-row enablement path: keep the
still-focused leading row's Actions live via `acceptsPendingRowStructuralKey`,
and teach `_PendingRowCommandDelegate` the same intents for selector/IME routing.
Do not wait for the new row host before boundary Backspace/Delete can join.

## docs — 2026-08-22 — Caret ownership needs one release-evidence gate

**What:** Review of the mirrored NEX-143 guidance exposed a gap between fresh
geometry evidence and shipped-artifact evidence. A generation-valid local query
and a passing stock renderer still cannot assign ownership if the final release
artifact, public lifecycle state, or served preview provenance is unproved.

**Why it mattered:** Release compilation can change lifecycle behavior before
the consumer ever paints. Assigning ownership earlier can misclassify a
release-only consumer failure as a Homeric geometry defect; editing the older
learning in place would also erase how the evidence contract evolved.

**Rule going forward:** Preserve dated learnings and append refinements. Before
assigning a caret defect, build and execute the final release artifact on the
target; capture public lifecycle readiness and runtime errors; construct fresh
`ParagraphGeometry` at each query; use a valid document-coordinate `DocOffset`;
verify source and layout generations against the current render witness and
prove an intentionally stale query fails closed; then compare transformed final
pixels with a stock renderer under identical constraints, text scale, style,
clipping, focus, and blink conditions. Only after every gate passes does invalid
geometry belong to Homeric or valid geometry with absent pixels belong to the
consumer. Preview evidence must also verify its recorded commit and remote bundle
hash against the final-release bundle actually served. Otherwise ownership
remains unresolved.

## editor-architect — 2026-08-21 — IME geometry is an attachment capability

**What:** Candidate-window and caret geometry was guarded by document identity
and layout generation but not by the exact platform-input host. A post-frame
callback from a recycled prior block, or from a replaced host for the same
block, could therefore overwrite the current input connection's caret and
composing rectangles. The input session now issues an opaque geometry lease
only to an identified attachment owner and rotates or revokes it on block
retarget, host replacement, structural survivor changes, blur, connection
loss, and disposal.

**Why it mattered:** The document can remain byte-identical while focus and the
platform input owner move. Document revision is therefore too weak for IME
geometry: stale coordinates can misplace autocorrection or candidate UI without
mutating content, making ordinary controller tests look green. Virtualization
and post-frame publication make this race routine rather than theoretical.

**Rule going forward:** Treat platform caret, composing, candidate, magnifier,
and toolbar geometry as revocable attachment capabilities. Capture the opaque
owner lease with the measured geometry, validate it again at publication, and
fail closed when no owner exists. Pair that lease with document identity and
monotonic layout generation; none is a substitute for the others.

## editor-architect — 2026-08-20 — Capture a commit before awaiting its normalization

**What:** A consumer session facade may need two distinct post-mutation
boundaries: a synchronous lossless capture for durability and one settled event
after compatibility normalization. Nexus's temporary AppFlowy host stages a
detached canonical snapshot into its existing save buffer during the engine's
after-transaction dispatch, then awaits structural repair. The repair stays in
the triggering undo group and its tagged nested transaction is folded into the
single settled event.

**Why it mattered:** If the only change event waits on asynchronous
normalization, the controller mutation can return before any durable owner has
seen it. Immediate teardown then correctly invalidates the delayed callback but
silently drops the latest edit. Conversely, publishing repair as a second user
commit exposes transient structure and creates duplicate autosave semantics.

**Rule going forward:** A host adapter transfers a detached lossless snapshot
to its durability owner synchronously at the canonical commit boundary, before
awaiting normalization. It publishes one settled consumer event afterward.
Session/input generations guard both paths, and disposal may cancel delayed
observation but never erase content that was already committed by the core.

## editor-architect — 2026-08-19 — Height reuse and glyph-layout reuse are separate caches

**What:** Natural-height virtualization retained scalar row measurements by
stable block ID, but every recycled `RenderHomericParagraph` still disposed its
shaped `ui.Paragraph`. A reverse traversal therefore repeated every engine
layout even though the height index was warm. The document viewport now owns a
separate bounded LRU of detached shaped paragraphs. A row releases exactly one
paragraph on disposal and can reclaim it only when block ID, source, resolved
styles, scaler, alignment, placeholder dimensions, paint styler, and wrap width
all still match. The cache never supplies a child extent; a miss performs the
same natural layout as before.

**Why it mattered:** Render-object-local caching cannot survive the lifecycle
virtualization deliberately creates. Conversely, putting engine objects into
the height index would couple scroll targeting to presentation ownership and
turn stale estimates into a correctness risk. Keeping the caches separate made
the 100k warmed trace perform zero repeated layouts while preserving 11 mounted
rows and bounding detached state to 2,048 entries and one million UTF-16 code
units.

**Rule going forward:** Cache compact measurements for indexing and cache shaped
engine resources for reuse under different owners. Transfer each engine object
between exactly one render object and one bounded document cache; validate the
complete layout witness before reuse, clear on system-font changes, dispose on
eviction/viewport teardown, and measure cold mount separately from warmed
scroll. Never improve a layout metric by retaining rows or by letting cached
heights constrain natural content.

## editor-architect — 2026-08-19 — A recycled row cannot own a document drag

**What:** Multi-block pointer selection began inside a paragraph, but the
selection anchor, autoscroll generation, and platform-input suspension had to
move to `HomericEditableDocument`. As the pointer autoscrolled, Flutter
recycled unrelated paragraph gesture detectors and invoked their reset
callbacks. Allowing any reset callback to cancel the global drag stopped
selection at the first recycled row. The document now binds each drag to its
starting host capability, keeps the input row alive through release, and
accepts end/cancel only from that owner or from a document-level invalidation.

**Why it mattered:** Virtualization turns ordinary widget disposal into a
high-frequency event. Lifecycle callbacks that are correct for a standalone
paragraph become stale capabilities once selection spans blocks. Without an
owner and generation, recycling can cancel current work, retarget the platform
connection through every intermediate row, or let a disposed row mutate the
current selection.

**Rule going forward:** Canonical document state and any transient operation
that can outlive one mounted row belong to the document host. Row callbacks
carry owner identity and current geometry; document mutation, dependency
replacement, focus loss, pointer cancellation, boundaries, and disposal stop
the operation centrally. Keep natural-height virtualization and input
capability lifetimes separate: a row may recycle freely unless it owns the
active platform epoch, while no recycled row may resurrect selection state.

## editor-architect — 2026-08-18 — Undo must invert mapping metadata, not only steps

**What:** Reversing `Step.invert(docBefore)` calls restored the document but
discarded the source transaction's mirror pairs. For a block move, those pairs
are what route positions through the delete into the matching insertion. The
new `Transaction.inverting` constructor applies inverse steps in reverse and
re-registers every pair at reversed indices.

**Why it mattered:** Document equality made the old undo look correct while a
caret or decoration inside the moved block mapped as `deletedAcross` and could
silently disappear. Content restoration and anchor restoration are separate
contracts; testing only the first leaves the editor's durable identity layer
unprotected.

**Rule going forward:** Build undo mappings through `Transaction.inverting`,
never by folding inverse steps alone. Any transform metadata that changes map
routing must define and test its inverse representation. For moves, pin both a
global caret position and a block-sharded decoration through the forward and
inverse transactions, in addition to asserting document equality.

## editor-architect — 2026-08-19 — A demo consumer must not become a second editor core

**What:** The playground used to own its own document, decorations, caret, transaction application, and undo stack. Adding the real editable paragraph on top would have left keyboard input in `HomericEditorController` while debug buttons and decoration controls mutated a parallel view-model. The migration instead made the view-model a thin adapter around one public controller and one shared epoch-bound input session. A narrow undoable `replaceDecorations` controller intent closed the only missing public seam, so decoration-only controls did not need to reconstruct the controller or retain shadow state.

**Why it mattered:** Parallel state can look correct while each path is tested alone, then lose selection, composition, decoration mapping, or undo order when a writer alternates between keyboard input and consumer controls. Active-block switching raises the same risk for platform input: every paragraph can be an entry point, but exactly one shared session must own the live epoch, committing the old block's visible composition before attaching the new one.

**Rule going forward:** A consumer adapter may translate UI commands into editor intents, but it does not own canonical document, decoration, selection, composition, or history state. If a legitimate consumer control cannot express its change through the controller, add and pin the smallest atomic controller intent instead of creating a shadow store. Share one input session across all one-active-block hosts, and treat theme, width, and projection changes as presentation rebuilds that preserve controller identity, focus, and logical selection.

## editor-architect — 2026-08-19 — Geometry overlays need a structural layout boundary and a current-input gate

**What:** Packaging the repeated paragraph-overlay dance exposed two separate responsibilities. First, overlay presentation must not participate in the paragraph's layout: the paragraph is the sole non-positioned child, while every consumer widget lives inside a fixed `Positioned.fill` plane. Second, a parent rebuild can happen *before* the child render object receives its new width, source, style, or scaler. Building from the held render object during that gap briefly reuses the old generation even though its `GeometryResult` is not stale yet; the relayout that would mark it stale has not run.

**Why it mattered:** The first implementation passed first-layout placement but called the overlay builder twice during a width change (`generation 1`, then `generation 2`). That is a one-frame wrong caret/footnote position, and generation stamping alone cannot detect it because the render object still truthfully reports generation 1 during the parent's build. The producer must compare the render object's actual constraints and layout inputs with the inputs being built now, suppress the overlay while they differ, then rebuild from the geometry callback after layout advances.

**Rule going forward:** A reusable geometry-overlay host enforces layout neutrality structurally, not by asking every feature author to remember `Positioned`. It also distinguishes “current for the last completed layout” from “current for the widget inputs being built now.” Render only when constraints, layout-affecting inputs, the caller's explicit slot-layout revision, and the observed generation all agree. If a conservative slot revision changes but the child measures identically, accept the still-current generation after that frame rather than waiting forever for a relayout signal that correctly never fires. Keep `GeometryResult.isStale` as the separate guard for asynchronous work that outlives a completed layout.

## docs — 2026-08-15 — Caret ownership starts at final pixels and preview provenance

**What:** Nexus NEX-143 did not reproduce on its `origin/main` at `3c35986`.
The consumer received valid `ParagraphGeometry.caretRect` output, exposed the
configured cursor in AppFlowy's render tree, and painted opaque sentinel RGBA
pixels inside the transformed caret rectangle. A stock AppFlowy paragraph did
the same, and bounded live-Chrome checks showed the blinking caret across
empty, end, wrapped trailing-space, palette, warm, and focus-mode cases. No
Homeric runtime code or Nexus dependency pin changed.

**Why it mattered:** Geometry is necessary but cannot prove that a writer sees
a stroke after the consumer applies width, coordinates, clipping, layer order,
color, selection state, and blink timing. Conversely, a missing-caret report
without the exact preview provenance cannot justify changing geometry that is
valid in both final-pixel and stock-renderer controls.

**Rule going forward:** Before assigning a caret defect to Homeric, record the
exact preview URL/build SHA and the platform, editability, focus, selection,
offset, palette, mode, and overlays. Compare final pixels at the consumer's
transformed delegate rectangle with a stock-renderer control. Invalid geometry
at a valid document offset belongs here; valid geometry plus absent pixels
belongs to the consumer integration; a green source SHA with a failing preview
starts with artifact, cache, environment, or focus provenance. Never assign
ownership from geometry alone or manufacture a red test when the reported
artifact is unavailable.

## docs — 2026-08-15 — Consumers need a release-safe geometry freshness contract

**What:** Nexus NEX-143 eventually reproduced only in a dart2js release build.
Its Homeric adapter used Flutter's `RenderObject.debugNeedsLayout` as a geometry
guard; the debug-only backing state was not initialized in release, so cursor
queries threw before AppFlowy could paint. The consumer replaced that diagnostic
with Flutter's public attached/sized render-object lifecycle and continued
reconstructing Homeric geometry per query. No Homeric runtime change was
required, and Homeric's generation signal remained scoped to overlay rebuilds.

**Why it mattered:** Debug widget tests proved correct caret rectangles and
pixels while missing the production-only exception. The document still accepted
input, which made transaction-level smoke checks green even though the user saw
no insertion point.

**Rule going forward:** Geometry consumers must use public lifecycle APIs, never
a framework `debug*` member, to decide whether a render object is ready.
Consumer integration tests should include the final release compiler and inspect
runtime errors as well as geometry and document mutations. Invalid Homeric
geometry belongs here; a release-unsafe consumer gate remains owned by the
consumer repository.

## editor-architect — 2026-08-13 — A generation stamp is not a subscription

**What:** With the journal flag on, inline aside chips rendered and footnote markers, mention hover targets, and annotation tap targets did not. That split *is* the diagnosis, and it localizes the bug before any debugging: chips are slots **inside** the paragraph and land on the first build; everything else is a positioned overlay **derived from** geometry, and geometry does not exist until after layout. The consumer subscribed to the editor's selection notifier and its AppFlowy `Node`; neither fires after first layout, so `overlayBuilder` returned nothing and waited for a next build that only arrived if the writer happened to type in that block.

**Why it mattered:** This is the complement of the 2026-08-09 entry below, and the pair is the whole lesson. There, generation-stamping relocated a missed subscription into a *thrown error* — loud, traceable, fixable. Here there was no signal to subscribe to at all, so the same class of mistake surfaced as **silent absence**: no exception, no wrong pixel, just a feature that never appeared. Silent absence is strictly worse than the throw, and we shipped it by tracking the layout generation privately and documenting "discard before the next relayout" without giving anyone a way to know a relayout happened. A post-frame callback on the consumer side would not have been enough either: geometry also moves on font swap, width change, and edit, and only the render object knows.

**Rule going forward:** Any API whose value only exists after layout ships its change signal **in the same unit**, and the signal is pushed — a callback or `Listenable` — never "the consumer will rebuild for some other reason." Two constraints that fell out and generalize:

* **Deliver the handle, not the derived object.** `onGeometryChanged` hands back the render object, not a `ParagraphGeometry`, because that class memoizes and asserts when held across a relayout — handing one over would manufacture the exact stale-instance case its guard exists to catch.
* **Defer a render-phase signal.** A consumer's natural reaction is `setState`, and mutating render objects during `flushLayout` asserts. The framework's own synchronous-from-`performLayout` notifier (`_RenderSizeChangedWithCallback`) documents the same hazard and dodges it by skipping the initial layout — the opposite of what an overlay signal must do. Use `schedulerPhase == persistentCallbacks → addPostFrameCallback`, coalesced, and read the generation at dispatch rather than at schedule so a double-layout reports the final one. This costs no latency: geometry follows layout follows build, so the consumer's rebuild lands next frame either way.
* **Free when unobserved, structurally.** The dispatch has exactly one call site, the tail of `performLayout`. Paint-only paths (`paintStyler`, `paintLayers`) never reach it, so an animated focus dim ticking every visible block per frame cannot become a rebuild. That is a property of where the call is, not a promise in a doc comment — and it is pinned by a test that mis-wires it and watches the count go from 1 to 11.

## editor-architect — 2026-08-12 — Tokenize the block, not the op, when a layer attribute splits a mark

**What:** A journal-layer attribute on the content character of `**B**` splits the delta into three ops (`**` / `B` / `**`). Homeric's projection tokenized each op in isolation and found no mark; AppFlowy's decorator tokenizes the full block then slices. The comment anchor lost its bold with no error.
**Why it mattered:** The flag flip made this the production path. `journal_markdown_layer_composition_test` was already written to catch per-run parsing — it was the first new failure after the known 19. Matching `_decorateWritingSurfaceRun` on the *branch* (native vs layer-only) is not enough; the tokenizer's *input* has to match too (`buildAscendMarkdownEditorTextSpanForRange` takes the block text).
**Rule going forward:** When a consumer's decorator tokenizes a range of a larger string, the projection that replaces it tokenizes that same larger string. Per-op parsing is only safe when delimiters and content are guaranteed to live in one op.

## editor-architect — 2026-08-12 — A companion plan needs a named owning branch, not just a doc in `docs/plans/`

**What:** Two agents forked the Homeric-paragraph companion plan 17 minutes apart and each implemented U1–U5. The merged branch was not the more advanced one. The plan document landing in `docs/plans/` was treated as a claim on the implementation; it is not.
**Why it mattered:** HOM-12's measurements, the four "closed behind the flag" features, and the flip failure count were all taken on the unmerged duplicate. Reconciling cost more than writing the companion plan. The reusable rule is cheap: a cross-repo companion plan records one owning branch in the plan doc itself, and a second agent starting the same units treats that branch as the work, not a prompt to begin again.
**Rule going forward:** When a plan spans two repos, the plan doc names the single implementation branch. A second session that finds the plan already in `docs/plans/` resumes that branch or stops; it does not open a parallel U1–U5.

## editor-architect — 2026-08-12 — Phase 2's workarounds narrow to the blocks that stay on AppFlowy; they do not delete

**What:** HOM-11's scope sentence said delete four workarounds when the journal flag flips. Measured: typing `# ` on an anchored paragraph carries both halves of the aside onto a heading, which still renders through AppFlowy. `journalAsideAnchorRunRangesIn` is a pure delta query Homeric's projection depends on. Notes and longform still mount AppFlowy paragraphs via `tightBlockComponentBuilders()`'s default-off flag.
**Why it mattered:** Deleting the composite would make a writer's note vanish with no error after a heading conversion. Gating the journal overlay/composite to non-paragraph blocks, and leaving the shared decorator intact for other surfaces, is the actual retirement. Deletion waits for Phase 5 (HOM-7), when AppFlowy goes.
**Rule going forward:** A workaround that is "only needed because of renderer X" is not dead when one surface leaves X. Check every block type and every surface that still mounts X before deleting. The journal flag is journal-scoped; do not thread it into `writing_surface_config.dart`.
## editor-architect — 2026-08-08 — StepMap semantics that anchor survival depends on

ProseMirror's position mapping is small but exact: `[start, oldSize, newSize]` triples in old-doc coordinates, an `assoc` bias for boundary positions, four deletion flags, and `recover`/mirror machinery. Two traps: (1) `deleted` fires too eagerly for anchor-removal policies — `deletedAcross` (content removed on both sides) is the real "this anchor's content is gone" signal; (2) a block **move** expressed as delete+insert marks everything inside as `deletedAcross` — moves must register their delete/insert StepMaps as a mirror pair so positions recover into the destination, or every anchor and decoration in a moved block dies.

## editor-architect — 2026-08-08 — Token counting is open+close, not fence-post

PM positions: each character costs 1 and each block contributes an opening *and* closing token (block size = content + 2). The fence-post misreading ("one token between blocks") is self-consistent enough to pass its own tests while diverging from every PM reference value, collapsing "between blocks" and "at block start" into one position, and making empty blocks unaddressable. Pin the scheme with hand-computed values on day one (two blocks "Hi"/"yo" → doc size 8, "y" at position 5, empty block size 2).

## editor-architect — 2026-08-08 — Decorations: per-end inclusivity and mapping context

A single global bias for decoration endpoints is a documented PM bug class (prosemirror issue #849) — each decoration needs `inclusiveStart`/`inclusiveEnd`. And a DecorationSet storing block-local offsets cannot remap from a Mapping alone: StepMaps speak global coordinates, so mapping needs document/change context (PM's `DecorationSet.map(mapping, doc)`; Homeric's `map(mapping, changeList)` with split/join/move id outcomes carried in the ChangeList).

## editor-architect — 2026-08-08 — Dart persistence and the PM reference landscape

For a per-keystroke hot path, hand-rolled structural sharing (shallow-copy small arrays, share children, cache sizes — what PM itself does) beats persistent-collection packages: `fast_immutable_collections`' unflushed-diff indirection adds unpredictable latency, and `built_collection` is copy-on-build, not sharing. Keep StepMap ranges as plain `List<int>`; pack recover values with multiplication, not `<<`, for dart2js/wasm safety. Reference note: all ProseMirror GitHub repos were archived April 2026 — mirrors remain stable porting references; current development is at code.haverbeke.berlin. Non-JS semantic cross-checks: the `prosemirror` PyPI port and `cozy/prosemirror-go`.

## editor-architect — 2026-08-09 — DocOffset/DocRange: typed offsets, not bare ints, at the render-layer boundary

The Phase 2 render layer's `ParagraphGeometry` (U4) never takes or returns a bare view-space `int`: every public method's signature is `DocOffset`/`DocRange` in, `DocOffset`/`DocRange` out, with `ui.Paragraph`-facing view-text math confined to private helpers (`_viewRangeOf`, `_docRangeOf`, `_caretMetrics`) that convert at the boundary and never leak the raw `int` back out. `DocOffset` is a zero-cost `extension type` over `int` specifically so this costs nothing at runtime while still making "which coordinate space is this" a compile-time question — a view-text offset literally cannot be passed where a document offset is expected without an explicit `ViewMap` call standing in the way. This directly operationalizes Nexus's 2026-08-08 "classify every offset consumer as document-space or view-space before wiring the map" postmortem at a new layer: the render layer is exactly where a silent view/doc mixup would previously have been easiest to introduce (every `dart:ui` query is view-space; every caller-facing API must be document-space), so making the type system enforce it there, not just in review, is the reusable pattern.

## editor-architect — 2026-08-09 — Two deliberately different opaque-payload equality conventions in one library

Homeric's render layer now has two families of caller-supplied opaque payload: `Decoration.spec`/`BlockParagraphSpec` (identity-equality — "same instance means same state, don't over-fire a rebuild") and `PaintLayer.spec` (value-equality — "same visual meaning even if freshly reconstructed this frame, don't over-repaint"). Both are correct for their own caller shape: decorations are typically held and mutated in place, so identity tracks real state changes; paint layers are typically rebuilt fresh every frame from animation state, so identity would make every frame register as "changed" and value equality is what actually detects "nothing visually different happened." The risk is a future opaque-spec type assuming a library-wide default and picking the wrong one silently. Rule: a new opaque-spec type must state which convention it uses in its own doc comment and pick deliberately based on how callers are expected to construct it (held-and-mutated vs. rebuilt-per-frame) — never inherit an assumption from a sibling type.

## orchestrator — 2026-08-18 — A folded delimiter and a soft wrap share one affinity decision

**What was verified:** In `aaaa **bold**`, hiding both delimiter pairs makes
document offset 6, strictly inside the opening delimiter, map to view offset 5,
exactly where the visible text wraps.
`ParagraphGeometry.caretRect` already carries the same `assoc` through both
the document-to-view fold and the visual-line choice: upstream lands at the
end of line 1, downstream at the start of line 2.

**Rule going forward:** A caret regression involving hidden text and wrapping
needs a fixture where the fold edge and wrap offset are literally identical.
Assert the full rectangle for both associations plus pre-wrap, post-wrap, and
wide-layout controls. Comparing two paths that share the same caret algorithm
is useful for mapping drift, but cannot replace independent pixel expectations.

## orchestrator — 2026-08-22 — Resolve a soft-wrap line from an interior grapheme, not engine affinity

Flutter's VM paragraph implementation honors `TextAffinity` when
`Paragraph.getLineBoundary` receives the exact offset shared by two visual
lines; Chrome can resolve both affinities to the same line. Homeric already has
platform-consistent caret geometry at that offset, so it can first prove the
offset is a real soft-wrap boundary, then query a grapheme strictly inside the
line selected by `assoc`. Ordinary offsets continue through the direct engine
query.

**Rule going forward:** when one logical offset has two visual homes, use
independent geometry to detect the ambiguity and move the engine query inside
the selected visual side. Never apply an unconditional `offset - 1` / `offset
+ 1` workaround: it changes ordinary line-boundary answers and can split a
multi-code-unit grapheme. Pin the exact wrap, both neighboring graphemes, a
wide-layout control, and a hidden-fold-at-wrap case on both VM and Chrome.

## editor-architect — 2026-08-09 — A seam-adapter contract test proves sufficiency, never agreement

Phase 2's U4 shipped a `SelectableMixin`-shaped adapter test proving every member AppFlowy requires is implementable purely from `ParagraphGeometry`. That claim was true and the test was worth having, and it could not have caught the first three bugs Nexus hit when it actually rendered through us — because *implementable* and *agrees with the renderer next to it* are different properties, and only the second one matters to a consumer running both. Nexus renders paragraphs through Homeric and headings, lists and quotes through AppFlowy in the same document, so a caret that is internally consistent but 4px off its neighbour is still a defect. The reusable rule: an API-sufficiency test belongs in the producing repo, but a *differential* test — both renderers mounted over the same document, answers compared offset by offset — belongs in the consuming one, and no amount of the former substitutes for the latter. Corollary for future phases: when a Phase's exit criterion is "the consumer uses it", the consumer's differential test is the exit criterion, not the producer's contract test.

## editor-architect — 2026-08-09 — What a second renderer actually disagrees about

Concrete inventory from Nexus's differential run, all found in one sitting, none predicted by the plan. (1) `TextHeightBehavior` was unreachable: `_paragraphStyle()` called `getParagraphStyle` without one and `BlockParagraphSpec` had no passthrough, so vertical metrics could not be matched at all — fixed by an opaque passthrough mirroring `strut`. `lineHeight` cannot express it; a multiplier and "does the multiplier pad the block's outer edges" are independent questions. (2) Box styles are a real fork in the road: our `includeLineSpacingMiddle`/`max` defaults are the gapless-highlight choice, AppFlowy asks for `max`/`tight`, and `max` width silently extends a box to the following whitespace (96px against 80px over `alpha`). Parameterizing them, which U4 did, is what made this a consumer decision instead of a blocker. (3) Fragment granularity is a *producer* virtue and a *consumer* liability: our finer per-fragment boxes are what remove Nexus's inline-aside splicing, and they also show hairline seams when painted as a selection highlight — so merging belongs in the consumer, which is the only layer that knows the rects are about to be painted rather than measured. (4) Tie-breaks differ: at a point exactly on a glyph's horizontal centre we round toward the leading edge and AppFlowy toward the trailing. (5) AppFlowy's end-of-text caret sits half-leading (`fontSize * (lineHeight - 1) / 2`) lower than its own carets at every other offset on the same line; ours is uniform. That last one is worth stating plainly: the "divergence" was the other renderer's bug, and the discipline that surfaced it was refusing to widen the comparison epsilon until the difference stopped showing.

## editor-architect — 2026-08-09 — Generation-stamped geometry relocates a missed subscription into a thrown error

`ParagraphGeometry` validates every document offset against the projection it was built from, and results carry a layout generation. That is the right design, and it has a consequence worth knowing before it bites: a consumer that forgets to subscribe to its model's change notifications does not degrade into stale pixels, it *throws*. Nexus's block widget listened to selection changes but not to the AppFlowy `Node` it rendered; AppFlowy mutates nodes in place and announces it with `notify()`, so the first keystroke after mount asked geometry for offset 30 of a zero-length projection and raised `DocOffsetOutOfRangeError` inside a selection notifier — 166 test failures whose stack traces pointed at us and whose cause was a missing `addListener` in the consumer. Two rules fall out. For us: this is a feature, keep the validation, but the error message must name both lengths (it does) because that pair is the entire diagnosis. For consumers: clamp incoming offsets against the geometry's own `docLength`, never against the live model's — between a mutation and the rebuild it triggers those two disagree by construction, and hosts like AppFlowy's selection service are not defensive about exceptions crossing back into them.
## editor-architect — 2026-08-18 — Split block identity is document-scoped, not process-scoped

Process-global counters cannot provide stable editor block identity: unrelated documents perturb their sequence, while undo-restored or consumer-supplied literal namespaces can collide. Implicit production split IDs are canonical lowercase `block-<UUID-v4>`. Transaction allocation guarantees uniqueness only against the current document and reservations in that transaction; history-wide UUID uniqueness remains probabilistic. Deterministic injected suppliers are caller-owned and must retain state across a document's undoable history rather than reset between transactions. An explicit `trailingBlockId` bypasses allocation but still receives structural validation, while seeded property operations continue to provide explicit IDs for reproducible replay. Allocation changes only Homeric `Block.id`; opaque/Nexus metadata is never rewritten.

## editor-architect — 2026-08-20 — Consumer policy belongs before every mutation, and geometry is a revocable capability

**What:** Moving a structured journal onto Homeric required more than exposing the current document. The controller now emits one typed event after each canonical commit, applies one block/range policy to text, structure, external transactions, and history, and runs ordered command interceptors before built-in behavior. Read-only mode closes accepted composition once, detaches platform input, and disables mutation while selection and copy remain available. Editable geometry is exposed only through a document-revision and layout-generation capability; active-caret geometry is flattened into a global rectangle, and a retained capability returns no result as soon as either witness changes.

**Why it mattered:** A consumer-side guard on key events cannot cover platform deltas, clipboard completion, semantics actions, drag reorder, undo/redo, or a custom command that calls back into the controller. Likewise, a retained `ParagraphGeometry` can be internally current for the last layout while already referring to the wrong canonical document. Both gaps create split ownership: one path silently bypasses opaque/read-only policy, while another paints a valid answer for stale input.

**Rule going forward:** Enforce editability and block/range policy at the canonical controller boundary, before callbacks, reveal hooks, history, or state mutation. An interceptor may ignore without mutation, reject without mutation, or handle through at most one observable controller intent. Publish post-commit mappings from the actual transaction—including exact inverse/forward mappings for undo and redo. Expose layout to consumers as a revocable, generation-stamped query capability and publish only flat global geometry outside its synchronous overlay callback.

## editor-architect — 2026-08-20 — A writer capability must carry identity through lifecycle gaps

**What:** The first real Homeric Journal host exposed several gaps that a
widget-mounted controller can cross before Flutter replaces its element. A
commit can arrive while the provider already describes the next entry as
loading; a platform callback can arrive after a delete cascade but before the
old host unmounts; and a seal can publish `settledAt` while its durable metadata
ack is still pending. The final integration gives every committed event its
own entry identity, advances the provider content capability synchronously on
successful deletion, and revokes input before capturing the seal snapshot.

**Why it mattered:** Session identity alone answers which controller emitted an
event, not which persisted entry owns it. Provider state alone is temporarily
ambiguous during loading, deletion, conflict replacement, and sealing.
Inferring identity from whichever session is currently visible can drop an
outgoing edit or route a stale callback into a deleted or newly opened entry.
Freezing after an await is equally late: the save/hash proof may already
describe an older snapshot. Even a timestamp is not sufficient action
identity: concurrent seal gestures can share a millisecond, while a later
unlock must invalidate and serialize behind any already-issued seal write.

**Rule going forward:** A canonical editor commit carries its stable consumer
identity through the persistence boundary. Lifecycle invalidation advances
synchronously before the old widget can emit again. Any action that declares a
snapshot final—seal, export, submit, or share—first settles composition and
revokes mutation, then captures and persists; if the action fails, restore the
same retained session's authority only after rechecking its generation and
current product state. Serialize conflicting per-entry lifecycle actions under
explicit attempt ownership; never use wall-clock equality as the authority to
roll back or complete them.

## editor-architect — 2026-08-20 — Touch chrome is a projection of canonical selection, not another editor

**What:** Mobile handles, magnifiers, long-press word selection, and the iOS
floating cursor all need transient platform state, but none owns document
selection. The document host resolves generation-stamped endpoint geometry;
paragraphs publish current geometry into two stable, document-owned physical
handle links; every drag or floating-cursor callback is bound to the current
document, layout, focus, and input epoch. Lifecycle and metrics changes
synchronously revoke that transient state without changing the logical
selection.

**Why it mattered:** A handle can outlive a recycled row, an overlay can remain
mounted across rotation, and AppKit/UIKit can finish a floating-cursor sequence
after focus or the platform connection has moved. Treating any of those objects
as authoritative creates a second selection owner and lets stale callbacks
mutate the document. Conversely, canceling the logical selection on background
or rotation destroys user state that remains perfectly valid. Normalized
selection start/end also swap when a dragged handle crosses its anchor; if the
layer-link identity swaps with them, Flutter can dispose the active recognizer
at the crossing or when the head enters a recycled row.

**Rule going forward:** Keep mobile chrome disposable and reconstructible from
canonical selection plus current geometry. Bind gesture/floating-cursor work to
revocable generations, cancel it on mutation, blur, lifecycle, metrics, or row
recycling, and require fresh focus before accepting more platform input. Keep
physical start/end handle identity document-owned while mapping normalized
endpoints onto those links, including the exact collapsed crossing point.
Widget and integration tests prove the contract; only recorded physical-device
runs certify platform behavior.

## editor-architect — 2026-08-21 — A valid text-input action is part of platform attachment

**What:** Homeric's delta input session used `TextInputAction.none`, which is
valid on Android but rejected by Flutter before `TextInput.attach` completes on
iOS. The input model, composition tests, and even an unsigned iOS release build
were all green because none mounted a focused input connection inside the iOS
embedder. A headless iPhone Simulator trace failed at the first focus request.
The cross-platform default is now `TextInputAction.newline`, which already maps
to Homeric's epoch-bound structural paragraph-break command.

**Why it mattered:** Input configuration is not inert metadata. Flutter checks
some values against the active embedder only when a real connection attaches,
so platform-neutral widget tests and compile-only host builds cannot establish
that an editor can focus on every supported OS.

**Rule going forward:** Exercise one focused, mounted text-input connection on
each platform host before calling it supported. Choose configuration values
from the intersection of the supported embedder sets, then prove the serialized
`TextInput.setClient` payload in unit tests and the attachment path in simulator
or device integration tests. Keep synthetic channel traces distinct from
physical keyboard and IME certification.

## quality — 2026-08-21 — Host-neutral editor tests must remain renderer-backed

**What:** A Journal conflict test stopped importing AppFlowy by reading the
shared session's canonical content. That was API-neutral but weakened the
test's defining guarantee: a new facade can hold the adopted body while the
mounted writer still paints the stale one. The final assertion scopes the
shared rendered-run adapter to the actual editable paragraph for each host;
for Homeric this also avoids counting the hover grabber as authored prose.

**Why it mattered:** Removing a renderer-specific type is not progress if the
replacement moves the observation above the failure boundary. Session state,
persisted JSON, and rendered glyphs can disagree during same-id adoption,
conflict replacement, recycling, or a missed rebuild. A broad subtree scan can
also mistake editor chrome, placeholders, or inline widgets for document text.

**Rule going forward:** When retiring editor-specific tests, preserve the
original observation layer. Use the shared session for canonical state and
leases, real platform-input helpers for mutation, and a renderer-neutral but
tightly scoped render probe for visible output. Assert the requested host is
actually mounted in every matrix case; never let a compatibility fallback make
a nominal Homeric test pass.

## orchestrator — 2026-08-22 — Platform evidence starts with an owned host

**What:** HOM-21's web ledger described best-effort behavior, but the Homeric
playground had no `web/` host and therefore could not launch or build a browser
acceptance runner. Adding the minimal package-owned host plus its adaptive icon
font turned Web from an aspirational matrix column into a warning-free release
artifact that can be exercised when browser policy permits.

**Why it mattered:** Shared widget tests and a portable Dart entrypoint do not
prove that a platform is runnable. Without an owned host, platform acceptance
cannot even begin, and documentation can accidentally imply a test surface
that does not exist.

**Rule going forward:** Before listing platform behavior as supported or
best-effort, require a checked-in host, a clean release build, and a repeatable
launch command. Keep host readiness, automated adapter evidence, browser or
device interaction, and certification as separate claims.

## render-engineer — 2026-09-02 — Snapshot side-channel styles before invalidating layout

**What:** A Journal host clears and refills a style map while rebuilding a
content-equal `ParagraphSource`. Relayout on every equal source created a
geometry-notification feedback loop on Flutter 3.47, but treating every refresh
as paint-only was also unsafe because the map can contain font metrics. The
render object now snapshots the exact styles used by its live paragraph,
ignores an unchanged refill, repaints paint-only differences, and relayouts once
when resolved metrics change.

**Why it mattered:** Source equality cannot prove that a stable callback returns
the same values. Unconditional invalidation loops when layout feeds host state,
while unconditional paint invalidation can retain stale wrapping, selection
geometry, and inline-child offsets after a metric change.

**Rule going forward:** When a stable callback reads mutable side-channel state,
compare a snapshot of its last consumed output at the render boundary. Skip
invalidation when the output is equal, repaint paint-only differences, and
relayout once for metric differences. Pin the unchanged notification loop plus
paint-only and metric-changing refreshes.

## editor-architect — 2026-08-31 — Pointer callbacks resolve geometry at event time

**What:** A paragraph can complete a render-only relayout without rebuilding
the widget closures installed by its overlay. Those closures retained the old
`ParagraphGeometry`, so the generation guard correctly rejected mouse taps,
selection-host hit tests, caret queries, hover, and touch geometry even though
the render object already had valid current geometry.

**Why it mattered:** A Nexus-side render-tree fallback appeared to repair the
first click after blur, but duplicated private hit-testing and still missed
later focused clicks. Enabling typewriter focus made the same stale active
caret query visible as inconsistent centering. Both symptoms came from the
editor's geometry-capability boundary, not from host focus policy.

**Rule going forward:** Closures may retain generation-stamped geometry for
painting and consumer overlays, but every pointer or selection-host callback
must ask the paragraph state for a fresh current geometry capability when the
event occurs. Keep stale generations fail-closed; refresh the witness instead
of bypassing the guard in a host application.

## editor-architect — 2026-09-01 — Cross-wrapper deletion follows surviving content

A mouse drag that visually begins at a private-comment row can resolve one
character inside that row. Treating only offset zero as a complete-wrapper
delete left the real selection inert. Homeric’s join descriptor provides the
safe distinction: a private-leading selection may cross into an ordinary
endpoint only when `removedOffset == removed.contentLength`, proving that no
ordinary suffix survives or is pulled into the private wrapper.

**Rule going forward:** Pin structural selection behavior at both the visual
boundary and the nearest interior caret. Permit removal of selected siblings
inside the leading private wrapper, but allow the final private-to-ordinary
join only when the ordinary endpoint is fully consumed. Test Delete and
Backspace, and keep a partial ordinary suffix as the fail-closed control.

## editor-architect — 2026-09-01 — View-only sigils join document selection explicitly

The private-comment `%%` is a separate view-only row cell, not canonical
paragraph text, so a mouse drag beginning on it never reaches Homeric's
paragraph selection host. The host must begin a document-owned pointer drag at
the corresponding block offset zero, forward move/up events in global
coordinates, and then end that same drag generation.

**Rule going forward:** Any selectable-looking chrome outside canonical text
must bridge into the editor's public document-selection API rather than
inventing local range math. Keep the drag owner in session state: selection
updates rebuild widgets between pointer-down and pointer-up, so a widget-owned
identity leaves input suspended and makes the next Delete appear inert.
## orchestrator — 2026-09-09 — Empty paragraph arrow navigation

Empty paragraphs have one insertion position. Do not require its caret rectangle
to touch the paragraph layout bounds before crossing Up/Down: Inter's empty
caret metrics differ from those bounds, while the Ahem test font masked the
failure. Keep the empty-block boundary case inside the existing selection,
geometry, and composition guards; preserve nonempty paragraph movement.

Regression: real-font native journal tests plus consecutive-empty traversal and
Shift-anchor tests. The consumer test first failed when the second Down stayed
in the first empty block. Comment deletion and undo remain independent guards.
## orchestrator — 2026-09-09 — Consumer privacy boundaries

Histos handles Backspace at offset zero of nonempty public prose following an
editable private comment as selection-only movement to the comment end. Generic
joining would change content ownership and is correctly rejected by its codec.
Keep this consumer policy outside Homeric; verify actual focus as well as global
selection, unchanged history, and subsequent editing in the destination block.
## orchestrator — 2026-09-09 — Glyphless projection boundaries

Use the current rendered paragraph's zero-line geometry, not canonical content
length, to identify the empty-caret fallback. Fully hidden nonempty text also
has no visual line. A constrained-height regression reproduces the mismatch
without relying on a particular font: ArrowLeft enters the hidden endpoint and
one ArrowDown leaves it without revealing text or changing history.

## engineer — 2026-09-22 — Host type-scale facade before notify (Nexus journal)

**What (Nexus host):** Journal body/heading styles rebuild through a mutable
`NexusTypeScale` facade written by `JournalSizeProvider` *before* notify — same
watch-delivery pattern as journal fonts/width. Heading ladder sizes scale with
body size. Appearance chrome is shell-owned and exclusive with the context panel.

**Why it matters for Homeric:** Homeric remains a presentation consumer (styles +
`maxWidth` at rebuild). Hosts that change type metrics must keep controller
identity and deliver size via rebuild, not remount.

**Rule going forward:** Facade-before-notify for call-time style metrics;
mirror text-layout / editor-architecture learnings in both repos in the same
change. Evidence: Nexus `JournalSizeProvider` / `NexusTypeScale`.

## editor-layout — 2026-09-22 — Appearance Size/Width are continuous sliders over px stores

*Mirrored from Nexus `LEARNINGS.md` per AGENTS.md Homeric compounding.*

Nexus Appearance rail and Settings Journal pane use continuous (fine-step)
sliders for body size (12–24) and column width (400–1000). Providers still store
the applied pixel value — not a preset id — so the control swap needed no
migration. Homeric remains a presentation consumer: `maxWidth` and body style
arrive via rebuild; controller identity is unchanged.

## engineer — 2026-09-29 — Build geometry overlays after the paragraph lays out (HOM-46)

**What:** `ParagraphOverlay` used to build its overlay from a `LayoutBuilder`
wrapped *around* the paragraph. That builder runs before the paragraph adopts
the frame's new source, so every keystroke saw stale geometry, dropped the
whole overlay plane (footnote markers, caret, placeholder) for one frame, and
rebuilt it after the post-frame geometry notice. Histos read that as a
flickering footnote marker.

**Fix:** host the overlay in a `LayoutBuilder` inside `Positioned.fill`.
`RenderStack` lays out positioned children after the non-positioned paragraph,
so the builder runs with same-frame geometry. `hasCurrentGeometry` (reset by
`markNeedsLayout`) still suppresses the rare paragraph that is its own relayout
boundary and lays out after the plane.

**Rule going forward:** never keep a stale overlay mounted as a flicker
workaround. Carets, placeholders, and selections are state-driven, and a
retained plane paints the placeholder over the first typed glyph. Derive
overlays after the geometry source lays out. A geometry callback that changes
overlay state must `setState` itself; the plane is not rebuilt for a layout it
already caught.

**Follow-on (same change):** a steadily mounted overlay exposed two
assumptions that the dropped frame had hidden.
- `HomericEditableBlockGeometry.isCurrent` has to compare against the live
  render generation, not the post-frame `_renderGeneration`. Otherwise
  consumers treat same-frame geometry as stale and paint nothing.
- The translucent selection plane must yield hit testing to inline slot
  children that handle pointer input, such as Histos aside chips. Otherwise
  it wins the tap arena. Histos chip taps only worked while the plane was
  missing.

## engineer — 2026-09-29 — Consumer non-text blocks are glyphless paragraphs (Nexus journal, HOM-48)

*Mirrored from Nexus `LEARNINGS.md` per AGENTS.md compounding.*

Histos renders a `---` divider as a `Block(type: 'divider')` with no runs. It
is still a `HomericEditableParagraph`, framed at 10px behind
`IgnorePointer`/`ExcludeSemantics`, so arrow keys can reach it but taps
cannot. It is created and removed by consumer `preInsert`/`preDelete`
interceptors, which use `HomericPreparedCommand` with a literal
`undoCheckpoint`. No new Homeric API was needed; a block-level
"caret skips this block" predicate is the remaining gap if arrow keys should
pass over it.

## engineer — 2026-10-01 — `scrollToBlockLatest`'s `reached` is not a stable reveal (Nexus focus panel)

*Mirrored from Nexus `LEARNINGS.md` per AGENTS.md compounding (Nexus PR
arodriguez47/nexus#258, "Open at a passage" entry).*

**What (Nexus host):** Histos opens a journal entry with a passage selected and
scrolled into view. `HomericJournalEditorSession.revealCanonicalRange` maps a
canonical text range to a Homeric selection, then calls
`HomericEditableDocumentState.scrollToBlockLatest`.

**Why it matters for Homeric:**

- **`reached` can be stale one frame later in a virtualized document.**
  `_scrollToBlock` jumps by the height cache, waits for the row to mount,
  centres it, and returns `reached`. On the next frame the newly mounted rows
  have been measured. Every unmeasured row above is re-estimated, so the
  target can move hundreds of pixels: unmounted, or kept alive off screen. In
  a 200-paragraph document the row was on screen at frame 1 and gone at frame
  2. A second call lands on the converged estimate and holds. Nexus works
  around this by checking painted selection geometry two frames after each
  attempt and retrying (three attempts).
- **A kept-alive off-screen row reports NaN rects, not an empty list.** Its
  paint transform is zero, so `localToGlobal` divides by a zero `w`. Any "is it
  visible" check over Homeric selection geometry must test `Rect.isFinite`.
  Otherwise NaN comparisons read as "not inside" in one place and flow into
  arithmetic (`jumpTo(NaN)`) in another.
- **Block granularity is not passage granularity.** `scrollToBlock` centres the
  whole row, so a paragraph taller than the viewport can leave the target text
  off screen. The consumer has to centre the selection's first rect after the
  block is reached.

**Rule going forward:** treat `HomericScrollToBlockResult.reached` as "the row
was mounted once", not "the row is visible now". Verify painted geometry after
the height cache settles. Candidate Homeric work: keep the target row anchored
across height-cache revisions (or re-verify internally before returning
`reached`), and add a range-granular reveal. Evidence: Nexus
`lib/widgets/homeric_journal_editor_session.dart` (`revealCanonicalRange`),
`test/widgets/homeric_journal_editor_session_reveal_test.dart`.

## engineer — 2026-10-03 — macOS menu validation is a protocol, not a FlutterAppDelegate override (HOM-25)

**What:** HOM-25 gated the playground's Undo/Redo menu items with
`override func validateMenuItem` and fell back to `super.validateMenuItem`.
With Flutter 3.47.2, `FlutterAppDelegate` does not implement that method, so
the macOS runner failed to compile ("does not override any method", "no member
'validateMenuItem'") and blocked `melos run benchmark`, which builds the same
runner in profile mode.

**Rule going forward:** Conform the `AppDelegate` to `NSMenuItemValidation`,
implement `validateMenuItem` without `override`, and return `true` for actions
the delegate does not own; AppKit's default is enabled. Do not rely on
superclass Objective-C members of Flutter's embedder classes. After any runner
Swift change, verify with `flutter build macos --profile` from
`packages/homeric/examples/playground`. Revert the tool's automatic
`MACOSX_DEPLOYMENT_TARGET` bump in `project.pbxproj` unless the change needs it.

## engineer — 2026-10-03 — iOS soft Backspace needs a character to delete at the block start

**What:** On iPhone, Backspace on an empty paragraph (or at the start of a
non-empty one) did nothing. HOM #38 fixed this for desktop and web by binding the
physical Backspace/Delete keys to `controller.deleteBackward()`, but the iOS soft
keyboard sends no key event. It calls UIKit `deleteBackward`, and Flutter's
`FlutterTextInputPlugin.mm` only builds a deletion when the caret is past offset
0. The platform value is the active block's raw text, so at the block start the
engine sends nothing and the session never hears the press.

**Fix:** on iOS (`!kIsWeb`, chosen per attachment epoch) the session's platform
value leads with one U+200B sentinel. Every selection, composing range, and
autocorrection range crossing the platform boundary shifts by one. A
`TextEditingDeltaDeletion` of exactly `[0, 1)` is not a text edit: it dispatches
`DeleteCharacterIntent(forward: false)` through the host command delegate (the
same guarded path as the physical key) and resyncs so the next press has a
fresh sentinel. Any other delta whose range swallows the sentinel still applies
as a block edit; the session restores the sentinel and pushes the value back.

- **Key bindings are not the only Backspace.** Any document-boundary command
  bound to a physical key needs a soft-keyboard path on iOS. Check what the
  engine sends for the edge case before assuming a delta arrives.
- **Test with the engine's message, not a key event.** `TargetPlatformVariant.only(iOS)`
  plus a `TextEditingDeltaDeletion` of the sentinel; key-event tests cannot
  catch this. Evidence: `test/input/text_input_session_test.dart` (iOS group),
  `test/editing/editable_document_test.dart` ("iOS soft Backspace crosses the
  block start"). Verified on the iOS 27 simulator through Nexus `mock_main`:
  empty-block removal and non-empty join, one action per press.
- **Auto-capitalisation** (superseded 2026-10-22): the default configuration now
  asks for sentence capitals, and the sentinel became `\n`; see "The iOS
  boundary sentinel is a line break".
- **Android is unverified.** Some IMEs send a DEL key event on an empty field
  and others call `deleteSurroundingText`, which also sends nothing at offset 0.
  Extend the sentinel to Android only after checking on a device.
- **A caret before the sentinel inserts at offset 0.** UIKit can place the
  caret ahead of U+200B; the insertion then displaces it. The session applies
  such insertions after the sentinel (`_insertAfterSentinel`) so the
  displaced character never becomes document text.

## engineer — 2026-10-03 — Keep the editing caret inside the viewport without typewriter mode

**What:** On iPhone with the keyboard up, the Nexus Journal's writing viewport
is about 209 pt tall. After Return and typing, the new line sat below the
viewport's bottom edge and stayed there. Homeric only scrolled the caret in
typewriter mode, or through pending-row settlement when the caret's row was not
mounted yet. A row that straddled the bottom edge was mounted, so nothing
revealed it.

**Fix:** `_applyTypewriterFocus` now also runs with typewriter mode off while
platform input is attached. It scrolls the minimum distance that keeps the
caret line inside the viewport, with one caret line of margin (at most a
quarter of the viewport). It triggers only on selection or content changes, so
a user scrolling away from the caret is never pulled back.

- **Two wrong hypotheses first.** A test that splits paragraphs past the edge
  passes without the fix, because settlement already scrolls unmounted rows in.
  Rows past the edge in the test harness are not mounted at all, even with a
  250 px cache extent. The failing case is a mounted row that straddles the
  edge. Debug prints on the simulator gave the real numbers: viewport top 188,
  height 209, caret 350–377.
- **Caret geometry often arrives one frame late** after a split. The existing
  two-retry loop covers it; a height-cache fallback was not needed.
- **Missing or non-finite geometry falls back to `scrollToBlock`.** A row
  scrolled far away is unmounted (null geometry) or kept alive with a zero
  paint transform (NaN rect). After the retries, or on a non-finite rect, the
  active block is scrolled in, up to three passes per selection and content
  revision: `scrollToBlock` reports a kept-alive row as reached once it is
  mounted, which a stale height estimate can leave off screen.
- **Only edits and selection changes reveal outside typewriter mode.**
  Forced reschedules (scroll-padding changes, height-cache corrections) are
  layout, not intent; letting them reveal pulled back a caret the user had
  scrolled away from. Record the last-seen selection and revision even when
  the input is not attached yet, or a later layout call looks like a change.
- **`addPostFrameCallback` does not request a frame.** The retry loop only ran
  while something else kept frames coming; on an idle surface attempt 2 never
  fired. Queue the retry and call `ensureVisualUpdate()`.
- Evidence: `test/editing/editable_document_test.dart` ("default scrolling
  keeps the editing caret inside the viewport"). The drag-autoscroll test now
  asserts the scroll does not continue down, since an edit may reveal its
  caret above.

## engineer — 2026-10-03 — Mirror: iOS single taps resolve after the double-tap window (Nexus mention cards)

Mirrored from Nexus `LEARNINGS.md` (arodriguez47/nexus#267).

- **On iOS, `HomericEditableParagraph` resolves a single tap only after the
  double-tap timeout**, so `onSingleTap` fires one `kDoubleTapTimeout` after
  the tap. A widget test that taps and then pumps without advancing time
  never sees the tap land; pump `kDoubleTapTimeout` first.
- **`onSingleTap` only covers taps on a paragraph.** Consumers that open
  transient UI from a tap (Nexus mention cards) need their own outside-tap
  dismissal, such as a `TapRegion`: taps in the gutter or empty scroll area
  reach no paragraph handler, and touch sends no hover exit.
- **Share the hit test between hover and tap.** Nexus reports both through
  one `reportMentionAt` over block geometry, so the staleness check
  (`geometry.isCurrent` plus re-resolving the mention) stays identical.

## engineer — 2026-10-04 — Mirror: typed fences span blocks (Nexus typed code fences)

Mirrored from Nexus `LEARNINGS.md` (arodriguez47/nexus#270).

- **A writer cannot type a newline into a Homeric paragraph.** Return always
  splits the block, so any multi-line markdown construct a consumer
  recognises (fenced code, and anything like it) arrives as consecutive
  blocks, never as one block containing `\n`. Consumers must detect it across
  blocks and decorate each block by its role; Nexus does this with
  `journalTypedFenceRoles` plus per-block decorations.
- **Fixtures with `\n` inside one block test only imported content.** The
  single-block fence contract (zero-length hide on fence lines, `code` style on
  the body; homeric#46 investigated it) holds, but it never covered what
  typing produces.
- **Collapsing a hidden block is not possible yet.** Hiding all of a fence
  line's text leaves an empty paragraph. A block-level collapse would be the
  Homeric-side follow-up if consumers need it.

## engineer — 2026-10-05 — Document geometry is a revocable capability with a pushed signal

**What:** Margin annotations need content beside any mounted block, outside
the paragraph whose overlay cannot hit-test past its own bounds.
`HomericEditableDocumentState.documentGeometry` publishes, for laid-out rows
only, a `LayerLink` per block, block and range rects in that link's space,
and `globalOrigin` for putting several blocks in one shared space.
`documentGeometryChanges` fires post-frame, coalesced, when any row lays out,
mounts or unmounts. Scrolling and paint-only changes never fire it.

- **Followers must paint after the editor.** Flutter requires a link's
  leader to paint before its followers ("LeaderLayer anchor must come before
  FollowerLayer in paint order"), so a following widget is a later `Stack`
  child, never an earlier one. Use `showWhenUnlinked: false`: rows in the
  cache extent are laid out but not painted, so their leader is absent.
- **Re-fetch on every signal.** Any row layout revokes the whole capability,
  and so does a document revision before the rows lay out. A text block can
  be in `mountedBlockIds` while `block(id)` is still null until its first
  geometry notice. A newly mounted block can cause two notifications in one
  post-frame pass.
- **`globalOrigin` moves with scrolling and does not revoke the capability.**
  Compare it only with values read in the same frame. Differences between
  blocks are scroll-invariant, which is all a cross-block solver needs.

## engineer — 2026-10-05 — Margin notes track blocks at composite time and re-solve on the signal

**What:** `HomericMarginLayer` (`package:homeric/margin.dart`) wraps each
block's notes in a `CompositedTransformFollower` on that block's link, so
scrolling and an edit above move the notes in the same frame as the text.
Offsets inside a block and collisions between blocks are re-solved after
`documentGeometryChanges`, so a reflow inside an annotated block lands one
frame late. Full-form heights are measured by an off-stage pass and handed
to an `AbstractLayoutBuilder` in the same layout, so the solver picks each
group's form before anything is shown. Full and compact forms are never
built side by side.

- **Mounting must not move what stays on screen.** A group's form depends
  on the next annotated block, and its position on the cascade from the
  previous one. The editor mounts only near the viewport, so a fresh solve
  per frame let an on-screen note compact or jump when a neighbour mounted.
  `MarginLayoutMemory` keeps placements of unchanged blocks across solves.
  Blocks that mount below are solved under the kept notes and never reopen
  them. Blocks that mount above are limited by the first kept note. Any other
  change reopens the block before it. The remaining instability is a newly
  mounted block above whose compact previews alone overrun the kept notes.
  It falls back to a fresh solve and is visible only when that cascade is
  taller than the cache extent.
- **Pending is not unmounted.** In a frame where the host rebuilds the layer
  after an edit but before the rows lay out, every text block's geometry is
  null. Dropping the notes would blank the margin for a frame. The layer
  keeps the last placements for that frame, because followers already carry
  the block movement, and re-solves on the signal that follows.
- **Clamp the overlay where its size is known.** The expanded note and the
  composer clamp inside the viewport in the canvas's `performLayout`, using
  the block's offset in the layer read at build. They then travel with their
  block while scrolling until the next solve.

## engineer — 2026-10-05 — Never read ancestor geometry while building

**What:** `HomericMarginLayer` called `localToGlobal` on itself in `build`,
and the document's `globalOrigin` closures, which also walk up the render
tree. Nexus gives the layer a `GlobalKey` to reach `focusNote`. A page
transition then wrapped the editor and the layer in a new `RenderTransform`
inside a `LayoutBuilder`. The re-parented layer rebuilt in that layout
callback, while the transform had never been laid out, and the walk hit
"RenderBox was not laid out". The same thing happens in an ordinary build
pass whenever a parent inserts a render object above a keyed child. Checking
only the layer's own `hasSize` cannot catch it: the reparented box keeps its
old size.

**Fix:** build reads only block-local geometry, such as links and range
rects. Block positions relative to the layer are read post-frame, when every
ancestor is laid out: in the `documentGeometryChanges` listener, which the
document already defers out of the frame, and in one coalesced post-frame
pass after every layer build. That pass rebuilds only when the values
differ. Origins are mapped into the layer's own space through one inverted
transform, so a transform shared by the editor and the layer cancels out. A
scaled transition no longer skews the margin's x offset. The layer's size
for overlay clamping is taken from its own layout constraints in the same
frame, not read at build.

**Rule going forward:** treat `build` as possibly running inside a layout
callback. Never call `localToGlobal`, `getTransformTo` or `size` on
ancestors, or on anything reached through them, from `build`. Read shared
space post-frame and correct in the next frame. Do not paper over it with a
`hasSize` guard on the read target. This supersedes the "read at build"
detail in the 2026-10-05 margin entry above.

## engineer — 2026-10-05 — Overlay activation and replaced host subtrees need explicit identity

**What:** the first margin consumer (Nexus annotations) hit two gaps. An
expanded note reacted to Enter, Space and the semantics tap but not to a
pointer, so touch users could never activate it a second time to open the
editor. And replacing one `HomericMarginComposer` with another in a single
rebuild reused the old composer's elements and focus scope: the new field
never took focus and the old field's state leaked into the new composer.

**Fix:** the expanded card is wrapped, inside its `TapRegion`, in the same
outermost opaque `GestureDetector(onTap:)` that resting notes use. Being the
shallowest tap recognizer, it loses the arena to any descendant that claims
the tap (a host button), and to the scroll view's drag once the pointer
crosses the slop. A composer now has an identity: an optional host `id`,
or `blockId` + `range` when both ids are null. A different composer gets a
new `FocusScopeNode` and a generation key on its `FocusScope`, so its
subtree is built fresh; the retired scope is disposed post-frame, the new
one takes focus, and the pre-composer focus target is kept for removal.

**Rule going forward:** every activation path the keyboard and semantics
offer must also exist for pointers, tested with a touch gesture that has no
preceding hover. When a host can swap one "open thing" for another of the
same type, define identity in the API and key the subtree on it; a
`Builder` that merely rebuilds is not a fresh instance. In widget tests,
once a tap recognizer shares the arena with a drag, a single large `moveBy`
is consumed crossing the slop and scrolls nothing; drag in steps.

## engineer — 2026-10-05 — Mirror: a margin beside a column-wide scrollable needs its own scroll (Nexus margin notes)

Mirrored from Nexus `LEARNINGS.md` (branch `t3code/margin-annotations-design`,
margin-annotations U7). The re-parenting half of that entry is covered here by
"Never read ancestor geometry while building" above.

- **The space beside a centred editor does not scroll it.** The editor's
  `Scrollable` is column-wide and `Align` hit-tests only its child, so a wheel
  over either gutter moved nothing, before any margin existed. A host that
  puts `HomericMarginLayer` beside the column must forward gutter scrolls
  itself: a translucent full-width `Listener` that registers wheels with the
  pointer-signal resolver (which honours the FIRST registration, so the prose
  scrollable or an expanded note's own scroll view still wins where it is
  hit), and drives `ScrollPosition.drag` with a fling for trackpads, which
  send pan-zoom events rather than `PointerScrollEvent`s.
- **Geometry assertions must outlast a host's entry transition.** Nexus scales
  the column 0.97→1 over 1200 ms after an entry switch; a rect read 200 ms in
  is ~1.7% small. Read geometry once any wrapping transform has settled.

## engineer — 2026-10-05 — Mirror: a focused node that unmounts sends no blur (Nexus margin note editor)

Mirrored from Nexus `LEARNINGS.md` (branch `t3code/margin-annotations-design`,
margin-annotations U8). Relevant to every Homeric overlay that hosts a field
(the margin composer, selection menus).

- **Detaching a focused node notifies nobody.** `FocusAttachment.detach`
  unfocuses the node and marks it detached: its own listeners and its
  ancestors' `Focus.onFocusChange` never hear that focus left. A host that
  saves on blur loses text when its composer is removed; flush on an explicit
  close. An ancestor `onFocusChange` used as a "focus is inside X" flag goes
  stale when a focused descendant unmounts; read `FocusManager.instance`
  instead.
- **`autofocus` is a no-op while the scope already has a focused child.** A
  field mounted with `autofocus: true` beside a focused editor, or while
  Homeric's selection menu is handing focus back to the paragraph, does not
  take focus. Request focus a frame after mount.
- **`addPostFrameCallback` does not ask for a frame**, restated from the
  2026-10-03 caret entry: a restore scheduled by an event that changes no
  widget state runs only at some unrelated later frame unless the caller also
  calls `ensureVisualUpdate()`.

## engineer — 2026-10-05 — Mirror: consuming margin geometry from a host (Nexus margin notes U9)

Mirrored from Nexus `LEARNINGS.md` (branch `t3code/margin-annotations-design`,
margin-annotations U9). The library-side points of that entry already live in
the three 2026-10-05 margin entries above; these are the host-side ones.

- **A note that is not placed cannot take focus.** `focusNote` returns false
  for a note whose block is not mounted. A "go to the note" command must
  first scroll the source in without moving the selection (Nexus's
  `revealBlockRange`: scroll-only, verified against painted geometry, bounded
  attempts), then retry `focusNote` for a bounded number of frames.
  `revealCanonicalRange` would select the passage and break "Escape returns
  the caret where it was".
- **Do not fix the one-frame reflow lag with a per-frame solve.** Hosts see a
  note land a frame after an edit reflows its block; that is the
  signal-driven re-solve working, and solving every frame brings back the
  jumps `MarginLayoutMemory` prevents.
- **Feed the layer and any "detached notes" list from one partition.** Nexus
  computes both from a single `marginNotePartition`, so a note whose passage
  was deleted leaves the margin and appears below in the same frame, never in
  both or neither.

## engineer — 2026-10-05 — An overlay menu must join the editor's TextFieldTapRegion, and `tester.tap` cannot prove it

- **Symptom (macOS app):** right-click menu Cut/Copy/Paste did nothing.
  Pre-existing since 0963f3d (touch chrome added `TextFieldTapRegion
  .onTapOutside -> _dismissContextMenu`); present in pinned b6bddcd.
- **Cause:** `ContextMenuController` puts the menu in the root overlay,
  outside the paragraph's `TextFieldTapRegion` group. A pointer-down on an
  item is a "tap outside", which dismisses the menu, and the item unmounts
  before pointer-up. Flutter's own `SelectionOverlay` wraps its toolbar in
  `TextFieldTapRegion` for this reason; Homeric's `_showContextMenu` now does
  too.
- **Why the tests missed it:** `tester.tap` sends down and up with no frame
  between them. The arena already holds the button's recognizer, so the tap
  fires even though the menu is gone. Any overlay-activation test needs a
  `createGesture(kind: mouse)` with a `pump()` between `down` and `up`.
  Evidence: `test/editing/editable_paragraph_test.dart` ("a real mouse
  click on a menu item survives frames between down and up"), plus Nexus
  `test/widgets/journal_context_menu_clipboard_test.dart`.

## engineer — 2026-10-06 — An edit at an inline slot needs the caret's side and the edit's range

- **Symptom (Nexus journal):** a footnote marker is a slot painted after its
  anchor character. Backspace with the caret drawn *after* the superscript
  deleted the period *before* it, and text typed before the marker landed
  after it.
- **Cause, part 1:** one document offset has two caret stops at a slot
  (`HomericCaretAffinity.upstream` before it, `downstream` after it). A
  consumer rule that reads only the offset treats both stops the same.
  Interceptors must read `selection.affinity` whenever the edit touches an
  offset where a slot sits.
- **Cause, part 2:** a block-local delete reached interceptors as `preDelete`
  with `forward: null` and only the pre-edit selection. A collapsed selection
  cannot tell backspace from forward delete, so a consumer had to guess which
  character was going. `HomericEditorCommand.edits` now carries the
  `CanonicalTextEdit`s `applyBlockEditBatch` is about to apply.
- **Margin follow-ons from the same pass:** `HomericMarginLayer` takes a
  `sourceHoveredNoteId` so a host can grow a note while its source text is
  hovered; a pointer on a note outranks it. A focused resting note shows a
  short rule in the gutter and grows like a hovered one. The old outline box
  read as a form field around the text.
- Evidence: `test/margin/margin_layer_test.dart` ("a note grows when its
  source text is hovered", "a focused note shows a gutter rule, not a box,
  and grows"); Nexus `test/widgets/journal_footnote_test.dart` ("typing and
  deleting at a footnote marker follow the side of the marker the caret is
  drawn on").

## engineer — 2026-10-09 — Mirror: `placeholderText` is focus-gated (Nexus values view)

- **Lesson (Nexus `LEARNINGS.md`, branch `claude/nexus-values-view-redesign-dec04d`):**
  `HomericEditableParagraph.placeholderText` paints only while the block is
  empty, holds a local selection, has focus, owns input, and is not
  read-only. A widget test asserting a placeholder must focus the editor
  first.
- **Verified against `main` at bf609da** (`editable_paragraph.dart`,
  `placeholderVisible` in `build`). The Nexus note pins c242dc2, which is
  not reachable from Homeric's `origin`; the gate itself dates from 1babe47.
- **Shape:** one line (`maxLines: 1`, `softWrap: false`, clipped), laid
  over `blockRect` inside `IgnorePointer`, keyed
  `homeric-placeholder-<blockId>`. It never enters content, layout,
  selection geometry, clipboard, or history.
- **Correction to the Nexus wording:** the placeholder is not absent from
  semantics. Its `RichText` sits in `ExcludeSemantics`, but the same string
  is the `hint` of the editable's own semantics node while visible. Assert
  on that node's `hint`, not on a separate label.
- Evidence: `test/editing/editable_paragraph_test.dart` ("placeholder is
  layout-neutral, pointer-transparent, and uses the editable semantics
  node", "placeholder visibility follows eligibility and one real input
  history unit").

## engineer — 2026-10-13 — A row decoration aligns to the first baseline, never to the line box

- **Lesson:** centring a glyph (the block grabber) on the first line's box
  leaves it floating against the text, because body text sits on its
  baseline, low in a tall (1.7×) line box, and the glyph's own font has
  different ascent/descent. Any host formula for "line centre" also breaks
  per font, scale and block kind. Read the content's real first baseline
  in layout and put the glyph's baseline there instead.
- **Shape (Homeric):** `HomericBlockGrabberStyle(alignment:
  HomericBlockGrabberAlignment.firstBaseline)` swaps the row's `Row` for a
  two-child render box that lays the content out first (same tight width,
  unbounded height as `Expanded`), then offsets only the grabber by
  `contentBaseline - grabberBaseline`. Text never moves; a block without a
  baseline falls back to `blockGrabberCenterY`.
- **Gotcha:** inside `performLayout` read baselines with
  `child.getDistanceToBaseline(baseline, onlyReal: true)`;
  `getDistanceToActualBaseline` asserts outside a baseline pass. Tests that
  read a baseline after layout wrap it in
  `RenderObject.debugCheckingIntrinsics = true`.
- Evidence: Homeric `test/editing/block_grabber_baseline_test.dart`; Nexus
  `test/widgets/homeric_journal_editor_session_test.dart` ("grabber sits on
  the first text baseline", every block kind at 1× and 2× text scale; fails
  by 40-90px with `center`).

## engineer — 2026-10-19 — Writing features live in Homeric as opt-in plugins, not in each app

- **Lesson:** the same writing detail built inside one app never reaches the
  next. Histos had `--` em dashes and Sprintnotes rebuilt them, while only
  Sprintnotes got curly quotes and the ellipsis. A writing rule that does not
  depend on an app's data model belongs in Homeric's `package:homeric/writing.dart`
  as a `HomericWritingFeature`. `HomericWritingKit.standard()` installs every
  host-free feature, so an app on the standard kit gains a new one by bumping
  Homeric and opts out by id (`without: {'smartPunctuation'}`).
- **Shape:** a feature is built only on public controller seams (command
  interceptors, prepared commands with a literal undo checkpoint). A host with
  its own interceptor chain (Histos's journal) calls
  `HomericSmartPunctuation(...).sessionFor(controller).prepare(command)` at the
  point the rule belongs in its chain, rather than `installOn`. Rules whose
  output is the host's model (what a `---` divider *is*, what an annotation
  stores) stay in the host until the representation is shared.
- **Gotcha:** "is this code?" at the caret must read the run plain typing
  joins (the run *before* the caret), not the run at the caret offset, or a
  `code` run's end is mistaken for plain text.
- Evidence: Homeric `test/writing/smart_punctuation_test.dart`; Nexus
  `test/utils/homeric_journal_typed_breaks_test.dart` ("Homeric smart
  punctuation in the journal").

## writing-module — 2026-10-19 — Syntax and presentation live in the writing module too

- **What moved:** typed note syntax (`HomericSyntax`: markdown, `[[links]]`,
  `#tags`, to-dos, dividers, asides, comments, annotations, footnotes,
  strikes, drop caps, images), wrap keys, footnote punctuation, typography,
  list glyphs, writing width and focus dimming. Apps keep their own chrome:
  margins, bubbles, the `[[` card menu, footnote placement, settings.
- **Shape:** decoration specs stay opaque. `HomericSyntax` emits
  `HomericMarkSpec` kinds and slot specs; each host styles them in
  `resolveStyle` / `slotBuilder` and paints washes with its own
  `HomericSyntaxPaint` colours. Options switch each form off per app.
- **Rule:** a host that stores marks as attributes (Histos's `nexus_*`)
  adapts at its edge rather than converting stored notes. Linked titles read
  whole (`HomericWikiLinks.readable` cuts only when a host passes
  `maxTitle`); writers shorten links with `|words`.
- **Gotcha:** setting the drag grabber width to 0 inside a card changes card
  heights, so a host that hides the grabber keeps its width and clips it.
- Evidence: `test/writing/writing_features_test.dart`,
  `test/writing/note_marks_test.dart`; Sprintnotes
  `test/writing_focus_test.dart`.

## engineer — 2026-10-21 — Decorations hug glyphs; only the selection keeps the line shape

- **Symptom:** a `{{passage|note}}` underline wrapping after a space ran
  from its last word on to the column edge (Sprintnotes Echo card), and
  Histos's annotation wash did the same.
- **Cause:** paint layers resolved through `rectsForRange`
  (`BoxWidthStyle.max`, the selection shape). That box keeps the space
  hanging at a soft wrap, and the engine reports that space stretched to
  the column edge. `BoxWidthStyle.tight` alone still includes the space.
- **Rule:** decorations use `ParagraphGeometry.inkRectsForRange` (tight
  boxes per line, trimmed of spaces at each line's ends); this is
  `PaintLayer`'s default (`PaintLayerFit.ink`). Selection paints and reports
  (`globalSelectionRects`) with `PaintLayerFit.line` / `rectsForRange`, so
  a wrapped selection stays gapless. Block geometry `rectsForRange` (host
  margin anchors, hit tests) is ink: hover areas match what is drawn.
- Evidence: `test/render/paint_layers_test.dart` ("a range wrapping across
  lines hugs its glyphs"); homeric#63.

## engineer — 2026-10-21 — A scaled host: measure against the viewport in its own units

- **Symptom:** with Histos zoomed to 150% (an app-wide zoom that lays the
  app out smaller and paints it scaled), a click in the lower half of the
  journal scrolled the page, selection drags autoscrolled from mid-page,
  and a drag across blocks stopped short of each line's end.
- **Cause:** `localToGlobal` and pointer positions are in window units, so
  under a scale they are longer than the editor's own. The caret reveal
  subtracted the viewport's window top from the caret's window top and
  compared that with the viewport's local height; the autoscroll band and
  the selection hosts' block rects were "window top-left & local size".
- **Rule:** compare against a viewport in its own units:
  `render.globalToLocal(windowPoint)` against `render.size`. A rect that is
  hit-tested or clamped in window units is the drawn rect,
  `MatrixUtils.transformRect(render.getTransformTo(null), Offset.zero &
  render.size)`. "Window top-left & local size" rects stay correct only
  when a consumer turns the top-left back with `globalToLocal` and keeps the
  size, never when it reads their far edges in window units.
- Evidence: `test/editing/scaled_host_test.dart` (each case fails on the
  old math); Histos zoom (nexus app_zoom).

## engineer — 2026-10-21 — iOS Smart Dashes rewrite the hyphens Homeric's rules match

**What:** On iPhone, Sprintnotes could not make `---` (divider) or `--` (em
dash) at a line start; a `- ` became a bullet that then took every further
dash. The text input session used Flutter's default configuration, which
leaves UIKit Smart Dashes on, so UIKit replaced hyphens itself before the
writing layer's `--` / `---` rules saw them. Histos had already hit this and
turned Smart Dashes off in its own configuration (nexus `913ef98`).

**Fix:** `HomericTextInputSession.defaultConfiguration` turns Smart Dashes off,
so every host gets the hyphens as typed. `HomericSmartPunctuation` also lets a
`-` typed on an empty `- ` bullet line become an em dash, so `- --` still
reaches a divider.

- **A platform text service that rewrites characters competes with any
  typed-syntax rule.** When Homeric owns a rule, turn the platform's version off
  in the input configuration rather than chasing its replacements.
- Evidence: `test/input/text_input_session_test.dart` (iOS group, "dashes typed
  at a line start on the soft keyboard"), `test/writing/smart_punctuation_test.dart`
  ("dashes typed at a line start with a hardware keyboard").

## editor-architect — 2026-10-22 — The iOS boundary sentinel is a line break; the edit menu is UIKit's

**What:** Sprintnotes on iPhone showed no edit menu on a press, no spell check
and no sentence capitals. Homeric owns its gestures, so nothing opens a menu
unless Homeric asks; touch only asked from a handle tap, and a focused iOS long
press did nothing (the earlier plan expected UIKit to take it, and UIKit never
sees the press). Capitals were off because Flutter's default is
`TextCapitalization.none`.

**Fix (homeric#68):**
- Touch opens the menu as Notes does: caret tap toggles, a tap inside the
  selection toggles, double tap opens it on the word, a focused long press
  carries the caret under the finger (loupe clamped to the block) and opens it
  on lift, and a released handle brings it back. Teardown and cancel paths end
  drags silently.
- On iOS 16+ the menu is `SystemContextMenuController`. Every editing item is
  a custom action through the paragraph's intents. UIKit's own Cut/Copy/Paste
  act on the hidden platform value (one block of raw source, deltas that
  reject `\n`), so they would drop multi-block selections, multi-line paste
  and host paste handlers. Look Up / Search Web / Share only read that value,
  so they stay native for single-block selections. The engine builds only the
  items it is sent: AutoFill and Scan Text cannot be offered.
- The sentinel is `\n`, not U+200B. UIKit's sentence detection treats a
  zero-width space as text, so a block start would not capitalise and Smart
  Quotes would close there. Newline checks now run on the block text after
  stripping the sentinel; Return still arrives as `performAction`.

**Rule going forward:** the platform value is UIKit's whole idea of the
document. Pick the sentinel for what UIKit infers from the context before the
caret (capitals, quotes, predictions), not only for deletability. Route menu
actions through Homeric intents; never let UIKit edit the hidden value
directly. Evidence: `test/editing/edit_menu_test.dart`,
`test/input/text_input_session_test.dart` (iOS group). Device check pending.

## engineer — 2026-10-22 — A placeholder always breaks; glue marks with a glyph

**What:** In Sprintnotes a footnote number or note flag at the end of a
sentence could wrap onto its own line with the period after it. SkParagraph
allows a line break on both sides of every placeholder (U+FFFC). A U+2060
word joiner next to it does not change that (checked in a probe).

**Fix (homeric#72):** a decoration spec that implements `HomericGluedSlot`
(footnote and annotation marks) is not a placeholder. It is one U+202F (narrow
no-break space, UAX#14 class GL, glues on both sides) at a 0.01 font size with
`letterSpacing` equal to the child's width, so its advance is the child's
width. The child is centred on that glyph's line, from the line's baseline
metrics. `slotRectsIn` is the single source of slot rects for painting and
`ParagraphGeometry.slotRectAt`. A widget slot is still one view unit, so the
ViewMap is unchanged.

**Rule going forward:** use a glued slot for any inline mark that must not
start or end a line on its own; use a placeholder only for content that may
wrap freely. Glued slots must stay a single line high (the glyph's box sits
on the baseline). Evidence: `test/render/glued_slot_test.dart`.
## editor-architect — 2026-10-22 — Homeric draws its own iOS loupe; a focused long press asks for touch chrome

**What:** Flutter 3.47 only ships the pre-iOS 17 `CupertinoTextMagnifier`
(small oval, tinted border, no zoom). Homeric's adaptive touch configuration
now resolves to `homericAdaptiveMagnifierConfiguration`: `HomericTextMagnifier`
on iOS (104x74 stadium, 1.25x, hairline edge, soft shadow, 30pt above the
line center), Flutter's default elsewhere. `RawMagnifier` paints its shadow
above the lens, so the loupe needs `Clip.hardEdge` or the lens turns grey.
The document magnifier lives in the touch overlay, which only exists once
touch chrome is requested; a focused iOS long press now requests it first,
or the first long press after a caret placed another way shows no loupe.

**Rule going forward:** Keep the configuration a single top-level const (the
overlay recreates on a non-identical configuration). Any new touch gesture
that shows the document magnifier must request touch chrome before it.
Mirror selection-geometry and editor-architecture learnings in Homeric and
Nexus in the same change.

**Update — system loupe:** On iOS the configuration now builds
`HomericSystemLoupe`, which asks the app over `homeric/loupe` (`begin`,
`move`, `end`; finger and caret in Flutter view points) for UIKit's own
`UITextLoupeSession` over the Flutter view, so it gets the system look
(Liquid Glass on iOS 26). An app whose iOS side doesn't answer, or answers
`begin` with false, gets the drawn `HomericTextMagnifier` from then on. The
Swift side lives in each app's Runner (Homeric has no native code).

## engineer — 2026-10-24 — A shape with ends needs one rect per line, and a seed that ignores size

**What:** `==highlights==` became a marker stroke (chisel ends, overshoot,
wobble). `inkRectsForRange` returns one box per font run (tight boxes), so
`==a *key* idea==` arrived as three rects on one line and drew three strokes
with seams. Seeding the wobble from the rect's size made every stroke jump to
a new shape each time a width crossed a pixel (window resize, text scale) and
on every keystroke inside the highlight.

**Fix:** `PaintLayerFit.inkLine` joins the ink boxes of each visual line
(`joinLineBoxes`) before the painter sees them. The marker's wobble is value
noise sampled by distance along the stroke, seeded only by which highlight it
is in its block (block id hash + ordinal), so moving a stroke moves it and
widening it extends it without reshaping what was drawn.

**Rule going forward:** a painter that draws anything with ends or
randomness uses `inkLine`, and never seeds from geometry. Evidence:
`test/writing/marker_stroke_test.dart`.

## editor-architect — 2026-10-28 — Line focus carries its line across a keystroke

**What:** Line focus dimming learns where the caret's visual line runs from
the paragraph's layout (`observeGeometry`, called while the overlay builds,
notifying after the frame). Paint layers are derived at build, before that
layout. Each keystroke bumps the document revision, so the stored line went
stale and `_activeRangeFor` fell back to the whole paragraph: the caret's
paragraph lit up for one frame on every key, a flicker while typing.

**Fix:** a stale line witness carries across the edit. Its end moves by how
much the block's length changed, and it widens to hold the selection, until
the new layout reports the line. What remains is a keystroke that wraps a
word onto the next line: that word settles one frame late, with the reflow.

**Rule going forward:** anything derived at build from layout geometry is a
frame behind an edit. Carry the last measured value through the edit; never
fall back to a wider default for that frame. A frame-exact fix would resolve
the line at paint time inside `paintLayerBand`. Evidence:
`test/writing/focus_dim_line_typing_test.dart`.
## engineer — 2026-10-28 — Touch handles hang from the foot of the line

**What:** On iPhone both selection handles drew one line above the selection.
Flutter's `SelectionOverlay` places each handle relative to its layer link's
leader, and EditableText puts that leader at the selection point, which is the
bottom of the caret's line. Homeric's `CompositedTransformTarget` for each
endpoint covered the caret rect, so the leader sat at the caret's top and the
iOS handles (anchored at the line's foot) moved up by a line height.

**Fix:** The endpoint target sits on the caret's bottom edge. Once the handles
hang below the line, a drag that feeds the raw fingertip into hit testing pulls
the selection onto the next line, so a handle drag keeps the finger's vertical
distance from the line's middle from where the drag began (as EditableText
does). The drawn edit menu gets a `secondaryAnchor` under the selection plus
the handle height, so without room above it doesn't cover the handles.

**Rule going forward:** anything that feeds `SelectionOverlay` uses Flutter's
selection points (the caret's bottom), never the caret rect's top-left. Touch
drags of a handle map `finger + grab offset`, not the finger. Evidence:
`test/editing/editable_document_test.dart` "iOS handles stand on the selected
line".

## engineer — 2026-10-29 — Marks centre on the letters, measured from the ink of an x

**What:** Bullets, to-do boxes and grips were placed from line metrics
(line height, ascent), so they sat low against lower-case text and drifted
further at large text sizes. A mark reads as level with its line when its
middle meets the middle of the lower-case letters: baseline − x-height / 2.
Flutter exposes ascent and descent but not x-height, so `HomericLetterMetrics`
measures it per face from the ink of an `x` (alpha ≥ 128, drawn at 96px with
a probe style that keeps only what shapes the glyph, never the host's paint),
or takes a host's registered `sxHeight` so the first frame is exact. Fonts
that load later re-measure (systemFonts listener); a measurement started
before that is discarded by identity, never stored.

**Rule going forward:** anything placed beside a line (marker, box, grip,
tick) derives its vertical centre from `midlineAboveBaseline` at the current
`TextScaler`, and its size and the list gutter (`HomericListLine.stepFor`)
scale with the same scaler. Never position from a fixed offset or line
height. Lay out a mark with `copyWith(inherit: false)` of the line's style so
its leading matches the paragraph. Prove changes across the real range
(text scale 0.55–3.1). Evidence: `test/render/letter_metrics_test.dart`,
`test/writing/list_mark_test.dart` (homeric#83).

## engineer — 2026-10-31 — A keyboard accessory row is part of the keyboard

**What:** Flutter has no `inputAccessoryView`; a row drawn over the touch
keyboard (`HomericKeyboardFormatBar`) is a widget above the Navigator,
positioned at `viewInsets.bottom`. Drawn alone it covers the last 44pt of
every page, and the caret can hide under it. The row instead adds its height
to `MediaQuery.viewInsets.bottom` for everything beneath it, as UIKit counts
an accessory in the keyboard's frame, so scaffolds and editors make room
with no per-page change. It shows only while a paragraph of a document holds
the primary focus (`HomericEditableDocument.ofPrimaryFocus`, which answers no
for a composer inside the document) and the keyboard is up. Its keys never
take focus, and the row is a `TextFieldTapRegion`, so a press keeps the
selection's handles and the keyboard.

**Rule going forward:** anything pinned to the keyboard joins the keyboard's
inset rather than overlaying the page; pages keep reading
`viewInsets.bottom > 0` as "keyboard up". A press that acts on the word at a
caret selects the word first and puts the caret back afterwards, or the next
key replaces the word. Evidence: `test/writing/keyboard_format_bar_test.dart`.

## engineer — 2026-11-01 — A relayout that moves nothing must not end a touch drag

**What:** On iPhone, Capture in Sprintnotes could not grow a selection: touching
a handle hid both handles at once. A `^^` drop cap's gap is a widget slot whose
`Decoration` hosts rebuild on every build, and `SlotSegment ==` compared
decorations by identity, so `ParagraphSource` never matched and the paragraph
reshaped every frame its host rebuilt. Every relayout bumps `layoutGeneration`,
and a generation change on the stationary paragraph revoked the handle drag
(and a long-press caret drag).

**Fix:** `SlotSegment` compares its widget decoration by value (kind, block,
range, inclusivity, spec). `RenderHomericParagraph.layoutShape` (size, the
shaped source including view map and segments, line metrics, inline child
offsets) lets a relayout with an equal shape keep a drag going; a real reflow,
or a fold that moves which offset sits where with the same view text, still
revokes it. Tests: `iOS handle drag outlives a relayout that moves nothing`,
`a widget built afresh with an equal spec is the same slot`, `layout shape`.

**Rule going forward:** `layoutGeneration` says a layout ran, not that anything
moved; compare shapes before revoking gesture state. Payloads on widget slots
need value equality, and a host's idle note should not relayout: watch
`layoutGeneration` across idle pumps when a view animates.

## engineer — 2026-11-09 — A caret beside a hidden delimiter has two places

**What:** In Sprintnotes, with `**Every**` opening a paragraph and its marks
folded, a caret just after the hidden `**` drew at the line's start. Backspace
there did nothing (`HomericMarkDeletes` stepped over the folded `**`, found the
block's edge and swallowed the key), where the eye expected the paragraph to
join the one above. Markdown marks revealed only the delimiter holding the
caret, half-open, so offsets 0 and 2 drew in the same place with different
meanings.

**Fix:** `HomericSyntax.decorationsFor(caret:)` shows both delimiters of a
`**bold**`, `*italic*`, `` `code` `` or `==highlight==` while the caret is in
`[start, end)`, as asides, strikes and annotations already did; just after the
closing delimiter the mark folds again. `HomericMarkDeletes` joins the blocks
when only folded marks stand between the caret and the edge (a host that keeps
marks drawn).

**Rule going forward:** a folded range must never leave two caret offsets that
draw in one place with different key behaviour. Either reveal it while the
caret could be on either side, or make every key treat it as absent.

## engineer — 2026-11-10 — Text slots draw hidden source as words, not a box

**What:** A widget slot is one U+FFFC placeholder: one box that cannot wrap
and does not take the line's style. A host that wants a hidden range (a
`[[target|Label]]` link in a heading) to read as words in the line now gives
its `replace` decoration a spec implementing `HomericTextSlot` (a marker on
`ReplacementContent`). The words are real view text: they wrap, the run style
resolver styles them, and the `ViewMap` folds them so the caret steps over
them and a tap on them lands on an edge of the source. `deriveViewText` and
`ParagraphSource` list them as `textSlots`; a revealed one is not listed.

**Spelling fence:** spelling reads view text, so it used to read the words,
and a fix mapped back with `toDoc(start, -1)` / `toDoc(end, 1)` would replace
the whole hidden source. Spelling now reads each text slot as U+FFFC of the
same length, drops any report that reaches into one, and maps a word that
only touches one with the assoc that keeps to its own side, so a fix never
takes in `[[t|` or `]]`.

**Gestures:** Homeric's paragraph has no recognizers; a tap on words goes to
the selection plane and moves the caret, which reveals the source.
`HomericEditableParagraph.textSlotBuilder` is called once per ink rect of
each text slot drawn as words and placed right above the selection plane, so
an opaque `GestureDetector` there takes the tap and the selection stays put.

**Trap:** a zero-length hide that starts where a replacement ends (the `]]`
after a label) joins the replacement's span in the `ViewMap`. A document range
ending at the label's end then maps inside the fold: `rectsForRange` on the
label alone comes back empty, and an inline over the label alone used to be
dropped. The same goes for an inline that ends after the `]]`, as emphasis
around a link does (`*[[t|Label]]*`: the italic ends after `]]`, inside the
fold). `deriveViewText` now keeps an inline that starts at or before
replacement content, and ends at its end or in the hides right after it,
covering the content. Only a replace over a non-empty range counts: content
inserted by a zero-length replace at an inline's end stays outside it.
Geometry for a text slot comes from its view range, widened in the document
to the folds around it.

**Second trap:** `Decoration.==` compares specs by identity, and a host whose
words come from live data builds a new spec on every derivation. A widget
keyed on the decoration is torn down on every rebuild, which drops a tap in
flight and the piece's State (hover cards, timers). Text slot pieces are
keyed by the slot's ordinal among drawn text slots and the line index.

**Rule going forward:** show hidden source as words through a text slot, not
a sized widget; reach its geometry through its view range, never through the
decoration's own document end; key anything built per decoration by place,
never by the decoration; and keep spelling and every other text reader off
the words, because they stand for source the writer cannot see.

## engineer — 2026-11-11 — Scribble needs a custom editor to answer iPadOS

**Symptom:** Apple Pencil handwriting (Scribble) did nothing over a Homeric
paragraph on iPad, while Flutter's own text fields (a search box) took it.

**Cause:** Scribble is a conversation, not a setting. iPadOS asks the app
which elements lie under the pen (`TextInputClient.requestElementsInRect`),
focuses one (`TextInputClient.focusElement`), and then places strokes,
scratch-outs and circle selections by the character rects of the focused
input (`TextInput.setSelectionRects`). `EditableText` answers all three
through its private `_ScribbleFocusable` and per-frame selection rects; a
custom editor on `DeltaTextInputClient` answers none, so the engine finds no
element and the pen is just a finger. Without rects, the engine's
`closestPositionToPoint` falls back to the current caret.

**Fix:** each `HomericEditableParagraph` registers a `ScribbleClient`
(bounds = the paragraph as drawn; in-rect = not read-only and the
paragraph is on the hit-test path at that point; focus = place the caret at
the pen as a tap would). The focused paragraph sends one rect per grapheme
with `publishGeometry(selectionRects:)` on iOS, only when the layout,
document or lease changed. Positions are block offsets plus the iOS
boundary sentinel, in the same space as the caret rect.

**Rule going forward:** anything that replaces `EditableText` must also
replace its platform conversations (Scribble, selection rects, placeholders
for Scribble's insert-space gesture, which Homeric still ignores). Rects sent
to the platform are in platform offsets, so they carry the sentinel. A
paragraph's overlay context is null on its first frame; tests pump once more.

## engineer — 2026-11-12 — Derived source text belongs inside the edit

**Symptom:** Enter after item 6 of a 7-item numbered list wrote a second
`7. `; the items after it never renumbered (Sprintnotes, reported on Mac).

**Cause:** a list number is source text, and only Enter knew how to count,
and only for the line it made. Every other edit (delete, move, drag, nest,
unlist, paste) left the numbers after it stale. Renumbering after the
commit would have been a second undo step, and Undo would land on the
broken numbers.

**Fix:** `HomericEditorController.addDocumentNormalizer`, a seam where a
writing feature appends steps to a forward edit's own transaction before it
commits (typed text, structural edits, host transactions, prepared
commands; never undo, redo or an open composition). The selection maps
through the appended steps. `HomericListNumbering` uses it to count every
run of numbered items in order.

**Rule going forward:** text that is derived from the rest of the document
but stored as source (list numbers, and anything like them) is kept right
by a normalizer, so the fix is part of the edit: one Undo, one committed
change, and the source the host saves and exports is already right.

## engineer — 2026-11-12 — A selection showed a drawn line marker twice

**Symptom:** selecting a bullet line in Sprintnotes showed the gutter
bullet and the raw `- ` side by side ("• - words"). Numbered lines, to-dos
and quotes did the same (number + `1. `, box + `- [ ] `, bar + `> `).

**Cause:** the editable paragraph reveals the source of every `replace`
decoration a selection touches (reveal-on-selection, so selected `**bold**`
shows its marks). A line marker the host draws somewhere else (the hang's
gutter, a to-do's box widget, the quote bar) does not know about that
reveal, so the drawn mark stays while its source comes back.

**Fix:** `HomericHeldUnderSelection`, an interface a `replace` spec can
implement: an expanded selection never reveals it; a caret or composing
range inside still does. `HomericListHangSpec`, the unhung list glyph, and
`MarkdownMarkHideSpec.lineMark` (via `markdownLineMarkHideReplacement`,
used for `> ` and `- [ ] `) implement it. `isMarkdownMarkHideDecoration`
still counts the line-mark spec, so source-visible mode shows it. A
selection ending at a line's start reaches that line as a collapsed piece,
so the held check reads the document's selection, not the piece.

**Rule going forward:** a marker folded out of the line and drawn as
something else takes a held spec. Marks whose source is the only thing
shown (`**`, `## `, `%%`) keep the plain hide spec and reveal as before.
## engineer — 2026-11-12 — A Windows input connection must name its view

**Symptom:** on Windows the editor showed a caret and took no letters at all
(Sprintnotes Quick Capture and the Capture view). Key events reached the
framework unclaimed, and a Material `TextField` in the same window typed
fine.

**Cause:** `HomericTextInputSession` attached with a `TextInputConfiguration`
whose `viewId` was null. The Windows engine (Flutter 3.47) routes typed
text by view, so a connection with no view got no
`updateEditingStateWithDeltas` and no legacy update either: the letters
were dropped in the engine, with nothing logged. `EditableText` sets
`viewId` from `View.of(context)`, which is why plain fields worked.

**Fix:** `HomericTextInputSession.viewId`, set by each editable paragraph
from `View.maybeOf(context)` beside the keyboard's brightness, and sent on
attach and through `updateConfig` when it changes. Any host that opens a
session without a paragraph has to set it too.

## engineer — 2026-12-07 — A shrinking viewport does not reveal the caret

**Symptom (Histos Journal, iPhone):** tapping low on a long entry, the
rising keyboard covered the caret; the first keystroke then snapped the
page up by about the keyboard's height in one frame. Separately, the
phone shell took its tab bar away on the keyboard's first frame, the
page grew, its scroll offset clamped, and the words dropped 23pt.

**Cause:** outside typewriter mode, `HomericEditableDocument` reveals
the caret only after an edit or a selection change while editing
(`_scheduleTypewriterFocus`); a viewport that shrinks under a still
caret is a forced layout, which deliberately never pulls the caret
back. (With `typewriterFocus` on, forced layouts do re-anchor the
caret line, so this only bites non-typewriter hosts.)

**Fix (host side, for now):** Histos's Journal session watches its
viewport height and, when it shrinks while editing with a collapsed
caret that was in view, scrolls by just enough to keep the caret one
line above the new bottom edge (post-frame, so it follows the keyboard
frame by frame). Bottom chrome is covered by the keyboard
(`KeyboardCoveredChrome`) instead of removed, so the page height holds
until the keyboard passes it. Probe: Histos
`test/views/journal_keyboard_steady_test.dart`.

**Rule going forward:** a caret that was visible stays visible when the
viewport shrinks; a caret the writer scrolled away from stays where it
is. If a second host needs this, move it into Homeric.

## Claude — 2026-12-09 — Flutter draws no hyphen, and fills a line with an overlong word

**Symptom:** a heading word wider than its line breaks on whatever
letter fills the line, with no hyphen. A soft hyphen (U+00AD) in the
word does give Flutter a break opportunity, but it draws nothing there.
A zero-width space after a drawn hyphen doesn't help either: when the
rest of the word is too long for any line, Flutter's line breaker fills
the current line with that word's letters rather than moving it down to
the break opportunity.

**Fix:** `homericHyphenBreaks` lays the text out the way Flutter will,
finds each line that ends inside a word, and moves that break back to
the last syllable break (Liang's TeX patterns) that still fits once a
hyphen is added. `homericHyphenDecorationsFor` then replaces the letter
before each break with `letter-\n`, which is view-only, so the stored
words never change. The hard break is what makes Flutter honour the
break. Hosts apply it only while the caret is outside the block.

**Also:** a `TextPainter` that is reused can answer `getLineBoundary`
with the line boxes of its previous text. Build a fresh painter whenever
the text changes between measurements.

## Claude — 2026-12-14 — A wash that fades words must land on ink, not on the paper

**Symptom:** focus dimming painted a flat wash of the page colour over
each dimmed line's rects. On a page that isn't one flat colour (paper
grain, a gradient) the wash shows as a faint box behind every dimmed
line.

**Fix:** `SolidWashSpec(color, inkOnly: true)`. The paragraph opens a
`saveLayer` around its glyphs and composites the wash onto them with
`BlendMode.srcATop`, so it changes only pixels the letters already
painted.

**Paint order:** layer one holds the glyphs, the slot children that
paint into the canvas, and the wash over the line's own box. A slot
child that composites its own layer (a `RepaintBoundary`) can't join
it, so it paints after `restore`, undimmed. Decide that per child
(`child.needsCompositing`), never from the paragraph's own
`needsCompositing`, or one boundary pulls every sibling out of the
layer. The ordinary overlays (underlines, marks) then go into a second
layer above every child, and the same wash fades them over the same
rects. Keep the wash to the line's own box in both layers: lines can
touch, and any reach below it (say, to catch an underline drawn under
the words) dims the next line's letters or marks too. An underline
below a dimmed line keeps its ink, as it did under the old flat wash.

## Engineer — 2026-12-17 — iOS Return can arrive ahead of the typing it separates

UIKit reports the Return action before it flushes the text deltas from the same turn. A single batch can include punctuation, a newline and the first letters of the next paragraph. The following batch can still name the text from before the split, a smart punctuation change or a Backspace that joined two paragraphs.

Keep the document’s input connection alive through a row change. Only its current owner may close it. Validate queued keystrokes against the exact text and caret the keyboard held, and discard that history on an external edit, selection change or blur. For regression coverage, replay the batches in Homeric’s `editable_document_test.dart` and type through more paragraphs than fit on an iPhone screen. Compare the saved text including paragraph breaks. A successful tap and a visible caret can both accompany missing letters.

Read-through taps should use the mounted paragraph’s hit test. `HomericDocumentGeometry.positionForGlobalPoint` chooses the nearest laid-out row and returns its canonical caret, accounting for scaling, soft wraps and hidden marks. Reacquire geometry after a layout change. Scanning every UTF-16 offset to find a nearby rectangle slows down long paragraphs.

## Engineer — 2026-12-18 — Keep the writing line visible through a keyboard resize

When a keyboard changes the space available for writing, call `preserveVisibleCaret()` on the mounted Homeric document before layout. It checks the focused, collapsed caret against the old viewport. A reader who has scrolled away keeps their place.

After a width change, measured paragraph heights can move the scroll anchor one frame after the first layout. Revealing the caret too early let that second adjustment push the last line above the screen. Let the queued height corrections settle before revealing it. On a phone, rotate with the keyboard up and check the whole line *before* typing. A keystroke can hide the bug by triggering another reveal.

An explicit jump back to a draft changes the scroll offset one frame before the caret paints at that offset. If the keyboard shrinks the viewport in that frame, the old rectangle still looks offscreen. Recheck the requested line after the jump, only while the selection and scroll position still match.

## Engineer — 2026-12-19 — Fit the painted caret to the visible text

A line box includes the space between lines. Size the visible stroke from the resolved font, text scale and alphabetic baseline. Keep the full line geometry for input, selection and scrolling. At a soft wrap, use the same affinity for the baseline, run and insertion point. A folded, empty heading needs its heading style before the first letter.

In Tayar, adding a LayoutBuilder only when a paragraph became a heading replaced the editor and lost the caret for a frame. Keep the editable paragraph under a stable parent. Check the first frame after typing the heading prefix, entering the first letter and deleting it.

A stroke centered on the tallest capital can leave the small capitals beside it at the bottom. Use the active face’s x-height and the local baseline to center the stroke on the smaller letters across styles. When the line limits its height, trim both ends by the same amount. Check the gaps above and below an x at different text scales. Comparing caret heights alone misses a displaced center.

On an empty line, the space template and its first typed letter have the same fractional strut bounds. Using the rounded paragraph height for the empty stroke changed its height by nearly a pixel on the first letter in OpenDyslexic. Use the template’s strut box for paint and leave the input rectangle alone.

A host may supply a placeholder in `resolveStyle` and the actual font in `paintStyler`. Use the style captured during shaping, including inherited font fields. Keep its index aligned with inline slots and take the run from the glyph used for placement. An offset inside a combining accent may advance into another run. Test a font change without changing the text and compare both sides of an accent.

## Engineer — 2026-12-20 — Test folded text at each visible caret stop

At a soft wrap, one insertion offset can have two line affinities. Several hidden offsets can also share a visible edge, while a glued superscript consumes one visible step. Walk the rendered stops in visual order, retain affinity for line commands, and check a round trip one key at a time. In Chrome, allowing the browser to move through its source-text input bypassed the rendered stops. A single Left moved the caret to the right when the source of a folded note opened.

A selection wash must use the selected glyphs' actual width. A maximum-width line box included unselected space after a wrapped word. Preserve the advance of selected spaces, and give a selected empty paragraph one space. Check both the rendered range and the saved source after replacement, deletion and undo. A correct-looking highlight can hide an unbalanced delimiter.

The shared checks live in `test/editing/keyboard_navigation_test.dart`, `test/render/glued_slot_test.dart` and `test/writing/mark_deletes_test.dart` in Homeric. Test folded text and deliberately opened source separately in both the VM and Chrome.

## Engineer — 2026-12-20 — Reflow a drop cap from its natural first line

A second-line spacer can force the very break a later layout is trying to measure. In Tayar a Library card widened in small steps kept the break from its narrowest width. Shape the opening once with only the first indent, count the real width of inline markers, and reuse a break only while the measure, face and opening still agree. Keep an opening quote inside the clipped viewport when the text has no margin.

Test the same mounted paragraph across several widths, a same-length edit that changes glyph widths, and a fresh paragraph at the destination width. Check where the first glyph of line two paints on the first frame and after layout settles. Tayar's `test/drop_cap_reflow_test.dart` covers those cases.

## Engineer — 2026-12-31 — Mend a hidden pair after the break, not before it

A link that shows only its words hides a target the writer never sees, so no key may cut it open. Return was the awkward one: list markers, quotes and indents each claim the break in their own interceptor, and a link feature that also claimed it would drop their work. A document normalizer runs after whichever of them handled the key and joins the same undo step. It follows each link's own first and last character through the transaction's mapping, closes the half before the break and removes the leftover `]]` after it. The same covers a selection deleted across blocks. Comparing texts instead looked enough and was not: letters that repeat on both sides of a cut moved into the wrong link, and a list renumbered first hid the new paragraph.

Folded delimiters that a caret may open (`==`) and source that it may not (a link's target) need different hide specs. The first is revealed by touching it. The second is `MarkdownMarkHideSpec.sealed`, which only source mode shows. Put the caret on every offset in the block and check that the visible text never changes.

The checks live in `test/writing/link_words_test.dart` and `test/editing/keyboard_navigation_test.dart`.
