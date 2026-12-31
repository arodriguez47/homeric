/// Experimental one-block desktop editing host.
library;

import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/cupertino.dart'
    show CupertinoLocalizations, CupertinoTheme;
import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart' show AdaptiveTextSelectionToolbar;
import 'package:flutter/rendering.dart' hide Decoration;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' hide Decoration;

import '../decoration/decoration.dart';
import '../decoration/markdown_mark_visibility.dart';
import '../input/text_input_session.dart';
import '../model/block.dart';
import '../model/position.dart';
import '../model/selection.dart';
import '../render/homeric_paragraph.dart';
import '../render/paint_layers.dart';
import '../render/paragraph_geometry.dart';
import '../render/paragraph_source.dart';
import '../view/view_map.dart';
import '../view/view_text.dart'
    show HomericTextSlot, objectReplacementCharacter;
import 'context_menu.dart';
import 'editable_document.dart';
import 'editor_clipboard.dart';
import 'editor_controller.dart';
import 'markdown_list_indent.dart';
import 'selection_overlay.dart';
import 'proofreading.dart';
import 'spell_check.dart';
import 'system_spelling.dart';

/// Builds layout-neutral consumer overlays from current paragraph geometry.
typedef HomericEditableOverlayBuilder = List<Widget> Function(
  BuildContext context,
  HomericEditableBlockGeometry geometry,
);

/// Builds the gesture child laid over one line of a text slot's words, or
/// null for none.
///
/// Homeric places the result with [Positioned.fromRect] at [piece]'s rect,
/// above the selection plane, so an opaque [GestureDetector] there takes
/// the tap and the caret stays where it was.
typedef HomericTextSlotBuilder = Widget? Function(
  BuildContext context,
  HomericTextSlotPiece piece,
);

/// Observes one tap after Homeric has arbitrated it against drag and
/// multi-click selection gestures.
typedef HomericEditableSingleTapCallback = void Function(
  HomericEditableBlockGeometry geometry,
  Offset localPosition,
  Offset globalPosition,
);

/// Observes pointer hover from the same current paragraph plane that owns
/// selection gestures, without installing a competing hit-test target.
typedef HomericEditableHoverCallback = void Function(
  HomericEditableBlockGeometry geometry,
  Offset localPosition,
  Offset globalPosition,
);

/// Observes a pointer leaving the current paragraph plane.
typedef HomericEditableHoverExitCallback = void Function(
  HomericEditableBlockGeometry geometry,
);

/// Projects transient consumer decorations from the current immutable block.
///
/// The callback runs inside each paragraph rebuild, after the controller has
/// resolved [blockId]. Returned decorations are merged with the controller's
/// canonical [DecorationSet] for layout, reveal, painting, slots, and
/// semantics, but are never written into editor history.
typedef HomericBlockDecorationDeriver = Iterable<Decoration> Function(
  Block block,
);

/// Derives transient paint layers from the current block and merged
/// controller-plus-consumer decorations.
typedef HomericBlockPaintLayerDeriver = Iterable<PaintLayer> Function(
  Block block,
  Iterable<Decoration> decorations,
);

/// A generation-stamped geometry capability for one editable block.
///
/// Query methods return `null` after the render generation becomes stale.
/// Consumers should derive widgets during [HomericEditableOverlayBuilder]
/// rather than retaining this capability as model state.
final class HomericEditableBlockGeometry {
  const HomericEditableBlockGeometry._({
    required this.blockId,
    required this.documentRevision,
    required this.layoutGeneration,
    required ParagraphGeometry geometry,
    required bool Function() isCurrent,
  })  : _geometry = geometry,
        _isCurrent = isCurrent;

  /// Stable canonical block ID.
  final String blockId;

  /// Controller document revision used by this layout.
  final int documentRevision;

  /// Render generation used by this layout.
  final int layoutGeneration;

  final ParagraphGeometry _geometry;
  final bool Function() _isCurrent;

  /// Whether queries still address the mounted current generation.
  bool get isCurrent => _isCurrent();

  /// Paragraph-local layout bounds, or `null` after invalidation.
  Rect? get blockRect => isCurrent ? _geometry.blockRect.value : null;

  /// Returns a paragraph-local caret rectangle for a canonical block offset.
  Rect? caretRect(
    int offset, {
    HomericCaretAffinity affinity = HomericCaretAffinity.downstream,
  }) =>
      isCurrent
          ? _geometry
              .caretRect(
                DocOffset(offset),
                assoc: affinity == HomericCaretAffinity.upstream ? -1 : 1,
              )
              .value
          : null;

  /// The baseline of the visual line holding canonical block [offset],
  /// paragraph-local; null after invalidation or for an empty paragraph.
  double? baselineAt(int offset) =>
      isCurrent ? _geometry.baselineAt(DocOffset(offset)).value : null;

  /// Returns paragraph-local rectangles for one canonical block range,
  /// hugging its glyphs on each line
  /// ([ParagraphGeometry.inkRectsForRange]).
  List<Rect>? rectsForRange(BlockTextRange range) => isCurrent
      ? List<Rect>.unmodifiable(
          _geometry
              .inkRectsForRange(DocRange(
                DocOffset(range.start),
                DocOffset(range.end),
              ))
              .value
              .map((box) => box.toRect()),
        )
      : null;

  /// [rectsForRange] over view text offsets: the ink of content with no
  /// document range of its own (a text slot's words).
  List<Rect>? _rectsForViewRange(int viewStart, int viewEnd) => isCurrent
      ? List<Rect>.unmodifiable(
          _geometry
              .inkRectsForViewRange(viewStart, viewEnd)
              .value
              .map((box) => box.toRect()),
        )
      : null;

  /// [rectsForRange] in the selection shape, matching the painted selection
  /// wash ([PaintLayerFit.line]).
  List<Rect>? _lineRectsForRange(BlockTextRange range) => isCurrent
      ? List<Rect>.unmodifiable(
          _geometry
              .rectsForRange(DocRange(
                DocOffset(range.start),
                DocOffset(range.end),
              ))
              .value
              .map((box) => box.toRect()),
        )
      : null;

  /// Returns the current visual line containing [offset] in canonical block
  /// coordinates, or `null` after this layout generation is invalidated.
  BlockTextRange? lineBoundaryAt(
    int offset, {
    HomericCaretAffinity affinity = HomericCaretAffinity.downstream,
  }) {
    if (!isCurrent) return null;
    final range = _geometry
        .lineBoundaryAt(
          DocOffset(offset),
          assoc: affinity == HomericCaretAffinity.upstream ? -1 : 1,
        )
        .value;
    return BlockTextRange(range.start.value, range.end.value);
  }

  /// Hit-tests [localPoint] into canonical block coordinates.
  HomericDocumentSelectionHit? positionForPoint(Offset localPoint) {
    if (!isCurrent) return null;
    final position = _geometry.positionForPoint(localPoint).value.value;
    final upstream = _geometry.caretRect(DocOffset(position), assoc: -1).value;
    final downstream = _geometry.caretRect(DocOffset(position), assoc: 1).value;
    return (
      offset: position,
      affinity: (localPoint - upstream.centerLeft).distanceSquared <
              (localPoint - downstream.centerLeft).distanceSquared
          ? HomericCaretAffinity.upstream
          : HomericCaretAffinity.downstream,
    );
  }
}

/// One line of a text slot's words, as offered to a [HomericTextSlotBuilder].
///
/// A text slot is a `replace` decoration whose spec is a [HomericTextSlot].
/// Its words wrap like any other text, so they can fill several lines; the
/// builder is called once for each of [rects].
final class HomericTextSlotPiece {
  const HomericTextSlotPiece._({
    required this.decoration,
    required this.rect,
    required this.rects,
    required this.index,
  });

  /// The `replace` decoration drawn as words; its spec is the
  /// [HomericTextSlot].
  final Decoration decoration;

  /// The text slot itself, the spec of [decoration].
  HomericTextSlot get textSlot => decoration.spec! as HomericTextSlot;

  /// The hidden source range the words stand for, in canonical block
  /// coordinates.
  BlockTextRange get range => BlockTextRange(decoration.start, decoration.end);

  /// This line's ink rect around the words, paragraph-local.
  final Rect rect;

  /// The ink rects of all the words, one per line, paragraph-local.
  final List<Rect> rects;

  /// Which of [rects] this piece is.
  final int index;

  @override
  String toString() =>
      'HomericTextSlotPiece($decoration, #$index of ${rects.length}, $rect)';
}

/// A directly editable Homeric paragraph backed by canonical editor state.
///
/// This surface is experimental until a real Nexus consumer validates it.
/// [controller] remains the sole owner of selection and composing state, and
/// [inputSession] must be shared by every paragraph participating in the same
/// one-active-block editor.
///
/// A host that hides canonical syntax must construct [controller] with
/// [HomericEditorController.onBeforeCanonicalMutation] so a pending deletion
/// can reveal the affected replace decoration before the document changes.
/// This widget additionally reveals replace decorations touched by the active
/// selection or composing range for its own layout, paint, and semantics.
class HomericEditableParagraph extends StatefulWidget {
  /// Whether [node] is in a selection menu a paragraph has open (a Mac's
  /// right-click menu takes focus for its keys). A host that ends writing
  /// when focus leaves its editor can keep writing under the menu: focus
  /// comes back to the paragraph when the menu closes.
  static bool isSelectionMenuFocus(FocusNode? node) {
    if (node == null) return false;
    for (final scope in _HomericContextMenuFocusScopeState.open) {
      if (identical(node, scope) || node.ancestors.contains(scope)) {
        return true;
      }
    }
    return false;
  }

  /// Creates one editable paragraph for [blockId].
  const HomericEditableParagraph({
    super.key,
    required this.controller,
    required this.inputSession,
    required this.blockId,
    required this.resolveStyle,
    this.focusNode,
    this.paragraphSpec = const BlockParagraphSpec(),
    this.baseStyle,
    this.textAlign = TextAlign.start,
    this.textScaler,
    this.placeholderText,
    this.placeholderStyle,
    this.semanticsHeader = false,
    this.deriveDecorations,
    this.markdownMarkVisibility = MarkdownMarkVisibility.livePreview,
    this.slotBuilder,
    this.slotLayoutRevision,
    this.slotAlignment = ui.PlaceholderAlignment.middle,
    this.slotBaseline,
    this.paintStyler,
    this.paintLayers = const <PaintLayer>[],
    this.derivePaintLayers,
    this.caretColor,
    this.selectionColor,
    this.inactiveSelectionColor,
    this.composingColor,
    this.caretWidth = 1.5,
    this.caretHeight,
    this.caretMetrics,
    this.clipboard = const SystemHomericClipboard(),
    this.pastePolicy = HomericPastePolicy.expandBlocks,
    this.onHostEvent,
    this.onShowToolbar,
    this.spellCheckProvider,
    this.spellingColor,
    this.proofreader,
    this.grammarColor,
    this.styleColor,
    this.onProofingIssueTap,
    this.overlayBuilder,
    this.textSlotBuilder,
    this.onSingleTap,
    this.onHover,
    this.onHoverExit,
    this.touchSelectionConfiguration,
    this.stylusHandwritingEnabled = true,
  })  : assert(caretWidth > 0),
        assert(caretHeight == null || caretHeight > 0);

  /// Canonical state owner.
  final HomericEditorController controller;

  /// Shared epoch-bound Flutter input session.
  final HomericTextInputSession inputSession;

  /// Stable id of the block rendered by this host.
  final String blockId;

  /// Resolves each current paragraph run to a painting style.
  final RunStyleResolver<TextStyle> resolveStyle;

  /// Optional persistent focus node owned by the caller.
  final FocusNode? focusNode;

  /// Block-level paragraph inputs.
  final BlockParagraphSpec paragraphSpec;

  /// Base paragraph style.
  final TextStyle? baseStyle;

  /// Paragraph alignment.
  final TextAlign textAlign;

  /// Explicit text scaling override.
  final TextScaler? textScaler;

  /// Optional prompt painted while this empty paragraph owns live input.
  ///
  /// The prompt is presentation-only: it does not enter canonical content,
  /// paragraph layout, selection geometry, clipboard output, or history.
  final String? placeholderText;

  /// Optional visual style for [placeholderText].
  ///
  /// When omitted, [baseStyle] is used when available.
  final TextStyle? placeholderStyle;

  /// Whether this paragraph's editable semantics node is a heading.
  ///
  /// The role is applied directly to the text-bearing boundary so native
  /// accessibility bridges do not split the heading flag from its value.
  final bool semanticsHeader;

  /// Derives consumer-owned, non-history decorations from the live block.
  ///
  /// Results must target [blockId]. They are recomputed rather than retained
  /// or mapped, and stable logical projections should reuse opaque `spec`
  /// identities to avoid unnecessary slot replacement or paragraph shaping.
  /// Range painting remains the separate [paintLayers] contract.
  final HomericBlockDecorationDeriver? deriveDecorations;

  /// Whether markdown delimiter hide replacements fold marks out of view
  /// text. Defaults to [MarkdownMarkVisibility.livePreview]; set to
  /// [MarkdownMarkVisibility.sourceVisible] for iA Writer-style editing.
  final MarkdownMarkVisibility markdownMarkVisibility;

  /// Builds inline slot children.
  final SlotWidgetBuilder? slotBuilder;

  /// Revision for geometry-affecting state owned by [slotBuilder].
  final Object? slotLayoutRevision;

  /// Inline slot alignment.
  final ui.PlaceholderAlignment slotAlignment;

  /// Baseline for baseline-relative [slotAlignment].
  final TextBaseline? slotBaseline;

  /// Existing paint-only glyph styler.
  final PaintOnlyStyler? paintStyler;

  /// Consumer paint layers. Editing layers are inserted around these in the
  /// fixed order: existing underlays, selection, glyphs, existing overlays,
  /// composing underline, then caret.
  final List<PaintLayer> paintLayers;

  /// Derives consumer-owned paint from the same current projection used by
  /// layout, slots, reveal, and semantics. Results are transient and do not
  /// enter controller state or history. They are paint-only and carry no
  /// accessibility meaning; use stable painter identities and value-equal
  /// specs when the logical result is unchanged.
  final HomericBlockPaintLayerDeriver? derivePaintLayers;

  /// Focused caret color, or a visible brightness-aware default.
  final Color? caretColor;

  /// Focused selection color, or a visible brightness-aware default.
  final Color? selectionColor;

  /// Unfocused expanded-selection color, or a subdued default.
  final Color? inactiveSelectionColor;

  /// Focused composing underline color, or a visible default.
  final Color? composingColor;

  /// Width of the focused caret.
  final double caretWidth;

  /// Painted height of the caret, or null for the full line box.
  ///
  /// The line box includes the paragraph's line-height leading, so with a
  /// tall `lineHeight` the default caret reaches well past the letters.
  /// A height here trims only what is painted, centred on the line box
  /// (Flutter's `cursorHeight` convention); never taller than the line.
  /// Geometry the editor reports (`caretRect`, the IME caret, scrolling
  /// into view) keeps the full line box.
  final double? caretHeight;

  /// Optional painted extents above and below the baseline, in logical
  /// pixels. The style supplies the visible run's typography at the caret
  /// (the base style when empty). A tight line shortens the stroke equally
  /// at both ends to preserve its center. Return null to use [caretHeight].
  /// Both options preserve hit testing, input geometry, selection and scrolling.
  final ({double ascent, double descent})? Function(
    TextStyle style,
    TextScaler scaler,
  )? caretMetrics;

  /// Injectable plain-text clipboard boundary.
  final HomericClipboardAdapter clipboard;

  /// Whether paste may expand into multiple blocks.
  ///
  /// Defaults to [HomericPastePolicy.expandBlocks] (pin `fe2089b1` behavior).
  /// Set [HomericPastePolicy.singleBlock] to reject multi-line pastes with
  /// [HomericPasteRejected].
  final HomericPastePolicy pastePolicy;

  /// Receives typed clipboard rejection and failure feedback.
  final ValueChanged<HomericHostEvent>? onHostEvent;

  /// Optional toolbar request used by the desktop menu layer.
  final VoidCallback? onShowToolbar;

  /// Optional projected-text spelling provider.
  ///
  /// Desktop spelling is disabled when this is null; Homeric never silently
  /// substitutes a platform spell engine.
  final HomericSpellCheckProvider? spellCheckProvider;

  /// Color of transient spelling squiggles.
  final Color? spellingColor;

  /// Optional grammar and style proofreading.
  ///
  /// A paragraph is proofread only while the caret is elsewhere, so
  /// nothing is checked as the writer types in it; typing there clears its
  /// marks until the caret leaves again.
  final HomericProofreader? proofreader;

  /// Color of the dotted line under a grammar finding.
  final Color? grammarColor;

  /// Color of the dashed line under a style finding or the writer's own
  /// rule.
  ///
  /// Every proofing mark is a line under the words (spelling wavy, grammar
  /// dotted, style dashed), never a fill behind them, so no mark reads as
  /// a highlight the writer made.
  final Color? styleColor;

  /// Called when a touch tap lands on a proofing finding, so the host can
  /// show its own sheet. Null shows the finding's fixes in the touch menu.
  /// A desktop click always opens the menu.
  final ValueChanged<HomericProofingTap>? onProofingIssueTap;

  /// Builds consumer overlays from the current paragraph generation.
  final HomericEditableOverlayBuilder? overlayBuilder;

  /// Builds a gesture child over each line of each text slot drawn as
  /// words (a `replace` decoration whose spec is a [HomericTextSlot]).
  ///
  /// A text slot revealed as source, because the selection touches it, is
  /// not offered. Each child sits above the selection plane, so an opaque
  /// [GestureDetector] there takes taps over the words without moving the
  /// caret into the hidden source. This works in read-only paragraphs too.
  final HomericTextSlotBuilder? textSlotBuilder;

  /// Observes a completed single tap after Homeric updates the caret.
  ///
  /// Drag, double-click, and triple-click sequences do not invoke this
  /// callback. Consumers may use current [HomericEditableBlockGeometry] for
  /// additive interactions without installing a competing gesture detector.
  final HomericEditableSingleTapCallback? onSingleTap;

  /// Observes hover without competing with Homeric's selection recognizer.
  final HomericEditableHoverCallback? onHover;

  /// Observes the pointer leaving this paragraph's hover plane.
  final HomericEditableHoverExitCallback? onHoverExit;

  /// Optional touch-selection override.
  ///
  /// This applies only to a standalone paragraph. A paragraph inside
  /// [HomericEditableDocument] always uses the document-owned policy so one
  /// cross-block overlay cannot resolve conflicting row configuration.
  final HomericTouchSelectionConfiguration? touchSelectionConfiguration;

  /// Whether an iPad's Scribble can write into this paragraph.
  ///
  /// When on, Apple Pencil handwriting anywhere over the words focuses the
  /// paragraph at the pen and becomes text, and the focused paragraph tells
  /// iPadOS where each character sits, so written words land where they were
  /// written, a scratch-out deletes, and a circle selects. Read-only
  /// paragraphs never take handwriting. Other platforms ignore it.
  final bool stylusHandwritingEnabled;

  @override
  State<HomericEditableParagraph> createState() =>
      _HomericEditableParagraphState();
}

class _HomericEditableParagraphState extends State<HomericEditableParagraph>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  static const _caretBlinkHalfPeriod = Duration(milliseconds: 500);
  static const _floatingCursorResetDuration = Duration(milliseconds: 75);

  late FocusNode _focusNode;
  int _geometryPublicationSerial = 0;
  int? _dragAnchor;
  BlockTextRange? _dragWordAnchor;
  _DragSelectionMode? _dragMode;
  bool _longPressActive = false;
  bool _longPressMovesCaret = false;
  ({int position, HomericCaretAffinity affinity})? _pendingIosTap;
  RenderHomericParagraph? _renderParagraph;
  HomericParagraphLayoutShape? _layoutShape;
  int? _renderGeneration;
  int? _geometryDocumentRevision;
  ParagraphGeometry? _paragraphGeometry;
  final LayerLink _selectionStartLayerLink = LayerLink();
  final LayerLink _selectionEndLayerLink = LayerLink();
  final LayerLink _localTouchToolbarLayerLink = LayerLink();

  /// Document geometry target at this paragraph's local origin.
  final LayerLink _documentBlockLayerLink = LayerLink();
  final HomericSelectionOverlayCoordinator _localTouchOverlayCoordinator =
      HomericSelectionOverlayCoordinator();
  HomericSelectionEndpoint? _localTouchMovingEndpoint;

  /// How far the finger landed from the middle of its handle's line. A drag
  /// carries the selection point, not the fingertip, as in EditableText.
  double _localTouchHandleGrabDy = 0;
  bool _localTouchSelectionRequested = false;
  bool _localTouchSelectionSyncScheduled = false;
  int _hostEpoch = 0;
  late _EditableHostCommandDelegate _commandDelegate;
  late HomericEditorClipboard _clipboard;
  HomericEditableDocumentState? _documentHost;
  late final VoidCallback _semanticsCopy;
  late final VoidCallback _semanticsCut;
  late final VoidCallback _semanticsPaste;
  late final VoidCallback _semanticsSelectAll;
  BuildContext? _commandContext;
  BuildContext? _overlayContext;
  late final _ParagraphScribbleClient _scribbleClient =
      _ParagraphScribbleClient(this);
  bool _scribbleRegistered = false;
  // What the platform last received as Scribble character rects.
  HomericTextInputGeometryLease? _scribbleRectsLease;
  int? _scribbleRectsGeneration;
  Object? _scribbleRectsDocument;
  // The window transform the platform last received, and how to resend it.
  Matrix4? _publishedTransform;
  bool Function(Matrix4 transform)? _republishTransform;
  bool _watchingTransform = false;
  Offset? _secondaryLocalPosition;
  BlockTextRange? _secondaryWordRange;
  ContextMenuController? _contextMenuController;
  SystemContextMenuController? _systemContextMenu;
  _MenuWitness? _systemContextMenuWitness;
  bool _contextMenuShownAtTapDown = false;
  int _spellRequestGeneration = 0;
  _SpellRequestKey? _spellRequestKey;
  List<_ResolvedSpellingSuggestion> _spellingSuggestions = const [];
  int _proofRequestGeneration = 0;
  _ProofRequestKey? _proofRequestKey;
  bool _proofingStale = false;
  _ResolvedProofing _proofing = _ResolvedProofing.empty;
  Timer? _caretTimer;
  final ValueNotifier<bool> _caretVisibility = ValueNotifier<bool>(true);
  HomericSelection? _caretSelection;
  HomericTextRange? _caretComposing;
  int _caretContentRevision = 0;
  bool _tickerEnabled = true;
  bool _disableAnimations = false;
  AnimationController? _floatingCursorResetController;
  Rect? _floatingCursorCaretRect;
  Rect? _floatingCursorResetFrom;
  Rect? _floatingCursorResetTo;
  Offset? _floatingCursorOffsetOrigin;
  Offset? _floatingCursorStartCenter;
  ({int offset, HomericCaretAffinity affinity})? _floatingCursorCandidate;
  int? _floatingCursorDocumentRevision;
  int? _floatingCursorLayoutGeneration;
  int? _floatingCursorHostEpoch;
  ({
    BlockTextRange range,
    int contentRevision,
    HomericTextRange? composing,
  })? _autocorrectionPrompt;
  bool _ownsInput = false;
  bool _inputSessionSyncScheduled = false;
  bool _disposing = false;

  HomericEditorController get _controller => widget.controller;

  @override
  void initState() {
    super.initState();
    _validateSession();
    _focusNode = widget.focusNode ?? FocusNode();
    _semanticsCopy = () => _dispatchIntent(CopySelectionTextIntent.copy);
    _semanticsCut = () => _dispatchIntent(const CopySelectionTextIntent.cut(
          SelectionChangedCause.toolbar,
        ));
    _semanticsPaste = () => _dispatchIntent(
          const PasteTextIntent(SelectionChangedCause.toolbar),
        );
    _semanticsSelectAll = () => _dispatchIntent(
          const SelectAllTextIntent(SelectionChangedCause.toolbar),
        );
    _renewHostBindings();
    _syncScribbleRegistration();
    _captureCaretState();
    _controller.addListener(_controllerChanged);
    _ownsInput = widget.inputSession.activeBlockId == widget.blockId;
    widget.inputSession.addListener(_inputSessionChanged);
    _spellingDictionary(widget)?.addListener(_spellingDictionaryChanged);
    widget.proofreader?.proofingChanges.addListener(_proofingChanged);
    WidgetsBinding.instance.addObserver(this);
    // A host may rebuild the same block under a different presentation
    // wrapper while retaining its document-owned FocusNode. The outgoing
    // paragraph closes its input epoch during disposal, but the replacement
    // receives an already-focused node, so Focus emits no new callback that
    // would normally attach input. Reconcile once after the replacement has
    // mounted and the outgoing host has finished disposing.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          _disposing ||
          !_focusNode.hasFocus ||
          _controller.isReadOnly ||
          _controller.activeBlockId != widget.blockId ||
          widget.inputSession.isAttached) {
        return;
      }
      _attachInput();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _syncCaretBlink(resetVisible: true);
      return;
    }
    _cancelPlatformTransientInput();
    _hideLocalTouchSelectionChrome();
    _dismissContextMenu();
    _stopCaretBlink();
    if (homericKeepsFocusThroughLifecycle) return;
    if (_controller.activeBlockId == widget.blockId) {
      final documentHost = _documentHost;
      if (documentHost != null) {
        documentHost.blurEditingFocus();
      } else {
        widget.inputSession.blur();
        _focusNode.unfocus();
      }
    }
  }

  @override
  void didChangeMetrics() {
    _cancelFloatingCursor();
    if (_longPressActive) _longPressCancel();
    if (!_localTouchSelectionRequested) return;
    _disposeLocalTouchSelectionOverlay();
    _scheduleLocalTouchSelectionSync();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final documentHost = HomericEditableDocument.maybeOf(context);
    if (!identical(documentHost, _documentHost)) {
      _hideLocalTouchSelectionChrome();
      _documentHost?.unregisterCommandHost(widget.blockId, _commandDelegate);
      _documentHost?.unregisterSelectionHost(widget.blockId, this);
      _documentHost = documentHost;
      documentHost?.registerCommandHost(widget.blockId, _commandDelegate);
    }
    _syncInputConfiguration();
    // `valuesOf` postdates Homeric's Flutter 3.24 minimum.
    // ignore: deprecated_member_use
    final tickerEnabled = TickerMode.of(context);
    final disableAnimations =
        MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (_tickerEnabled == tickerEnabled &&
        _disableAnimations == disableAnimations) {
      return;
    }
    _tickerEnabled = tickerEnabled;
    _disableAnimations = disableAnimations;
    _syncCaretBlink(resetVisible: disableAnimations);
  }

  @override
  void didUpdateWidget(HomericEditableParagraph oldWidget) {
    super.didUpdateWidget(oldWidget);
    _validateSession();
    final hadFocus = _focusNode.hasFocus;
    final controllerChanged =
        !identical(oldWidget.controller, widget.controller);
    final sessionChanged =
        !identical(oldWidget.inputSession, widget.inputSession);
    final blockChanged = oldWidget.blockId != widget.blockId;
    final focusNodeChanged = !identical(oldWidget.focusNode, widget.focusNode);
    final caretDependenciesChanged =
        controllerChanged || sessionChanged || blockChanged || focusNodeChanged;
    final spellProviderChanged =
        !identical(oldWidget.spellCheckProvider, widget.spellCheckProvider);
    final hostDependenciesChanged = controllerChanged ||
        sessionChanged ||
        blockChanged ||
        focusNodeChanged ||
        !identical(oldWidget.clipboard, widget.clipboard) ||
        oldWidget.pastePolicy != widget.pastePolicy;
    final oldDelegate = _commandDelegate;
    if (hadFocus &&
        (controllerChanged ||
            sessionChanged ||
            blockChanged ||
            focusNodeChanged)) {
      oldWidget.inputSession.blur();
    }
    if (controllerChanged) {
      oldWidget.controller.removeListener(_controllerChanged);
      widget.controller.addListener(_controllerChanged);
    }
    if (sessionChanged) {
      oldWidget.inputSession.removeListener(_inputSessionChanged);
      widget.inputSession.addListener(_inputSessionChanged);
      _syncInputConfiguration();
    }
    if (sessionChanged || blockChanged) {
      _ownsInput = widget.inputSession.activeBlockId == widget.blockId;
    }
    if (focusNodeChanged) {
      if (oldWidget.focusNode == null) _focusNode.dispose();
      _focusNode = widget.focusNode ?? FocusNode();
      if (hadFocus) _focusNode.requestFocus();
    }
    if (spellProviderChanged) {
      _spellingDictionary(oldWidget)
          ?.removeListener(_spellingDictionaryChanged);
      _spellingDictionary(widget)?.addListener(_spellingDictionaryChanged);
    }
    if (!identical(oldWidget.proofreader, widget.proofreader)) {
      oldWidget.proofreader?.proofingChanges.removeListener(_proofingChanged);
      widget.proofreader?.proofingChanges.addListener(_proofingChanged);
      _proofRequestGeneration++;
      _proofRequestKey = null;
      _proofing = _ResolvedProofing.empty;
    }
    if (hostDependenciesChanged || spellProviderChanged) {
      _clearTransientState();
    }
    if (blockChanged || controllerChanged) {
      _proofing = _ResolvedProofing.empty;
    }
    if (!identical(
      oldWidget.touchSelectionConfiguration,
      widget.touchSelectionConfiguration,
    )) {
      _hideLocalTouchSelectionChrome();
    }
    if (hostDependenciesChanged) {
      _documentHost?.unregisterCommandHost(oldWidget.blockId, oldDelegate);
      _documentHost?.unregisterSelectionHost(oldWidget.blockId, this);
      _renewHostBindings();
      _documentHost?.registerCommandHost(widget.blockId, _commandDelegate);
    }
    if (hadFocus && _focusNode.hasFocus && hostDependenciesChanged) {
      if (_controller.document.indexOfBlockId(widget.blockId) != null) {
        if (_controller.activeBlockId != widget.blockId) {
          _relocate(0, 0);
        } else {
          _attachInput();
        }
      }
    }
    _syncScribbleRegistration();
    if (controllerChanged) _captureCaretState();
    if (caretDependenciesChanged) {
      _syncCaretBlink(resetVisible: hadFocus);
    }
  }

  @override
  void dispose() {
    _disposing = true;
    _hostEpoch++;
    if (_scribbleRegistered) {
      TextInput.unregisterScribbleElement(_scribbleClient.elementIdentifier);
      _scribbleRegistered = false;
    }
    _clearTransientState();
    _localTouchOverlayCoordinator.dispose();
    _floatingCursorResetController?.dispose();
    _floatingCursorResetController = null;
    WidgetsBinding.instance.removeObserver(this);
    _stopCaretBlink();
    _caretVisibility.dispose();
    _clipboard.dispose();
    _documentHost?.unregisterCommandHost(widget.blockId, _commandDelegate);
    _documentHost?.unregisterSelectionHost(widget.blockId, this);
    _controller.removeListener(_controllerChanged);
    widget.inputSession.removeListener(_inputSessionChanged);
    _spellingDictionary(widget)?.removeListener(_spellingDictionaryChanged);
    widget.proofreader?.proofingChanges.removeListener(_proofingChanged);
    _releaseOwnedInput();
    if (widget.focusNode == null) _focusNode.dispose();
    super.dispose();
  }

  // Return can retarget the connection before focus leaves this row.
  // A sliver can also build and recycle the pending paragraph before it
  // takes over. Neither row may close someone else's live connection.
  void _releaseOwnedInput() {
    final lease = widget.inputSession.geometryLeaseFor(
      blockId: widget.blockId,
      owner: _commandDelegate,
    );
    if (lease != null) widget.inputSession.blur();
  }

  void _renewHostBindings() {
    if (_hostEpoch != 0) _clipboard.dispose();
    final epoch = ++_hostEpoch;
    _commandDelegate = _EditableHostCommandDelegate(this, epoch);
    _clipboard = HomericEditorClipboard(
      controller: widget.controller,
      blockId: widget.blockId,
      adapter: widget.clipboard,
      isHostCurrent: () => _isHostEpochCurrent(epoch),
      onEvent: (event) => widget.onHostEvent?.call(event),
      pastePolicy: widget.pastePolicy,
    );
  }

  bool _isHostEpochCurrent(int epoch) =>
      mounted &&
      epoch == _hostEpoch &&
      _ownsEditingFocus &&
      _controller.activeBlockId == widget.blockId &&
      (_controller.isReadOnly ||
          widget.inputSession.activeBlockId == widget.blockId);

  bool get _ownsEditingFocus =>
      _focusNode.hasFocus || (_contextMenuController?.isShown ?? false);

  void _inputSessionChanged() {
    final ownsInput = widget.inputSession.activeBlockId == widget.blockId;
    if (_ownsInput == ownsInput || _inputSessionSyncScheduled) return;
    _inputSessionSyncScheduled = true;
    scheduleMicrotask(() {
      _inputSessionSyncScheduled = false;
      if (!mounted) return;
      final currentOwnsInput =
          widget.inputSession.activeBlockId == widget.blockId;
      if (_ownsInput == currentOwnsInput) return;
      setState(() => _ownsInput = currentOwnsInput);
    });
  }

  bool _attachInput() =>
      !_controller.isReadOnly &&
      (_documentHost?.attachCommandHost(
            widget.blockId,
            _commandDelegate,
          ) ??
          widget.inputSession.attach(
            blockId: widget.blockId,
            commandDelegate: _commandDelegate,
          ));

  // The keyboard follows the app's theme, not the system's light or dark. A
  // Material Theme publishes its brightness through CupertinoTheme too. The
  // connection also names the view the paragraph is drawn in, without which
  // the Windows engine drops typed text.
  void _syncInputConfiguration() {
    widget.inputSession
      ..keyboardAppearance = CupertinoTheme.maybeBrightnessOf(context)
      ..viewId = View.maybeOf(context)?.viewId;
  }

  void _validateSession() {
    if (!identical(widget.controller, widget.inputSession.controller)) {
      throw ArgumentError('inputSession must observe controller');
    }
  }

  void _controllerChanged() {
    if (!mounted) return;
    if (_floatingCursorHostEpoch != null &&
        (_floatingCursorDocumentRevision != _controller.documentRevision ||
            _controller.activeBlockId != widget.blockId ||
            _controller.isReadOnly ||
            _controller.composing != null)) {
      _cancelFloatingCursor(notify: false);
    }
    if (_controller.isReadOnly) {
      if (widget.inputSession.activeBlockId == widget.blockId) {
        widget.inputSession.blur();
      }
    } else if (_focusNode.hasFocus &&
        _controller.activeBlockId == widget.blockId &&
        !widget.inputSession.isAttached) {
      _attachInput();
    }
    if (_spellingSuggestions.isNotEmpty &&
        _spellingSuggestions.first.contentRevision !=
            _controller.contentRevision) {
      _spellingSuggestions = const [];
    }
    final autocorrectionPrompt = _autocorrectionPrompt;
    if (autocorrectionPrompt != null &&
        (autocorrectionPrompt.contentRevision != _controller.contentRevision ||
            autocorrectionPrompt.composing != _controller.composing)) {
      _clearAutocorrectionPrompt();
    }
    final systemMenuWitness = _systemContextMenuWitness;
    if (systemMenuWitness != null &&
        !_isMenuWitnessCurrent(systemMenuWitness)) {
      // UIKit keeps its menu up through typing and selection changes that a
      // Flutter-drawn menu would not survive; its actions are stale now.
      _dismissContextMenu();
    }
    final caretStateChanged = _captureCaretState();
    if (caretStateChanged) _syncCaretBlink(resetVisible: true);
    if (_localTouchSelectionRequested) {
      _scheduleLocalTouchSelectionSync();
    }
    setState(() {});
  }

  bool _captureCaretState() {
    final selection = _controller.selection;
    final composing = _controller.composing;
    final contentRevision = _controller.contentRevision;
    final changed = selection != _caretSelection ||
        composing != _caretComposing ||
        contentRevision != _caretContentRevision;
    _caretSelection = selection;
    _caretComposing = composing;
    _caretContentRevision = contentRevision;
    return changed;
  }

  bool get _canBlinkCaret {
    final selection = _localSelection();
    return _ownsEditingFocus &&
        !_controller.isReadOnly &&
        selection != null &&
        selection.isCollapsed &&
        _controller.composing == null;
  }

  void _syncCaretBlink({required bool resetVisible}) {
    _stopCaretBlink();
    if (resetVisible || _disableAnimations) _caretVisibility.value = true;
    if (!_canBlinkCaret || !_tickerEnabled || _disableAnimations) return;
    _caretTimer = Timer.periodic(_caretBlinkHalfPeriod, (_) {
      if (!_canBlinkCaret) {
        _stopCaretBlink();
        return;
      }
      _caretVisibility.value = !_caretVisibility.value;
    });
  }

  void _stopCaretBlink() {
    _caretTimer?.cancel();
    _caretTimer = null;
  }

  Block? get _block => _controller.document.blockById(widget.blockId);

  @override
  Widget build(BuildContext context) {
    final block = _block;
    if (block == null) return const SizedBox.shrink();
    final localSelection = _localSelection();
    final placeholderVisible = widget.placeholderText != null &&
        block.contentLength == 0 &&
        localSelection != null &&
        _focusNode.hasFocus &&
        !_controller.isReadOnly &&
        _ownsInput;
    final fullySelectedEmptyBlock = block.contentLength == 0 &&
        (_documentHost?.isBlockFullySelected(widget.blockId) ?? false);
    final localComposing = _localComposing();
    final derivedDecorations = widget.deriveDecorations?.call(block);
    final decorations = List<Decoration>.unmodifiable(<Decoration>[
      ..._controller.decorations.forBlock(widget.blockId),
      if (derivedDecorations != null) ...derivedDecorations,
    ]);
    final reveal = RevealState.forMarkdownMarkVisibility(
      visibility: widget.markdownMarkVisibility,
      decorations: decorations,
      selectionReveal: _revealState(
        decorations,
        localSelection,
        localComposing,
        expanded: !(_controller.selection?.isCollapsed ?? true),
      ),
    );
    final source = ParagraphSource<TextStyle>.build(
      block: block,
      decorations: decorations,
      reveal: reveal,
      resolveStyle: widget.resolveStyle,
      spec: widget.paragraphSpec,
    );
    final semanticsReveal =
        widget.markdownMarkVisibility == MarkdownMarkVisibility.sourceVisible
            ? reveal
            : RevealState.none;
    final semanticsSource = ParagraphSource<Object?>.build(
      block: block,
      decorations: decorations,
      reveal: semanticsReveal,
      resolveStyle: (_) => null,
      spec: widget.paragraphSpec,
    );
    _ensureSpellCheck(semanticsSource, block.text);
    final focused = localSelection != null &&
        (_ownsEditingFocus || (_documentHost?.hasEditingFocus ?? false));
    _ensureProofreading(semanticsSource, block.text, writingHere: focused);
    final brightness = MediaQuery.maybePlatformBrightnessOf(context) ??
        ui.PlatformDispatcher.instance.platformBrightness;
    final caretColor = widget.caretColor ??
        (brightness == Brightness.dark
            ? const Color(0xFFF3F5FF)
            : const Color(0xFF202124));
    final selectionColor = widget.selectionColor ??
        (brightness == Brightness.dark
            ? const Color(0x668FA8FF)
            : const Color(0x664F64C8));
    final inactiveSelectionColor = widget.inactiveSelectionColor ??
        (brightness == Brightness.dark
            ? const Color(0x338FA8FF)
            : const Color(0x334F64C8));
    final composingColor = widget.composingColor ??
        (brightness == Brightness.dark
            ? const Color(0xFF9DB2FF)
            : const Color(0xFF3F51B5));
    final spellingColor = widget.spellingColor ??
        (brightness == Brightness.dark
            ? const Color(0xFFFF7B72)
            : const Color(0xFFD93025));
    final grammarColor = widget.grammarColor ??
        (brightness == Brightness.dark
            ? const Color(0xFF7FB2E5)
            : const Color(0xFF2F6FA8));
    final styleColor = widget.styleColor ??
        (brightness == Brightness.dark
            ? const Color(0xFFD9A84A)
            : const Color(0xFFA9781E));
    final proofing = _controller.composing == null
        ? _currentProofing
        : const <_ResolvedProofingIssue>[];
    final derivedPaintLayers = List<PaintLayer>.unmodifiable(
      widget.derivePaintLayers?.call(block, decorations) ??
          const <PaintLayer>[],
    );
    final editingLayers = <PaintLayer>[
      ...widget.paintLayers,
      ...derivedPaintLayers,
      if (_autocorrectionPrompt?.range case final range?)
        PaintLayer(
          range: DocRange(
            DocOffset(range.start),
            DocOffset(range.end),
          ),
          band: PaintBand.underlay,
          painter: solidWashPainter,
          spec: SolidWashSpec(selectionColor),
        ),
      if (localSelection != null && !localSelection.isCollapsed)
        PaintLayer(
          range: DocRange(
            DocOffset(localSelection.start),
            DocOffset(localSelection.end),
          ),
          band: PaintBand.underlay,
          painter: solidWashPainter,
          spec: SolidWashSpec(
            focused ? selectionColor : inactiveSelectionColor,
          ),
          fit: PaintLayerFit.line,
        ),
      // Style first, so spelling and grammar marks, which matter more,
      // draw over the dashes where ranges overlap.
      for (final found in proofing)
        if (found.issue.mark == HomericProofingMark.style)
          PaintLayer(
            range: DocRange(
              DocOffset(found.range.start),
              DocOffset(found.range.end),
            ),
            band: PaintBand.overlay,
            painter: _paintProofingDashes,
            spec: UnderlineSpec(styleColor),
            // One dash pattern per line, across bold or bidi runs.
            fit: PaintLayerFit.inkLine,
          ),
      for (final suggestion in _currentSpellingSuggestions)
        // The word still being typed, caret at its end, waits until the
        // writer moves on, as on macOS.
        if (!(focused &&
            localSelection.isCollapsed &&
            localSelection.start == suggestion.range.end))
          PaintLayer(
            range: DocRange(
              DocOffset(suggestion.range.start),
              DocOffset(suggestion.range.end),
            ),
            band: PaintBand.overlay,
            painter: _paintSpellingSquiggle,
            spec: UnderlineSpec(spellingColor),
          ),
      for (final found in proofing)
        if (found.issue.mark == HomericProofingMark.grammar)
          PaintLayer(
            range: DocRange(
              DocOffset(found.range.start),
              DocOffset(found.range.end),
            ),
            band: PaintBand.overlay,
            painter: _paintProofingDots,
            spec: UnderlineSpec(grammarColor),
            fit: PaintLayerFit.inkLine,
          ),
      if (focused && localComposing != null && !localComposing.isCollapsed)
        PaintLayer(
          range: DocRange(
            DocOffset(localComposing.start),
            DocOffset(localComposing.end),
          ),
          band: PaintBand.overlay,
          painter: underlinePainter,
          spec: UnderlineSpec(composingColor, thickness: 1.5, gap: -1),
        ),
    ];

    final paragraph = HomericParagraph(
      key: ValueKey<String>('homeric-editable-${widget.blockId}'),
      source: source,
      baseStyle: widget.baseStyle,
      textAlign: widget.textAlign,
      textScaler: widget.textScaler,
      slotBuilder: widget.slotBuilder,
      slotAlignment: widget.slotAlignment,
      slotBaseline: widget.slotBaseline,
      paintStyler: widget.paintStyler,
      paintLayers: editingLayers,
      semanticsSource: semanticsSource,
      onGeometryChanged: _geometryChanged,
    );

    final body = ParagraphOverlay(
      paragraph: paragraph,
      slotLayoutRevision: widget.slotLayoutRevision,
      excludeParagraphSemantics: true,
      overlayBuilder: (overlayContext, geometry) {
        _overlayContext = overlayContext;
        final geometryDocumentRevision = _controller.documentRevision;
        _geometryDocumentRevision = geometryDocumentRevision;
        final consumerGeometry =
            _consumerGeometry(geometry, geometryDocumentRevision);
        _documentHost?.registerSelectionHost(
          widget.blockId,
          owner: this,
          globalRect: () {
            final render = overlayContext.findRenderObject();
            if (render is! RenderBox || !render.attached || !render.hasSize) {
              return null;
            }
            // The block as drawn in the window, size included: drag hit
            // tests and clamps pointer positions to it, and a scaled host
            // (an app-wide zoom) draws it larger than its local size. The
            // top left stays the block's own origin, which geometry reads.
            return render.localToGlobal(Offset.zero) &
                MatrixUtils.transformRect(
                  render.getTransformTo(null),
                  Offset.zero & render.size,
                ).size;
          },
          hitTest: (globalPoint) {
            final current = _currentConsumerGeometry();
            if (current == null) return null;
            final render = overlayContext.findRenderObject();
            if (render is! RenderBox || !render.attached || !render.hasSize) {
              return null;
            }
            final localPoint = render.globalToLocal(globalPoint);
            final paragraphGeometry = current._geometry;
            final rect = paragraphGeometry.blockRect.value;
            final hit = _caretForPoint(
              paragraphGeometry,
              Offset(
                localPoint.dx.clamp(rect.left, rect.right),
                localPoint.dy.clamp(rect.top, rect.bottom),
              ),
            );
            return (offset: hit.position, affinity: hit.affinity);
          },
          wordRangeAt: (globalPoint) {
            final current = _currentConsumerGeometry();
            if (current == null) return null;
            final render = overlayContext.findRenderObject();
            if (render is! RenderBox || !render.attached || !render.hasSize) {
              return null;
            }
            final localPoint = render.globalToLocal(globalPoint);
            final paragraphGeometry = current._geometry;
            final rect = paragraphGeometry.blockRect.value;
            return _wordForPoint(
              paragraphGeometry,
              Offset(
                localPoint.dx.clamp(rect.left, rect.right),
                localPoint.dy.clamp(rect.top, rect.bottom),
              ),
            );
          },
          globalRangeRects: (range) {
            final current = _currentConsumerGeometry();
            if (current == null) return null;
            final render = overlayContext.findRenderObject();
            if (render is! RenderBox || !render.attached || !render.hasSize) {
              return null;
            }
            final localRects = current._lineRectsForRange(range);
            if (localRects == null) return null;
            return <Rect>[
              for (final rect in localRects)
                render.localToGlobal(rect.topLeft) & rect.size,
            ];
          },
          activeCaretGeometry: () {
            final current = _currentConsumerGeometry();
            if (current == null ||
                _controller.activeBlockId != widget.blockId) {
              return null;
            }
            final selection = _localSelection();
            final render = overlayContext.findRenderObject();
            if (selection == null ||
                !selection.isCollapsed ||
                render is! RenderBox ||
                !render.attached ||
                !render.hasSize) {
              return null;
            }
            final localRect = current.caretRect(
              selection.head,
              affinity: selection.affinity,
            );
            if (localRect == null) return null;
            final globalOrigin = render.localToGlobal(localRect.topLeft);
            return HomericActiveCaretGeometry(
              blockId: widget.blockId,
              documentRevision: current.documentRevision,
              layoutGeneration: current.layoutGeneration,
              globalRect: globalOrigin & localRect.size,
            );
          },
          magnifierInfo: (globalPoint) {
            final current = _currentConsumerGeometry();
            if (current == null) return null;
            return _magnifierInfoForPoint(
              current._geometry,
              overlayContext,
              globalPoint,
            );
          },
          selectionEndpointGeometry: (endpoint, blockOffset, affinity) {
            final current = _currentConsumerGeometry();
            if (_resolvedTouchSelectionConfiguration == null ||
                current == null) {
              return null;
            }
            final localEndpoint = _localSelectionEndpoint(endpoint);
            if (localEndpoint == null ||
                localEndpoint.offset != blockOffset ||
                localEndpoint.affinity != affinity) {
              return null;
            }
            final render = overlayContext.findRenderObject();
            if (render is! RenderBox || !render.attached || !render.hasSize) {
              return null;
            }
            final localRect = current.caretRect(
              blockOffset,
              affinity: affinity,
            );
            if (localRect == null) return null;
            return (
              globalRect:
                  render.localToGlobal(localRect.topLeft) & localRect.size,
              layoutGeneration: current.layoutGeneration,
              layerLink: _selectionLayerLink(endpoint),
              textDirection:
                  widget.paragraphSpec.direction == ParagraphDirection.rtl
                      ? TextDirection.rtl
                      : TextDirection.ltr,
            );
          },
          blockLayerLink: _documentBlockLayerLink,
          // Resolved when queried, never retained from this build.
          blockGeometry: _currentConsumerGeometry,
        );
        _scheduleGeometryPublication(overlayContext, geometry);
        final caret = focused &&
                localSelection.isCollapsed &&
                _floatingCursorCaretRect == null
            ? geometry
                .caretRect(
                  DocOffset(localSelection.head),
                  assoc: _assoc(localSelection.affinity),
                )
                .value
            : null;
        final selectionPlane = Listener(
          behavior: HitTestBehavior.translucent,
          onPointerCancel: (_) => _cancelGestureSequence(),
          child: TextSelectionGestureDetector(
            behavior: HitTestBehavior.translucent,
            onTapDown: (details) {
              final current = _currentGeometry();
              if (current != null) _tapDown(current, details);
            },
            onSingleTapUp: (details) {
              final current = _currentConsumerGeometry();
              if (current == null) return;
              _completeSingleTap(details.kind);
              _completeProofingTap(details.kind);
              widget.onSingleTap?.call(
                current,
                details.localPosition,
                details.globalPosition,
              );
            },
            onDoubleTapDown: (details) {
              final current = _currentGeometry();
              if (current != null) _doubleTapDown(current, details);
            },
            onTripleTapDown: (details) {
              final current = _currentGeometry();
              if (current != null) _tripleTapDown(current, details);
            },
            onSingleLongTapStart: (details) {
              final current = _currentGeometry();
              if (current != null) _longPressStart(current, details);
            },
            onSingleLongTapMoveUpdate: (details) {
              final current = _currentGeometry();
              if (current != null) _longPressMoveUpdate(current, details);
            },
            onSingleLongTapEnd: (_) => _longPressEnd(),
            onDragSelectionStart: (details) {
              final current = _currentGeometry();
              if (current != null) _startSelectionDrag(current, details);
            },
            onDragSelectionUpdate: (details) {
              final current = _currentGeometry();
              if (current != null) {
                _updateSelectionDrag(current, details.localPosition);
              }
            },
            onDragSelectionEnd: (_) => _endSelectionPointer(),
            onSingleTapCancel: _cancelGestureSequence,
            onTapTrackReset: _cancelGestureSequence,
            onSecondaryTapDown: (details) {
              final current = _currentGeometry();
              if (current != null) {
                _secondaryTapDown(current, details.localPosition);
              }
            },
            onSecondaryTap: () => _showContextMenu(useSecondaryAnchor: true),
            child: const SizedBox.expand(),
          ),
        );
        final hoverPlane = widget.onHover == null && widget.onHoverExit == null
            ? selectionPlane
            : MouseRegion(
                opaque: false,
                onHover: (event) {
                  final current = _currentConsumerGeometry();
                  if (current == null) return;
                  widget.onHover?.call(
                    current,
                    event.localPosition,
                    event.position,
                  );
                },
                onExit: (_) {
                  widget.onHoverExit?.call(
                    _currentConsumerGeometry() ?? consumerGeometry,
                  );
                },
                child: selectionPlane,
              );
        return <Widget>[
          Positioned.fill(
            child: _YieldToInteractiveSlots(
              paragraph: () => _renderParagraph,
              child: hoverPlane,
            ),
          ),
          ..._textSlotPieces(overlayContext, source, consumerGeometry),
          ..._selectionEndpointTargets(geometry),
          if (fullySelectedEmptyBlock)
            Positioned.fromRect(
              rect: geometry.emptySelectionRect.value,
              child: IgnorePointer(
                child: ColoredBox(
                  key: ValueKey<String>(
                    'homeric-empty-selection-${widget.blockId}',
                  ),
                  color: focused ? selectionColor : inactiveSelectionColor,
                ),
              ),
            ),
          if (placeholderVisible)
            Positioned.fromRect(
              rect: geometry.blockRect.value,
              child: IgnorePointer(
                child: ExcludeSemantics(
                  child: RichText(
                    key: ValueKey<String>(
                      'homeric-placeholder-${widget.blockId}',
                    ),
                    text: TextSpan(
                      text: widget.placeholderText,
                      style: widget.placeholderStyle ??
                          widget.baseStyle ??
                          const TextStyle(),
                    ),
                    textAlign: widget.textAlign,
                    textDirection:
                        widget.paragraphSpec.direction == ParagraphDirection.rtl
                            ? TextDirection.rtl
                            : TextDirection.ltr,
                    textScaler: widget.textScaler ??
                        MediaQuery.textScalerOf(overlayContext),
                    maxLines: 1,
                    overflow: TextOverflow.clip,
                    softWrap: false,
                  ),
                ),
              ),
            ),
          ...?widget.overlayBuilder?.call(
            overlayContext,
            consumerGeometry,
          ),
          if (caret != null)
            Positioned.fromRect(
              key: ValueKey<String>('homeric-caret-${widget.blockId}'),
              rect: _paintedCaretRect(caret, geometry, localSelection),
              child: ValueListenableBuilder<bool>(
                valueListenable: _caretVisibility,
                builder: (_, visible, __) => IgnorePointer(
                  child: visible
                      ? ColoredBox(color: caretColor)
                      : const SizedBox.shrink(),
                ),
              ),
            ),
          if (_floatingCursorCaretRect case final floatingCaret?)
            Positioned.fromRect(
              key: ValueKey<String>(
                'homeric-floating-caret-${widget.blockId}',
              ),
              rect: _paintedCaretRect(floatingCaret, geometry, localSelection),
              child: IgnorePointer(
                child: ColoredBox(color: caretColor),
              ),
            ),
        ];
      },
    );

    final shortcuts = <ShortcutActivator, Intent>{
      // Flutter web normally hands these keys back to the browser. Its
      // hidden input contains the entire markdown and has different line
      // breaks. Navigate the painted text, including the sides of a marker.
      if (kIsWeb)
        for (final forward in const [false, true])
          for (final shift in const [false, true]) ...{
            SingleActivator(
              forward
                  ? LogicalKeyboardKey.arrowRight
                  : LogicalKeyboardKey.arrowLeft,
              shift: shift,
            ): ExtendSelectionByCharacterIntent(
                forward: forward, collapseSelection: !shift),
            SingleActivator(
              forward
                  ? LogicalKeyboardKey.arrowRight
                  : LogicalKeyboardKey.arrowLeft,
              alt: _isApplePlatform,
              control: !_isApplePlatform,
              shift: shift,
            ): _isApplePlatform && shift
                ? ExtendSelectionToNextWordBoundaryOrCaretLocationIntent(
                    forward: forward)
                : ExtendSelectionToNextWordBoundaryIntent(
                    forward: forward, collapseSelection: !shift),
            if (_isApplePlatform)
              SingleActivator(
                forward
                    ? LogicalKeyboardKey.arrowRight
                    : LogicalKeyboardKey.arrowLeft,
                meta: true,
                shift: shift,
              ): ExtendSelectionToLineBreakIntent(
                  forward: forward, collapseSelection: !shift)
            else
              SingleActivator(
                forward ? LogicalKeyboardKey.end : LogicalKeyboardKey.home,
                shift: shift,
              ): ExtendSelectionToLineBreakIntent(
                  forward: forward, collapseSelection: !shift),
          },
      // Browser text input knows only one paragraph, so document navigation
      // must reach our existing guarded movement action rather than the DOM.
      if (_documentHost != null) ...{
        const SingleActivator(LogicalKeyboardKey.arrowUp):
            const ExtendSelectionVerticallyToAdjacentLineIntent(
                forward: false, collapseSelection: true),
        const SingleActivator(LogicalKeyboardKey.arrowDown):
            const ExtendSelectionVerticallyToAdjacentLineIntent(
                forward: true, collapseSelection: true),
        const SingleActivator(LogicalKeyboardKey.arrowUp, shift: true):
            const ExtendSelectionVerticallyToAdjacentLineIntent(
                forward: false, collapseSelection: false),
        const SingleActivator(LogicalKeyboardKey.arrowDown, shift: true):
            const ExtendSelectionVerticallyToAdjacentLineIntent(
                forward: true, collapseSelection: false),
      },
      // Native input owns only this paragraph's text. At its edge (or with
      // a document selection), it cannot delete a block boundary and may
      // emit no text delta at all. Keep those keys in the document controller.
      for (final forward in <bool>[false, true])
        if (_documentHost != null)
          SingleActivator(
            forward ? LogicalKeyboardKey.delete : LogicalKeyboardKey.backspace,
          ): DeleteCharacterIntent(forward: forward),
      if (_documentHost != null)
        const SingleActivator(LogicalKeyboardKey.enter):
            const HomericInsertParagraphBreakIntent(),
      if (_documentHost != null)
        const SingleActivator(LogicalKeyboardKey.numpadEnter):
            const HomericInsertParagraphBreakIntent(),
      // Option+Up/Down jump between paragraph edges in native Apple text
      // views. Flutter's default maps them to line edges, which duplicates
      // Cmd+Left/Right and leaves no paragraph jump at all.
      if (_isApplePlatform) ...{
        const SingleActivator(LogicalKeyboardKey.arrowUp, alt: true):
            const ExtendSelectionToNextParagraphBoundaryIntent(
                forward: false, collapseSelection: true),
        const SingleActivator(LogicalKeyboardKey.arrowDown, alt: true):
            const ExtendSelectionToNextParagraphBoundaryIntent(
                forward: true, collapseSelection: true),
      },
      const SingleActivator(LogicalKeyboardKey.tab):
          const _TraverseIntent(false),
      const SingleActivator(LogicalKeyboardKey.tab, shift: true):
          const _TraverseIntent(true),
      // Control-Tab always leaves the text, as in native text views, so a
      // document whose Tab indents is never a keyboard trap.
      const SingleActivator(LogicalKeyboardKey.tab, control: true):
          const _TraverseIntent(false),
      const SingleActivator(LogicalKeyboardKey.tab, control: true, shift: true):
          const _TraverseIntent(true),
      const SingleActivator(
        LogicalKeyboardKey.arrowUp,
        meta: true,
        shift: true,
      ): const _MoveDocumentBlockIntent(-1),
      const SingleActivator(
        LogicalKeyboardKey.arrowDown,
        meta: true,
        shift: true,
      ): const _MoveDocumentBlockIntent(1),
      // With ⌥ as well: the same move, which a host's onMoveBlock may read
      // as "this line alone" (HomericBlockFamily does).
      const SingleActivator(
        LogicalKeyboardKey.arrowUp,
        meta: true,
        shift: true,
        alt: true,
      ): const _MoveDocumentBlockIntent(-1),
      const SingleActivator(
        LogicalKeyboardKey.arrowDown,
        meta: true,
        shift: true,
        alt: true,
      ): const _MoveDocumentBlockIntent(1),
    };
    final documentCommandBindings = _documentHost?.commandBindings ??
        const <HomericDocumentCommandBinding>[];
    final commandBindings =
        <ShortcutActivator, List<HomericDocumentCommandBinding>>{};
    for (final binding in documentCommandBindings) {
      // Bindings for one chord share a group in registration order, even
      // when hosts pass distinct activator instances.
      final key = commandBindings.keys.firstWhere(
        (key) => _sameChord(key, binding.shortcut),
        orElse: () => binding.shortcut,
      );
      commandBindings
          .putIfAbsent(key, () => <HomericDocumentCommandBinding>[])
          .add(binding);
    }
    for (final entry in commandBindings.entries) {
      // The paragraph's own binding for the same chord (Tab's traversal)
      // runs when the document's commands pass, whether or not the host's
      // activator is the same instance.
      final same = shortcuts.keys
          .where((key) => _sameChord(key, entry.key))
          .toList(growable: false);
      final fallback =
          shortcuts[entry.key] ?? (same.isEmpty ? null : shortcuts[same.first]);
      for (final key in same) {
        if (!identical(key, entry.key)) shortcuts.remove(key);
      }
      shortcuts[entry.key] = _DocumentCommandIntent(
        List<HomericDocumentCommandBinding>.unmodifiable(entry.value),
        registrationOwner: documentCommandBindings,
        fallback: fallback,
        appKitSelector: _appKitSelectorForShortcut(entry.key),
      );
    }
    final actions = <Type, Action<Intent>>{
      DoNothingAndStopPropagationTextIntent:
          DoNothingAction(consumesKey: false),
      _MoveCaretIntent: _HostAction<_MoveCaretIntent>(
        enabled: (_) => _canUseSelectionActions,
        invoke: _moveCaret,
      ),
      _TraverseIntent: _HostAction<_TraverseIntent>(
        invoke: _handleTraverseIntent,
      ),
      _MoveDocumentBlockIntent: _HostAction<_MoveDocumentBlockIntent>(
        // Keep the exact chord at this nearest command boundary even when
        // composition or a cross-block selection makes the move a no-op.
        enabled: (_) => _canMutateActions && _documentHost != null,
        invoke: (intent) {
          widget.inputSession.suppressNextSelector(intent.delta < 0
              ? 'moveToBeginningOfDocumentAndModifySelection:'
              : 'moveToEndOfDocumentAndModifySelection:');
          return _documentHost?.moveActiveBlock(intent.delta);
        },
      ),
      HomericInsertParagraphBreakIntent:
          _HostAction<HomericInsertParagraphBreakIntent>(
        enabled: (_) =>
            _ownsEditingFocus &&
            (_documentHost?.acceptsPendingRowStructuralKey ?? false),
        invoke: (_) => _controller.insertParagraphBreak(),
      ),
      DismissIntent: _HostAction<DismissIntent>(
        enabled: (_) => _contextMenuController?.isShown ?? false,
        invoke: (_) => _dismissContextMenu(),
      ),
      DeleteCharacterIntent: _HostAction<DeleteCharacterIntent>(
        // Match Enter: after a split the active block can advance before the
        // trailing row mounts, so the still-focused leading row must keep
        // boundary Backspace/Delete live through pending-row settlement.
        enabled: (intent) =>
            !_nativeInputTakesDelete(forward: intent.forward) &&
            (_documentHost?.acceptsPendingRowStructuralKey ?? true) &&
            (_canMutateActions ||
                (_ownsEditingFocus &&
                    !_controller.isReadOnly &&
                    _controller.composing == null &&
                    (_documentHost?.acceptsPendingRowStructuralKey ?? false))),
        invoke: (intent) => intent.forward
            ? _controller.deleteForward()
            : _controller.deleteBackward(),
      ),
      ExtendSelectionByCharacterIntent:
          _HostAction<ExtendSelectionByCharacterIntent>(
        enabled: (_) => _canUseSelectionActions,
        invoke: (intent) => _moveCaret(_MoveCaretIntent(
          intent.forward
              ? CaretMovementDirection.right
              : CaretMovementDirection.left,
          !intent.collapseSelection,
        )),
      ),
      ExtendSelectionVerticallyToAdjacentLineIntent:
          _HostAction<ExtendSelectionVerticallyToAdjacentLineIntent>(
        enabled: (_) => _canUseSelectionActions,
        invoke: (intent) => _moveCaret(_MoveCaretIntent(
          intent.forward
              ? CaretMovementDirection.down
              : CaretMovementDirection.up,
          !intent.collapseSelection,
        )),
      ),
      ExtendSelectionToLineBreakIntent:
          _HostAction<ExtendSelectionToLineBreakIntent>(
        enabled: (_) => _canUseSelectionActions,
        invoke: (intent) => _moveToLineBoundary(
          forward: intent.forward,
          extend: !intent.collapseSelection,
        ),
      ),
      ExpandSelectionToLineBreakIntent:
          _HostAction<ExpandSelectionToLineBreakIntent>(
        enabled: (_) => _canUseSelectionActions,
        invoke: (intent) => _moveToLineBoundary(
          forward: intent.forward,
          extend: true,
        ),
      ),
      ExtendSelectionToDocumentBoundaryIntent:
          _HostAction<ExtendSelectionToDocumentBoundaryIntent>(
        enabled: (_) => _canUseSelectionActions && _documentHost != null,
        invoke: (intent) => _documentHost?.moveToDocumentBoundary(
          forward: intent.forward,
          extend: !intent.collapseSelection,
        ),
      ),
      ExpandSelectionToDocumentBoundaryIntent:
          _HostAction<ExpandSelectionToDocumentBoundaryIntent>(
        enabled: (_) => _canMutateActions && _documentHost != null,
        // AppKit delivers Cmd+Shift+Up/Down through these document-boundary
        // selectors instead of the raw key path. Keep the native selector
        // route converged with the document block-move shortcut.
        invoke: (intent) =>
            _documentHost?.moveActiveBlock(intent.forward ? 1 : -1),
      ),
      ExtendSelectionToNextWordBoundaryIntent:
          _HostAction<ExtendSelectionToNextWordBoundaryIntent>(
        enabled: (_) => _canUseSelectionActions,
        invoke: (intent) => _moveByWord(
          forward: intent.forward,
          collapseSelection: intent.collapseSelection,
        ),
      ),
      ExtendSelectionToNextWordBoundaryOrCaretLocationIntent:
          _HostAction<ExtendSelectionToNextWordBoundaryOrCaretLocationIntent>(
        enabled: (_) => _canUseSelectionActions,
        invoke: (intent) => _moveByWord(
          forward: intent.forward,
          collapseSelection: intent.collapseSelection,
          collapseAtReversal: intent.collapseAtReversal,
        ),
      ),
      DeleteToNextWordBoundaryIntent:
          _HostAction<DeleteToNextWordBoundaryIntent>(
        enabled: (_) => _canMutateActions,
        invoke: (intent) => _deleteByWord(forward: intent.forward),
      ),
      // Cmd+Backspace / Cmd+Delete on macOS, Ctrl+K (deleteToEndOfParagraph:)
      // and the matching AppKit selectors: delete to the visual line edge.
      DeleteToLineBreakIntent: _HostAction<DeleteToLineBreakIntent>(
        enabled: (_) => _canMutateActions,
        invoke: (intent) => _deleteToLineBoundary(forward: intent.forward),
      ),
      // Option+Up/Down on macOS: caret to the start/end of the paragraph.
      ExtendSelectionToNextParagraphBoundaryIntent:
          _HostAction<ExtendSelectionToNextParagraphBoundaryIntent>(
        enabled: (_) => _canUseSelectionActions,
        invoke: (intent) {
          // AppKit may follow the handled chord with its own line-edge
          // selector, which would undo a step into the next paragraph.
          widget.inputSession.suppressNextSelector(intent.forward
              ? 'moveToEndOfParagraph:'
              : 'moveToBeginningOfParagraph:');
          return _moveToParagraphBoundary(
            forward: intent.forward,
            collapseSelection: intent.collapseSelection,
          );
        },
      ),
      ExtendSelectionToNextParagraphBoundaryOrCaretLocationIntent: _HostAction<
          ExtendSelectionToNextParagraphBoundaryOrCaretLocationIntent>(
        enabled: (_) => _canUseSelectionActions,
        invoke: (intent) => _moveToParagraphBoundary(
          forward: intent.forward,
          collapseSelection: intent.collapseSelection,
        ),
      ),
      // Ctrl+T on macOS (transpose:).
      TransposeCharactersIntent: _HostAction<TransposeCharactersIntent>(
        enabled: (_) => _canMutateActions,
        invoke: (_) => _transposeCharacters(),
      ),
      CopySelectionTextIntent: _HostAction<CopySelectionTextIntent>(
        enabled: (intent) =>
            _canCopy && (!intent.collapseSelection || _canMutateActions),
        invoke: (intent) =>
            intent.collapseSelection ? _clipboard.cut() : _clipboard.copy(),
      ),
      PasteTextIntent: _HostAction<PasteTextIntent>(
        enabled: (_) => _canMutateActions,
        invoke: (_) => _clipboard.paste(),
      ),
      SelectAllTextIntent: _HostAction<SelectAllTextIntent>(
        enabled: (_) =>
            _canUseSelectionActions &&
            (_documentHost != null || block.contentLength > 0),
        invoke: (_) => _documentHost?.selectAll() ?? _selectAll(),
      ),
      UndoTextIntent: _HostAction<UndoTextIntent>(
        enabled: (_) => _canMutateActions && _controller.canUndo,
        invoke: (_) {
          // Cmd+Z may also arrive as AppKit `undo:` after the shortcut path.
          // Suppress the follow-up selector so one physical command cannot
          // mutate history twice.
          widget.inputSession.suppressNextSelector('undo:');
          return _controller.undo();
        },
      ),
      RedoTextIntent: _HostAction<RedoTextIntent>(
        enabled: (_) => _canMutateActions && _controller.canRedo,
        invoke: (_) {
          widget.inputSession.suppressNextSelector('redo:');
          return _controller.redo();
        },
      ),
      _DocumentCommandIntent: _DocumentCommandAction(this, _hostEpoch),
    };

    final semanticsSelection = localSelection == null
        ? null
        : TextSelection(
            baseOffset: localSelection.anchor,
            extentOffset: localSelection.head,
            affinity: localSelection.affinity == HomericCaretAffinity.upstream
                ? TextAffinity.upstream
                : TextAffinity.downstream,
          );
    return _EditableSemantics(
      value: block.text,
      hint: placeholderVisible ? widget.placeholderText : null,
      header: widget.semanticsHeader,
      selection: semanticsSelection,
      focused: _focusNode.hasFocus,
      editable:
          _documentHost == null || _controller.activeBlockId == widget.blockId,
      readOnly: _controller.isReadOnly,
      textDirection: widget.paragraphSpec.direction == ParagraphDirection.rtl
          ? TextDirection.rtl
          : TextDirection.ltr,
      onFocus: _focusNode.requestFocus,
      onTap: _focusNode.requestFocus,
      onSetText: _controller.isReadOnly ? null : _setSemanticsText,
      onSetSelection: _setSemanticsSelection,
      onCopy: _canCopy ? _semanticsCopy : null,
      onCut: _canCopy && _canMutateActions ? _semanticsCut : null,
      onPaste: _canMutateActions ? _semanticsPaste : null,
      onSelectAll: _canUseSelectionActions && block.contentLength > 0
          ? _semanticsSelectAll
          : null,
      child: TextFieldTapRegion(
        onTapOutside: (_) {
          _documentHost?.hideTouchSelectionChrome();
          _hideLocalTouchSelectionChrome();
          _dismissContextMenu();
        },
        child: DefaultTextEditingShortcuts(
          child: Shortcuts(
            shortcuts: shortcuts,
            child: Actions(
              actions: actions,
              child: Builder(
                builder: (commandContext) {
                  _commandContext = commandContext;
                  return Focus(
                    focusNode: _focusNode,
                    onFocusChange: _focusChanged,
                    // Inside a document, the paragraph's origin is published
                    // as this block's geometry origin.
                    child: _documentHost == null
                        ? body
                        : CompositedTransformTarget(
                            link: _documentBlockLayerLink,
                            child: body,
                          ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }

  bool get _canUseSelectionActions =>
      _ownsEditingFocus &&
      _controller.activeBlockId == widget.blockId &&
      _controller.composing == null;

  bool get _canMutateActions =>
      _canUseSelectionActions && !_controller.isReadOnly;

  /// Whether UIKit's text input, not the framework, should take a Backspace
  /// or forward Delete.
  ///
  /// An iPad with a hardware keyboard sends one key event per press; iOS
  /// repeats a held key only inside its own text input, as `deleteBackward`
  /// calls. A Backspace the framework handles therefore deletes one letter
  /// however long it is held. Flutter's text fields hand the key back to
  /// UIKit for the same reason, so this does too wherever UIKit can make the
  /// delete: a caret or selection inside this block's words, with the block
  /// attached to the platform's input. The deletes it cannot make, at a
  /// block's edge or across blocks, stay with the document.
  bool _nativeInputTakesDelete({required bool forward}) {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.iOS) return false;
    if (_documentHost == null || !_ownsInput) return false;
    if (widget.inputSession.activeBlockId != widget.blockId) return false;
    final block = _block;
    final selection = _controller.selection;
    if (block == null || selection == null) return false;
    final document = _controller.document;
    final index = document.indexOfBlockId(widget.blockId);
    if (index == null) return false;
    final contentStart = document.positionAt(index, 0);
    final contentEnd = document.positionAt(index, block.contentLength);
    if (selection.start < contentStart || selection.end > contentEnd) {
      return false;
    }
    if (!selection.isCollapsed) return true;
    final offset = selection.head - contentStart;
    return forward ? offset < block.contentLength : offset > 0;
  }

  bool get _canCopy {
    final selection = _controller.selection;
    return _canUseSelectionActions &&
        selection != null &&
        !selection.isCollapsed;
  }

  Object? _dispatchIntent(Intent intent) {
    final commandContext = _commandContext;
    return commandContext == null
        ? null
        : Actions.maybeInvoke(commandContext, intent);
  }

  /// Tab nests a markdown list item; Shift+Tab outdents. Otherwise focus
  /// traversal (desktop foundation R8 for non-list text).
  Object? _handleTraverseIntent(_TraverseIntent intent) {
    if (_tryMarkdownListIndent(outdent: intent.backward)) {
      return null;
    }
    return intent.backward
        ? _focusNode.previousFocus()
        : _focusNode.nextFocus();
  }

  bool _tryMarkdownListIndent({required bool outdent}) {
    if (!_canMutateActions) return false;
    final local = _localSelection();
    if (local == null || !local.isCollapsed) return false;
    final block = _block;
    if (block == null) return false;
    final edit = outdent
        ? HomericMarkdownListIndent.outdent(block.text)
        : HomericMarkdownListIndent.nest(block.text);
    if (edit == null) return false;
    final nextCaret = (local.head + edit.caretDelta)
        .clamp(0, block.contentLength + edit.caretDelta);
    return _controller.applyBlockEditBatch(
      blockId: widget.blockId,
      edits: <CanonicalTextEdit>[
        CanonicalTextEdit(edit.start, edit.end, edit.replacement),
      ],
      selection: BlockTextSelection.collapsed(nextCaret),
    );
  }

  _DocumentCommandDisposition _invokeDocumentCommand(
    _DocumentCommandIntent intent,
    int epoch,
  ) {
    if (!_isHostEpochCurrent(epoch)) {
      return _DocumentCommandDisposition.ignored;
    }
    final documentHost = _documentHost;
    if (documentHost == null) return _DocumentCommandDisposition.ignored;
    if (!identical(documentHost.commandBindings, intent.registrationOwner)) {
      return _DocumentCommandDisposition.ignored;
    }
    final context = documentHost.createCommandContext(
      blockId: widget.blockId,
      hostEpoch: epoch,
      isCurrent: () => _isHostEpochCurrent(epoch),
    );
    for (final binding in intent.bindings) {
      if (!context.isCurrent) {
        return _DocumentCommandDisposition.ignored;
      }
      final revisionBefore = _controller.stateRevision;
      final result = binding.onInvoke(context);
      if (_controller.stateRevision != revisionBefore) {
        throw StateError(
          'A Homeric document command handler must return before editor '
          'state changes.',
        );
      }
      switch (result) {
        case HomericDocumentCommandIgnored():
          continue;
        case HomericDocumentCommandRejected():
          _suppressFollowUpSelector(intent);
          final rejection = HomericDocumentCommandRejection(
            reason: result.reason,
            announcement: result.announcement,
            blockId: widget.blockId,
            hostEpoch: epoch,
          );
          documentHost.reportCommandRejection(rejection);
          // Flutter 3.24 does not yet expose the multi-view announcement API.
          // ignore: deprecated_member_use
          SemanticsService.announce(
            result.announcement,
            Directionality.of(this.context),
          );
          return _DocumentCommandDisposition.handled;
        case HomericDocumentCommandHandled():
          _suppressFollowUpSelector(intent);
          return _DocumentCommandDisposition.handled;
        case HomericDocumentCommandPrepared():
          if (!context.isCurrent) {
            return _DocumentCommandDisposition.ignored;
          }
          _controller.applyPreparedCommand(result.command);
          _suppressFollowUpSelector(intent);
          return _DocumentCommandDisposition.handled;
      }
    }
    final fallback = intent.fallback;
    final commandContext = _commandContext;
    if (fallback != null && context.isCurrent && commandContext != null) {
      final action =
          Actions.maybeFind<Intent>(commandContext, intent: fallback);
      if (action == null || !action.isEnabled(fallback)) {
        return _DocumentCommandDisposition.ignored;
      }
      final result = _dispatchIntent(fallback);
      return switch (action.toKeyEventResult(fallback, result)) {
        KeyEventResult.handled => _DocumentCommandDisposition.handled,
        KeyEventResult.ignored => _DocumentCommandDisposition.ignored,
        KeyEventResult.skipRemainingHandlers =>
          _DocumentCommandDisposition.skipRemainingHandlers,
      };
    }
    return _DocumentCommandDisposition.ignored;
  }

  void _suppressFollowUpSelector(_DocumentCommandIntent intent) {
    final selector = intent.appKitSelector;
    if (selector != null) widget.inputSession.suppressNextSelector(selector);
  }

  Object? _selectAll() {
    final block = _block;
    if (block == null) return null;
    // Select All owns the complete source range. Arrow extension may
    // move an anchor past hidden markup at the start of the paragraph.
    final start = _controller.globalPositionForBlockOffset(widget.blockId, 0);
    _controller.setSelection(
      HomericSelection(anchor: start, head: start + block.contentLength),
      navigation: true,
      resetPreferredX: true,
    );
    return null;
  }

  BlockTextSelection? _localSelection() {
    final documentHost = _documentHost;
    if (documentHost != null) {
      return documentHost.selectionFragmentForBlock(widget.blockId);
    }
    final selection = _controller.selection;
    if (selection == null) return null;
    try {
      return BlockTextSelection(
        anchor: _controller.blockOffsetForGlobalPosition(
          widget.blockId,
          selection.anchor,
        ),
        head: _controller.blockOffsetForGlobalPosition(
          widget.blockId,
          selection.head,
        ),
        affinity: selection.affinity,
      );
    } on ArgumentError {
      return null;
    }
  }

  ({int offset, HomericCaretAffinity affinity})? _localSelectionEndpoint(
    HomericSelectionEndpoint endpoint,
  ) {
    final selection = _controller.selection;
    if (selection == null) return null;
    final globalPosition = endpoint == HomericSelectionEndpoint.start
        ? selection.start
        : selection.end;
    final resolved = _controller.document.resolve(globalPosition);
    if (resolved is! InlinePosition || resolved.block.id != widget.blockId) {
      return null;
    }
    return (
      offset: resolved.offset,
      affinity: globalPosition == selection.head
          ? selection.affinity
          : endpoint == HomericSelectionEndpoint.start
              ? HomericCaretAffinity.downstream
              : HomericCaretAffinity.upstream,
    );
  }

  LayerLink _selectionLayerLink(HomericSelectionEndpoint endpoint) {
    final documentHost = _documentHost;
    if (documentHost != null) {
      return documentHost.touchSelectionLayerLink(endpoint);
    }
    final selection = _controller.selection;
    final physicalEndpoint = selection == null
        ? endpoint
        : homericPhysicalSelectionEndpoint(
            endpoint: endpoint,
            selectionStart: selection.start,
            selectionEnd: selection.end,
            selectionHead: selection.head,
            movingEndpoint: _localTouchMovingEndpoint,
          );
    return physicalEndpoint == HomericSelectionEndpoint.start
        ? _selectionStartLayerLink
        : _selectionEndLayerLink;
  }

  List<Widget> _selectionEndpointTargets(ParagraphGeometry geometry) {
    if (_resolvedTouchSelectionConfiguration == null) {
      return const <Widget>[];
    }
    final targets = <Widget>[];
    for (final endpoint in HomericSelectionEndpoint.values) {
      final local = _localSelectionEndpoint(endpoint);
      if (local == null) continue;
      final rect = geometry
          .caretRect(
            DocOffset(local.offset),
            assoc: _assoc(local.affinity),
          )
          .value;
      // Flutter's handles hang from the selection point at the foot of the
      // line, as EditableText leads them, so the target sits on that line's
      // bottom edge rather than over the caret.
      targets.add(
        Positioned.fromRect(
          rect: Rect.fromLTWH(
            rect.left,
            rect.bottom,
            rect.width <= 0 ? 1 : rect.width,
            0,
          ),
          child: IgnorePointer(
            child: CompositedTransformTarget(
              key: ValueKey<(HomericSelectionEndpoint, String)>(
                (endpoint, widget.blockId),
              ),
              link: _selectionLayerLink(endpoint),
              child: const SizedBox.expand(),
            ),
          ),
        ),
      );
    }
    return targets;
  }

  HomericResolvedTouchSelectionConfiguration?
      get _resolvedTouchSelectionConfiguration {
    final documentHost = _documentHost;
    if (documentHost != null) {
      return documentHost.resolvedTouchSelectionConfiguration;
    }
    return (widget.touchSelectionConfiguration ??
            const HomericTouchSelectionConfiguration.adaptive())
        .resolve(defaultTargetPlatform);
  }

  BlockTextRange? _localComposing() {
    final composing = _controller.composing;
    if (composing == null) return null;
    try {
      return BlockTextRange(
        _controller.blockOffsetForGlobalPosition(
          widget.blockId,
          composing.start,
        ),
        _controller.blockOffsetForGlobalPosition(
          widget.blockId,
          composing.end,
        ),
      );
    } on ArgumentError {
      return null;
    }
  }

  RevealState _revealState(
    List<Decoration> decorations,
    BlockTextSelection? selection,
    BlockTextRange? composing, {
    required bool expanded,
  }) {
    final revealed = <Decoration>[];
    // A folded superscript has a visible edge at the start of its source.
    // Keep it folded at either edge and when selected whole. A caret or
    // composition inside the source still opens it for editing.
    late final markers = <int>{
      for (final d in decorations)
        if (d.kind == DecorationKind.widget && d.spec is HomericGluedSlot)
          d.start,
    };

    bool holdsMarker(Decoration hide) {
      if (selection == null || !isMarkdownMarkHideDecoration(hide)) {
        return false;
      }
      final atEdge = selection.isCollapsed && selection.start == hide.start;
      final covers = selection.start <= hide.start && selection.end >= hide.end;
      return (atEdge || covers) && markers.contains(hide.start);
    }

    for (final decoration in decorations) {
      if (decoration.kind != DecorationKind.replace) continue;
      if (isSealedMarkHideDecoration(decoration)) continue;
      // A marker the host draws elsewhere stays folded under a selection;
      // only a caret in it shows its source.
      // The document's selection, not this block's piece of it: one that
      // ends at this block's start reaches it as a collapsed piece.
      final keepFolded = _controller.navigateVisibleText &&
          isMarkdownMarkHideDecoration(decoration) &&
          selection != null &&
          (expanded &&
                  selection.start <= decoration.start &&
                  selection.end >= decoration.end ||
              _controller.navigationOrigin != null &&
                  selection.start == decoration.start);
      final held = decoration.spec is HomericHeldUnderSelection && expanded ||
          holdsMarker(decoration) ||
          keepFolded;
      if ((!held &&
              _touches(decoration.start, decoration.end, selection?.start,
                  selection?.end)) ||
          _touches(decoration.start, decoration.end, composing?.start,
              composing?.end)) {
        revealed.add(decoration);
      }
    }
    return revealed.isEmpty ? RevealState.none : RevealState.of(revealed);
  }

  static bool _touches(int start, int end, int? rangeStart, int? rangeEnd) {
    if (rangeStart == null || rangeEnd == null) return false;
    // Decoration ranges are half-open [start, end); a collapsed caret exactly
    // at end must not reveal (e.g. trailing space after `[label](url)`).
    if (rangeStart == rangeEnd) return rangeStart >= start && rangeStart < end;
    return rangeStart < end && rangeEnd > start;
  }

  void _tapDown(ParagraphGeometry geometry, TapDragDownDetails details) {
    _proofingTapDown = null;
    if (details.consecutiveTapCount != 1 || !_canUsePointer(geometry)) return;
    _contextMenuShownAtTapDown = _isContextMenuShown;
    _dismissContextMenu();
    final hit = _caretForPoint(geometry, details.localPosition);
    _resetPointerState();
    if (defaultTargetPlatform == TargetPlatform.iOS &&
        details.kind == PointerDeviceKind.touch &&
        _ownsEditingFocus &&
        !_controller.isReadOnly) {
      _pendingIosTap = hit;
      return;
    }
    _relocate(hit.position, hit.position, affinity: hit.affinity);
    _syncTouchSelectionChrome(details.kind);
    // A click on a proofing mark offers its fix once the press lifts.
    final proofing = _proofingIssueAt(hit.position);
    if (proofing != null) {
      _proofingTapDown = (found: proofing, point: details.localPosition);
    }
  }

  ({_ResolvedProofingIssue found, Offset point})? _proofingTapDown;

  void _completeProofingTap(PointerDeviceKind? kind) {
    final pending = _proofingTapDown;
    _proofingTapDown = null;
    if (pending == null || _controller.isReadOnly) return;
    final found = pending.found;
    if (!_currentProofing.contains(found)) return;
    final onTap = widget.onProofingIssueTap;
    if (_isTouchKind(kind) && !_usesDesktopMenu && onTap != null) {
      onTap(_proofingTapFor(found));
      return;
    }
    // The click's focus settles first; then the menu has a host.
    void show() {
      if (!mounted || !_currentProofing.contains(found)) return;
      _secondaryLocalPosition = pending.point;
      _secondaryWordRange = found.range;
      _showContextMenu(useSecondaryAnchor: true);
    }

    if (_canUseSelectionActions) {
      show();
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) => show());
      WidgetsBinding.instance.scheduleFrame();
    }
  }

  void _completeSingleTap(PointerDeviceKind? kind) {
    final pending = _pendingIosTap;
    final menuWasShown = _contextMenuShownAtTapDown;
    _pendingIosTap = null;
    _contextMenuShownAtTapDown = false;
    if (pending == null) return;
    // As in Notes, a tap on the caret or inside the selection toggles the edit
    // menu and leaves the selection where it is.
    final selection = _localSelection();
    if (selection != null &&
        (selection.isCollapsed
            ? pending.position == selection.head
            : pending.position >= selection.start &&
                pending.position <= selection.end)) {
      if (!menuWasShown) _showContextMenu();
      return;
    }
    _relocate(
      pending.position,
      pending.position,
      affinity: pending.affinity,
    );
    _syncTouchSelectionChrome(kind);
    // A tap on a misspelled word offers its replacements.
    // A touch menu has nothing to offer for a word with no guesses; the
    // desktop menu still has Learn and Ignore.
    final spelling = _spellingSuggestionAt(pending.position);
    if (spelling != null &&
        (_usesDesktopMenu || spelling.replacements.isNotEmpty)) {
      _showContextMenu();
      return;
    }
    // A tap on a proofing mark offers its fix: the menu on a desktop, the
    // host's sheet on touch.
    final proofing = _proofingIssueAt(pending.position);
    if (proofing != null) {
      final onTap = widget.onProofingIssueTap;
      if (!_usesDesktopMenu && onTap != null) {
        onTap(_proofingTapFor(proofing));
      } else {
        _secondaryWordRange = proofing.range;
        _showContextMenu();
      }
    }
  }

  void _doubleTapDown(
    ParagraphGeometry geometry,
    TapDragDownDetails details,
  ) {
    if (!_canUsePointer(geometry)) return;
    _dismissContextMenu();
    _startWordSelection(geometry, details.localPosition);
    _syncTouchSelectionChrome(details.kind);
    if (_isTouchKind(details.kind)) _showContextMenu();
  }

  void _tripleTapDown(
    ParagraphGeometry geometry,
    TapDragDownDetails details,
  ) {
    if (!_canUsePointer(geometry)) return;
    _dismissContextMenu();
    _startParagraphSelection();
    _syncTouchSelectionChrome(details.kind);
  }

  void _startSelectionDrag(
    ParagraphGeometry geometry,
    TapDragStartDetails details,
  ) {
    if (!_canUsePointer(geometry)) return;
    _dismissContextMenu();
    final count = details.consecutiveTapCount;
    if (count >= 3) {
      _startParagraphSelection();
      _syncTouchSelectionChrome(details.kind);
      return;
    }
    if (count == 2) {
      _startWordSelection(geometry, details.localPosition);
      _syncTouchSelectionChrome(details.kind);
      return;
    }
    final hit = _caretForPoint(geometry, details.localPosition);
    _dragMode = _DragSelectionMode.character;
    _dragAnchor = hit.position;
    _dragWordAnchor = null;
    _relocate(hit.position, hit.position, affinity: hit.affinity);
    _syncTouchSelectionChrome(details.kind);
    final documentHost = _documentHost;
    if (documentHost != null) {
      documentHost.beginPointerSelectionDrag(
        _controller.globalPositionForBlockOffset(
          widget.blockId,
          hit.position,
        ),
        owner: this,
      );
    }
  }

  void _longPressStart(
    ParagraphGeometry geometry,
    LongPressStartDetails details,
  ) {
    if (!_canUsePointer(geometry)) return;
    if (defaultTargetPlatform == TargetPlatform.iOS &&
        _ownsEditingFocus &&
        !_controller.isReadOnly &&
        widget.inputSession.activeBlockId == widget.blockId) {
      // As in Notes, a long press while writing carries the caret under the
      // finger with the magnifier, and lifting opens the edit menu.
      _resetPointerState();
      _dismissContextMenu();
      _longPressActive = true;
      _longPressMovesCaret = true;
      // The loupe lives in the touch chrome, which a caret placed some other
      // way (a key, a fresh open) may not have asked for yet.
      _syncTouchSelectionChrome(PointerDeviceKind.touch);
      _moveCaretUnderLongPress(
        geometry,
        details.localPosition,
        details.globalPosition,
      );
      return;
    }
    _longPressActive = true;
    _dismissContextMenu();
    final word = _wordForPoint(geometry, details.localPosition);
    _startWordSelection(geometry, details.localPosition);
    _syncTouchSelectionChrome(PointerDeviceKind.touch);
    final documentHost = _documentHost;
    if (documentHost != null) {
      documentHost.beginPointerWordSelectionDrag(
        _controller.globalPositionForBlockOffset(widget.blockId, word.start),
        _controller.globalPositionForBlockOffset(widget.blockId, word.end),
        owner: this,
      );
      documentHost.updateTouchSelectionMagnifier(
        details.globalPosition,
        owner: this,
      );
    } else {
      _updateLocalTouchMagnifier(geometry, details.globalPosition);
    }
  }

  void _longPressMoveUpdate(
    ParagraphGeometry geometry,
    LongPressMoveUpdateDetails details,
  ) {
    if (!_longPressActive) return;
    if (_longPressMovesCaret) {
      _moveCaretUnderLongPress(
        geometry,
        details.localPosition,
        details.globalPosition,
      );
      return;
    }
    final documentHost = _documentHost;
    if (documentHost != null) {
      if (!documentHost.updatePointerSelectionDrag(
        details.globalPosition,
        owner: this,
      )) {
        _longPressActive = false;
        return;
      }
      documentHost.updateTouchSelectionMagnifier(
        details.globalPosition,
        owner: this,
      );
      return;
    }
    _updateSelectionDrag(geometry, details.localPosition);
    _updateLocalTouchMagnifier(geometry, details.globalPosition);
  }

  void _moveCaretUnderLongPress(
    ParagraphGeometry geometry,
    Offset localPosition,
    Offset globalPosition,
  ) {
    final hit = _caretForPoint(geometry, localPosition);
    _relocate(hit.position, hit.position, affinity: hit.affinity);
    final documentHost = _documentHost;
    final render = _overlayContext?.findRenderObject();
    if (documentHost != null && render is RenderBox && render.hasSize) {
      // The caret stays in this block, so the loupe does too: past its edge
      // the document magnifier would preview another block's text.
      // Clamp in the box's own space (hosts may scale it) and stay a hair
      // inside the far edges, which belong to the next block's hit test.
      final local = render.globalToLocal(globalPosition);
      final clamped = Offset(
        local.dx.clamp(0, math.max(0, render.size.width - 0.5)).toDouble(),
        local.dy.clamp(0, math.max(0, render.size.height - 0.5)).toDouble(),
      );
      documentHost.updateTouchSelectionMagnifier(
        render.localToGlobal(clamped),
      );
    } else if (documentHost == null) {
      _updateLocalTouchMagnifier(geometry, globalPosition);
    }
  }

  void _longPressEnd() {
    final wasActive = _longPressActive;
    _longPressActive = false;
    _documentHost?.hideTouchSelectionMagnifier();
    _localTouchOverlayCoordinator.hideMagnifier();
    _endSelectionPointer();
    if (wasActive) _showContextMenu();
  }

  void _longPressCancel() {
    _longPressActive = false;
    _documentHost?.hideTouchSelectionMagnifier();
    _localTouchOverlayCoordinator.hideMagnifier();
    _cancelSelectionPointer();
  }

  void _cancelGestureSequence() {
    if (_longPressActive) {
      _longPressCancel();
    } else {
      _cancelSelectionPointer();
    }
  }

  void _updateLocalTouchMagnifier(
    ParagraphGeometry geometry,
    Offset globalPosition,
  ) {
    final overlayContext = _overlayContext;
    if (overlayContext == null) return;
    final info = _magnifierInfoForPoint(
      geometry,
      overlayContext,
      globalPosition,
    );
    if (info == null) {
      _localTouchOverlayCoordinator.hideMagnifier();
    } else {
      _localTouchOverlayCoordinator.showOrUpdateMagnifier(info);
    }
  }

  void _syncTouchSelectionChrome(PointerDeviceKind? kind) {
    final documentHost = _documentHost;
    if (kind == null ||
        kind == PointerDeviceKind.touch ||
        kind == PointerDeviceKind.stylus) {
      if (documentHost != null) {
        documentHost.showTouchSelectionChrome();
      } else {
        _showLocalTouchSelectionChrome();
      }
    } else {
      if (documentHost != null) {
        documentHost.hideTouchSelectionChrome();
      } else {
        _hideLocalTouchSelectionChrome();
      }
    }
  }

  void _showLocalTouchSelectionChrome() {
    if (_documentHost != null ||
        _resolvedTouchSelectionConfiguration == null ||
        _localSelection() == null) {
      _hideLocalTouchSelectionChrome();
      return;
    }
    _localTouchSelectionRequested = true;
    _scheduleLocalTouchSelectionSync();
  }

  void _hideLocalTouchSelectionChrome() {
    _localTouchSelectionRequested = false;
    _localTouchSelectionSyncScheduled = false;
    _disposeLocalTouchSelectionOverlay();
  }

  void _scheduleLocalTouchSelectionSync() {
    if (_localTouchSelectionSyncScheduled) return;
    _localTouchSelectionSyncScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _localTouchSelectionSyncScheduled = false;
      if (mounted && _localTouchSelectionRequested) {
        _syncLocalTouchSelectionOverlay();
      }
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  void _syncLocalTouchSelectionOverlay() {
    final configuration = _resolvedTouchSelectionConfiguration;
    final selection = _localSelection();
    final geometry = _currentGeometry();
    final overlayContext = _overlayContext;
    final render = overlayContext?.findRenderObject();
    if (_documentHost != null ||
        configuration == null ||
        selection == null ||
        geometry == null ||
        !_isCurrentGeometry(geometry) ||
        render is! RenderBox ||
        !render.attached ||
        !render.hasSize ||
        Overlay.maybeOf(context, rootOverlay: true) == null) {
      _disposeLocalTouchSelectionOverlay();
      return;
    }
    var start = _localTouchEndpoint(
      HomericSelectionEndpoint.start,
      geometry,
      render,
    );
    var end = _localTouchEndpoint(
      HomericSelectionEndpoint.end,
      geometry,
      render,
    );
    if (homericPhysicalSelectionEndpoint(
          endpoint: HomericSelectionEndpoint.start,
          selectionStart: selection.start,
          selectionEnd: selection.end,
          selectionHead: selection.head,
          movingEndpoint: _localTouchMovingEndpoint,
        ) ==
        HomericSelectionEndpoint.end) {
      final previousStart = start;
      start = end;
      end = previousStart;
    }
    if (start == null || end == null) {
      _disposeLocalTouchSelectionOverlay();
      return;
    }
    _localTouchOverlayCoordinator.sync(
      context: context,
      debugRequiredFor: widget,
      controls: configuration.selectionControls,
      magnifierConfiguration: configuration.magnifierConfiguration,
      toolbarLayerLink: _localTouchToolbarLayerLink,
      collapsed: selection.isCollapsed && _localTouchMovingEndpoint == null,
      start: start,
      end: end,
      onSelectionHandleTapped: _showContextMenu,
      onStartHandleDragStart: (details) => _beginLocalTouchHandleDrag(
        HomericSelectionEndpoint.start,
        details.globalPosition,
      ),
      onStartHandleDragUpdate: (details) =>
          _updateLocalTouchHandleDrag(details.globalPosition),
      onStartHandleDragEnd: (_) => _releaseLocalTouchHandle(),
      onEndHandleDragStart: (details) => _beginLocalTouchHandleDrag(
        HomericSelectionEndpoint.end,
        details.globalPosition,
      ),
      onEndHandleDragUpdate: (details) =>
          _updateLocalTouchHandleDrag(details.globalPosition),
      onEndHandleDragEnd: (_) => _releaseLocalTouchHandle(),
    );
  }

  void _beginLocalTouchHandleDrag(
    HomericSelectionEndpoint endpoint,
    Offset globalPosition,
  ) {
    final selection = _localSelection();
    final geometry = _currentGeometry();
    if (selection == null ||
        geometry == null ||
        _controller.composing != null) {
      _endLocalTouchHandleDrag();
      return;
    }
    _localTouchMovingEndpoint = endpoint;
    _dragMode = _DragSelectionMode.character;
    _dragWordAnchor = null;
    _dragAnchor = endpoint == HomericSelectionEndpoint.start
        ? selection.end
        : selection.start;
    final render = _overlayContext?.findRenderObject();
    final local = _localSelectionEndpoint(endpoint);
    final moving = render is RenderBox && render.attached && local != null
        ? render.localToGlobal(geometry
            .caretRect(DocOffset(local.offset), assoc: _assoc(local.affinity))
            .value
            .center)
        : null;
    _localTouchHandleGrabDy =
        moving == null ? 0 : moving.dy - globalPosition.dy;
    _updateLocalTouchMagnifier(
      geometry,
      globalPosition.translate(0, _localTouchHandleGrabDy),
    );
  }

  void _updateLocalTouchHandleDrag(Offset globalPosition) {
    if (_localTouchMovingEndpoint == null) return;
    final geometry = _currentGeometry();
    final overlayContext = _overlayContext;
    final render = overlayContext?.findRenderObject();
    if (geometry == null ||
        !_isCurrentGeometry(geometry) ||
        render is! RenderBox ||
        !render.attached) {
      _endLocalTouchHandleDrag();
      return;
    }
    final point = globalPosition.translate(0, _localTouchHandleGrabDy);
    _updateSelectionDrag(geometry, render.globalToLocal(point));
    _updateLocalTouchMagnifier(geometry, point);
  }

  void _endLocalTouchHandleDrag() {
    if (_localTouchMovingEndpoint == null) return;
    _localTouchMovingEndpoint = null;
    _localTouchOverlayCoordinator.hideMagnifier();
    _resetPointerState();
  }

  /// A released handle brings the edit menu back, as in Notes. Teardown and
  /// cancellation end the drag through [_endLocalTouchHandleDrag] silently.
  void _releaseLocalTouchHandle() {
    if (_localTouchMovingEndpoint == null) return;
    _endLocalTouchHandleDrag();
    _showContextMenu();
  }

  HomericSelectionOverlayEndpoint? _localTouchEndpoint(
    HomericSelectionEndpoint endpoint,
    ParagraphGeometry geometry,
    RenderBox render,
  ) {
    final local = _localSelectionEndpoint(endpoint);
    if (local == null) return null;
    final rect = geometry
        .caretRect(
          DocOffset(local.offset),
          assoc: _assoc(local.affinity),
        )
        .value;
    return HomericSelectionOverlayEndpoint(
      globalRect: render.localToGlobal(rect.topLeft) & rect.size,
      layerLink: _selectionLayerLink(endpoint),
      textDirection: widget.paragraphSpec.direction == ParagraphDirection.rtl
          ? TextDirection.rtl
          : TextDirection.ltr,
    );
  }

  void _disposeLocalTouchSelectionOverlay() {
    _endLocalTouchHandleDrag();
    _localTouchOverlayCoordinator.hide();
  }

  void _updateSelectionDrag(ParagraphGeometry geometry, Offset point) {
    final documentHost = _documentHost;
    if (documentHost?.pointerSelectionDragActive ?? false) {
      final render = _overlayContext?.findRenderObject();
      if (render is RenderBox && render.attached) {
        documentHost!.updatePointerSelectionDrag(
          render.localToGlobal(point),
          owner: this,
        );
      }
      return;
    }
    final anchor = _dragAnchor;
    final mode = _dragMode;
    if (anchor == null || mode == null || !_canUsePointer(geometry)) return;
    if (mode == _DragSelectionMode.paragraph) {
      final length = _block?.contentLength ?? 0;
      _relocate(0, length);
      return;
    }
    final rect = geometry.blockRect.value;
    final clamped = Offset(
      point.dx.clamp(rect.left, rect.right),
      point.dy.clamp(rect.top, rect.bottom),
    );
    if (mode == _DragSelectionMode.word) {
      final initial = _dragWordAnchor;
      if (initial == null) return;
      final word = _wordForPoint(geometry, clamped);
      if (word.end <= initial.start) {
        _relocate(initial.end, word.start,
            affinity: HomericCaretAffinity.upstream);
      } else {
        _relocate(initial.start, word.end);
      }
      return;
    }
    final hit = _caretForPoint(geometry, clamped);
    _relocate(anchor, hit.position, affinity: hit.affinity);
  }

  bool _canUsePointer(ParagraphGeometry geometry) =>
      _isCurrentGeometry(geometry) &&
      (_controller.composing == null ||
          _controller.activeBlockId != widget.blockId);

  void _startWordSelection(ParagraphGeometry geometry, Offset point) {
    final word = _wordForPoint(geometry, point);
    _dragMode = _DragSelectionMode.word;
    _dragWordAnchor = word;
    _dragAnchor = word.start;
    _relocate(word.start, word.end);
  }

  void _startParagraphSelection() {
    final length = _block?.contentLength ?? 0;
    _dragMode = _DragSelectionMode.paragraph;
    _dragAnchor = 0;
    _dragWordAnchor = null;
    _relocate(0, length);
  }

  BlockTextRange _wordForPoint(ParagraphGeometry geometry, Offset point) {
    final hit = _caretForPoint(geometry, point);
    return _wordForHit(geometry, hit);
  }

  BlockTextRange _wordForHit(
    ParagraphGeometry geometry,
    ({int position, HomericCaretAffinity affinity}) hit,
  ) {
    final range = geometry
        .wordBoundaryAt(
          DocOffset(hit.position),
          assoc: _assoc(hit.affinity),
        )
        .value;
    return BlockTextRange(range.start.value, range.end.value);
  }

  void _resetPointerState() {
    _longPressActive = false;
    _longPressMovesCaret = false;
    _pendingIosTap = null;
    _dragAnchor = null;
    _dragWordAnchor = null;
    _dragMode = null;
  }

  void _endSelectionPointer() {
    _documentHost?.endPointerSelectionDrag(owner: this);
    _resetPointerState();
  }

  void _cancelSelectionPointer() {
    if (_longPressActive) return;
    _documentHost?.cancelPointerSelectionDrag(owner: this);
    _resetPointerState();
  }

  void _secondaryTapDown(ParagraphGeometry geometry, Offset point) {
    if (!_canUsePointer(geometry)) return;
    _resetPointerState();
    final hit = _caretForPoint(geometry, point);
    final selection = _localSelection();
    final insideSelection = selection != null &&
        !selection.isCollapsed &&
        hit.position >= selection.start &&
        hit.position < selection.end;
    final word = _wordForHit(geometry, hit);
    if (!insideSelection) _relocate(word.start, word.end);
    _secondaryLocalPosition = point;
    _secondaryWordRange = word;
  }

  void _showContextMenu({bool useSecondaryAnchor = false}) {
    final context = _overlayContext;
    final point =
        useSecondaryAnchor ? _secondaryLocalPosition : _selectionMenuAnchor();
    if (context == null || point == null || !_canUseSelectionActions) return;
    if (_currentGeometry() == null) return;
    if (!useSecondaryAnchor) {
      final geometry = _currentGeometry();
      final selection = _localSelection();
      if (geometry != null && selection != null) {
        final range = geometry
            .wordBoundaryAt(
              DocOffset(selection.head),
              assoc: _assoc(selection.affinity),
            )
            .value;
        // A caret at either edge of a misspelled word still offers it.
        final misspelled = selection.isCollapsed
            ? _spellingSuggestionAt(selection.head)
            : null;
        final proofing = selection.isCollapsed && misspelled == null
            ? _proofingIssueAt(selection.head)
            : null;
        _secondaryWordRange = misspelled?.range ??
            proofing?.range ??
            BlockTextRange(range.start.value, range.end.value);
      }
    }
    widget.onShowToolbar?.call();
    final render = context.findRenderObject();
    if (render is! RenderBox || !render.attached) return;
    final witness = _MenuWitness(
      epoch: _hostEpoch,
      stateRevision: _controller.stateRevision,
    );
    final desktop = _usesDesktopMenu;
    if (!desktop && _usesSystemContextMenu(context)) {
      _showSystemContextMenu(
        context,
        witness,
        render,
        useSecondaryAnchor ? null : _selectionMenuRect(),
        point,
      );
      return;
    }
    if (Overlay.maybeOf(context, rootOverlay: true) == null) return;
    final below = useSecondaryAnchor ? null : _selectionMenuBelow(render);
    // A tablet's desktop menu opened by touch hangs under the selection and
    // its handles, as a right click's hangs from the pointer.
    final anchor =
        desktop && below != null ? below : render.localToGlobal(point);
    _dismissContextMenu();
    late final ContextMenuController menu;
    menu = ContextMenuController(onRemove: () {
      if (identical(_contextMenuController, menu)) {
        _contextMenuController = null;
      }
      if (mounted && !_disposing) _focusNode.requestFocus();
    });
    _contextMenuController = menu;
    menu.show(
      context: context,
      debugRequiredFor: widget,
      contextMenuBuilder: (menuContext) {
        final buttonItems = _contextMenuItems(witness);
        final adaptiveButtons = AdaptiveTextSelectionToolbar.getAdaptiveButtons(
          menuContext,
          buttonItems,
        ).toList(growable: false);
        // The menu lives in the root overlay, outside this paragraph's
        // TextFieldTapRegion. Join that group so a pointer-down on a menu item
        // is not a tap outside the editor: otherwise onTapOutside dismisses
        // the menu on down, the item unmounts before up, and a real mouse
        // click never activates it.
        return TextFieldTapRegion(
          child: _HomericContextMenuFocusScope(
            // A touch toolbar leaves the keyboard with the text, so a
            // hardware keyboard's Tab still indents rather than walking the
            // toolbar's buttons.
            takesFocus: desktop,
            canFocus: () =>
                mounted && menu.isShown && _isMenuWitnessCurrent(witness),
            onStale: _dismissContextMenu,
            child: Shortcuts(
              shortcuts: const <ShortcutActivator, Intent>{
                SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
                SingleActivator(LogicalKeyboardKey.numpadEnter):
                    ActivateIntent(),
                SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
              },
              child: Focus(
                canRequestFocus: false,
                onFocusChange: (focused) {
                  if (!focused && menu.isShown) _dismissContextMenu();
                },
                onKeyEvent: (_, event) {
                  if (event is KeyDownEvent &&
                      event.logicalKey == LogicalKeyboardKey.escape) {
                    _dismissContextMenu();
                    return KeyEventResult.handled;
                  }
                  return KeyEventResult.ignored;
                },
                child: desktop
                    ? _desktopContextMenu(menuContext, witness, anchor)
                    : AdaptiveTextSelectionToolbar(
                        anchors: TextSelectionToolbarAnchors(
                          primaryAnchor: anchor,
                          secondaryAnchor: below,
                        ),
                        children: <Widget>[
                          for (var index = 0;
                              index < adaptiveButtons.length;
                              index++)
                            Actions(
                              actions: <Type, Action<Intent>>{
                                ActivateIntent: CallbackAction<ActivateIntent>(
                                  onInvoke: (_) {
                                    buttonItems[index].onPressed?.call();
                                    return null;
                                  },
                                ),
                              },
                              child: adaptiveButtons[index],
                            ),
                        ],
                      ),
              ),
            ),
          ),
        );
      },
    );
  }

  /// The caret or selection bounds the iOS edit menu points at.
  Rect? _selectionMenuRect() {
    final geometry = _currentGeometry();
    final selection = _localSelection();
    if (geometry == null || selection == null) return null;
    if (selection.isCollapsed) {
      return geometry
          .caretRect(
            DocOffset(selection.head),
            assoc: _assoc(selection.affinity),
          )
          .value;
    }
    final boxes = geometry
        .rectsForRange(DocRange(
          DocOffset(selection.start),
          DocOffset(selection.end),
        ))
        .value;
    if (boxes.isEmpty) return null;
    var rect = boxes.first.toRect();
    for (final box in boxes.skip(1)) {
      rect = rect.expandToInclude(box.toRect());
    }
    return rect;
  }

  Offset? _selectionMenuAnchor() => _selectionMenuRect()?.topCenter;

  /// Where a drawn menu without room above the selection goes instead: under
  /// the selection and the touch handles hanging from it, as EditableText
  /// places its own.
  Offset? _selectionMenuBelow(RenderBox render) {
    final rect = _selectionMenuRect();
    if (rect == null) return null;
    final controls = _resolvedTouchSelectionConfiguration?.selectionControls;
    final lineHeight = _currentGeometry()
            ?.caretRect(
              DocOffset(_localSelection()?.end ?? 0),
            )
            .value
            .height ??
        rect.height;
    // Only the part of the end handle that hangs below the line: iOS counts
    // the stem on the line in the handle's height.
    final handle = controls == null
        ? 0.0
        : controls.getHandleSize(lineHeight).height -
            controls
                .getHandleAnchor(TextSelectionHandleType.right, lineHeight)
                .dy;
    final below = render.localToGlobal(rect.bottomCenter + Offset(0, handle));
    // A selection running past the keyboard would put the menu off screen;
    // keep a menu's height of room above the screen's bottom.
    final media = MediaQuery.maybeOf(context);
    if (media == null) return below;
    final floor = media.size.height -
        media.viewInsets.bottom -
        media.padding.bottom -
        _kDrawnMenuRoom;
    return Offset(below.dx, below.dy.clamp(0, floor < 0 ? 0 : floor));
  }

  /// The right-click menu on desktop: the host's format bar over the
  /// spelling suggestions, the edit items with their keys, Undo and Redo,
  /// then the host's items.
  Widget _desktopContextMenu(
    BuildContext context,
    _MenuWitness witness,
    Offset anchor,
  ) {
    final localizations = WidgetsLocalizations.of(context);
    final cupertino = Localizations.of<CupertinoLocalizations>(
      context,
      CupertinoLocalizations,
    );
    final selection = _localSelection();
    HomericMenuRow row(ContextMenuButtonItem item, {bool emphasized = false}) {
      final (label, shortcut) = switch (item.type) {
        ContextMenuButtonType.cut => (
            cupertino?.cutButtonLabel ?? localizations.cutButtonLabel,
            homericMenuShortcut('X'),
          ),
        ContextMenuButtonType.copy => (
            cupertino?.copyButtonLabel ?? localizations.copyButtonLabel,
            homericMenuShortcut('C'),
          ),
        ContextMenuButtonType.paste => (
            cupertino?.pasteButtonLabel ?? localizations.pasteButtonLabel,
            homericMenuShortcut('V'),
          ),
        ContextMenuButtonType.selectAll => (
            cupertino?.selectAllButtonLabel ??
                localizations.selectAllButtonLabel,
            homericMenuShortcut('A'),
          ),
        _ => (
            item.label ?? '',
            switch (item.label) {
              'Undo' => homericMenuShortcut('Z'),
              'Redo' => homericMenuShortcut('Z', shift: true),
              _ => null,
            },
          ),
      };
      return HomericMenuRow(
        label: label,
        shortcut: shortcut,
        onPressed: item.onPressed,
        emphasized: emphasized,
      );
    }

    return HomericContextMenu(
      anchor: anchor,
      actions: _formatBarActions(witness, selection),
      sections: <List<HomericMenuRow>>[
        [
          for (final item in _spellingMenuItems(witness))
            row(item, emphasized: true),
        ],
        [
          for (final item in _spellingDictionaryMenuItems(witness)) row(item),
        ],
        ..._proofingMenuSections(witness),
        [for (final item in _editingMenuItems(witness)) row(item)],
        [for (final item in _historyMenuItems(witness)) row(item)],
        [
          for (final item in _hostContextMenuItems(witness, selection))
            row(item),
        ],
      ],
    );
  }

  /// The host's format bar, each press dropped when the selection moved
  /// since the menu opened.
  List<HomericFormatAction> _formatBarActions(
    _MenuWitness witness,
    BlockTextSelection? blockSelection,
  ) {
    final builder = _documentHost?.selectionFormatBarBuilder;
    final selection = _controller.selection;
    if (builder == null ||
        selection == null ||
        blockSelection == null ||
        _controller.isReadOnly) {
      return const <HomericFormatAction>[];
    }
    return <HomericFormatAction>[
      for (final action in builder(selection, widget.blockId, blockSelection))
        if (action.onPressed case final onPressed?)
          action.copyWith(onPressed: () {
            final isCurrent = _isMenuWitnessCurrent(witness);
            _dismissContextMenu();
            if (isCurrent) onPressed();
          })
        else
          action,
    ];
  }

  List<ContextMenuButtonItem> _contextMenuItems(_MenuWitness witness) {
    final selection = _localSelection();
    return <ContextMenuButtonItem>[
      ..._spellingMenuItems(witness),
      ..._proofingFixItems(witness),
      ..._editingMenuItems(witness),
      ..._historyMenuItems(witness),
      ..._hostContextMenuItems(witness, selection),
    ];
  }

  /// The misspelled words under the right click.
  Iterable<_ResolvedSpellingSuggestion> get _misspelledUnderMenu =>
      _currentSpellingSuggestions.where((suggestion) {
        final word = _secondaryWordRange;
        return word != null &&
            suggestion.range.start <= word.start &&
            suggestion.range.end >= word.end;
      });

  /// "No Guesses Found" for a misspelled word with none, then Learn
  /// Spelling and Ignore Spelling when the checker keeps a dictionary. The
  /// desktop menu only: the touch menus keep to the guesses. Windows gets
  /// its own words for them, as its other apps say them.
  List<ContextMenuButtonItem> _spellingDictionaryMenuItems(
    _MenuWitness witness,
  ) {
    final misspelled = _misspelledUnderMenu.firstOrNull;
    if (misspelled == null) return const <ContextMenuButtonItem>[];
    final dictionary = switch (widget.spellCheckProvider) {
      final HomericSpellingDictionary dictionary => dictionary,
      _ => null,
    };
    void teach(Future<void> Function(String word) action) {
      final isCurrent = _isMenuWitnessCurrent(witness);
      _dismissContextMenu();
      _focusNode.requestFocus();
      if (isCurrent) action(misspelled.word);
    }

    final windows = defaultTargetPlatform == TargetPlatform.windows;
    return <ContextMenuButtonItem>[
      if (misspelled.replacements.isEmpty)
        ContextMenuButtonItem(
          label: windows ? 'No suggestions' : 'No Guesses Found',
          onPressed: null,
        ),
      if (dictionary != null) ...[
        ContextMenuButtonItem(
          label: windows ? 'Add to dictionary' : 'Learn Spelling',
          onPressed: () => teach(dictionary.learnSpelling),
        ),
        ContextMenuButtonItem(
          label: windows ? 'Ignore all' : 'Ignore Spelling',
          onPressed: () => teach(dictionary.ignoreSpelling),
        ),
      ],
    ];
  }

  Iterable<ContextMenuButtonItem> _spellingMenuItems(_MenuWitness witness) {
    final spelling = _misspelledUnderMenu;
    return <ContextMenuButtonItem>[
      for (final suggestion in spelling)
        for (final replacement in suggestion.replacements)
          ContextMenuButtonItem(
            label: replacement,
            onPressed: _controller.isReadOnly
                ? null
                : () => _applySpellingSuggestion(
                      witness,
                      suggestion,
                      replacement,
                    ),
          ),
    ];
  }

  /// Cut, Copy, Paste and Select All, in that order.
  List<ContextMenuButtonItem> _editingMenuItems(_MenuWitness witness) {
    final selection = _localSelection();
    final block = _block;
    final canCopy = selection != null && !selection.isCollapsed;
    final canSelectAll = block != null &&
        block.contentLength > 0 &&
        (selection == null ||
            selection.start != 0 ||
            selection.end != block.contentLength);
    return <ContextMenuButtonItem>[
      ContextMenuButtonItem(
        type: ContextMenuButtonType.cut,
        onPressed: canCopy && !_controller.isReadOnly
            ? () => _invokeMenuIntent(
                  witness,
                  const CopySelectionTextIntent.cut(
                    SelectionChangedCause.toolbar,
                  ),
                )
            : null,
      ),
      ContextMenuButtonItem(
        type: ContextMenuButtonType.copy,
        onPressed: canCopy
            ? () => _invokeMenuIntent(witness, CopySelectionTextIntent.copy)
            : null,
      ),
      ContextMenuButtonItem(
        type: ContextMenuButtonType.paste,
        onPressed: _controller.isReadOnly
            ? null
            : () => _invokeMenuIntent(
                  witness,
                  const PasteTextIntent(SelectionChangedCause.toolbar),
                ),
      ),
      ContextMenuButtonItem(
        type: ContextMenuButtonType.selectAll,
        onPressed: canSelectAll
            ? () => _invokeMenuIntent(
                  witness,
                  const SelectAllTextIntent(SelectionChangedCause.toolbar),
                )
            : null,
      ),
    ];
  }

  List<ContextMenuButtonItem> _historyMenuItems(_MenuWitness witness) {
    return <ContextMenuButtonItem>[
      ContextMenuButtonItem(
        // Flutter exposes localized button types for Cut through Select All,
        // but no public Undo/Redo context-menu label in the supported SDKs.
        label: 'Undo',
        onPressed: !_controller.isReadOnly && _controller.canUndo
            ? () => _invokeMenuIntent(
                  witness,
                  const UndoTextIntent(SelectionChangedCause.toolbar),
                )
            : null,
      ),
      ContextMenuButtonItem(
        label: 'Redo',
        onPressed: !_controller.isReadOnly && _controller.canRedo
            ? () => _invokeMenuIntent(
                  witness,
                  const RedoTextIntent(SelectionChangedCause.toolbar),
                )
            : null,
      ),
    ];
  }

  bool get _isContextMenuShown =>
      (_contextMenuController?.isShown ?? false) || _systemContextMenu != null;

  static bool _isTouchKind(PointerDeviceKind? kind) =>
      kind == null ||
      kind == PointerDeviceKind.touch ||
      kind == PointerDeviceKind.stylus;

  _ResolvedSpellingSuggestion? _spellingSuggestionAt(int offset) {
    for (final suggestion in _currentSpellingSuggestions) {
      if (suggestion.range.start <= offset && offset <= suggestion.range.end) {
        return suggestion;
      }
    }
    return null;
  }

  /// The desktop menu: on a desktop, or on a tablet typing on a hardware
  /// keyboard (no on-screen keyboard while this paragraph takes input).
  bool get _usesDesktopMenu =>
      homericUsesDesktopMenu() ||
      (homericTabletUsesDesktopMenu() &&
          !_controller.isReadOnly &&
          widget.inputSession.isAttached &&
          widget.inputSession.activeBlockId == widget.blockId);

  /// Whether UIKit's own edit menu can stand in for the Flutter-drawn one.
  ///
  /// The engine presents it from the hidden text input view, so this block
  /// must own the platform input connection (iOS 16 and later).
  bool _usesSystemContextMenu(BuildContext context) =>
      !_controller.isReadOnly &&
      widget.inputSession.isAttached &&
      widget.inputSession.activeBlockId == widget.blockId &&
      SystemContextMenu.isSupported(context);

  /// Shows UIKit's edit menu over [localRect], or over [point] for a
  /// secondary click.
  ///
  /// Every editing item is a custom action routed through this paragraph's
  /// intents. UIKit's own Cut, Copy and Paste edit the hidden platform text,
  /// one block of raw source, so they would miss multi-block selections,
  /// multi-line plain text and the host's pasted pictures. Look Up, Search
  /// Web and Share only read that text, so they stay native for a selection
  /// inside this block.
  void _showSystemContextMenu(
    BuildContext context,
    _MenuWitness witness,
    RenderBox render,
    Rect? localRect,
    Offset point,
  ) {
    final localizations = WidgetsLocalizations.of(context);
    final cupertino = Localizations.of<CupertinoLocalizations>(
      context,
      CupertinoLocalizations,
    );
    String? titleFor(ContextMenuButtonItem item) =>
        item.label ??
        switch (item.type) {
          ContextMenuButtonType.cut =>
            cupertino?.cutButtonLabel ?? localizations.cutButtonLabel,
          ContextMenuButtonType.copy =>
            cupertino?.copyButtonLabel ?? localizations.copyButtonLabel,
          ContextMenuButtonType.paste =>
            cupertino?.pasteButtonLabel ?? localizations.pasteButtonLabel,
          ContextMenuButtonType.selectAll => cupertino?.selectAllButtonLabel ??
              localizations.selectAllButtonLabel,
          _ => null,
        };
    final items = <IOSSystemContextMenuItemData>[];
    void add(ContextMenuButtonItem item) {
      final onPressed = item.onPressed;
      final title = titleFor(item);
      if (onPressed == null || title == null) return;
      items.add(IOSSystemContextMenuItemDataCustom(
        title: title,
        onPressed: onPressed,
      ));
    }

    final selection = _localSelection();
    final collapsed = selection == null || selection.isCollapsed;
    _spellingMenuItems(witness).forEach(add);
    _proofingFixItems(witness).forEach(add);
    if (collapsed && _block != null && _block!.contentLength > 0) {
      add(ContextMenuButtonItem(
        label: 'Select',
        onPressed: () => _selectWordFromMenu(witness),
      ));
    }
    _editingMenuItems(witness).forEach(add);
    if (!collapsed && _selectionIsInThisBlock) {
      items
        ..add(IOSSystemContextMenuItemDataLookUp(
          title: localizations.lookUpButtonLabel,
        ))
        ..add(IOSSystemContextMenuItemDataSearchWeb(
          title: localizations.searchWebButtonLabel,
        ))
        ..add(IOSSystemContextMenuItemDataShare(
          title: localizations.shareButtonLabel,
        ));
    }
    _hostContextMenuItems(witness, selection).forEach(add);
    _historyMenuItems(witness).forEach(add);
    if (items.isEmpty) return;

    final target = MatrixUtils.transformRect(
      render.getTransformTo(null),
      localRect ?? Rect.fromCenter(center: point, width: 1, height: 1),
    );
    _dismissContextMenu();
    late final SystemContextMenuController menu;
    menu = SystemContextMenuController(onSystemHide: () {
      if (identical(_systemContextMenu, menu)) {
        _systemContextMenu = null;
        _systemContextMenuWitness = null;
      }
    });
    _systemContextMenu = menu;
    _systemContextMenuWitness = witness;
    menu.showWithItems(target, items);
  }

  bool get _selectionIsInThisBlock {
    final selection = _controller.selection;
    if (selection == null) return false;
    try {
      _controller.blockOffsetForGlobalPosition(
          widget.blockId, selection.anchor);
      _controller.blockOffsetForGlobalPosition(widget.blockId, selection.head);
      return true;
    } on ArgumentError {
      return false;
    }
  }

  /// The edit menu's Select: the word at the caret, then the menu again for
  /// that selection.
  void _selectWordFromMenu(_MenuWitness witness) {
    final isCurrent = _isMenuWitnessCurrent(witness);
    _dismissContextMenu();
    final geometry = _currentGeometry();
    final selection = _localSelection();
    if (!isCurrent || geometry == null || selection == null) return;
    final word = _wordForHit(
      geometry,
      (position: selection.head, affinity: selection.affinity),
    );
    _relocate(word.start, word.end);
    _syncTouchSelectionChrome(PointerDeviceKind.touch);
    // UIKit dismisses the menu after this action returns; show the next one
    // once that has happened.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_disposing) _showContextMenu();
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  Iterable<ContextMenuButtonItem> _hostContextMenuItems(
    _MenuWitness witness,
    BlockTextSelection? blockSelection,
  ) {
    final builder = _documentHost?.selectionMenuItemsBuilder;
    final selection = _controller.selection;
    if (builder == null || selection == null || blockSelection == null) {
      return const <ContextMenuButtonItem>[];
    }
    return builder(selection, widget.blockId, blockSelection).map((item) {
      final onPressed = item.onPressed;
      if (onPressed == null) return item;
      return item.copyWith(onPressed: () {
        final isCurrent = _isMenuWitnessCurrent(witness);
        // Dismiss first: removing the menu refocuses this paragraph, and a
        // host item may move focus elsewhere, such as into a note composer.
        _dismissContextMenu();
        if (isCurrent) onPressed();
      });
    });
  }

  void _invokeMenuIntent(_MenuWitness witness, Intent intent) {
    final isCurrent = _isMenuWitnessCurrent(witness);
    if (!isCurrent) {
      _dismissContextMenu();
      return;
    }
    _focusNode.requestFocus();
    // Dispatch while the menu still counts as this host's editing focus. The
    // focus request settles after this callback, but Actions enablement and an
    // async clipboard witness must be captured synchronously.
    _dispatchIntent(intent);
    _dismissContextMenu();
  }

  void _applySpellingSuggestion(
    _MenuWitness witness,
    _ResolvedSpellingSuggestion suggestion,
    String replacement,
  ) {
    final isCurrent = _isMenuWitnessCurrent(witness);
    _dismissContextMenu();
    if (!isCurrent ||
        suggestion.contentRevision != _controller.contentRevision ||
        replacement.contains('\n') ||
        replacement.contains('\r')) {
      return;
    }
    _controller.applyBlockEditBatch(
      blockId: widget.blockId,
      edits: <CanonicalTextEdit>[
        CanonicalTextEdit(
          suggestion.range.start,
          suggestion.range.end,
          replacement,
        ),
      ],
      selection: BlockTextSelection.collapsed(
        suggestion.range.start + replacement.length,
      ),
    );
    _focusNode.requestFocus();
  }

  bool _isMenuWitnessCurrent(_MenuWitness witness) =>
      _isHostEpochCurrent(witness.epoch) &&
      witness.stateRevision == _controller.stateRevision &&
      _controller.composing == null;

  void _dismissContextMenu() {
    final menu = _contextMenuController;
    _contextMenuController = null;
    menu?.remove();
    final systemMenu = _systemContextMenu;
    _systemContextMenu = null;
    _systemContextMenuWitness = null;
    // Disposing hides the menu if UIKit has not already.
    systemMenu?.dispose();
  }

  void _clearTransientState() {
    _cancelFloatingCursor(notify: false);
    _clearAutocorrectionPrompt();
    _resetPointerState();
    _hideLocalTouchSelectionChrome();
    _secondaryLocalPosition = null;
    _secondaryWordRange = null;
    _dismissContextMenu();
    _spellRequestGeneration++;
    _spellRequestKey = null;
    _spellingSuggestions = const [];
    _proofRequestGeneration++;
    _proofRequestKey = null;
  }

  void _updateFloatingCursor(RawFloatingCursorPoint point, int epoch) {
    if (!_isHostEpochCurrent(epoch) ||
        defaultTargetPlatform != TargetPlatform.iOS) {
      return;
    }
    switch (point.state) {
      case FloatingCursorDragState.Start:
        _startFloatingCursor(point, epoch);
        return;
      case FloatingCursorDragState.Update:
        _moveFloatingCursor(point, epoch);
        return;
      case FloatingCursorDragState.End:
        _endFloatingCursor(epoch);
        return;
    }
  }

  void _startFloatingCursor(RawFloatingCursorPoint point, int epoch) {
    _cancelFloatingCursor(notify: false);
    final selection = _localSelection();
    final geometry = _currentGeometry();
    if (selection == null ||
        !selection.isCollapsed ||
        geometry == null ||
        !_isCurrentGeometry(geometry) ||
        _controller.isReadOnly ||
        _controller.composing != null) {
      return;
    }
    final caret = geometry
        .caretRect(
          DocOffset(selection.head),
          assoc: _assoc(selection.affinity),
        )
        .value;
    _floatingCursorOffsetOrigin = point.offset ?? Offset.zero;
    _floatingCursorStartCenter = point.startLocation?.$1 ?? caret.center;
    _floatingCursorCandidate = (
      offset: selection.head,
      affinity: selection.affinity,
    );
    _floatingCursorDocumentRevision = _controller.documentRevision;
    _floatingCursorLayoutGeneration = geometry.generation;
    _floatingCursorHostEpoch = epoch;
    _floatingCursorCaretRect = caret;
    _stopCaretBlink();
    _caretVisibility.value = true;
    if (mounted) setState(() {});
  }

  void _moveFloatingCursor(RawFloatingCursorPoint point, int epoch) {
    if (_floatingCursorHostEpoch != epoch || point.offset == null) return;
    final geometry = _currentGeometry();
    final origin = _floatingCursorOffsetOrigin;
    final startCenter = _floatingCursorStartCenter;
    if (geometry == null ||
        !_floatingCursorWitnessIsCurrent(
          epoch,
          layoutGeneration: geometry.generation,
        ) ||
        origin == null ||
        startCenter == null) {
      _cancelFloatingCursor();
      return;
    }
    final bounds = geometry.blockRect.value;
    final rawCenter = startCenter + point.offset! - origin;
    final boundedCenter = Offset(
      rawCenter.dx.clamp(bounds.left, bounds.right),
      rawCenter.dy.clamp(bounds.top, bounds.bottom),
    );
    final hit = _caretForPoint(geometry, boundedCenter);
    final target = geometry
        .caretRect(
          DocOffset(hit.position),
          assoc: _assoc(hit.affinity),
        )
        .value;
    _floatingCursorCandidate = (
      offset: hit.position,
      affinity: hit.affinity,
    );
    _floatingCursorCaretRect = Rect.fromCenter(
      center: boundedCenter,
      width: target.width,
      height: target.height,
    );
    if (mounted) setState(() {});
  }

  void _endFloatingCursor(int epoch) {
    if (_floatingCursorHostEpoch != epoch ||
        !_floatingCursorWitnessIsCurrent(epoch)) {
      _cancelFloatingCursor();
      return;
    }
    final selection = _localSelection();
    if (selection == null || !selection.isCollapsed) {
      _cancelFloatingCursor();
      return;
    }
    final candidate = _floatingCursorCandidate;
    final geometry = _currentGeometry();
    if (candidate == null ||
        geometry == null ||
        !_isCurrentGeometry(geometry)) {
      _cancelFloatingCursor();
      return;
    }
    final target = geometry
        .caretRect(
          DocOffset(candidate.offset),
          assoc: _assoc(candidate.affinity),
        )
        .value;
    if (_disableAnimations || _floatingCursorCaretRect == null) {
      _finishFloatingCursor(epoch);
      return;
    }
    _floatingCursorResetFrom = _floatingCursorCaretRect;
    _floatingCursorResetTo = target;
    final controller = _floatingCursorResetController ??= AnimationController(
      vsync: this,
      duration: _floatingCursorResetDuration,
    )
      ..addListener(_floatingCursorResetTick)
      ..addStatusListener(_floatingCursorResetStatusChanged);
    controller.forward(from: 0);
  }

  void _floatingCursorResetTick() {
    final from = _floatingCursorResetFrom;
    final to = _floatingCursorResetTo;
    final controller = _floatingCursorResetController;
    if (from == null || to == null || controller == null) return;
    _floatingCursorCaretRect = Rect.lerp(from, to, controller.value);
    if (mounted) setState(() {});
  }

  void _floatingCursorResetStatusChanged(AnimationStatus status) {
    if (status != AnimationStatus.completed) return;
    final epoch = _floatingCursorHostEpoch;
    if (epoch == null) {
      _cancelFloatingCursor();
    } else {
      _finishFloatingCursor(epoch);
    }
  }

  void _finishFloatingCursor(int epoch) {
    final candidate = _floatingCursorCandidate;
    final current = _localSelection();
    final canSettle = candidate != null &&
        current != null &&
        current.isCollapsed &&
        _floatingCursorWitnessIsCurrent(epoch);
    _cancelFloatingCursor();
    if (!canSettle) return;
    _controller.setSelection(HomericSelection.collapsed(
      _controller.globalPositionForBlockOffset(
        widget.blockId,
        candidate.offset,
      ),
      affinity: candidate.affinity,
    ));
  }

  bool _floatingCursorWitnessIsCurrent(
    int epoch, {
    int? layoutGeneration,
  }) =>
      _floatingCursorHostEpoch == epoch &&
      _floatingCursorDocumentRevision == _controller.documentRevision &&
      _floatingCursorLayoutGeneration ==
          (layoutGeneration ?? _currentGeometry()?.generation) &&
      _controller.activeBlockId == widget.blockId &&
      !_controller.isReadOnly &&
      _controller.composing == null &&
      _isHostEpochCurrent(epoch);

  void _cancelFloatingCursor({bool notify = true}) {
    final hadFloatingCursor = _floatingCursorHostEpoch != null ||
        _floatingCursorCaretRect != null ||
        (_floatingCursorResetController?.isAnimating ?? false);
    if (!hadFloatingCursor) return;
    _floatingCursorResetController?.stop();
    _floatingCursorResetFrom = null;
    _floatingCursorResetTo = null;
    _floatingCursorCaretRect = null;
    _floatingCursorOffsetOrigin = null;
    _floatingCursorStartCenter = null;
    _floatingCursorCandidate = null;
    _floatingCursorDocumentRevision = null;
    _floatingCursorLayoutGeneration = null;
    _floatingCursorHostEpoch = null;
    _syncCaretBlink(resetVisible: true);
    if (notify && mounted) setState(() {});
  }

  void _cancelPlatformTransientInput() {
    _cancelFloatingCursor();
    _clearAutocorrectionPrompt(notify: true);
    _endLocalTouchHandleDrag();
    _documentHost?.cancelTransientTouchInput(owner: this);
    _resetPointerState();
  }

  void _showAutocorrectionPromptRect(TextRange range, int epoch) {
    final block = _block;
    if (!_isHostEpochCurrent(epoch) ||
        block == null ||
        !range.isValid ||
        range.isCollapsed ||
        range.end > block.contentLength) {
      return;
    }
    final prompt = (
      range: BlockTextRange(range.start, range.end),
      contentRevision: _controller.contentRevision,
      composing: _controller.composing,
    );
    if (_autocorrectionPrompt == prompt) return;
    setState(() => _autocorrectionPrompt = prompt);
  }

  void _clearAutocorrectionPrompt({bool notify = false}) {
    if (_autocorrectionPrompt == null) return;
    _autocorrectionPrompt = null;
    if (notify && mounted) setState(() {});
  }

  Iterable<_ResolvedSpellingSuggestion> get _currentSpellingSuggestions =>
      _spellingSuggestions.where(
        (suggestion) =>
            suggestion.contentRevision == _controller.contentRevision,
      );

  static Listenable? _spellingDictionary(HomericEditableParagraph widget) =>
      switch (widget.spellCheckProvider) {
        final HomericSpellingDictionary dictionary =>
          dictionary.spellingChanges,
        _ => null,
      };

  /// A word was learned or ignored: check this paragraph again, keeping
  /// today's squiggles until the answer comes.
  void _spellingDictionaryChanged() {
    if (!mounted || _disposing) return;
    _spellRequestKey = null;
    setState(() {});
  }

  void _ensureSpellCheck(ParagraphSource<Object?> source, String docText) {
    final provider = widget.spellCheckProvider;
    if (provider == null ||
        _controller.composing != null ||
        !_isHostEpochCurrent(_hostEpoch)) {
      return;
    }
    final spelled = _SpelledText.of(source, docText);
    final key = _SpellRequestKey(
      provider: provider,
      blockId: widget.blockId,
      contentRevision: _controller.contentRevision,
      text: spelled.text,
      viewMap: source.viewMap,
    );
    if (_spellRequestKey == key) return;
    _spellRequestKey = key;
    // Squiggles for this very text stay up while it is checked again (a
    // learned word); any other text drops them.
    if (_spellingSuggestions.isNotEmpty &&
        _spellingSuggestions.first.contentRevision != key.contentRevision) {
      _spellingSuggestions = const [];
    }
    final generation = ++_spellRequestGeneration;
    final epoch = _hostEpoch;
    late final Future<List<SuggestionSpan>> pending;
    try {
      pending = provider.check(HomericSpellCheckRequest(
        blockId: key.blockId,
        text: key.text,
        contentRevision: key.contentRevision,
      ));
    } on Object {
      return;
    }
    pending.then((suggestions) {
      if (!mounted ||
          epoch != _hostEpoch ||
          generation != _spellRequestGeneration ||
          _spellRequestKey != key ||
          _controller.contentRevision != key.contentRevision ||
          _controller.composing != null) {
        return;
      }
      final resolved = <_ResolvedSpellingSuggestion>[];
      for (final suggestion in suggestions) {
        // A word with no guesses is still misspelled: it keeps its
        // squiggle, and the menu says there are no guesses.
        if (suggestion.range.start < 0 ||
            suggestion.range.end <= suggestion.range.start ||
            suggestion.range.end > spelled.text.length) {
          continue;
        }
        final range = spelled.docRangeOf(
          suggestion.range.start,
          suggestion.range.end,
        );
        if (range == null) continue;
        resolved.add(_ResolvedSpellingSuggestion(
          word: spelled.text.substring(
            suggestion.range.start,
            suggestion.range.end,
          ),
          range: range,
          replacements: List<String>.unmodifiable(suggestion.suggestions),
          contentRevision: key.contentRevision,
        ));
      }
      setState(() => _spellingSuggestions = List.unmodifiable(resolved));
    }, onError: (_) {
      if (!mounted ||
          epoch != _hostEpoch ||
          generation != _spellRequestGeneration ||
          _spellRequestKey != key) {
        return;
      }
      setState(() => _spellingSuggestions = const []);
    });
  }

  /// Findings for the paragraph's words as they stand; none once its text
  /// has changed since they were found.
  List<_ResolvedProofingIssue> get _currentProofing {
    final block = _block;
    if (block == null || block.text != _proofing.docText) {
      return const <_ResolvedProofingIssue>[];
    }
    return _proofing.issues;
  }

  _ResolvedProofingIssue? _proofingIssueAt(int offset) {
    // Inside a mark first, so a mark flush after another one wins at its
    // first letter; then the end of a mark, for a click just past it.
    for (final found in _currentProofing) {
      if (found.range.start <= offset && offset < found.range.end) {
        return found;
      }
    }
    for (final found in _currentProofing) {
      if (offset == found.range.end) return found;
    }
    return null;
  }

  /// The writer's choices changed: check again, keeping today's marks until
  /// the answer comes. A paragraph being written is checked too, since the
  /// writer is not typing in it while changing a setting.
  void _proofingChanged() {
    if (!mounted || _disposing) return;
    _proofRequestKey = null;
    _proofingStale = true;
    setState(() {});
  }

  void _ensureProofreading(
    ParagraphSource<Object?> source,
    String docText, {
    required bool writingHere,
  }) {
    final proofreader = widget.proofreader;
    // Unlike spelling, every paragraph is proofread, not only the one with
    // the caret: the one with the caret is the one that waits.
    if (proofreader == null || _controller.composing != null) return;
    // The paragraph being written waits until the caret leaves it.
    if (writingHere && !_proofingStale) return;
    final spelled = _SpelledText.of(source, docText);
    final key = _ProofRequestKey(
      proofreader: proofreader,
      blockId: widget.blockId,
      docText: docText,
      projectedText: spelled.text,
    );
    if (_proofRequestKey == key) return;
    // Findings for this very text stand until the new ones come.
    if (!_proofingStale &&
        _proofing.docText == docText &&
        _proofing.projectedText == spelled.text) {
      _proofRequestKey = key;
      return;
    }
    _proofRequestKey = key;
    _proofingStale = false;
    final generation = ++_proofRequestGeneration;
    late final Future<List<HomericProofingIssue>> pending;
    try {
      pending = proofreader.proofread(HomericSpellCheckRequest(
        blockId: widget.blockId,
        text: spelled.text,
        contentRevision: _controller.contentRevision,
      ));
    } on Object {
      return;
    }
    pending.then((issues) {
      if (!mounted ||
          _disposing ||
          generation != _proofRequestGeneration ||
          _proofRequestKey != key ||
          _block?.text != docText) {
        return;
      }
      final resolved = <_ResolvedProofingIssue>[];
      for (final issue in issues) {
        if (issue.range.start < 0 ||
            issue.range.end <= issue.range.start ||
            issue.range.end > spelled.text.length) {
          continue;
        }
        final range = spelled.docRangeOf(issue.range.start, issue.range.end);
        if (range == null) continue;
        resolved.add(_ResolvedProofingIssue(
          issue: issue,
          range: range,
          words: docText.substring(range.start, range.end),
          checked: spelled.text.substring(issue.range.start, issue.range.end),
          checkedStart: issue.range.start,
        ));
      }
      setState(() {
        _proofing = _ResolvedProofing(
          docText,
          List.unmodifiable(resolved),
          projectedText: spelled.text,
          checkedText: spelled.text,
        );
      });
    }, onError: (_) {});
  }

  /// The findings under the right click or the click on a mark.
  List<_ResolvedProofingIssue> get _proofingUnderMenu {
    final word = _secondaryWordRange;
    if (word == null) return const [];
    return [
      for (final found in _currentProofing)
        if (found.range.start < word.end && found.range.end > word.start ||
            (word.start == word.end &&
                found.range.start <= word.start &&
                word.start <= found.range.end))
          found,
    ].take(2).toList();
  }

  String _fixLabel(_ResolvedProofingIssue found, String replacement) =>
      replacement.isEmpty ? 'Remove "${found.words.trim()}"' : replacement;

  /// Each finding's fixes, its reason, Ignore here and its rule action, as
  /// a section each.
  List<List<HomericMenuRow>> _proofingMenuSections(_MenuWitness witness) {
    final proofreader = widget.proofreader;
    if (proofreader == null) return const [];
    final dark = (MediaQuery.maybePlatformBrightnessOf(context) ??
            ui.PlatformDispatcher.instance.platformBrightness) ==
        Brightness.dark;
    final windows = defaultTargetPlatform == TargetPlatform.windows;
    final sections = <List<HomericMenuRow>>[];
    for (final found in _proofingUnderMenu) {
      final marker = found.issue.mark == HomericProofingMark.grammar
          ? (widget.grammarColor ??
              (dark ? const Color(0xFF7FB2E5) : const Color(0xFF2F6FA8)))
          : (widget.styleColor ??
              (dark ? const Color(0xFFD9A84A) : const Color(0xFFA9781E)));
      final action = proofreader.ruleActionFor(found.issue);
      sections.add(<HomericMenuRow>[
        for (final replacement in found.fixes.take(3))
          HomericMenuRow(
            label: _fixLabel(found, replacement),
            emphasized: true,
            onPressed: _controller.isReadOnly
                ? null
                : () => _applyProofingFix(witness, found, replacement),
          ),
        HomericMenuRow.note(found.issue.message, marker: marker),
      ]);
      sections.add(<HomericMenuRow>[
        HomericMenuRow(
          label: windows ? 'Ignore' : 'Ignore here',
          onPressed: () {
            _dismissContextMenu();
            _focusNode.requestFocus();
            _ignoreProofing(found);
          },
        ),
        if (action != null)
          HomericMenuRow(
            label: action.label,
            onPressed: () {
              _dismissContextMenu();
              // A rule turned off reports the change, and the marks go
              // then; an Edit rule left unsaved keeps them.
              action.onPressed();
            },
          ),
      ]);
    }
    return sections;
  }

  /// Fix rows for the touch menus, which keep to the fixes.
  List<ContextMenuButtonItem> _proofingFixItems(_MenuWitness witness) => [
        for (final found in _proofingUnderMenu)
          for (final replacement in found.fixes.take(2))
            ContextMenuButtonItem(
              label: _fixLabel(found, replacement),
              onPressed: _controller.isReadOnly
                  ? null
                  : () => _applyProofingFix(witness, found, replacement),
            ),
      ];

  HomericProofingTap _proofingTapFor(_ResolvedProofingIssue found) {
    final action = widget.proofreader?.ruleActionFor(found.issue);
    final issue = found.fixes.isEmpty && found.issue.replacements.isNotEmpty
        ? HomericProofingIssue(
            range: found.issue.range,
            group: found.issue.group,
            ruleId: found.issue.ruleId,
            message: found.issue.message,
          )
        : found.issue;
    final controller = _controller;
    return HomericProofingTap(
      issue: issue,
      words: found.words,
      // The host's sheet may take focus: the fix holds while the words, the
      // finding and the controller are still the ones tapped.
      apply: (replacement) {
        if (!identical(controller, _controller)) return;
        _applyProofingFix(null, found, replacement, refocus: false);
      },
      ignore: () => _ignoreProofing(found),
      ruleAction: action == null
          ? null
          : HomericProofingRuleAction(
              label: action.label,
              onPressed: action.onPressed,
            ),
    );
  }

  void _ignoreProofing(_ResolvedProofingIssue found) {
    if (!mounted) return;
    setState(() {
      _proofing = _proofing.without((other) => identical(other, found));
    });
    widget.proofreader?.ignore(
      widget.blockId,
      found.issue,
      found.checked,
      occurrence: HomericProofreader.occurrenceOf(
        _proofing.checkedText ?? '',
        found.checked,
        found.checkedStart,
      ),
    );
  }

  /// Applies [replacement] as one undoable edit, and keeps the paragraph's
  /// other marks where their words still are.
  void _applyProofingFix(
    _MenuWitness? witness,
    _ResolvedProofingIssue found,
    String replacement, {
    bool refocus = true,
  }) {
    final isCurrent = witness == null
        ? mounted &&
            _controller.composing == null &&
            _proofing.issues.any((other) => identical(other, found))
        : _isMenuWitnessCurrent(witness);
    _dismissContextMenu();
    final block = _block;
    if (!isCurrent ||
        block == null ||
        block.text != _proofing.docText ||
        !found.fixes.contains(replacement) ||
        replacement.contains('\n') ||
        replacement.contains('\r')) {
      return;
    }
    final range = found.range;
    final nextText =
        block.text.replaceRange(range.start, range.end, replacement);
    final delta = replacement.length - (range.end - range.start);
    final kept = <_ResolvedProofingIssue>[
      for (final other in _proofing.issues)
        if (other.range.end <= range.start)
          other
        else if (other.range.start >= range.end)
          other.shifted(delta),
    ];
    final before = _proofing;
    final beforeKey = _proofRequestKey;
    // A fix is offered only where the words read as checked, so the
    // checked text takes the same edit at the same length.
    final checkedText = _proofing.checkedText?.replaceRange(
      found.checkedStart,
      found.checkedStart + found.checked.length,
      replacement,
    );
    _proofing = _ResolvedProofing(
      nextText,
      List.unmodifiable(kept),
      checkedText: checkedText,
    );
    final applied = _controller.applyBlockEditBatch(
      blockId: widget.blockId,
      edits: <CanonicalTextEdit>[
        CanonicalTextEdit(range.start, range.end, replacement),
      ],
      selection: BlockTextSelection.collapsed(range.start + replacement.length),
    );
    if (!applied || _block?.text != nextText) {
      // Refused: the words and their marks stay as they were.
      _proofing = before;
      _proofRequestKey = beforeKey;
      return;
    }
    // The fixed paragraph is not being written: its marks stay until the
    // next look checks it again.
    _proofRequestKey = _ProofRequestKey(
      proofreader: widget.proofreader!,
      blockId: widget.blockId,
      docText: nextText,
      projectedText: null,
    );
    if (refocus) _focusNode.requestFocus();
  }

  ({int position, HomericCaretAffinity affinity}) _caretForPoint(
      ParagraphGeometry geometry, Offset point) {
    final position = geometry.positionForPoint(point).value.value;
    final upstream = geometry.caretRect(DocOffset(position), assoc: -1).value;
    final downstream = geometry.caretRect(DocOffset(position), assoc: 1).value;
    final upstreamDistance = (point - upstream.centerLeft).distanceSquared;
    final downstreamDistance = (point - downstream.centerLeft).distanceSquared;
    return (
      position: position,
      affinity: upstreamDistance < downstreamDistance
          ? HomericCaretAffinity.upstream
          : HomericCaretAffinity.downstream,
    );
  }

  MagnifierInfo? _magnifierInfoForPoint(
    ParagraphGeometry geometry,
    BuildContext overlayContext,
    Offset globalPoint,
  ) {
    if (!_isCurrentGeometry(geometry)) return null;
    final render = overlayContext.findRenderObject();
    if (render is! RenderBox || !render.attached || !render.hasSize) {
      return null;
    }
    final blockRect = geometry.blockRect.value;
    final localPoint = render.globalToLocal(globalPoint);
    final clamped = Offset(
      localPoint.dx.clamp(blockRect.left, blockRect.right),
      localPoint.dy.clamp(blockRect.top, blockRect.bottom),
    );
    final hit = _caretForPoint(geometry, clamped);
    final caret = geometry
        .caretRect(
          DocOffset(hit.position),
          assoc: _assoc(hit.affinity),
        )
        .value;
    final lineRange = geometry
        .lineBoundaryAt(
          DocOffset(hit.position),
          assoc: _assoc(hit.affinity),
        )
        .value;
    var lineRect = caret;
    for (final box in geometry.rectsForRange(lineRange).value) {
      lineRect = lineRect.expandToInclude(box.toRect());
    }
    Rect globalRect(Rect rect) =>
        render.localToGlobal(rect.topLeft) & rect.size;
    return MagnifierInfo(
      globalGesturePosition: globalPoint,
      caretRect: globalRect(caret),
      fieldBounds: globalRect(blockRect),
      currentLineBoundaries: globalRect(lineRect),
    );
  }

  void _relocate(int anchor, int head,
      {HomericCaretAffinity affinity = HomericCaretAffinity.downstream}) {
    final selection = HomericSelection(
      anchor: _controller.globalPositionForBlockOffset(widget.blockId, anchor),
      head: _controller.globalPositionForBlockOffset(widget.blockId, head),
      affinity: affinity,
    );
    _controller.relocateSelection(selection);
    _focusNode.requestFocus();
    _attachInput();
  }

  Object? _moveCaret(_MoveCaretIntent intent) {
    final documentHost = _documentHost;
    final documentSelectionIsCrossBlock =
        documentHost != null && !documentHost.selectionIsBlockLocal;
    if (documentSelectionIsCrossBlock && !intent.extend) {
      documentHost.moveDocumentSelection(
        intent.direction,
        extend: intent.extend,
      );
      return null;
    }
    final local = _localSelection();
    if (local == null) return null;
    if (!intent.extend && !local.isCollapsed) {
      if (intent.direction == CaretMovementDirection.left ||
          intent.direction == CaretMovementDirection.right) {
        final edge = intent.direction == CaretMovementDirection.left
            ? local.start
            : local.end;
        _setLocalSelection(
          edge,
          edge,
          affinity: intent.direction == CaretMovementDirection.left
              ? HomericCaretAffinity.upstream
              : HomericCaretAffinity.downstream,
          resetPreferredX: true,
        );
        return null;
      }
    }
    final geometry = _currentGeometry();
    if (geometry == null) return null;
    final result = geometry
        .moveCaret(
          DocOffset(local.head),
          affinity: local.affinity,
          direction: intent.direction,
          skipHidden: _controller.navigateVisibleText,
          preferredX: _controller.preferredX,
        )
        .value;
    final target = result.position.value;
    final map = _renderParagraph!.viewMap;
    final sameEdge = local.head == target ||
        _controller.navigateVisibleText &&
            map.docToView(local.head) == map.docToView(target);
    final crossesHorizontalBoundary = sameEdge &&
        (intent.direction == CaretMovementDirection.left && target == 0 ||
            intent.direction == CaretMovementDirection.right &&
                target == geometry.docLength);
    if (documentHost != null &&
        (crossesHorizontalBoundary || result.atVerticalBoundary) &&
        documentHost.moveAcrossBlockBoundary(
          widget.blockId,
          intent.direction,
          extend: intent.extend,
          preferredX: result.preferredX,
        )) {
      return null;
    }
    if (crossesHorizontalBoundary && local.head != target) return null;
    final anchor = intent.extend ? local.anchor : target;
    if (documentSelectionIsCrossBlock && intent.extend) {
      documentHost.setSelectionHead(
        widget.blockId,
        result.position.value,
        affinity: result.affinity,
        preferredX: result.preferredX,
        resetPreferredX: result.preferredX == null,
      );
    } else {
      _setLocalSelection(
        anchor,
        result.position.value,
        affinity: result.affinity,
        preferredX: result.preferredX,
        resetPreferredX: result.preferredX == null,
      );
    }
    return null;
  }

  Object? _moveToLineBoundary({
    required bool forward,
    required bool extend,
  }) {
    final local = _localSelection();
    final geometry = _currentGeometry();
    if (local == null || geometry == null) return null;
    final boundary = geometry
        .lineBoundaryAt(
          DocOffset(local.head),
          assoc: _assoc(local.affinity),
        )
        .value;
    final target = forward ? boundary.end.value : boundary.start.value;
    // The end of one line and the start of the next share an offset.
    // Face into the line we moved along so repeated commands stay there.
    _setLocalSelection(
      extend ? local.anchor : target,
      target,
      affinity: forward
          ? HomericCaretAffinity.upstream
          : HomericCaretAffinity.downstream,
      resetPreferredX: true,
    );
    return null;
  }

  Object? _moveByWord({
    required bool forward,
    required bool collapseSelection,
    bool collapseAtReversal = false,
  }) {
    final local = _localSelection();
    final geometry = _currentGeometry();
    if (local == null || geometry == null) return null;
    final result = geometry
        .moveByWord(
          DocOffset(local.head),
          direction: forward
              ? WordMovementDirection.forward
              : WordMovementDirection.backward,
          affinity: local.affinity,
        )
        .value;
    final crossedAnchor = collapseAtReversal &&
        (local.anchor - local.head) * (local.anchor - result.position.value) <
            0;
    final collapseAtAnchor = !collapseSelection &&
        (crossedAnchor || result.position.value == local.anchor);
    final target = collapseAtAnchor ? local.anchor : result.position.value;
    _setLocalSelection(
      collapseSelection || collapseAtAnchor ? target : local.anchor,
      target,
      affinity:
          collapseAtAnchor ? HomericCaretAffinity.downstream : result.affinity,
      resetPreferredX: true,
    );
    return null;
  }

  Object? _deleteByWord({required bool forward}) {
    final local = _localSelection();
    if (local == null) return null;
    if (!local.isCollapsed) {
      _controller.deleteBackward();
      return null;
    }
    final geometry = _currentGeometry();
    if (geometry == null) return null;
    final result = geometry
        .moveByWord(
          DocOffset(local.head),
          direction: forward
              ? WordMovementDirection.forward
              : WordMovementDirection.backward,
          affinity: local.affinity,
        )
        .value;
    final start = forward ? local.head : result.position.value;
    final end = forward ? result.position.value : local.head;
    if (start == end) {
      // At a paragraph edge the word delete joins the neighbouring block,
      // the way a native text view treats the line break as one character.
      return _deleteAcrossBoundary(forward: forward, at: local.head);
    }
    _controller.applyBlockEditBatch(
      blockId: widget.blockId,
      edits: <CanonicalTextEdit>[CanonicalTextEdit(start, end, '')],
      selection: BlockTextSelection.collapsed(start),
    );
    return null;
  }

  /// Deletes from the caret to the edge of its visual line (macOS
  /// Cmd+Backspace / Cmd+Delete). A caret already at that edge deletes one
  /// character instead, so repeated presses keep eating backwards through
  /// paragraph breaks the way TextEdit and Notes do.
  Object? _deleteToLineBoundary({required bool forward}) {
    final local = _localSelection();
    if (local == null) return null;
    if (!local.isCollapsed) {
      _controller.deleteBackward();
      return null;
    }
    final geometry = _currentGeometry();
    if (geometry == null) return null;
    final boundary = geometry
        .lineBoundaryAt(
          DocOffset(local.head),
          assoc: _assoc(local.affinity),
        )
        .value;
    final start = forward ? local.head : boundary.start.value;
    final end = forward ? boundary.end.value : local.head;
    if (start >= end) {
      return _deleteAcrossBoundary(forward: forward, at: local.head);
    }
    _controller.applyBlockEditBatch(
      blockId: widget.blockId,
      edits: <CanonicalTextEdit>[CanonicalTextEdit(start, end, '')],
      selection: BlockTextSelection.collapsed(start),
    );
    return null;
  }

  /// Falls back to a single-character delete when a range delete is empty.
  ///
  /// Only at the block's own edge, where that delete is the structural join;
  /// mid-block an empty range means the platform reported no boundary, and
  /// deleting a character there would surprise the writer.
  Object? _deleteAcrossBoundary({required bool forward, required int at}) {
    final length = _block?.text.length;
    if (length == null) return null;
    if (forward ? at < length : at > 0) return null;
    return forward ? _controller.deleteForward() : _controller.deleteBackward();
  }

  /// Moves (or extends) the caret to the start or end of this paragraph.
  /// Already there, it steps one position on, into the neighbouring block.
  Object? _moveToParagraphBoundary({
    required bool forward,
    required bool collapseSelection,
  }) {
    final local = _localSelection();
    final block = _block;
    if (local == null || block == null) return null;
    final target = forward ? block.text.length : 0;
    if (local.head == target) {
      return _moveCaret(_MoveCaretIntent(
        forward ? CaretMovementDirection.right : CaretMovementDirection.left,
        !collapseSelection,
      ));
    }
    _setLocalSelection(
      collapseSelection ? target : local.anchor,
      target,
      affinity: forward
          ? HomericCaretAffinity.upstream
          : HomericCaretAffinity.downstream,
      resetPreferredX: true,
    );
    return null;
  }

  /// Swaps the characters either side of a collapsed caret (macOS Ctrl+T).
  /// At the end of a paragraph it swaps the last two, as AppKit does.
  Object? _transposeCharacters() {
    final local = _localSelection();
    final block = _block;
    if (local == null || block == null || !local.isCollapsed) return null;
    final text = block.text;
    if (text.length < 2 || local.head == 0) return null;
    final end = local.head < text.length ? local.head + 1 : local.head;
    final start = end - 2;
    final first = text.substring(start, start + 1);
    final second = text.substring(start + 1, end);
    // Never split a surrogate pair; the swap would corrupt both glyphs.
    if (_isSurrogate(first.codeUnitAt(0)) ||
        _isSurrogate(second.codeUnitAt(0))) {
      return null;
    }
    _controller.applyBlockEditBatch(
      blockId: widget.blockId,
      edits: <CanonicalTextEdit>[
        CanonicalTextEdit(start, end, '$second$first'),
      ],
      selection: BlockTextSelection.collapsed(end),
    );
    return null;
  }

  static bool get _isApplePlatform =>
      defaultTargetPlatform == TargetPlatform.macOS ||
      defaultTargetPlatform == TargetPlatform.iOS;

  static bool _isSurrogate(int codeUnit) => (codeUnit & 0xF800) == 0xD800;

  ParagraphGeometry? _currentGeometry() {
    final render = _renderParagraph;
    if (render == null ||
        _geometryDocumentRevision != _controller.documentRevision ||
        !render.hasCurrentGeometry ||
        render.layoutGeneration != _renderGeneration) {
      return null;
    }
    final geometry = _paragraphGeometry;
    if (geometry != null && geometry.generation == _renderGeneration) {
      return geometry;
    }
    return _paragraphGeometry = ParagraphGeometry(render);
  }

  /// The [HomericEditableParagraph.textSlotBuilder] children for the text
  /// slots drawn as words, one per line of each, placed over its ink.
  List<Widget> _textSlotPieces(
    BuildContext context,
    ParagraphSource<Object?> source,
    HomericEditableBlockGeometry geometry,
  ) {
    final builder = widget.textSlotBuilder;
    if (builder == null || source.textSlots.isEmpty) return const <Widget>[];
    final pieces = <Widget>[];
    for (var ordinal = 0; ordinal < source.textSlots.length; ordinal++) {
      final slot = source.textSlots[ordinal];
      final decoration = slot.decoration;
      // Measured on the words' own view range: the decoration's document
      // range can't reach them (a hide right after the words joins their
      // span in the view map, and words inserted where nothing was hidden
      // have no document width at all).
      final rects = geometry._rectsForViewRange(slot.viewStart, slot.viewEnd);
      // Stale geometry offers nothing until the next layout.
      if (rects == null) return const <Widget>[];
      for (var index = 0; index < rects.length; index++) {
        final child = builder(
          context,
          HomericTextSlotPiece._(
            decoration: decoration,
            rect: rects[index],
            rects: rects,
            index: index,
          ),
        );
        if (child == null) continue;
        pieces.add(Positioned.fromRect(
          // Keyed by place, not by the decoration: a host may build a new
          // spec each derivation, and Decoration.== compares specs by
          // identity, so that key would tear the piece down (dropping a
          // tap in flight and its State) on every rebuild.
          key: ValueKey<Object>(('homeric-text-slot', ordinal, index)),
          rect: rects[index],
          child: child,
        ));
      }
    }
    return pieces;
  }

  HomericEditableBlockGeometry _consumerGeometry(
    ParagraphGeometry geometry,
    int documentRevision,
  ) =>
      HomericEditableBlockGeometry._(
        blockId: widget.blockId,
        documentRevision: documentRevision,
        layoutGeneration: geometry.generation,
        geometry: geometry,
        isCurrent: () =>
            documentRevision == _controller.documentRevision &&
            _isCurrentGeometry(geometry),
      );

  HomericEditableBlockGeometry? _currentConsumerGeometry() {
    final geometry = _currentGeometry();
    if (geometry == null) return null;
    return _consumerGeometry(geometry, _controller.documentRevision);
  }

  bool _isCurrentGeometry(ParagraphGeometry geometry) {
    final render = _renderParagraph;
    // Compare against the live render generation, not _renderGeneration:
    // ParagraphOverlay builds in the same frame as the relayout, before the
    // post-frame geometry notice advances _renderGeneration.
    return render != null &&
        _geometryDocumentRevision == _controller.documentRevision &&
        render.hasCurrentGeometry &&
        geometry.generation == render.layoutGeneration;
  }

  void _geometryChanged(RenderHomericParagraph render, int generation) {
    final geometryChanged =
        !identical(_renderParagraph, render) || _renderGeneration != generation;
    if (_floatingCursorHostEpoch != null &&
        _floatingCursorLayoutGeneration != generation) {
      // Notify: the overlay plane may already have been built from this
      // layout, in which case ParagraphOverlay does not rebuild it again.
      _cancelFloatingCursor();
    }
    // A relayout that put everything back where it was (a host rebuilding
    // around the gesture) leaves a long press or a handle drag going.
    final shape = render.layoutShape;
    final sameShape = identical(_renderParagraph, render) &&
        shape != null &&
        shape == _layoutShape;
    _layoutShape = shape;
    if (geometryChanged &&
        !sameShape &&
        (_longPressActive || _localTouchMovingEndpoint != null)) {
      _cancelPlatformTransientInput();
    }
    if (geometryChanged) {
      _paragraphGeometry = null;
    }
    _renderParagraph = render;
    _renderGeneration = generation;
    // Covers a paragraph that relays out as its own boundary, without its
    // row, and the first geometry of a newly mounted paragraph.
    if (geometryChanged) _documentHost?.mountedGeometryChanged();
    _documentHost?.selectionHostLayoutChanged(
      widget.blockId,
      owner: this,
      layoutGeneration: generation,
      sameShape: sameShape,
    );
  }

  void _setLocalSelection(
    int anchor,
    int head, {
    required HomericCaretAffinity affinity,
    double? preferredX,
    bool resetPreferredX = false,
  }) {
    if (_controller.navigateVisibleText && anchor != head) {
      // Starting to extend from a folded edge selects the next letter,
      // never the invisible punctuation sharing the anchor. Reversing
      // back to that edge must leave a collapsed selection.
      final map = _renderParagraph?.viewMap;
      if (map != null) {
        final side = anchor < head ? 1 : -1;
        final a = map.docToView(anchor, assoc: side);
        final h = map.docToView(head, assoc: -side);
        if (a == h) {
          head = anchor;
        } else {
          anchor = map.viewToDoc(a, assoc: side);
        }
      }
    }
    _controller.setSelection(
      HomericSelection(
        anchor:
            _controller.globalPositionForBlockOffset(widget.blockId, anchor),
        head: _controller.globalPositionForBlockOffset(widget.blockId, head),
        affinity: affinity,
      ),
      navigation: true,
      preferredX: preferredX,
      resetPreferredX: resetPreferredX,
    );
  }

  void _focusChanged(bool focused) {
    if (focused) {
      if (_controller.activeBlockId != widget.blockId) {
        _relocate(0, 0);
      } else {
        _attachInput();
      }
    } else if (_contextMenuController?.isShown ?? false) {
      // The adaptive toolbar is part of this host's editing focus. Keyboard
      // traversal may focus a menu button without ending the input epoch.
    } else if (_documentHost?.pointerSelectionDragActive ?? false) {
      // Recycling may temporarily remove focus from the anchor row while the
      // document coordinator owns the drag and preserves its input epoch.
      _documentHost?.schedulePointerDragFocusLossCheck();
    } else {
      _cancelSelectionPointer();
      _clearTransientState();
      _releaseOwnedInput();
      _renewHostBindings();
      _documentHost?.registerCommandHost(widget.blockId, _commandDelegate);
    }
    _syncCaretBlink(resetVisible: true);
    if (mounted) setState(() {});
  }

  void _setSemanticsText(String text) {
    if (text.contains('\n') || text.contains('\r')) return;
    final block = _block;
    if (block == null) return;
    _relocate(0, block.contentLength);
    _controller.replaceSelection(text);
  }

  void _setSemanticsSelection(TextSelection selection) {
    final block = _block;
    if (block == null ||
        !selection.isValid ||
        selection.start < 0 ||
        selection.end > block.contentLength) {
      return;
    }
    _relocate(
      selection.baseOffset,
      selection.extentOffset,
      affinity: selection.affinity == TextAffinity.upstream
          ? HomericCaretAffinity.upstream
          : HomericCaretAffinity.downstream,
    );
  }

  void _scheduleGeometryPublication(
      BuildContext overlayContext, ParagraphGeometry geometry) {
    if (!_focusNode.hasFocus || _controller.activeBlockId != widget.blockId) {
      return;
    }
    final serial = ++_geometryPublicationSerial;
    final geometryLease = widget.inputSession.geometryLeaseFor(
      blockId: widget.blockId,
      owner: _commandDelegate,
    );
    if (geometryLease == null) return;
    final documentRevision = _controller.document;
    final generation = geometry.generation;
    final blockRect = geometry.blockRect;
    final localSelection = _localSelection();
    if (localSelection == null) return;
    final caret = geometry.caretRect(
      DocOffset(localSelection.head),
      assoc: _assoc(localSelection.affinity),
    );
    Rect? composingRect;
    final composing = _localComposing();
    if (composing != null && !composing.isCollapsed) {
      final boxes = geometry
          .rectsForRange(DocRange(
            DocOffset(composing.start),
            DocOffset(composing.end),
          ))
          .value;
      for (final box in boxes) {
        composingRect = composingRect == null
            ? box.toRect()
            : composingRect.expandToInclude(box.toRect());
      }
    }
    final selectionRects = _scribbleSelectionRects(geometry, geometryLease);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          blockRect.isStale ||
          caret.isStale ||
          !identical(documentRevision, _controller.document) ||
          _geometryPublicationSerial != serial) {
        return;
      }
      final render = overlayContext.findRenderObject();
      if (render is! RenderBox || !render.attached) return;
      final transform = render.getTransformTo(null);
      final editableSize = blockRect.value.size;
      final caretRect = caret.value;
      final published = widget.inputSession.publishGeometry(
        lease: geometryLease,
        documentRevision: documentRevision,
        layoutGeneration: generation,
        editableSize: editableSize,
        transform: transform,
        caretRect: caretRect,
        composingRect: composingRect,
        selectionRects: selectionRects,
      );
      if (!published) return;
      if (selectionRects != null) {
        _scribbleRectsLease = geometryLease;
        _scribbleRectsGeneration = generation;
        _scribbleRectsDocument = documentRevision;
      }
      _publishedTransform = transform;
      _republishTransform = (moved) => widget.inputSession.publishGeometry(
            lease: geometryLease,
            documentRevision: documentRevision,
            layoutGeneration: generation,
            editableSize: editableSize,
            transform: moved,
            caretRect: caretRect,
            composingRect: composingRect,
          );
      _watchPublishedTransform(render);
    });
  }

  /// Follows the focused paragraph as it scrolls or moves without a new
  /// layout, which would not rebuild the overlay: the platform's input view,
  /// where Scribble writes and the keyboard's candidates sit, moves with it.
  /// Runs after frames that are drawn anyway and stops once input leaves.
  void _watchPublishedTransform(RenderBox render) {
    if (_watchingTransform) return;
    _watchingTransform = true;
    void check(Duration _) {
      final republish = _republishTransform;
      if (!mounted ||
          republish == null ||
          !render.attached ||
          widget.inputSession.activeBlockId != widget.blockId) {
        _watchingTransform = false;
        return;
      }
      final transform = render.getTransformTo(null);
      if (transform != _publishedTransform) {
        if (republish(transform)) {
          _publishedTransform = transform;
        } else {
          // Superseded: the next full publication restarts the watch.
          _republishTransform = null;
          _watchingTransform = false;
          return;
        }
      }
      WidgetsBinding.instance.addPostFrameCallback(check);
    }

    WidgetsBinding.instance.addPostFrameCallback(check);
  }

  void _syncScribbleRegistration() {
    final enabled = widget.stylusHandwritingEnabled;
    if (enabled == _scribbleRegistered) return;
    if (enabled) {
      TextInput.registerScribbleElement(
        _scribbleClient.elementIdentifier,
        _scribbleClient,
      );
    } else {
      TextInput.unregisterScribbleElement(_scribbleClient.elementIdentifier);
    }
    _scribbleRegistered = enabled;
  }

  /// One rect per character of this block, for Scribble on an iPad, or null
  /// when the platform already has this layout's rects.
  List<SelectionRect>? _scribbleSelectionRects(
    ParagraphGeometry geometry,
    HomericTextInputGeometryLease lease,
  ) {
    if (kIsWeb ||
        defaultTargetPlatform != TargetPlatform.iOS ||
        !widget.stylusHandwritingEnabled) {
      return null;
    }
    final document = _controller.document;
    if (identical(_scribbleRectsLease, lease) &&
        _scribbleRectsGeneration == geometry.generation &&
        identical(_scribbleRectsDocument, document)) {
      return null;
    }
    final block = _block;
    if (block == null) return null;
    final length = math.min(block.text.length, geometry.docLength);
    final rects = <SelectionRect>[];
    var start = 0;
    for (final character in block.text.characters) {
      final end = start + character.length;
      if (end > length) break;
      final boxes = geometry
          .rectsForRange(
            DocRange(DocOffset(start), DocOffset(end)),
            heightStyle: ui.BoxHeightStyle.includeLineSpacingMiddle,
            widthStyle: ui.BoxWidthStyle.tight,
          )
          .value;
      // Hidden source (a folded mark) has no box and stays unwritable.
      if (boxes.isNotEmpty) {
        final box = boxes.first;
        rects.add(SelectionRect(
          position: start,
          bounds: box.toRect(),
          direction: box.direction,
        ));
      }
      start = end;
    }
    return rects;
  }

  /// The paragraph as drawn in the window, for Scribble's hit areas.
  Rect _scribbleBounds() {
    final render = _overlayContext?.findRenderObject();
    if (!mounted ||
        render is! RenderBox ||
        !render.attached ||
        !render.hasSize) {
      return Rect.zero;
    }
    return MatrixUtils.transformRect(
      render.getTransformTo(null),
      Offset.zero & render.size,
    );
  }

  bool _isInScribbleRect(Rect rect) {
    if (!mounted || _controller.isReadOnly) return false;
    final bounds = _scribbleBounds();
    if (bounds == Rect.zero || !bounds.overlaps(rect)) return false;
    // The whole paragraph, words, slots, and the room past its last word.
    final render = context.findRenderObject();
    if (render == null) return false;
    // Only where the paragraph is the thing on screen, not under a sheet.
    final result = HitTestResult();
    WidgetsBinding.instance.hitTestInView(
      result,
      bounds.intersect(rect).center,
      View.of(context).viewId,
    );
    return result.path.any((entry) => identical(entry.target, render));
  }

  /// Scribble began writing over this paragraph: the caret goes where the
  /// pen touched and the paragraph takes input, as a tap there would.
  void _scribbleFocus(Offset globalOffset) {
    if (!mounted || _controller.isReadOnly) return;
    final geometry = _currentGeometry();
    final render = _overlayContext?.findRenderObject();
    if (geometry == null ||
        render is! RenderBox ||
        !render.attached ||
        !render.hasSize) {
      return;
    }
    final rect = geometry.blockRect.value;
    final local = render.globalToLocal(globalOffset);
    final hit = _caretForPoint(
      geometry,
      Offset(
        local.dx.clamp(rect.left, rect.right),
        local.dy.clamp(rect.top, rect.bottom),
      ),
    );
    _dismissContextMenu();
    _hideLocalTouchSelectionChrome();
    _relocate(hit.position, hit.position, affinity: hit.affinity);
  }

  /// Fit the stroke inside the line without moving its insertion point.
  Rect _paintedCaretRect(
      Rect caret, ParagraphGeometry geometry, BlockTextSelection? selection) {
    final resolve = widget.caretMetrics;
    if (resolve != null && selection != null) {
      final floating = _floatingCursorCandidate;
      final offset = DocOffset(floating?.offset ?? selection.head);
      final assoc = _assoc(floating?.affinity ?? selection.affinity);
      final run = geometry.caretTypography(offset, assoc: assoc);
      final metrics = resolve(run.style, run.scaler);
      if (metrics != null) {
        assert(metrics.ascent > 0 && metrics.descent >= 0);
        // A floating cursor follows the finger away from its target line.
        final dy = floating == null
            ? 0.0
            : caret.top - geometry.caretRect(offset, assoc: assoc).value.top;
        final baseline = run.baseline + dy;
        final center = baseline + (metrics.descent - metrics.ascent) / 2;
        final strut = run.emptyStrut;
        final lineTop = strut == null ? caret.top : caret.top + strut.top;
        final lineBottom =
            strut == null ? caret.bottom : caret.top + strut.bottom;
        final half = math.min(
          (metrics.ascent + metrics.descent) / 2,
          math.min(center - lineTop, lineBottom - center),
        );
        if (half > 0) {
          return Rect.fromCenter(
            center: Offset(caret.left, center),
            width: widget.caretWidth,
            height: 2 * half,
          );
        }
      }
    }
    final height = math.min(widget.caretHeight ?? caret.height, caret.height);
    return Rect.fromLTWH(
      caret.left - widget.caretWidth / 2,
      caret.top + (caret.height - height) / 2,
      widget.caretWidth,
      height,
    );
  }

  static int _assoc(HomericCaretAffinity affinity) =>
      affinity == HomericCaretAffinity.upstream ? -1 : 1;
}

/// A paragraph as iPadOS Scribble sees it: somewhere to write.
final class _ParagraphScribbleClient implements ScribbleClient {
  _ParagraphScribbleClient(this._state)
      : elementIdentifier = 'homeric-paragraph-${_nextIdentifier++}';

  static int _nextIdentifier = 1;

  final _HomericEditableParagraphState _state;

  @override
  final String elementIdentifier;

  @override
  Rect get bounds => _state._scribbleBounds();

  @override
  bool isInScribbleRect(Rect rect) => _state._isInScribbleRect(rect);

  @override
  void onScribbleFocus(Offset offset) => _state._scribbleFocus(offset);
}

/// Lets pointer input fall through to interactive inline slot children.
///
/// The selection plane covers the whole paragraph and is translucent, so
/// without this its recognizers join, and win, the arena for taps meant for
/// a chip rendered inside the text.
class _YieldToInteractiveSlots extends SingleChildRenderObjectWidget {
  const _YieldToInteractiveSlots({
    required this.paragraph,
    required super.child,
  });

  final RenderHomericParagraph? Function() paragraph;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderYieldToInteractiveSlots(paragraph);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderYieldToInteractiveSlots renderObject,
  ) {
    renderObject.paragraph = paragraph;
  }
}

class _RenderYieldToInteractiveSlots extends RenderProxyBox {
  _RenderYieldToInteractiveSlots(this.paragraph);

  RenderHomericParagraph? Function() paragraph;

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    final render = paragraph();
    if (render != null && render.attached && render.hasSize) {
      final local = render.globalToLocal(localToGlobal(position));
      if (render.hitsInteractiveSlot(local)) return false;
    }
    return super.hitTest(result, position: position);
  }
}

class _HomericContextMenuFocusScope extends StatefulWidget {
  const _HomericContextMenuFocusScope({
    required this.takesFocus,
    required this.canFocus,
    required this.onStale,
    required this.child,
  });

  /// Whether the menu moves keyboard focus to its first item.
  final bool takesFocus;
  final bool Function() canFocus;
  final VoidCallback onStale;
  final Widget child;

  @override
  State<_HomericContextMenuFocusScope> createState() =>
      _HomericContextMenuFocusScopeState();
}

class _HomericContextMenuFocusScopeState
    extends State<_HomericContextMenuFocusScope> {
  final FocusScopeNode _scope = FocusScopeNode(
    debugLabel: 'Homeric context menu',
  );

  /// The menus open now, for [HomericEditableParagraph.isSelectionMenuFocus].
  static final Set<FocusScopeNode> open = <FocusScopeNode>{};

  @override
  void initState() {
    super.initState();
    open.add(_scope);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (!widget.canFocus()) {
        widget.onStale();
        return;
      }
      if (widget.takesFocus) _scope.nextFocus();
    });
  }

  @override
  void dispose() {
    open.remove(_scope);
    _scope.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FocusScope(
        node: _scope,
        child: widget.child,
      );
}

final class _MoveCaretIntent extends Intent {
  const _MoveCaretIntent(this.direction, this.extend);

  final CaretMovementDirection direction;
  final bool extend;
}

final class _MoveDocumentBlockIntent extends Intent {
  const _MoveDocumentBlockIntent(this.delta);

  final int delta;
}

enum _DragSelectionMode { character, word, paragraph }

final class _MenuWitness {
  const _MenuWitness({
    required this.epoch,
    required this.stateRevision,
  });

  final int epoch;
  final int stateRevision;
}

/// What spelling reads for one paragraph: its view text, with each
/// [HomericSpelledSlot] read as the letters it stands for and each
/// [HomericTextSlot]'s words blanked out.
final class _SpelledText {
  const _SpelledText._(this.text, this._viewMap, this._standIns, this._fences);

  factory _SpelledText.of(ParagraphSource<Object?> source, String docText) {
    final map = source.viewMap;
    // A text slot's words stand for hidden source, so spelling reads them
    // as object replacement characters of the same length: no word inside
    // them is checked, and every offset still maps through the view.
    var viewText = source.viewText;
    if (source.textSlots.isNotEmpty) {
      final blanked = StringBuffer();
      var from = 0;
      for (final slot in source.textSlots) {
        blanked
          ..write(viewText.substring(from, slot.viewStart))
          ..write(objectReplacementCharacter * (slot.viewEnd - slot.viewStart));
        from = slot.viewEnd;
      }
      blanked.write(viewText.substring(from));
      viewText = blanked.toString();
    }
    final standIns = <({int view, int start, int length, int doc})>[];
    final text = StringBuffer();
    var view = 0;
    for (final slot in source.slots) {
      final spec = slot.spec;
      final spelling = spec is HomericSpelledSlot ? spec.spelledAs : null;
      if (spelling == null || spelling.isEmpty) continue;
      // The letters must be the end of what the slot folds, so a fix
      // edits them and leaves the rest of the fold.
      final docStart = map.viewToDoc(slot.viewOffset, assoc: -1);
      final docEnd = map.viewToDoc(slot.viewEnd, assoc: 1);
      final doc = docEnd - spelling.length;
      if (doc < docStart ||
          docEnd > docText.length ||
          docText.substring(doc, docEnd) != spelling) {
        continue;
      }
      text.write(viewText.substring(view, slot.viewOffset));
      standIns.add((
        view: slot.viewOffset,
        start: text.length,
        length: spelling.length,
        doc: doc,
      ));
      text.write(spelling);
      view = slot.viewEnd;
    }
    // Each text slot's words, where they sit in the text spelling reads.
    final fences = <({int start, int end})>[
      for (final slot in source.textSlots)
        () {
          var shift = 0;
          for (final standIn in standIns) {
            if (standIn.view >= slot.viewStart) break;
            shift += standIn.length - 1;
          }
          return (start: slot.viewStart + shift, end: slot.viewEnd + shift);
        }(),
    ];
    if (standIns.isEmpty) {
      return _SpelledText._(viewText, map, const [], fences);
    }
    text.write(viewText.substring(view));
    return _SpelledText._(text.toString(), map, standIns, fences);
  }

  final String text;
  final ViewMap _viewMap;
  final List<({int view, int start, int length, int doc})> _standIns;
  final List<({int start, int end})> _fences;

  /// The document range of `[start, end)` in [text], or null when it
  /// reaches into a text slot's words, which stand for hidden source.
  ///
  /// A range that ends where a text slot starts, or starts where one ends,
  /// keeps to its own side, so a fix never takes in the hidden source
  /// beside the words.
  BlockTextRange? docRangeOf(int start, int end) {
    var startAssoc = -1;
    var endAssoc = 1;
    for (final fence in _fences) {
      if (start < fence.end && end > fence.start) return null;
      if (end == fence.start) endAssoc = -1;
      if (start == fence.end) startAssoc = 1;
    }
    final docStart = _toDoc(start, assoc: startAssoc);
    final docEnd = _toDoc(end, assoc: endAssoc);
    return docStart < docEnd ? BlockTextRange(docStart, docEnd) : null;
  }

  /// The document offset of [offset] in [text].
  int _toDoc(int offset, {required int assoc}) {
    // Each stand-in reads as its letters where the view has one slot.
    var shift = 0;
    for (final standIn in _standIns) {
      if (offset < standIn.start) break;
      if (offset <= standIn.start + standIn.length) {
        return standIn.doc + offset - standIn.start;
      }
      shift += standIn.length - 1;
    }
    return _viewMap.viewToDoc(offset - shift, assoc: assoc);
  }
}

final class _SpellRequestKey {
  const _SpellRequestKey({
    required this.provider,
    required this.blockId,
    required this.contentRevision,
    required this.text,
    required this.viewMap,
  });

  final HomericSpellCheckProvider provider;
  final String blockId;
  final int contentRevision;
  final String text;
  final ViewMap viewMap;

  @override
  bool operator ==(Object other) =>
      other is _SpellRequestKey &&
      identical(other.provider, provider) &&
      other.blockId == blockId &&
      other.contentRevision == contentRevision &&
      other.text == text &&
      other.viewMap == viewMap;

  @override
  int get hashCode => Object.hash(
        identityHashCode(provider),
        blockId,
        contentRevision,
        text,
        viewMap,
      );
}

final class _ResolvedSpellingSuggestion {
  const _ResolvedSpellingSuggestion({
    required this.word,
    required this.range,
    required this.replacements,
    required this.contentRevision,
  });

  /// The word as spelling read it.
  final String word;
  final BlockTextRange range;
  final List<String> replacements;
  final int contentRevision;
}

/// What a host gets when a touch tap lands on a proofing finding: the
/// finding and what the writer can do with it.
@immutable
final class HomericProofingTap {
  const HomericProofingTap({
    required this.issue,
    required this.words,
    required this.apply,
    required this.ignore,
    this.ruleAction,
  });

  final HomericProofingIssue issue;

  /// The paragraph's words the finding covers.
  final String words;

  /// Replaces the words with one of [issue]'s replacements, as one Undo.
  final ValueChanged<String> apply;

  /// Stops showing this finding here until the app quits.
  final VoidCallback ignore;

  /// "Turn off this rule" or "Edit rule", when the proofreader offers one.
  final HomericProofingRuleAction? ruleAction;
}

final class _ProofRequestKey {
  const _ProofRequestKey({
    required this.proofreader,
    required this.blockId,
    required this.docText,
    required this.projectedText,
  });

  final HomericProofreader proofreader;
  final String blockId;
  final String docText;

  /// The text the proofreader reads, which decorations can change while
  /// [docText] stays the same; null when not yet known.
  final String? projectedText;

  @override
  bool operator ==(Object other) =>
      other is _ProofRequestKey &&
      identical(other.proofreader, proofreader) &&
      other.blockId == blockId &&
      other.docText == docText &&
      other.projectedText == projectedText;

  @override
  int get hashCode => Object.hash(
      identityHashCode(proofreader), blockId, docText, projectedText);
}

final class _ResolvedProofing {
  const _ResolvedProofing(
    this.docText,
    this.issues, {
    this.projectedText,
    this.checkedText,
  });

  static const empty = _ResolvedProofing(null, <_ResolvedProofingIssue>[]);

  /// The paragraph's text the findings were made for.
  final String? docText;

  /// The text the proofreader read, or null when the findings were carried
  /// over a fix and the next look should check again.
  final String? projectedText;

  /// The text as the proofreader reads it now, carried over fixes, where
  /// [_ResolvedProofingIssue.checkedStart] points.
  final String? checkedText;
  final List<_ResolvedProofingIssue> issues;

  _ResolvedProofing without(bool Function(_ResolvedProofingIssue) test) =>
      _ResolvedProofing(
        docText,
        List.unmodifiable(issues.where((found) => !test(found))),
        projectedText: projectedText,
        checkedText: checkedText,
      );
}

final class _ResolvedProofingIssue {
  const _ResolvedProofingIssue({
    required this.issue,
    required this.range,
    required this.words,
    required this.checked,
    required this.checkedStart,
  });

  final HomericProofingIssue issue;

  /// The replacements a fix may use: none when the words in the block hold
  /// hidden source (a `**` folded away) that a replacement would delete.
  List<String> get fixes =>
      words == checked ? issue.replacements : const <String>[];

  /// Where the words sit in the block's text.
  final BlockTextRange range;

  /// The block's words in [range].
  final String words;

  /// The words as the proofreader read them.
  final String checked;

  /// Where [checked] starts in [_ResolvedProofing.checkedText].
  final int checkedStart;

  _ResolvedProofingIssue shifted(int by) => _ResolvedProofingIssue(
        issue: issue,
        range: BlockTextRange(range.start + by, range.end + by),
        words: words,
        checked: checked,
        checkedStart: checkedStart + by,
      );
}

/// A row of round dots under a grammar finding.
void _paintProofingDots(
  ui.Canvas canvas,
  Rect rect,
  Object? spec,
) {
  final style = spec! as UnderlineSpec;
  const radius = 1.15;
  const step = 4.0;
  final y = rect.bottom - 0.25;
  final paint = ui.Paint()..color = style.color;
  final count = math.max(1, ((rect.width - radius * 2) / step).floor() + 1);
  final used = (count - 1) * step;
  var x = rect.left + (rect.width - used) / 2;
  for (var i = 0; i < count; i++) {
    canvas.drawCircle(Offset(x, y), radius, paint);
    x += step;
  }
}

/// Short dashes under a style finding: a nudge, quieter than grammar's
/// dots and never a fill that could pass for a highlight.
void _paintProofingDashes(
  ui.Canvas canvas,
  Rect rect,
  Object? spec,
) {
  final style = spec! as UnderlineSpec;
  const dash = 3.5;
  const gap = 2.5;
  const step = dash + gap;
  final y = rect.bottom - 0.25;
  final paint = ui.Paint()
    ..color = style.color
    ..style = ui.PaintingStyle.stroke
    ..strokeWidth = 1.4
    ..strokeCap = ui.StrokeCap.round;
  final count = math.max(1, ((rect.width + gap) / step).floor());
  final used = count * step - gap;
  var x = rect.left + (rect.width - used) / 2;
  for (var i = 0; i < count; i++) {
    canvas.drawLine(
      Offset(math.max(x, rect.left), y),
      Offset(math.min(x + dash, rect.right), y),
      paint,
    );
    x += step;
  }
}

void _paintSpellingSquiggle(
  ui.Canvas canvas,
  Rect rect,
  Object? spec,
) {
  final style = spec! as UnderlineSpec;
  final baseline = rect.bottom - 0.25;
  const halfWave = 2.0;
  const amplitude = 1.0;
  final path = ui.Path()..moveTo(rect.left, baseline);
  var x = rect.left;
  var rises = true;
  while (x < rect.right) {
    x = x + halfWave < rect.right ? x + halfWave : rect.right;
    path.lineTo(x, baseline + (rises ? -amplitude : amplitude));
    rises = !rises;
  }
  canvas.drawPath(
    path,
    ui.Paint()
      ..color = style.color
      ..style = ui.PaintingStyle.stroke
      ..strokeWidth = 1.0,
  );
}

final class _TraverseIntent extends Intent {
  const _TraverseIntent(this.backward);

  final bool backward;
}

final class _DocumentCommandIntent extends Intent {
  const _DocumentCommandIntent(
    this.bindings, {
    required this.registrationOwner,
    required this.fallback,
    required this.appKitSelector,
  });

  final List<HomericDocumentCommandBinding> bindings;
  final Object registrationOwner;
  final Intent? fallback;
  final String? appKitSelector;
}

String? _appKitSelectorForShortcut(ShortcutActivator shortcut) {
  if (shortcut ==
      const SingleActivator(
        LogicalKeyboardKey.arrowUp,
        meta: true,
        shift: true,
      )) {
    return 'moveToBeginningOfDocumentAndModifySelection:';
  }
  if (shortcut ==
      const SingleActivator(
        LogicalKeyboardKey.arrowDown,
        meta: true,
        shift: true,
      )) {
    return 'moveToEndOfDocumentAndModifySelection:';
  }
  return null;
}

enum _DocumentCommandDisposition { ignored, handled, skipRemainingHandlers }

final class _DocumentCommandAction extends Action<_DocumentCommandIntent> {
  _DocumentCommandAction(this.state, this.epoch);

  final _HomericEditableParagraphState state;
  final int epoch;

  @override
  bool isEnabled(_DocumentCommandIntent intent) =>
      state._isHostEpochCurrent(epoch);

  @override
  _DocumentCommandDisposition invoke(_DocumentCommandIntent intent) =>
      state._invokeDocumentCommand(intent, epoch);

  @override
  KeyEventResult toKeyEventResult(
    _DocumentCommandIntent intent,
    _DocumentCommandDisposition invokeResult,
  ) =>
      switch (invokeResult) {
        _DocumentCommandDisposition.handled => KeyEventResult.handled,
        _DocumentCommandDisposition.ignored => KeyEventResult.ignored,
        _DocumentCommandDisposition.skipRemainingHandlers =>
          KeyEventResult.skipRemainingHandlers,
      };
}

final class _HostAction<T extends Intent> extends Action<T> {
  _HostAction(
      {required Object? Function(T intent) invoke,
      bool Function(T intent)? enabled})
      : _invoke = invoke,
        _enabled = enabled;

  final Object? Function(T intent) _invoke;
  final bool Function(T intent)? _enabled;

  @override
  bool isEnabled(T intent) => _enabled?.call(intent) ?? true;

  @override
  Object? invoke(T intent) => _invoke(intent);
}

final class _EditableHostCommandDelegate
    implements HomericTextInputCommandDelegate {
  const _EditableHostCommandDelegate(this.state, this.epoch);

  final _HomericEditableParagraphState state;
  final int epoch;

  @override
  Object? invoke(Intent intent) {
    if (!state._isHostEpochCurrent(epoch)) return null;
    return state._dispatchIntent(intent);
  }

  @override
  void showToolbar() {
    if (!state._isHostEpochCurrent(epoch)) return;
    state._showContextMenu();
  }

  @override
  void showAutocorrectionPromptRect(TextRange range) {
    state._showAutocorrectionPromptRect(range, epoch);
  }

  @override
  void updateFloatingCursor(RawFloatingCursorPoint point) {
    state._updateFloatingCursor(point, epoch);
  }

  @override
  void cancelTransientInput() {
    if (!state.mounted || epoch != state._hostEpoch) return;
    state._cancelPlatformTransientInput();
  }
}

/// Room a drawn edit menu needs above the screen's bottom: its 44-point bar
/// and the gap Flutter leaves around it.
const _kDrawnMenuRoom = 52.0;

const _selectAllSemanticsAction = CustomSemanticsAction(label: 'Select all');

final class _EditableSemantics extends SingleChildRenderObjectWidget {
  const _EditableSemantics({
    required this.value,
    required this.hint,
    required this.header,
    required this.selection,
    required this.focused,
    required this.editable,
    required this.readOnly,
    required this.textDirection,
    required this.onFocus,
    required this.onTap,
    required this.onSetText,
    required this.onSetSelection,
    required this.onCopy,
    required this.onCut,
    required this.onPaste,
    required this.onSelectAll,
    required super.child,
  });

  final String value;
  final String? hint;
  final bool header;
  final TextSelection? selection;
  final bool focused;
  final bool editable;
  final bool readOnly;
  final TextDirection textDirection;
  final VoidCallback onFocus;
  final VoidCallback onTap;
  final ValueChanged<String>? onSetText;
  final ValueChanged<TextSelection> onSetSelection;
  final VoidCallback? onCopy;
  final VoidCallback? onCut;
  final VoidCallback? onPaste;
  final VoidCallback? onSelectAll;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderEditableSemantics(
        value: value,
        hint: hint,
        header: header,
        selection: selection,
        focused: focused,
        editable: editable,
        readOnly: readOnly,
        textDirection: textDirection,
        onFocus: onFocus,
        onTap: onTap,
        onSetText: onSetText,
        onSetSelection: onSetSelection,
        onCopy: onCopy,
        onCut: onCut,
        onPaste: onPaste,
        onSelectAll: onSelectAll,
      );

  @override
  void updateRenderObject(
      BuildContext context, _RenderEditableSemantics renderObject) {
    renderObject
      ..value = value
      ..hint = hint
      ..header = header
      ..selection = selection
      ..focused = focused
      ..editable = editable
      ..readOnly = readOnly
      ..textDirection = textDirection
      ..onFocus = onFocus
      ..onTap = onTap
      ..onSetText = onSetText
      ..onSetSelection = onSetSelection
      ..onCopy = onCopy
      ..onCut = onCut
      ..onPaste = onPaste
      ..onSelectAll = onSelectAll;
  }
}

final class _RenderEditableSemantics extends RenderProxyBox {
  _RenderEditableSemantics({
    required String value,
    required String? hint,
    required bool header,
    required TextSelection? selection,
    required bool focused,
    required bool editable,
    required bool readOnly,
    required TextDirection textDirection,
    required VoidCallback onFocus,
    required VoidCallback onTap,
    required ValueChanged<String>? onSetText,
    required ValueChanged<TextSelection> onSetSelection,
    required VoidCallback? onCopy,
    required VoidCallback? onCut,
    required VoidCallback? onPaste,
    required VoidCallback? onSelectAll,
  })  : _value = value,
        _hint = hint,
        _header = header,
        _selection = selection,
        _focused = focused,
        _editable = editable,
        _readOnly = readOnly,
        _textDirection = textDirection,
        _onFocus = onFocus,
        _onTap = onTap,
        _onSetText = onSetText,
        _onSetSelection = onSetSelection,
        _onCopy = onCopy,
        _onCut = onCut,
        _onPaste = onPaste,
        _onSelectAll = onSelectAll;

  String _value;
  String? _hint;
  bool _header;
  TextSelection? _selection;
  bool _focused;
  bool _editable;
  bool _readOnly;
  TextDirection _textDirection;
  VoidCallback _onFocus;
  VoidCallback _onTap;
  ValueChanged<String>? _onSetText;
  ValueChanged<TextSelection> _onSetSelection;
  VoidCallback? _onCopy;
  VoidCallback? _onCut;
  VoidCallback? _onPaste;
  VoidCallback? _onSelectAll;

  set value(String value) {
    if (_value == value) return;
    _value = value;
    markNeedsSemanticsUpdate();
  }

  set hint(String? value) {
    if (_hint == value) return;
    _hint = value;
    markNeedsSemanticsUpdate();
  }

  set header(bool value) {
    if (_header == value) return;
    _header = value;
    markNeedsSemanticsUpdate();
  }

  set selection(TextSelection? value) {
    if (_selection == value) return;
    _selection = value;
    markNeedsSemanticsUpdate();
  }

  set focused(bool value) {
    if (_focused == value) return;
    _focused = value;
    markNeedsSemanticsUpdate();
  }

  set editable(bool value) {
    if (_editable == value) return;
    _editable = value;
    markNeedsSemanticsUpdate();
  }

  set readOnly(bool value) {
    if (_readOnly == value) return;
    _readOnly = value;
    markNeedsSemanticsUpdate();
  }

  set textDirection(TextDirection value) {
    if (_textDirection == value) return;
    _textDirection = value;
    markNeedsSemanticsUpdate();
  }

  set onFocus(VoidCallback value) {
    if (identical(_onFocus, value)) return;
    _onFocus = value;
    markNeedsSemanticsUpdate();
  }

  set onTap(VoidCallback value) {
    if (identical(_onTap, value)) return;
    _onTap = value;
    markNeedsSemanticsUpdate();
  }

  set onSetText(ValueChanged<String>? value) {
    if (identical(_onSetText, value)) return;
    _onSetText = value;
    markNeedsSemanticsUpdate();
  }

  set onSetSelection(ValueChanged<TextSelection> value) {
    if (identical(_onSetSelection, value)) return;
    _onSetSelection = value;
    markNeedsSemanticsUpdate();
  }

  set onCopy(VoidCallback? value) {
    if (identical(_onCopy, value)) return;
    _onCopy = value;
    markNeedsSemanticsUpdate();
  }

  set onCut(VoidCallback? value) {
    if (identical(_onCut, value)) return;
    _onCut = value;
    markNeedsSemanticsUpdate();
  }

  set onPaste(VoidCallback? value) {
    if (identical(_onPaste, value)) return;
    _onPaste = value;
    markNeedsSemanticsUpdate();
  }

  set onSelectAll(VoidCallback? value) {
    if (identical(_onSelectAll, value)) return;
    _onSelectAll = value;
    markNeedsSemanticsUpdate();
  }

  @override
  void describeSemanticsConfiguration(SemanticsConfiguration config) {
    super.describeSemanticsConfiguration(config);
    config
      ..isSemanticBoundary = true
      ..isHeader = _header
      ..value = _value
      ..textDirection = _textDirection
      ..onFocus = _onFocus
      ..onTap = _onTap;
    if (_hint case final hint?) config.hint = hint;
    if (!_editable) return;
    config
      ..isTextField = true
      ..isReadOnly = _readOnly
      ..isMultiline = false
      ..isFocused = _focused
      ..onSetSelection = _onSetSelection;
    if (_onSetText case final callback?) config.onSetText = callback;
    if (_onCopy case final callback?) config.onCopy = callback;
    if (_onCut case final callback?) config.onCut = callback;
    if (_onPaste case final callback?) config.onPaste = callback;
    if (_onSelectAll case final callback?) {
      config.customSemanticsActions = <CustomSemanticsAction, VoidCallback>{
        _selectAllSemanticsAction: callback,
      };
    }
    final selection = _selection;
    if (selection != null) config.textSelection = selection;
  }
}

/// Whether [a] and [b] are the same single key chord.
bool _sameChord(ShortcutActivator a, ShortcutActivator b) {
  if (identical(a, b)) return true;
  if (a is! SingleActivator || b is! SingleActivator) return false;
  return a.trigger == b.trigger &&
      a.shift == b.shift &&
      a.control == b.control &&
      a.alt == b.alt &&
      a.meta == b.meta &&
      a.numLock == b.numLock &&
      a.includeRepeats == b.includeRepeats;
}
