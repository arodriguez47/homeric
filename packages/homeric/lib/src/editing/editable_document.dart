/// Experimental document-owned editing coordination.
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/cupertino.dart'
    show cupertinoTextSelectionHandleControls;
import 'package:flutter/foundation.dart'
    show
        TargetPlatform,
        ValueListenable,
        defaultTargetPlatform,
        kIsWeb,
        visibleForTesting;
import 'package:flutter/material.dart'
    show TextMagnifier, materialTextSelectionHandleControls;
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart' show SchedulerPhase;
import 'package:flutter/services.dart' show RawFloatingCursorPoint;
import 'package:flutter/widgets.dart';
import 'package:meta/meta.dart' show internal;

import '../input/text_input_session.dart';
import '../model/block.dart';
import '../model/document.dart';
import '../model/position.dart';
import '../model/selection.dart';
import '../render/paragraph_geometry.dart';
import '../render/homeric_paragraph.dart';
import '../render/letter_metrics.dart';
import 'block_height_cache.dart';
import 'editable_paragraph.dart'
    show HomericEditableBlockGeometry, HomericEditableParagraph;
import 'editor_controller.dart';
import 'selection_overlay.dart';
import 'text_magnifier.dart';
import '../transform/builders.dart';
import '../transform/transaction.dart';

typedef HomericEditableBlockBuilder = Widget Function(
  BuildContext context,
  Block block,
  FocusNode focusNode,
);

/// Consumer-owned presentation for the document edge grabber.
///
/// Homeric keeps the 44px reorder target and its semantics stable while the
/// consumer chooses how prominently the `⋮` glyph is painted. The default
/// remains fully visible for products that want an explicit affordance;
/// setting [idleOpacity] to zero creates a hover-only desktop handle without
/// changing drag or accessibility behavior.
/// Default logical width of the block reorder grabber column.
const double kHomericBlockGrabberWidth = 44;

/// Document padding used by [HomericEditableDocument.compact].
const EdgeInsets kHomericCompactDocumentPadding = EdgeInsets.all(8);

/// Suggested per-block bottom inset for compact / chrome-less hosts.
const EdgeInsets kHomericCompactParagraphInsets = EdgeInsets.only(bottom: 4);

/// How the grabber glyph is placed against its block's first line.
enum HomericBlockGrabberAlignment {
  /// The glyph is centred on `blockGrabberCenterY` (half the column width by
  /// default).
  center,

  /// The glyph sits on the block's first text baseline, so its foot lines up
  /// with the bottom of the first line's letters whatever the font, size or
  /// line height. `blockGrabberCenterY` is ignored; a block that reports no
  /// baseline (an image, a divider) falls back to [center].
  firstBaseline,

  /// The glyph, drawn as three dots, centres on the middle of the block's
  /// first-line lower-case letters: half an x-height above its baseline
  /// ([HomericLetterMetrics]), in the face
  /// [HomericBlockGrabberStyle.letterStyle] names. It reads as level with
  /// the words whatever the font, size or line height. A block that
  /// reports no baseline falls back to [center].
  firstLineLetters,
}

final class HomericBlockGrabberStyle {
  const HomericBlockGrabberStyle({
    this.idleOpacity = 1,
    this.hoverOpacity = 1,
    this.fadeDuration = const Duration(milliseconds: 100),
    this.textStyle,
    this.alignment = HomericBlockGrabberAlignment.center,
    this.holdsRowHeight = true,
    this.letterStyle,
  })  : assert(idleOpacity >= 0 && idleOpacity <= 1),
        assert(hoverOpacity >= 0 && hoverOpacity <= 1);

  /// Vertical placement of the glyph. Changing it changes row layout.
  final HomericBlockGrabberAlignment alignment;

  /// Whether a block's row is at least as tall as the grabber's square
  /// slot. Off, a row is as tall as its block, so blocks the host sets with
  /// no gap between them (list items) sit a line apart, and a grabber
  /// taller than its row reaches past it, where it paints but takes no
  /// pointers. Changing it changes row layout.
  final bool holdsRowHeight;

  /// Glyph opacity while the pointer is outside this block's handle.
  final double idleOpacity;

  /// Glyph opacity while the pointer is over this block's handle.
  final double hoverOpacity;

  /// Duration used when moving between idle and hover opacity.
  final Duration fadeDuration;

  /// Optional glyph style merged over the inherited text color.
  final TextStyle? textStyle;

  /// The text style of [block]'s first line, whose letters the glyph
  /// centres on under [HomericBlockGrabberAlignment.firstLineLetters].
  /// Null, or a null answer, reads the inherited text style.
  final TextStyle? Function(Block block)? letterStyle;
}

/// Platform-adaptive touch-selection policy for an editable host.
final class HomericTouchSelectionConfiguration {
  /// Uses Flutter's mobile controls and magnifier on iOS and Android.
  const HomericTouchSelectionConfiguration.adaptive({
    this.selectionControls,
    this.magnifierConfiguration,
    this.enableOnDesktop = false,
  }) : enabled = true;

  /// Disables touch handles, toolbar, magnifier, and long-press chrome.
  const HomericTouchSelectionConfiguration.disabled()
      : enabled = false,
        selectionControls = null,
        magnifierConfiguration = null,
        enableOnDesktop = false;

  /// Whether touch-selection chrome may be resolved.
  final bool enabled;

  /// Optional consumer controls replacing the platform mobile default.
  final TextSelectionControls? selectionControls;

  /// Optional consumer magnifier replacing the default: the system loupe on
  /// iOS ([homericAdaptiveMagnifierConfiguration], [HomericSystemLoupe]),
  /// Flutter's on Android.
  final TextMagnifierConfiguration? magnifierConfiguration;

  /// Opts desktop platforms into touch chrome.
  ///
  /// Desktop opt-in requires explicit [selectionControls] so Homeric never
  /// guesses a consumer's hybrid mouse/touch policy.
  final bool enableOnDesktop;

  /// Resolves this policy for [platform], or returns `null` when disabled.
  HomericResolvedTouchSelectionConfiguration? resolve(
    TargetPlatform platform,
  ) {
    if (!enabled) return null;
    final mobileControls = switch (platform) {
      TargetPlatform.iOS => cupertinoTextSelectionHandleControls,
      TargetPlatform.android => materialTextSelectionHandleControls,
      _ => null,
    };
    final controls = selectionControls ?? mobileControls;
    final isMobile =
        platform == TargetPlatform.iOS || platform == TargetPlatform.android;
    if (controls == null || (!isMobile && !enableOnDesktop)) return null;
    return HomericResolvedTouchSelectionConfiguration(
      selectionControls: controls,
      magnifierConfiguration: magnifierConfiguration ??
          switch (platform) {
            TargetPlatform.iOS => homericAdaptiveMagnifierConfiguration,
            // Flutter's keeps Android's handles out of the lens.
            TargetPlatform.android =>
              TextMagnifier.adaptiveMagnifierConfiguration,
            _ => TextMagnifierConfiguration.disabled,
          },
    );
  }
}

/// Resolved controls used by one current editable host.
final class HomericResolvedTouchSelectionConfiguration {
  const HomericResolvedTouchSelectionConfiguration({
    required this.selectionControls,
    required this.magnifierConfiguration,
  });

  final TextSelectionControls selectionControls;
  final TextMagnifierConfiguration magnifierConfiguration;
}

/// Epoch-bound context supplied to a document-level command binding.
final class HomericDocumentCommandContext {
  const HomericDocumentCommandContext._({
    required this.document,
    required this.selection,
    required this.composing,
    required this.stateRevision,
    required this.documentRevision,
    required this.blockId,
    required this.hostEpoch,
    required bool Function() isCurrent,
  }) : _isCurrent = isCurrent;

  /// Immutable canonical document captured before the handler runs.
  final Document document;

  /// Directional selection captured before the handler runs.
  final HomericSelection? selection;

  /// Canonical composition captured before the handler runs.
  final HomericTextRange? composing;

  /// Listener-visible state generation captured before the handler runs.
  final int stateRevision;

  /// Canonical document generation captured before the handler runs.
  final int documentRevision;

  /// Stable block id of the paragraph that received the command.
  final String blockId;

  /// Mounted paragraph command generation.
  final int hostEpoch;

  final bool Function() _isCurrent;

  /// Whether this command still belongs to the active mounted host.
  bool get isCurrent => _isCurrent();
}

/// Result returned by a [HomericDocumentCommandHandler].
sealed class HomericDocumentCommandResult {
  const HomericDocumentCommandResult();

  /// Continue through later registrations, then the built-in action.
  static const ignored = HomericDocumentCommandIgnored();

  /// Stop after the consumer handled the command.
  static const handled = HomericDocumentCommandHandled();

  /// Ask the mounted host to apply one already-prepared canonical command.
  static HomericDocumentCommandPrepared prepared(
    HomericPreparedCommand command,
  ) =>
      HomericDocumentCommandPrepared(command);

  /// Stop without mutation and report a typed rejection.
  static HomericDocumentCommandRejected rejected(
    Object reason, {
    required String announcement,
  }) =>
      HomericDocumentCommandRejected(
        reason,
        announcement: announcement,
      );
}

/// The binding did not claim the physical command.
final class HomericDocumentCommandIgnored extends HomericDocumentCommandResult {
  const HomericDocumentCommandIgnored();
}

/// The binding handled the physical command.
final class HomericDocumentCommandHandled extends HomericDocumentCommandResult {
  const HomericDocumentCommandHandled();
}

/// The binding prepared one mutation for the mounted host to apply.
final class HomericDocumentCommandPrepared
    extends HomericDocumentCommandResult {
  const HomericDocumentCommandPrepared(this.command);

  /// Frozen canonical command applied only after the handler returns.
  final HomericPreparedCommand command;
}

/// The binding rejected the physical command with consumer-owned feedback.
final class HomericDocumentCommandRejected
    extends HomericDocumentCommandResult {
  const HomericDocumentCommandRejected(
    this.reason, {
    required this.announcement,
  });

  /// Consumer-defined typed rejection reason.
  final Object reason;

  /// Accessible explanation announced by the mounted document host.
  final String announcement;
}

/// Handles one document-level consumer shortcut.
typedef HomericDocumentCommandHandler = HomericDocumentCommandResult Function(
  HomericDocumentCommandContext context,
);

/// Epoch-bound context supplied before any block-reorder mutation.
final class HomericBlockMoveContext {
  HomericBlockMoveContext._({
    required this.document,
    required this.selection,
    required this.composing,
    required this.stateRevision,
    required this.documentRevision,
    required this.blockId,
    required this.targetIndex,
    required this.isStep,
    required bool Function() isCurrent,
    List<String>? blockIds,
  })  : blockIds = blockIds ?? <String>[blockId],
        _isCurrent = isCurrent;

  final Document document;
  final HomericSelection? selection;
  final HomericTextRange? composing;
  final int stateRevision;
  final int documentRevision;
  final String blockId;
  final int targetIndex;

  /// The run of lines that moves, in document order, [blockId] first: the
  /// lines a selection spans when ⌘⇧↑/↓ is pressed over several of them,
  /// otherwise just [blockId]. A run always moves as a step
  /// ([isStep]); its [targetIndex] is where a one-line move of the
  /// neighbour it passes would put [blockId] (one up or one down).
  final List<String> blockIds;

  /// Whether this is a one-line step (⌘⇧↑/↓, `moveBlockBy`) rather than a
  /// drop at [targetIndex] (the grabber): a host that moves groups steps
  /// past a neighbour, but honours a drop's place.
  final bool isStep;
  final bool Function() _isCurrent;

  /// Whether the originating reorder capability still owns current state.
  bool get isCurrent => _isCurrent();

  /// [selection] carried through [transaction], a move of this context's
  /// run: see [runSelectionAfter].
  HomericSelection? selectionAfter(Transaction transaction) {
    final selection = this.selection;
    return selection == null
        ? null
        : runSelectionAfter(transaction, selection, blockIds);
  }

  /// [selection] carried through [transaction], a move of the run
  /// [blockIds], so that the run it reads as afterwards is still
  /// [blockIds]. A run whose last line is empty can only end on that
  /// line's offset 0, which reads as leaving the line out; the selection
  /// ends at the start of the line after the run instead, as a fresh
  /// selection over the same lines would.
  static HomericSelection runSelectionAfter(
    Transaction transaction,
    HomericSelection selection,
    List<String> blockIds,
  ) {
    final mapped = selection.map(transaction.mapping);
    if (blockIds.isEmpty) return mapped;
    final document = transaction.doc;
    final last = document.indexOfBlockId(blockIds.last);
    if (last == null ||
        document.blocks[last].contentLength > 0 ||
        last + 1 >= document.blockCount) {
      return mapped;
    }
    final first = document.indexOfBlockId(blockIds.first);
    final end = document.resolve(mapped.end);
    if (first == null ||
        first == last ||
        end is! InlinePosition ||
        end.blockIndex != last) {
      return mapped;
    }
    final next = document.positionAt(last + 1, 0);
    return mapped.isForward
        ? mapped.copyWith(head: next)
        : mapped.copyWith(anchor: next);
  }
}

/// Consumer hook for grouping or rejecting one block-reorder request.
typedef HomericBlockMoveHandler = HomericDocumentCommandResult Function(
  HomericBlockMoveContext context,
);

/// One ordered document-level shortcut/action registration.
final class HomericDocumentCommandBinding {
  const HomericDocumentCommandBinding({
    required this.shortcut,
    required this.onInvoke,
  });

  /// Physical shortcut resolved inside the nearest editable paragraph.
  final ShortcutActivator shortcut;

  /// Typed consumer action.
  final HomericDocumentCommandHandler onInvoke;
}

/// Observable rejection from a document command binding.
final class HomericDocumentCommandRejection {
  const HomericDocumentCommandRejection({
    required this.reason,
    required this.announcement,
    required this.blockId,
    required this.hostEpoch,
  });

  final Object reason;
  final String announcement;
  final String blockId;

  final int hostEpoch;
}

/// Observable rejection from a document-owned reorder surface.
final class HomericBlockMoveRejection {
  const HomericBlockMoveRejection({
    required this.reason,
    required this.announcement,
    required this.blockId,
    required this.documentRevision,
  });

  final Object reason;
  final String announcement;
  final String blockId;
  final int documentRevision;
}

typedef HomericDocumentSelectionHit = ({
  int offset,
  HomericCaretAffinity affinity,
});

typedef HomericDocumentSelectionHitTest = HomericDocumentSelectionHit? Function(
    Offset globalPoint);

/// Which normalized edge of the canonical selection is being queried.
enum HomericSelectionEndpoint { start, end }

/// Maps a normalized selection edge to the physical handle that owns it.
@internal
HomericSelectionEndpoint homericPhysicalSelectionEndpoint({
  required HomericSelectionEndpoint endpoint,
  required int selectionStart,
  required int selectionEnd,
  required int selectionHead,
  required HomericSelectionEndpoint? movingEndpoint,
}) {
  if (movingEndpoint == null) return endpoint;
  final opposite = movingEndpoint == HomericSelectionEndpoint.start
      ? HomericSelectionEndpoint.end
      : HomericSelectionEndpoint.start;
  if (selectionStart == selectionEnd) {
    return endpoint == HomericSelectionEndpoint.start
        ? movingEndpoint
        : opposite;
  }
  final position = endpoint == HomericSelectionEndpoint.start
      ? selectionStart
      : selectionEnd;
  return position == selectionHead ? movingEndpoint : opposite;
}

/// Revocable geometry for one normalized canonical selection endpoint.
final class HomericSelectionEndpointGeometry {
  const HomericSelectionEndpointGeometry._({
    required this.endpoint,
    required this.blockId,
    required this.blockOffset,
    required this.globalPosition,
    required this.affinity,
    required this.documentRevision,
    required this.layoutGeneration,
    required this.textDirection,
    required Rect globalRect,
    required LayerLink layerLink,
    required bool Function() isCurrent,
  })  : _globalRect = globalRect,
        _layerLink = layerLink,
        _isCurrent = isCurrent;

  final HomericSelectionEndpoint endpoint;
  final String blockId;
  final int blockOffset;
  final int globalPosition;
  final HomericCaretAffinity affinity;
  final int documentRevision;
  final int layoutGeneration;
  final TextDirection textDirection;

  final Rect _globalRect;
  final LayerLink _layerLink;
  final bool Function() _isCurrent;

  /// Whether this snapshot still addresses the mounted current generation.
  bool get isCurrent => _isCurrent();

  /// Current global caret rectangle, or `null` after invalidation.
  Rect? get globalRect => isCurrent ? _globalRect : null;

  /// Current caret line height, or `null` after invalidation.
  double? get lineHeight => globalRect?.height;

  /// Current composited handle target, or `null` after invalidation.
  LayerLink? get layerLink => isCurrent ? _layerLink : null;
}

enum HomericScrollToBlockResult { reached, missing, stale, notReached }

/// Outcome of settling keyboard focus on a stable block.
enum HomericFocusSettlementResult { focused, missing, stale, notReached }

/// Current active-caret geometry in global coordinates.
final class HomericActiveCaretGeometry {
  /// Creates a generation-stamped active-caret snapshot.
  const HomericActiveCaretGeometry({
    required this.blockId,
    required this.documentRevision,
    required this.layoutGeneration,
    required this.globalRect,
  });

  /// Stable active block ID.
  final String blockId;

  /// Controller document revision used to shape the paragraph.
  final int documentRevision;

  /// Render generation used to query the caret.
  final int layoutGeneration;

  /// Caret rectangle in global coordinates.
  final Rect globalRect;
}

/// Builds host-owned selection context-menu items.
///
/// [selection] is the live canonical selection when the menu builds, and
/// [blockSelection] is its fragment inside [blockId], the row showing the
/// menu. Returned items are appended after Homeric's built-in items. Homeric
/// dismisses the menu before invoking an item's `onPressed`, and drops the
/// press when the selection changed after the menu was shown.
typedef HomericSelectionMenuItemsBuilder = List<ContextMenuButtonItem> Function(
  HomericSelection selection,
  String blockId,
  BlockTextSelection blockSelection,
);

/// One button on the format bar across the top of the desktop selection
/// menu: an icon, with a tooltip naming it and saying what it does.
@immutable
final class HomericFormatAction {
  /// Creates a button labelled [label] that draws [icon].
  const HomericFormatAction({
    required this.icon,
    this.glyph,
    required this.label,
    this.description,
    this.syntax,
    this.shortcut,
    this.isActive = false,
    this.startsGroup = false,
    this.actsOnBlock = false,
    this.isStyle = false,
    this.actsAtCaret = false,
    this.onPressed,
  });

  /// The button's glyph.
  final IconData icon;

  /// A drawn glyph shown instead of [icon], for a mark no icon font has
  /// (such as the writing module's `HomericFootnoteGlyph`). The bar sizes and inks it through
  /// the surrounding [IconTheme], as it does [icon].
  final Widget? glyph;

  /// Its name, first line of the tooltip and the button's semantics label.
  final String label;

  /// One sentence on what it does to the words, under the name.
  final String? description;

  /// What typing does the same, such as `==words==`, shown in the tooltip.
  final String? syntax;

  /// The key that does the same, such as `⌘B`, beside the name.
  final String? shortcut;

  /// Whether the selection already carries it; the button shows pressed and
  /// pressing it takes it off.
  final bool isActive;

  /// Whether a thin rule separates this button from the one before.
  final bool startsGroup;

  /// Whether it acts on the whole block (an indent), not on the words: the
  /// keyboard bar keeps such buttons in sight at its end, and presses them
  /// as they are, without first selecting the word at the caret.
  final bool actsOnBlock;

  /// Whether it styles the words (Bold, Highlight, a quote) rather than
  /// attaching something to them or moving the line: a phone's keyboard
  /// bar keeps such buttons behind its Aa key, to make room.
  final bool isStyle;

  /// Whether the caret sits inside a mark this button started there
  /// (`**▍**`): the keyboard bar then hands every button the caret itself,
  /// not the word around it, so a second press steps out of the mark
  /// rather than styling the words just typed.
  final bool actsAtCaret;

  /// Runs once the menu has closed; null shows the button disabled.
  final VoidCallback? onPressed;

  /// The same button with the given fields replaced.
  HomericFormatAction copyWith({
    IconData? icon,
    Widget? glyph,
    String? label,
    String? description,
    String? syntax,
    String? shortcut,
    bool? isActive,
    bool? startsGroup,
    bool? actsOnBlock,
    bool? isStyle,
    bool? actsAtCaret,
    VoidCallback? onPressed,
  }) =>
      HomericFormatAction(
        icon: icon ?? this.icon,
        glyph: glyph ?? this.glyph,
        label: label ?? this.label,
        description: description ?? this.description,
        syntax: syntax ?? this.syntax,
        shortcut: shortcut ?? this.shortcut,
        isActive: isActive ?? this.isActive,
        startsGroup: startsGroup ?? this.startsGroup,
        actsOnBlock: actsOnBlock ?? this.actsOnBlock,
        isStyle: isStyle ?? this.isStyle,
        actsAtCaret: actsAtCaret ?? this.actsAtCaret,
        onPressed: onPressed ?? this.onPressed,
      );
}

/// Builds the format bar for the desktop selection menu.
///
/// Called with the same arguments as [HomericSelectionMenuItemsBuilder].
/// Homeric dismisses the menu before invoking a button's `onPressed`, and
/// drops the press when the selection changed after the menu was shown.
typedef HomericSelectionFormatBarBuilder = List<HomericFormatAction> Function(
  HomericSelection selection,
  String blockId,
  BlockTextSelection blockSelection,
);

/// Revocable geometry for the rows a [HomericEditableDocument] has laid out.
///
/// Obtain one from [HomericEditableDocumentState.documentGeometry] and
/// re-obtain it whenever
/// [HomericEditableDocumentState.documentGeometryChanges] fires. A capability
/// becomes stale, and every query returns `null`, as soon as any row lays out,
/// mounts or unmounts, or the canonical document changes. Scrolling does not
/// make it stale: rows keep their geometry and [HomericMountedBlockGeometry.layerLink]
/// carries the scroll offset at composite time.
final class HomericDocumentGeometry {
  const HomericDocumentGeometry._(
    this._state, {
    required this.generation,
    required this.documentRevision,
  });

  final HomericEditableDocumentState _state;

  /// Document geometry generation captured by this capability.
  final int generation;

  /// Controller document revision captured by this capability.
  final int documentRevision;

  /// Whether queries still address the current rows and document.
  bool get isCurrent =>
      _state.mounted &&
      _state._documentGeometryGeneration == generation &&
      _state.widget.controller.documentRevision == documentRevision;

  /// Ids of blocks with a laid-out row, in document order, or `null` once
  /// stale.
  ///
  /// Rows recycled out of the cache extent are absent, and so are rows kept
  /// alive off-screen, which are not laid out or painted.
  List<String>? get mountedBlockIds =>
      isCurrent ? _state._mountedGeometryBlockIds() : null;

  /// Geometry for one laid-out block, or `null` when [blockId] has no
  /// laid-out row or this capability is stale.
  HomericMountedBlockGeometry? block(String blockId) =>
      isCurrent ? _state._mountedBlockGeometry(this, blockId) : null;

  /// Canonical caret nearest [globalPoint] among laid-out text rows.
  ///
  /// A reader opening an editor can transfer a tap without measuring
  /// every letter. The paragraph's own hit test handles scaling, hidden
  /// spans and direction changes. Returns null for stale geometry.
  ({String blockId, int offset, HomericCaretAffinity affinity})?
      positionForGlobalPoint(Offset globalPoint) {
    final ids = mountedBlockIds;
    if (ids == null || !globalPoint.isFinite) return null;
    var nearest = double.infinity;
    ({String id, _MountedSelectionHost host, Offset point})? target;
    for (final id in ids) {
      final host = _state._selectionHosts[id];
      if (host == null) continue;
      final rect = host.globalRect();
      if (rect == null || !rect.isFinite) continue;
      final point = Offset(
        globalPoint.dx.clamp(rect.left, rect.right),
        globalPoint.dy.clamp(rect.top, rect.bottom),
      );
      final distance = (point.dy - globalPoint.dy).abs();
      if (distance >= nearest) continue;
      target = (id: id, host: host, point: point);
      nearest = distance;
      if (distance == 0) break;
    }
    if (target == null) return null;
    final hit = target.host.hitTest(target.point);
    if (hit == null) return null;
    return (blockId: target.id, offset: hit.offset, affinity: hit.affinity);
  }
}

/// Geometry for one laid-out block, expressed in the coordinate space of
/// [layerLink].
///
/// The link's origin is the block's local origin. For a block rendered by a
/// [HomericEditableParagraph] that is the paragraph's top-left, so [blockRect],
/// [rectsForRange] and [caretRect] are paragraph-local, matching
/// [HomericEditableBlockGeometry]. For any other block it is the top-left of
/// the widget returned by the document's block builder. A
/// [CompositedTransformFollower] on [layerLink] tracks the block through
/// scroll and movement in the frame they happen; offsets inside the block
/// change only on relayout, which the document signals.
///
/// Every query returns `null` once [isCurrent] is false. Non-finite
/// rectangles are never returned.
final class HomericMountedBlockGeometry {
  const HomericMountedBlockGeometry._({
    required this.blockId,
    required HomericDocumentGeometry document,
    required LayerLink layerLink,
    required int contentLength,
    required Offset? Function() globalOrigin,
    Rect? blockRect,
    HomericEditableBlockGeometry? text,
  })  : _document = document,
        _layerLink = layerLink,
        _contentLength = contentLength,
        _globalOrigin = globalOrigin,
        _blockRect = blockRect,
        _text = text;

  /// Stable canonical block ID.
  final String blockId;

  final HomericDocumentGeometry _document;
  final LayerLink _layerLink;
  final int _contentLength;
  final Offset? Function() _globalOrigin;
  final Rect? _blockRect;
  final HomericEditableBlockGeometry? _text;

  /// Whether this block is rendered by an editable paragraph with text
  /// geometry. Other blocks report only [blockRect].
  bool get hasText => _text != null;

  /// Whether queries still address the current layout.
  bool get isCurrent => _document.isCurrent && (_text?.isCurrent ?? true);

  /// Composited target whose origin is this block's local origin, or `null`
  /// once stale.
  ///
  /// Flutter requires a link's leader to paint before its followers: place a
  /// following widget after the editor in paint order, for example as a later
  /// [Stack] child. Use `showWhenUnlinked: false`, because the leader is not
  /// painted while its row is off-screen.
  LayerLink? get layerLink => isCurrent ? _layerLink : null;

  /// Global position of the [layerLink] origin in the last completed
  /// layout, or `null` once stale or while the block is detached.
  ///
  /// Unlike every other query this moves with scrolling, which does not make
  /// the capability stale. Compare it only with positions read in the same
  /// frame, for example to put several blocks in one shared space.
  Offset? get globalOrigin {
    if (!isCurrent) return null;
    final origin = _globalOrigin();
    return origin != null && origin.isFinite ? origin : null;
  }

  /// Block bounds in link space, or `null` once stale.
  Rect? get blockRect {
    if (!isCurrent) return null;
    final rect = _text?.blockRect ?? _blockRect;
    return rect != null && rect.isFinite ? rect : null;
  }

  /// Visual line rectangles for a canonical block range, in link space.
  ///
  /// Returns an empty list for a range whose text is entirely hidden, such as
  /// a folded range, and for blocks without text; fall back to [caretRect] at
  /// the range start. Returns `null` once stale or when [range] lies outside
  /// the block.
  List<Rect>? rectsForRange(BlockTextRange range) {
    if (!isCurrent || range.end > _contentLength) return null;
    final text = _text;
    if (text == null) return const <Rect>[];
    final rects = text.rectsForRange(range);
    if (rects == null) return null;
    return List<Rect>.unmodifiable(rects.where((rect) => rect.isFinite));
  }

  /// The alphabetic baseline of the visual line holding canonical block
  /// [offset], in link space: where that line's letters stand. A host
  /// lines a mark up with the letters from it, half an x-height above
  /// ([HomericLetterMetrics.midlineAboveBaseline]).
  ///
  /// Returns `null` once stale, for blocks without text or with none
  /// typed, or when [offset] lies outside the block.
  double? baselineAt(int offset) {
    final text = _text;
    if (!isCurrent || text == null || offset < 0 || offset > _contentLength) {
      return null;
    }
    final baseline = text.baselineAt(offset);
    return baseline != null && baseline.isFinite ? baseline : null;
  }

  /// Caret rectangle at a canonical block [offset], in link space.
  ///
  /// Returns `null` once stale, for blocks without text, or when [offset] lies
  /// outside the block.
  Rect? caretRect(
    int offset, {
    HomericCaretAffinity affinity = HomericCaretAffinity.downstream,
  }) {
    final text = _text;
    if (!isCurrent || text == null || offset < 0 || offset > _contentLength) {
      return null;
    }
    final rect = text.caretRect(offset, affinity: affinity);
    return rect != null && rect.isFinite ? rect : null;
  }
}

const _documentSelectAllSemanticsAction =
    CustomSemanticsAction(label: 'Select all document text');
const _documentUndoSemanticsAction =
    CustomSemanticsAction(label: 'Undo document edit');
const _documentRedoSemanticsAction =
    CustomSemanticsAction(label: 'Redo document edit');

/// Coordinates one canonical controller and one platform input session.
///
/// This first-stage shell intentionally owns no scrolling or row-height policy;
/// it establishes the document-level input capability that the virtualized
/// viewport builds on.
class HomericEditableDocument extends StatefulWidget {
  const HomericEditableDocument({
    super.key,
    required this.controller,
    required this.inputSession,
    required this.child,
    this.commandBindings = const <HomericDocumentCommandBinding>[],
    this.onMoveBlock,
    this.onMoveRejected,
    this.onCommandRejected,
    this.touchSelectionConfiguration =
        const HomericTouchSelectionConfiguration.adaptive(),
    this.selectionMenuItemsBuilder,
    this.selectionFormatBarBuilder,
  })  : blockBuilder = null,
        hiddenBlockIds = null,
        blockGrabberStyle = const HomericBlockGrabberStyle(),
        blockGrabberWidth = kHomericBlockGrabberWidth,
        blockGrabberCenterY = null,
        scrollController = null,
        padding = EdgeInsets.zero,
        scrollPadding = null,
        cacheExtent = 250,
        estimatedBlockHeight = 48,
        layoutRevision = null,
        typewriterFocus = false,
        typewriterAnchor = 0.5,
        typewriterHoldsLine = false,
        onTypewriterAnchorChanged = null;

  const HomericEditableDocument.builder({
    super.key,
    required this.controller,
    required this.inputSession,
    required this.blockBuilder,
    this.hiddenBlockIds,
    this.blockGrabberCenterY,
    this.blockGrabberWidth = kHomericBlockGrabberWidth,
    this.scrollController,
    this.padding = EdgeInsets.zero,
    this.scrollPadding,
    this.cacheExtent = 250,
    this.estimatedBlockHeight = 48,
    this.layoutRevision,
    this.typewriterFocus = false,
    this.typewriterAnchor = 0.5,
    this.typewriterHoldsLine = false,
    this.onTypewriterAnchorChanged,
    this.commandBindings = const <HomericDocumentCommandBinding>[],
    this.onMoveBlock,
    this.onMoveRejected,
    this.onCommandRejected,
    this.blockGrabberStyle = const HomericBlockGrabberStyle(),
    this.touchSelectionConfiguration =
        const HomericTouchSelectionConfiguration.adaptive(),
    this.selectionMenuItemsBuilder,
    this.selectionFormatBarBuilder,
  })  : assert(cacheExtent >= 0),
        assert(estimatedBlockHeight > 0),
        assert(typewriterAnchor >= 0 && typewriterAnchor <= 1),
        assert(blockGrabberWidth >= 0),
        child = null;

  /// Chrome-less compact preset: collapsed grabber column and tighter padding.
  ///
  /// Pairs with [kHomericCompactParagraphInsets] in the host [blockBuilder]
  /// for card-style surfaces. Defaults otherwise match [.builder].
  const HomericEditableDocument.compact({
    super.key,
    required this.controller,
    required this.inputSession,
    required this.blockBuilder,
    this.hiddenBlockIds,
    this.blockGrabberCenterY,
    this.scrollController,
    this.scrollPadding,
    this.cacheExtent = 250,
    this.estimatedBlockHeight = 36,
    this.layoutRevision,
    this.typewriterFocus = false,
    this.typewriterAnchor = 0.5,
    this.typewriterHoldsLine = false,
    this.onTypewriterAnchorChanged,
    this.commandBindings = const <HomericDocumentCommandBinding>[],
    this.onMoveBlock,
    this.onMoveRejected,
    this.onCommandRejected,
    this.blockGrabberStyle = const HomericBlockGrabberStyle(),
    this.touchSelectionConfiguration =
        const HomericTouchSelectionConfiguration.adaptive(),
    this.selectionMenuItemsBuilder,
    this.selectionFormatBarBuilder,
    this.padding = kHomericCompactDocumentPadding,
    this.blockGrabberWidth = 0,
  })  : assert(cacheExtent >= 0),
        assert(estimatedBlockHeight > 0),
        assert(typewriterAnchor >= 0 && typewriterAnchor <= 1),
        assert(blockGrabberWidth >= 0),
        child = null;

  final HomericEditorController controller;
  final HomericTextInputSession inputSession;
  final Widget? child;
  final HomericEditableBlockBuilder? blockBuilder;

  /// Blocks the host has folded out of sight, by id.
  ///
  /// A hidden block keeps its place, text and identity in the document; its
  /// row lays out at zero height, paints nothing, takes no pointer, focus or
  /// semantics, and arrow keys step over it. Nothing else changes: undo,
  /// saved text and commands still see every block, so a host that hides
  /// blocks owns revealing them before a caret, find or edit lands inside.
  final ValueListenable<Set<String>>? hiddenBlockIds;
  final ScrollController? scrollController;
  final EdgeInsetsGeometry padding;

  /// Optional live scroll padding, overriding [padding] without replacing the
  /// controller or input session.
  final ValueListenable<EdgeInsetsGeometry>? scrollPadding;
  final double cacheExtent;
  final double estimatedBlockHeight;
  final Object? layoutRevision;

  /// When true, holds the collapsed caret line at [typewriterAnchor] of the
  /// document viewport by scrolling the page (iA Writer-style typewriter
  /// focus). Opt-in: hosts must set this on [HomericEditableDocument.builder].
  ///
  /// Near document edges, scroll extent may prevent holding the line there;
  /// a [padding] / [scrollPadding] of `viewport * typewriterAnchor` above and
  /// `viewport * (1 - typewriterAnchor)` below gives room from the first
  /// line to the last.
  final bool typewriterFocus;

  /// Where [typewriterFocus] holds the caret line, as a fraction of the
  /// viewport height from its top: 0.5 (the default) is the middle, 1/3 the
  /// top third. With [typewriterHoldsLine], only where it starts.
  final double typewriterAnchor;

  /// When true, [typewriterFocus] holds the caret line wherever the writer
  /// leaves it rather than at a fixed [typewriterAnchor]: turning typewriter
  /// focus on keeps the line where it is, and a click or tap that moves the
  /// caret, or a scroll by the writer, moves the held height there. Typing,
  /// Return and the arrow keys then scroll the page under that height.
  final bool typewriterHoldsLine;

  /// Reports the height [typewriterHoldsLine] moved the line to, as a
  /// fraction like [typewriterAnchor], so a host can start there next time.
  final ValueChanged<double>? onTypewriterAnchorChanged;

  /// Ordered consumer shortcut registrations shared by every paragraph.
  ///
  /// As with other Flutter widget collections, treat this list as immutable
  /// and replace it with a new instance when registrations change.
  final List<HomericDocumentCommandBinding> commandBindings;

  /// Optional consumer policy shared by drag, semantics, and programmatic
  /// reorder surfaces. Ignored results retain Homeric's built-in move.
  final HomericBlockMoveHandler? onMoveBlock;

  /// Receives typed feedback when a document-owned reorder is rejected.
  final ValueChanged<HomericBlockMoveRejection>? onMoveRejected;

  /// Receives typed rejected-command feedback.
  final ValueChanged<HomericDocumentCommandRejection>? onCommandRejected;

  /// Presentation applied to every document edge grabber.
  final HomericBlockGrabberStyle blockGrabberStyle;

  /// Logical width of the reorder grabber column.
  ///
  /// Defaults to [kHomericBlockGrabberWidth] (`44`). Set to `0` to collapse
  /// the column entirely: the drag listener, grabber semantics, and layout
  /// slot are skipped. Non-zero widths keep a square hit target of that size.
  final double blockGrabberWidth;

  /// Resolves the grabber's visual center, in logical pixels from the row top.
  ///
  /// Defaults to half of [blockGrabberWidth] (22 when width is 44). The result
  /// must be finite and nonnegative. The drag target is
  /// [blockGrabberWidth] × [blockGrabberWidth]; centers below half-width move
  /// only the glyph. Keep this callback stable across builds to retain cached
  /// row heights. When its captured layout state changes, update
  /// [layoutRevision] even if the callback itself is unchanged.
  final double Function(BuildContext context, Block block)? blockGrabberCenterY;

  /// Touch-selection policy shared by every mounted paragraph.
  final HomericTouchSelectionConfiguration touchSelectionConfiguration;

  /// Optional host items appended after the built-in selection context-menu
  /// items of every paragraph in this document.
  ///
  /// When null, the menu is unchanged.
  final HomericSelectionMenuItemsBuilder? selectionMenuItemsBuilder;

  /// Optional formatting buttons across the top of every paragraph's
  /// right-click menu on desktop, each with a tooltip saying what it does.
  ///
  /// When null, or when it returns nothing, the menu has no bar.
  final HomericSelectionFormatBarBuilder? selectionFormatBarBuilder;

  /// Returns the nearest document editing coordinator, if present.
  static HomericEditableDocumentState? maybeOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<_HomericEditableDocumentScope>()
      ?.state;

  /// The document whose paragraph holds the app's primary focus, or null
  /// when the focus is anywhere else (a note composer inside the document
  /// counts as elsewhere).
  static HomericEditableDocumentState? ofPrimaryFocus() {
    final node = FocusManager.instance.primaryFocus;
    final context = node?.context;
    if (node == null || context == null || !context.mounted) return null;
    final state = context
        .getInheritedWidgetOfExactType<_HomericEditableDocumentScope>()
        ?.state;
    if (state == null || !state.mounted) return null;
    return state._mountedFocusNodes.containsValue(node) ? state : null;
  }

  @override
  State<HomericEditableDocument> createState() =>
      HomericEditableDocumentState();
}

class HomericEditableDocumentState extends State<HomericEditableDocument>
    with WidgetsBindingObserver {
  bool _selectionDragActive = false;
  final Map<String, HomericTextInputCommandDelegate> _commandHosts = {};
  final Map<String, BuildContext> _mountedRows = <String, BuildContext>{};
  final Map<String, FocusNode> _mountedFocusNodes = <String, FocusNode>{};
  final Map<String, GlobalKey> _rowKeys = <String, GlobalKey>{};
  final Map<GlobalKey, String> _blockIdsByRowKey = <GlobalKey, String>{};
  final Map<String, _MountedSelectionHost> _selectionHosts =
      <String, _MountedSelectionHost>{};
  final LayerLink _touchToolbarLayerLink = LayerLink();
  final LayerLink _touchStartHandleLayerLink = LayerLink();
  final LayerLink _touchEndHandleLayerLink = LayerLink();
  final HomericSelectionOverlayCoordinator _touchOverlayCoordinator =
      HomericSelectionOverlayCoordinator();
  final Object _touchHandleDragOwner = Object();
  HomericSelectionEndpoint? _touchMovingEndpoint;

  /// How far the finger landed from the middle of its handle's line. A drag
  /// carries the selection point, not the fingertip, as in EditableText.
  double _touchHandleGrabDy = 0;
  String? _touchStationaryBlockId;
  Object? _touchStationaryHostOwner;
  int? _touchStationaryLayoutGeneration;
  bool _touchSelectionRequested = false;
  bool _touchSelectionSyncScheduled = false;
  late BlockHeightCache _heightCache;
  late final HomericParagraphLayoutCache _paragraphLayoutCache;
  late ScrollController _scrollController;
  double _layoutWidth = 0;
  double _pendingAnchorCorrection = 0;
  bool _anchorCorrectionScheduled = false;
  int _heightOrderDocumentRevision = -1;
  int _heightOrderStructureRevision = -1;
  int _heightOrderRebuildCount = 0;
  Document? _heightOrderDocument;
  Object? _globalLayoutSignature;
  _BlockMoveWitness? _dragMoveWitness;
  final ValueNotifier<String?> _reorderingBlockId =
      ValueNotifier<String?>(null);

  /// The block a grabber drag is carrying, from the grab to the drop; null
  /// otherwise. A host listens to show what travels with it.
  ValueListenable<String?> get reorderingBlockId => _reorderingBlockId;
  int _selectionDragGeneration = 0;
  int? _selectionDragAnchor;
  ({int start, int end})? _selectionDragWordAnchor;
  int? _selectionDragDocumentRevision;
  Object? _selectionDragOwner;
  Offset? _selectionDragPointer;
  Timer? _selectionAutoScrollTimer;
  int _selectionAutoScrollDirection = 0;
  int _focusRequestGeneration = 0;
  int _consumerScrollGeneration = 0;
  int _focusLossCheckGeneration = 0;
  int _typewriterFocusGeneration = 0;

  /// Where [HomericEditableDocument.typewriterHoldsLine] holds the line,
  /// once the writer has put it somewhere.
  double? _heldTypewriterAnchor;

  /// A pointer is down (or just came up) over the document: a caret it
  /// places stays where it lands and becomes the held height.
  bool _pointerPlacesCaret = false;

  /// The writer is scrolling the page (a drag or a wheel).
  bool _writerScrolled = false;
  VoidCallback? _removeTypewriterScrollIdleListener;
  HomericSelection? _typewriterSelection;
  int _typewriterContentRevision = -1;
  (HomericSelection?, int)? _caretRevealFallbackKey;
  int _caretRevealFallbackPasses = 0;
  static const int _maxCaretRevealFallbackPasses = 3;
  HomericSelection? _semanticsSelection;
  HomericTextRange? _semanticsComposing;
  bool _semanticsCanUndo = false;
  bool _semanticsCanRedo = false;
  bool _semanticsReadOnly = false;
  final Map<String, _DocumentBlockRowState> _rowAnchors =
      <String, _DocumentBlockRowState>{};
  final _DocumentGeometryNotifier _documentGeometryChanges =
      _DocumentGeometryNotifier();
  int _documentGeometryGeneration = 0;
  bool _documentGeometryNotificationScheduled = false;

  /// Current ordered consumer command bindings.
  List<HomericDocumentCommandBinding> get commandBindings =>
      widget.commandBindings;

  /// Current host items appended to every paragraph's selection menu.
  HomericSelectionMenuItemsBuilder? get selectionMenuItemsBuilder =>
      widget.selectionMenuItemsBuilder;

  /// Current format bar across the top of every paragraph's desktop menu.
  HomericSelectionFormatBarBuilder? get selectionFormatBarBuilder =>
      widget.selectionFormatBarBuilder;

  /// Current revocable geometry for the rows this document has laid out.
  ///
  /// Re-obtain it after every [documentGeometryChanges] notification; a
  /// retained capability answers `null` once that signal's cause happened.
  HomericDocumentGeometry get documentGeometry => HomericDocumentGeometry._(
        this,
        generation: _documentGeometryGeneration,
        documentRevision: widget.controller.documentRevision,
      );

  /// Notifies after any frame in which a row laid out, mounted or unmounted,
  /// for text and non-text blocks alike.
  ///
  /// Notifications are deferred out of the frame and coalesced, so a
  /// listener may call `setState`. Paint-only changes, such as selection
  /// colour or caret blink, and scrolling do not notify: a row's local
  /// geometry is unchanged by them, and [HomericMountedBlockGeometry.layerLink]
  /// carries the scroll offset.
  Listenable get documentGeometryChanges => _documentGeometryChanges;

  /// Revokes [documentGeometry] and schedules one [documentGeometryChanges]
  /// notification.
  @internal
  void mountedGeometryChanged() {
    _documentGeometryGeneration++;
    if (_documentGeometryNotificationScheduled) return;
    if (WidgetsBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      _documentGeometryNotificationScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _documentGeometryNotificationScheduled = false;
        if (mounted) _documentGeometryChanges.notify();
      }, debugLabel: 'HomericEditableDocument.documentGeometryChanges');
      return;
    }
    if (mounted) _documentGeometryChanges.notify();
  }

  List<String> _mountedGeometryBlockIds() {
    final document = widget.controller.document;
    final mounted = <({int index, String blockId})>[];
    for (final blockId in <String>{
      ..._rowAnchors.keys,
      ..._selectionHosts.keys
    }) {
      final index = document.indexOfBlockId(blockId);
      if (index == null || !(_rowAnchors[blockId]?.isLaidOut ?? true)) {
        continue;
      }
      mounted.add((index: index, blockId: blockId));
    }
    mounted.sort((left, right) => left.index.compareTo(right.index));
    return List<String>.unmodifiable(mounted.map((entry) => entry.blockId));
  }

  HomericMountedBlockGeometry? _mountedBlockGeometry(
    HomericDocumentGeometry document,
    String blockId,
  ) {
    final index = widget.controller.document.indexOfBlockId(blockId);
    if (index == null) return null;
    final row = _rowAnchors[blockId];
    if (row != null && !row.isLaidOut) return null;
    final contentLength =
        widget.controller.document.blocks[index].contentLength;
    final host = _selectionHosts[blockId];
    final textLink = host?.blockLayerLink;
    final textGeometry = host?.blockGeometry;
    if (textLink != null && textGeometry != null) {
      final text = textGeometry();
      if (text == null) return null;
      return HomericMountedBlockGeometry._(
        blockId: blockId,
        document: document,
        layerLink: textLink,
        contentLength: contentLength,
        // The paragraph plane's origin is the link origin.
        globalOrigin: () => host!.globalRect()?.topLeft,
        text: text,
      );
    }
    final size = row?.contentSize;
    if (row == null || size == null) return null;
    return HomericMountedBlockGeometry._(
      blockId: blockId,
      document: document,
      layerLink: row.layerLink,
      contentLength: contentLength,
      globalOrigin: () => row.contentGlobalOrigin,
      blockRect: Offset.zero & size,
    );
  }

  /// Reports one rejected command through the document-owned callback.
  void reportCommandRejection(HomericDocumentCommandRejection rejection) =>
      widget.onCommandRejected?.call(rejection);

  /// Creates a host-owned epoch witness for a mounted paragraph command.
  HomericDocumentCommandContext createCommandContext({
    required String blockId,
    required int hostEpoch,
    required bool Function() isCurrent,
  }) =>
      HomericDocumentCommandContext._(
        document: widget.controller.document,
        selection: widget.controller.selection,
        composing: widget.controller.composing,
        stateRevision: widget.controller.stateRevision,
        documentRevision: widget.controller.documentRevision,
        blockId: blockId,
        hostEpoch: hostEpoch,
        isCurrent: isCurrent,
      );

  @override
  void initState() {
    super.initState();
    _validateSession();
    _heightCache = BlockHeightCache(
      estimatedHeight: widget.estimatedBlockHeight,
    );
    _paragraphLayoutCache = HomericParagraphLayoutCache();
    _scrollController = widget.scrollController ?? ScrollController();
    _syncOrder(force: true);
    _captureSemanticsState();
    widget.controller.addListener(_controllerChanged);
    widget.scrollPadding?.addListener(_scrollPaddingChanged);
    widget.hiddenBlockIds?.addListener(_hiddenBlocksChanged);
    _hiddenSeen = Set<String>.of(widget.hiddenBlockIds?.value ?? const {});
    FocusManager.instance.addListener(_focusTreeChanged);
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) return;
    if (homericKeepsFocusThroughLifecycle) {
      cancelPointerSelectionDrag();
      hideTouchSelectionChrome();
      return;
    }
    blurEditingFocus();
  }

  @override
  void didChangeMetrics() {
    cancelPointerSelectionDrag();
    if (!_touchSelectionRequested) return;
    _disposeTouchSelectionOverlay();
    _scheduleTouchSelectionSync();
  }

  @override
  void didUpdateWidget(HomericEditableDocument oldWidget) {
    super.didUpdateWidget(oldWidget);
    _validateSession();
    final scrollControllerChanged =
        !identical(oldWidget.scrollController, widget.scrollController);
    final scrollPaddingChanged =
        !identical(oldWidget.scrollPadding, widget.scrollPadding);
    if (!identical(oldWidget.controller, widget.controller) ||
        !identical(oldWidget.inputSession, widget.inputSession) ||
        scrollControllerChanged) {
      cancelPointerSelectionDrag();
      hideTouchSelectionChrome();
    } else if (!identical(
      oldWidget.touchSelectionConfiguration,
      widget.touchSelectionConfiguration,
    )) {
      hideTouchSelectionChrome();
    }
    if (!identical(oldWidget.controller, widget.controller)) {
      oldWidget.controller.removeListener(_controllerChanged);
      widget.controller.addListener(_controllerChanged);
      mountedGeometryChanged();
      _focusRequestGeneration++;
      _paragraphLayoutCache.clear();
      _syncOrder(force: true);
      _captureSemanticsState();
    }
    if (!identical(oldWidget.inputSession, widget.inputSession)) {
      _releasePendingInput(oldWidget.inputSession);
      oldWidget.inputSession.resumeDeltas();
      if (_selectionDragActive) widget.inputSession.suspendDeltas();
    }
    if (!identical(oldWidget.hiddenBlockIds, widget.hiddenBlockIds)) {
      oldWidget.hiddenBlockIds?.removeListener(_hiddenBlocksChanged);
      widget.hiddenBlockIds?.addListener(_hiddenBlocksChanged);
      _hiddenBlocksChanged();
    }
    if (scrollPaddingChanged) {
      oldWidget.scrollPadding?.removeListener(_scrollPaddingChanged);
      widget.scrollPadding?.addListener(_scrollPaddingChanged);
    }
    if (scrollControllerChanged) {
      _typewriterFocusGeneration++;
      _cancelTypewriterScrollIdleWait();
      if (oldWidget.scrollController == null) _scrollController.dispose();
      _scrollController = widget.scrollController ?? ScrollController();
    }
    if (oldWidget.estimatedBlockHeight != widget.estimatedBlockHeight) {
      _heightCache = BlockHeightCache(
        estimatedHeight: widget.estimatedBlockHeight,
      );
      _syncOrder(force: true);
    }
    if (!widget.typewriterFocus && oldWidget.typewriterFocus) {
      _typewriterFocusGeneration++;
      _cancelTypewriterScrollIdleWait();
    }
    if (widget.typewriterFocus &&
        widget.typewriterHoldsLine &&
        (!oldWidget.typewriterFocus || !oldWidget.typewriterHoldsLine)) {
      // The last frame's layout still stands: hold the line where it is.
      _holdCaretLine();
    }
    if (widget.typewriterFocus &&
        (!oldWidget.typewriterFocus ||
            !identical(oldWidget.controller, widget.controller) ||
            scrollControllerChanged ||
            scrollPaddingChanged ||
            oldWidget.padding != widget.padding ||
            oldWidget.typewriterAnchor != widget.typewriterAnchor ||
            oldWidget.typewriterHoldsLine != widget.typewriterHoldsLine ||
            oldWidget.layoutRevision != widget.layoutRevision)) {
      _scheduleTypewriterFocus(force: true);
    }
  }

  /// Whether the host has folded [blockId] out of sight.
  bool isBlockHidden(String blockId) =>
      widget.hiddenBlockIds?.value.contains(blockId) ?? false;

  Set<String> _hiddenSeen = const <String>{};

  void _hiddenBlocksChanged() {
    final now = widget.hiddenBlockIds?.value ?? const <String>{};
    // Rows out of the mounted range never rebuild to report their new
    // height: a folded row is known to take none, an unfolded one is
    // unknown again until it lays out.
    // A mounted row measures itself on the rebuild, which keeps the
    // viewport's anchor; only the rest are assumed.
    for (final id in now.difference(_hiddenSeen)) {
      if (!_mountedRows.containsKey(id)) _heightCache.assume(id, 0);
    }
    for (final id in _hiddenSeen.difference(now)) {
      if (!_mountedRows.containsKey(id)) _heightCache.assume(id, null);
    }
    _hiddenSeen = Set<String>.of(now);
    if (mounted) setState(() {});
  }

  /// Folded rows the cache has no height for (a fresh cache, a block back
  /// from undo) take none, as they will once laid out.
  void _assumeFoldedHeights() {
    for (final id in _hiddenSeen) {
      if (_heightCache.heightFor(id) == null && !_mountedRows.containsKey(id)) {
        _heightCache.assume(id, 0);
      }
    }
  }

  void _scrollPaddingChanged() {
    _scheduleTypewriterFocus(force: true);
  }

  /// Suspends platform deltas while a document-global drag moves its head.
  bool get pointerSelectionDragActive =>
      _selectionDragActive && _selectionDragAnchor != null;

  /// Number of full stable-ID order rebuilds performed by this viewport.
  ///
  /// Exposed for performance-contract tests; ordinary block-local text edits
  /// must not advance it.
  int get debugHeightOrderRebuildCount => _heightOrderRebuildCount;

  /// Number of block rows currently mounted in the reorderable sliver.
  ///
  /// Exposed for performance-contract tests and profile harnesses. Prefer this
  /// over walking the element tree with a test [Finder] while scrolling.
  int get debugMountedRowCount => _mountedRows.length;

  /// Measured row height, or its estimate when no current measurement exists.
  @visibleForTesting
  double debugCachedBlockHeight(int index) =>
      _heightCache.offsetBefore(index + 1) - _heightCache.offsetBefore(index);

  /// Number of detached shaped paragraphs retained for recycled rows.
  int get debugParagraphLayoutCacheEntries => _paragraphLayoutCache.entryCount;

  /// Bounded retained source-text footprint of the paragraph cache.
  int get debugParagraphLayoutCacheTextCodeUnits =>
      _paragraphLayoutCache.textCodeUnits;

  /// Cancels a pointer drag if focus remains outside every editor row.
  ///
  /// The deferred check lets a recycled row transfer focus within the same
  /// frame without terminating the document-owned drag.
  void schedulePointerDragFocusLossCheck() {
    if (!pointerSelectionDragActive) return;
    final generation = ++_focusLossCheckGeneration;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          generation != _focusLossCheckGeneration ||
          !pointerSelectionDragActive ||
          hasEditingFocus) {
        return;
      }
      _cancelPointerSelectionDragWithoutRetarget();
      widget.inputSession.blur();
    });
  }

  void _focusTreeChanged() {
    if (pointerSelectionDragActive) schedulePointerDragFocusLossCheck();
  }

  /// Suspends platform deltas while a document-global drag moves its head.
  void beginSelectionDrag() {
    if (_selectionDragActive) return;
    _selectionDragActive = true;
    widget.inputSession.suspendDeltas();
  }

  /// Starts one document-owned pointer selection generation at [anchor].
  void beginPointerSelectionDrag(int anchor, {Object? owner}) {
    cancelPointerSelectionDrag();
    _selectionDragGeneration++;
    _focusLossCheckGeneration++;
    _selectionDragAnchor = anchor;
    _selectionDragWordAnchor = null;
    _selectionDragDocumentRevision = widget.controller.documentRevision;
    _selectionDragOwner = owner;
    beginSelectionDrag();
  }

  /// Starts a word-granular touch drag with one immutable initial word.
  void beginPointerWordSelectionDrag(
    int start,
    int end, {
    Object? owner,
  }) {
    beginPointerSelectionDrag(start, owner: owner);
    _selectionDragWordAnchor = (start: start, end: end);
  }

  /// Extends the current pointer selection through mounted row geometry.
  ///
  /// [autoscrollPoint] is where the finger is when that differs from the
  /// selection point, as for a touch handle held away from its line; the
  /// viewport edges scroll for the finger.
  bool updatePointerSelectionDrag(
    Offset globalPoint, {
    Object? owner,
    Offset? autoscrollPoint,
  }) {
    if (owner != null && !identical(owner, _selectionDragOwner)) return false;
    if (!_selectionDragActive || _selectionDragAnchor == null) return false;
    _selectionDragPointer = globalPoint;
    _updatePointerSelectionHead(globalPoint);
    _syncSelectionAutoscroll(autoscrollPoint ?? globalPoint);
    return true;
  }

  /// Ends the pointer generation and retargets platform input once.
  bool endPointerSelectionDrag({Object? owner}) {
    if (owner != null && !identical(owner, _selectionDragOwner)) return false;
    final wasTouchHandleDrag =
        identical(_selectionDragOwner, _touchHandleDragOwner);
    _stopSelectionAutoscroll();
    _selectionDragPointer = null;
    _selectionDragAnchor = null;
    _selectionDragWordAnchor = null;
    _selectionDragDocumentRevision = null;
    _selectionDragOwner = null;
    _selectionDragGeneration++;
    _focusLossCheckGeneration++;
    if (wasTouchHandleDrag) {
      _touchMovingEndpoint = null;
      _clearTouchStationaryWitness();
      _touchOverlayCoordinator.hideMagnifier();
      if (_touchSelectionRequested) _scheduleTouchSelectionSync();
    }
    return endSelectionDrag();
  }

  /// Cancels any pointer generation without retaining a recurrent timer.
  void cancelPointerSelectionDrag({Object? owner}) {
    if (owner != null && !identical(owner, _selectionDragOwner)) return;
    if (!_selectionDragActive && _selectionAutoScrollTimer == null) return;
    endPointerSelectionDrag(owner: owner);
  }

  void _cancelPointerSelectionDragWithoutRetarget() {
    if (!_selectionDragActive && _selectionAutoScrollTimer == null) return;
    final wasTouchHandleDrag =
        identical(_selectionDragOwner, _touchHandleDragOwner);
    _stopSelectionAutoscroll();
    _selectionDragPointer = null;
    _selectionDragAnchor = null;
    _selectionDragWordAnchor = null;
    _selectionDragDocumentRevision = null;
    _selectionDragOwner = null;
    _selectionDragGeneration++;
    _focusLossCheckGeneration++;
    if (wasTouchHandleDrag) {
      _touchMovingEndpoint = null;
      _clearTouchStationaryWitness();
      _touchOverlayCoordinator.hideMagnifier();
    }
    if (_selectionDragActive) {
      _selectionDragActive = false;
      widget.inputSession.resumeDeltas();
    }
    if (mounted) setState(() {});
  }

  /// Registers current mounted hit-test geometry for [blockId].
  void registerSelectionHost(
    String blockId, {
    required Object owner,
    required Rect? Function() globalRect,
    required HomericDocumentSelectionHitTest hitTest,
    required BlockTextRange? Function(Offset globalPoint) wordRangeAt,
    required List<Rect>? Function(BlockTextRange range) globalRangeRects,
    required HomericActiveCaretGeometry? Function() activeCaretGeometry,
    required MagnifierInfo? Function(Offset globalPoint) magnifierInfo,
    required ({
      Rect globalRect,
      int layoutGeneration,
      LayerLink layerLink,
      TextDirection textDirection,
    })?
        Function(
      HomericSelectionEndpoint endpoint,
      int blockOffset,
      HomericCaretAffinity affinity,
    ) selectionEndpointGeometry,
    LayerLink? blockLayerLink,
    HomericEditableBlockGeometry? Function()? blockGeometry,
  }) {
    final ownerChanged = !identical(_selectionHosts[blockId]?.owner, owner);
    _selectionHosts[blockId] = _MountedSelectionHost(
      owner: owner,
      globalRect: globalRect,
      hitTest: hitTest,
      wordRangeAt: wordRangeAt,
      globalRangeRects: globalRangeRects,
      activeCaretGeometry: activeCaretGeometry,
      magnifierInfo: magnifierInfo,
      selectionEndpointGeometry: selectionEndpointGeometry,
      blockLayerLink: blockLayerLink,
      blockGeometry: blockGeometry,
    );
    if (ownerChanged) mountedGeometryChanged();
    if (_touchSelectionRequested) _scheduleTouchSelectionSync();
  }

  /// Removes a selection host only when [owner] still owns it.
  void unregisterSelectionHost(String blockId, Object owner) {
    if (identical(_selectionHosts[blockId]?.owner, owner)) {
      _selectionHosts.remove(blockId);
      mountedGeometryChanged();
      final stationaryHostRecycled = blockId == _touchStationaryBlockId &&
          identical(owner, _touchStationaryHostOwner);
      if (stationaryHostRecycled) {
        _touchStationaryHostOwner = null;
        _touchStationaryLayoutGeneration = null;
      }
      if (_touchSelectionRequested &&
          !(stationaryHostRecycled &&
              identical(_selectionDragOwner, _touchHandleDragOwner))) {
        _scheduleTouchSelectionSync();
      }
    }
  }

  /// Revokes a handle drag only when its stationary geometry changes.
  @internal

  ///
  /// [sameShape] says the host laid out again and placed everything where it
  /// was, as a host rebuilding around a drag does: the handle keeps going.
  void selectionHostLayoutChanged(
    String blockId, {
    required Object owner,
    required int layoutGeneration,
    bool sameShape = false,
  }) {
    if (!identical(_selectionDragOwner, _touchHandleDragOwner) ||
        blockId != _touchStationaryBlockId) {
      return;
    }
    if (_touchStationaryHostOwner == null) return;
    if (identical(owner, _touchStationaryHostOwner) &&
        layoutGeneration == _touchStationaryLayoutGeneration) {
      return;
    }
    if (identical(owner, _touchStationaryHostOwner) && sameShape) {
      _touchStationaryLayoutGeneration = layoutGeneration;
      return;
    }
    cancelTransientTouchInput();
  }

  /// Retargets once to the final selection head and resumes platform input.
  bool endSelectionDrag() {
    if (!_selectionDragActive) return false;
    _selectionDragActive = false;
    final retargeted = _retargetActiveHost();
    widget.inputSession.resumeDeltas();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() {});
    });
    return retargeted;
  }

  /// Registers the current mounted command capability for [blockId].
  void registerCommandHost(
    String blockId,
    HomericTextInputCommandDelegate delegate,
  ) {
    _commandHosts[blockId] = delegate;
  }

  /// Removes [delegate] only when it is still the current host capability.
  void unregisterCommandHost(
    String blockId,
    HomericTextInputCommandDelegate delegate,
  ) {
    if (identical(_commandHosts[blockId], delegate)) {
      _commandHosts.remove(blockId);
    }
  }

  /// Opens the selection's menu on the paragraph the selection's head is
  /// in, the only paragraph that owns it: on a Mac the right-click menu
  /// (format bar and rows), on a touch screen the edit menu. For a host
  /// whose own layer sits over the selected words and takes their clicks
  /// (a handle that drags them out), so a right-click there still finds
  /// the menu. Returns whether a paragraph was there to open it.
  bool showSelectionMenu() {
    final id = widget.controller.activeBlockId;
    final host = id == null ? null : _commandHosts[id];
    if (host == null) return false;
    host.showToolbar();
    return true;
  }

  /// Attaches platform input through the document-owned host capability.
  bool attachCommandHost(
    String blockId,
    HomericTextInputCommandDelegate delegate,
  ) {
    registerCommandHost(blockId, delegate);
    if (widget.controller.isReadOnly) return false;
    return widget.inputSession.attach(
      blockId: blockId,
      commandDelegate: delegate,
    );
  }

  /// Whether [blockId] can move through any reorder surface right now.
  bool canReorderBlock(String blockId) {
    final document = widget.controller.document;
    if (widget.controller.isReadOnly ||
        document.indexOfBlockId(blockId) == null ||
        widget.controller.composing != null) {
      return false;
    }
    final selection = widget.controller.selection;
    if (selection == null) return false;
    final anchor = document.resolve(selection.anchor);
    final head = document.resolve(selection.head);
    return anchor is InlinePosition &&
        head is InlinePosition &&
        anchor.blockIndex == head.blockIndex;
  }

  /// Whether any mounted paragraph currently owns the editing focus.
  bool get hasEditingFocus =>
      _mountedFocusNodes.values.any((focusNode) => focusNode.hasFocus);

  /// Ends the current platform epoch and removes focus from every mounted row.
  void blurEditingFocus() {
    cancelPointerSelectionDrag();
    hideTouchSelectionChrome();
    widget.inputSession.blur();
    for (final focusNode in _mountedFocusNodes.values) {
      focusNode.unfocus();
    }
  }

  /// Stable id of the mounted paragraph that currently owns focus.
  String? get focusedBlockId {
    for (final entry in _mountedFocusNodes.entries) {
      if (entry.value.hasFocus) return entry.key;
    }
    return null;
  }

  /// Current generation-stamped active caret, or `null` while unavailable.
  HomericActiveCaretGeometry? get activeCaretGeometry {
    final blockId = widget.controller.activeBlockId;
    return blockId == null
        ? null
        : _selectionHosts[blockId]?.activeCaretGeometry();
  }

  /// Keep a visible editing caret in view across a host resize.
  ///
  /// Call before layout, while the previous viewport is still available.
  /// An offscreen caret belongs to a reader who scrolled away. Typewriter
  /// mode already maintains its own anchor.
  void preserveVisibleCaret() {
    if (widget.typewriterFocus ||
        !hasEditingFocus ||
        !widget.inputSession.isAttached ||
        widget.controller.selection?.isCollapsed != true ||
        !_scrollController.hasClients ||
        _scrollController.position.isScrollingNotifier.value) {
      return;
    }
    final rect = activeCaretGeometry?.globalRect;
    final view = context.findRenderObject();
    if (rect == null ||
        !rect.isFinite ||
        view is! RenderBox ||
        !view.attached ||
        !view.hasSize ||
        !(Offset.zero & view.size).contains(view.globalToLocal(rect.center))) {
      return;
    }

    // Rows report new heights after layout. A correction above the top
    // row can scroll again on the following frame. Let it finish before
    // revealing the line, without chasing a continuously changing layout.
    final generation = ++_typewriterFocusGeneration;
    void settle(int frame) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted ||
            generation != _typewriterFocusGeneration ||
            !hasEditingFocus ||
            !widget.inputSession.isAttached ||
            _writerScrolled ||
            !_scrollController.hasClients ||
            _scrollController.position.isScrollingNotifier.value) {
          return;
        }
        if (frame == 0 || (_anchorCorrectionScheduled && frame < 3)) {
          settle(frame + 1);
          return;
        }
        _applyTypewriterFocus();
      });
      WidgetsBinding.instance.ensureVisualUpdate();
    }

    settle(0);
  }

  /// Current platform touch-selection policy for this document.
  HomericResolvedTouchSelectionConfiguration?
      get resolvedTouchSelectionConfiguration =>
          widget.touchSelectionConfiguration.resolve(defaultTargetPlatform);

  /// Returns current geometry for one normalized selection endpoint.
  HomericSelectionEndpointGeometry? selectionEndpointGeometry(
    HomericSelectionEndpoint endpoint,
  ) {
    final selection = widget.controller.selection;
    if (selection == null) return null;
    final globalPosition = endpoint == HomericSelectionEndpoint.start
        ? selection.start
        : selection.end;
    final resolved = widget.controller.document.resolve(globalPosition);
    if (resolved is! InlinePosition) return null;
    final host = _selectionHosts[resolved.block.id];
    if (host == null) return null;
    final affinity = globalPosition == selection.head
        ? selection.affinity
        : endpoint == HomericSelectionEndpoint.start
            ? HomericCaretAffinity.downstream
            : HomericCaretAffinity.upstream;
    final raw = host.selectionEndpointGeometry(
      endpoint,
      resolved.offset,
      affinity,
    );
    if (raw == null) return null;
    final documentRevision = widget.controller.documentRevision;
    final owner = host.owner;
    bool isCurrent() {
      if (widget.controller.documentRevision != documentRevision) return false;
      final currentHost = _selectionHosts[resolved.block.id];
      if (currentHost == null || !identical(currentHost.owner, owner)) {
        return false;
      }
      final current = currentHost.selectionEndpointGeometry(
        endpoint,
        resolved.offset,
        affinity,
      );
      return current != null &&
          current.layoutGeneration == raw.layoutGeneration &&
          identical(current.layerLink, raw.layerLink);
    }

    return HomericSelectionEndpointGeometry._(
      endpoint: endpoint,
      blockId: resolved.block.id,
      blockOffset: resolved.offset,
      globalPosition: globalPosition,
      affinity: affinity,
      documentRevision: documentRevision,
      layoutGeneration: raw.layoutGeneration,
      textDirection: raw.textDirection,
      globalRect: raw.globalRect,
      layerLink: raw.layerLink,
      isCurrent: isCurrent,
    );
  }

  /// Whether document-owned touch handles are currently mounted.
  bool get touchSelectionChromeVisible => _touchOverlayCoordinator.visible;

  /// Whether the current start handle is visible in the document viewport.
  @visibleForTesting
  bool get debugTouchStartHandleVisible =>
      _touchOverlayCoordinator.startHandleVisible;

  /// Whether the current end handle is visible in the document viewport.
  @visibleForTesting
  bool get debugTouchEndHandleVisible =>
      _touchOverlayCoordinator.endHandleVisible;

  /// Whether the adaptive touch magnifier currently has an overlay entry.
  @visibleForTesting
  bool get debugTouchMagnifierVisible =>
      _touchOverlayCoordinator.magnifierVisible;

  /// Logical endpoint currently owned by a touch-handle drag.
  @visibleForTesting
  HomericSelectionEndpoint? get debugTouchMovingEndpoint =>
      _touchMovingEndpoint;

  /// Stable document-owned attachment for one logical selection endpoint.
  ///
  /// During a drag the logical start/end may swap, but the physical handle
  /// being dragged must retain its layer link across rows and at the exact
  /// collapsed crossing point.
  @internal
  LayerLink touchSelectionLayerLink(HomericSelectionEndpoint endpoint) {
    final selection = widget.controller.selection;
    final physicalEndpoint = selection == null
        ? endpoint
        : homericPhysicalSelectionEndpoint(
            endpoint: endpoint,
            selectionStart: selection.start,
            selectionEnd: selection.end,
            selectionHead: selection.head,
            movingEndpoint: _touchMovingEndpoint,
          );
    return physicalEndpoint == HomericSelectionEndpoint.start
        ? _touchStartHandleLayerLink
        : _touchEndHandleLayerLink;
  }

  /// Shows touch handles for the current canonical selection after layout.
  void showTouchSelectionChrome() {
    if (resolvedTouchSelectionConfiguration == null ||
        widget.controller.selection == null) {
      hideTouchSelectionChrome();
      return;
    }
    _touchSelectionRequested = true;
    _scheduleTouchSelectionSync();
  }

  /// Whether a still-focused recycled row may forward one structural key.
  ///
  /// A paragraph break advances the canonical active block synchronously,
  /// before the fresh row can mount and take focus. Hardware can deliver a
  /// second Return during that gap; the document remains the command owner and
  /// accepts it unless another transient document gesture or mutation gate is
  /// active.
  @internal
  bool get acceptsPendingRowStructuralKey =>
      mounted &&
      !_selectionDragActive &&
      !widget.controller.isReadOnly &&
      widget.controller.composing == null &&
      widget.controller.activeBlockId != null;

  /// Hides every document-owned touch overlay without changing selection.
  void hideTouchSelectionChrome() {
    _touchSelectionRequested = false;
    _touchSelectionSyncScheduled = false;
    if (identical(_selectionDragOwner, _touchHandleDragOwner)) {
      _cancelPointerSelectionDragWithoutRetarget();
    }
    _disposeTouchSelectionOverlay();
  }

  /// Revokes touch state owned by [owner] or by the document handle overlay.
  ///
  /// Platform connection closure must not retarget input while it is already
  /// being torn down, so this cancellation never calls [endSelectionDrag].
  @internal
  void cancelTransientTouchInput({Object? owner}) {
    final dragOwner = _selectionDragOwner;
    if (owner == null ||
        identical(dragOwner, owner) ||
        identical(dragOwner, _touchHandleDragOwner)) {
      _cancelPointerSelectionDragWithoutRetarget();
    }
    hideTouchSelectionChrome();
  }

  void _scheduleTouchSelectionSync() {
    if (_touchSelectionSyncScheduled) return;
    _touchSelectionSyncScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _touchSelectionSyncScheduled = false;
      if (mounted && _touchSelectionRequested) _syncTouchSelectionOverlay();
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  void _syncTouchSelectionOverlay() {
    final configuration = resolvedTouchSelectionConfiguration;
    final selection = widget.controller.selection;
    if (configuration == null || selection == null) {
      hideTouchSelectionChrome();
      return;
    }
    final rawStart = selectionEndpointGeometry(HomericSelectionEndpoint.start);
    final rawEnd = selectionEndpointGeometry(HomericSelectionEndpoint.end);
    var start =
        rawStart != null && _touchEndpointIsVisible(rawStart) ? rawStart : null;
    var end = rawEnd != null && _touchEndpointIsVisible(rawEnd) ? rawEnd : null;
    if (homericPhysicalSelectionEndpoint(
          endpoint: HomericSelectionEndpoint.start,
          selectionStart: selection.start,
          selectionEnd: selection.end,
          selectionHead: selection.head,
          movingEndpoint: _touchMovingEndpoint,
        ) ==
        HomericSelectionEndpoint.end) {
      final previousStart = start;
      start = end;
      end = previousStart;
    }
    if (start == null && end == null) {
      _disposeTouchSelectionOverlay();
      return;
    }
    _touchOverlayCoordinator.sync(
      context: context,
      debugRequiredFor: widget,
      controls: configuration.selectionControls,
      magnifierConfiguration: configuration.magnifierConfiguration,
      toolbarLayerLink: _touchToolbarLayerLink,
      collapsed: selection.isCollapsed && _touchMovingEndpoint == null,
      start: _touchOverlayEndpoint(start),
      end: _touchOverlayEndpoint(end),
      onSelectionHandleTapped: _showTouchToolbar,
      onStartHandleDragStart: (details) => _beginTouchHandleDrag(
        HomericSelectionEndpoint.start,
        details.globalPosition,
      ),
      onStartHandleDragUpdate: (details) =>
          _updateTouchHandleDrag(details.globalPosition),
      onStartHandleDragEnd: (_) => _endTouchHandleDrag(),
      onEndHandleDragStart: (details) => _beginTouchHandleDrag(
        HomericSelectionEndpoint.end,
        details.globalPosition,
      ),
      onEndHandleDragUpdate: (details) =>
          _updateTouchHandleDrag(details.globalPosition),
      onEndHandleDragEnd: (_) => _endTouchHandleDrag(),
    );
  }

  void _beginTouchHandleDrag(
    HomericSelectionEndpoint endpoint,
    Offset globalPosition,
  ) {
    final selection = widget.controller.selection;
    if (selection == null || widget.controller.composing != null) {
      _endTouchHandleDrag();
      return;
    }
    final stationaryEndpoint = endpoint == HomericSelectionEndpoint.start
        ? HomericSelectionEndpoint.end
        : HomericSelectionEndpoint.start;
    final stationary = stationaryEndpoint == HomericSelectionEndpoint.start
        ? selection.start
        : selection.end;
    final resolved = widget.controller.document.resolve(stationary);
    if (resolved is! InlinePosition) {
      _touchOverlayCoordinator.hideMagnifier();
      return;
    }
    final stationaryGeometry = selectionEndpointGeometry(stationaryEndpoint);
    final stationaryOwner = stationaryGeometry == null
        ? null
        : _selectionHosts[stationaryGeometry.blockId]?.owner;
    beginPointerSelectionDrag(stationary, owner: _touchHandleDragOwner);
    _touchMovingEndpoint = endpoint;
    _touchStationaryBlockId = resolved.block.id;
    _touchStationaryHostOwner = stationaryOwner;
    _touchStationaryLayoutGeneration = stationaryGeometry?.layoutGeneration;
    final moving = selectionEndpointGeometry(endpoint)?.globalRect;
    final render = context.findRenderObject();
    // Endpoint rects carry a global top-left and a local size; a zoomed host
    // draws the line taller by its scale.
    final scale = render is RenderBox && render.attached
        ? render.localToGlobal(const Offset(0, 1)).dy -
            render.localToGlobal(Offset.zero).dy
        : 1.0;
    _touchHandleGrabDy = moving == null
        ? 0
        : moving.top + moving.height * scale / 2 - globalPosition.dy;
    _updateTouchMagnifier(globalPosition.translate(0, _touchHandleGrabDy));
  }

  void _updateTouchHandleDrag(Offset globalPosition) {
    if (_touchMovingEndpoint == null ||
        !identical(_selectionDragOwner, _touchHandleDragOwner)) {
      return;
    }
    final point = globalPosition.translate(0, _touchHandleGrabDy);
    updatePointerSelectionDrag(
      point,
      owner: _touchHandleDragOwner,
      autoscrollPoint: globalPosition,
    );
    _updateTouchMagnifier(point);
  }

  void _endTouchHandleDrag() {
    final wasHandleDrag = _selectionDragActive &&
        identical(_selectionDragOwner, _touchHandleDragOwner);
    endPointerSelectionDrag(owner: _touchHandleDragOwner);
    // As in Notes, letting go of a handle brings the edit menu back.
    if (wasHandleDrag) _showTouchToolbar();
  }

  void _clearTouchStationaryWitness() {
    _touchStationaryBlockId = null;
    _touchStationaryHostOwner = null;
    _touchStationaryLayoutGeneration = null;
  }

  /// Updates the document-owned magnifier from a current touch gesture.
  bool updateTouchSelectionMagnifier(
    Offset globalPosition, {
    Object? owner,
  }) {
    if (owner != null && !identical(owner, _selectionDragOwner)) return false;
    _updateTouchMagnifier(globalPosition);
    return true;
  }

  /// Hides the document-owned magnifier without changing logical selection.
  void hideTouchSelectionMagnifier() {
    _touchOverlayCoordinator.hideMagnifier();
  }

  void _updateTouchMagnifier(Offset globalPosition) {
    final info = _magnifierInfoAt(globalPosition);
    if (info == null) {
      _touchOverlayCoordinator.hideMagnifier();
      return;
    }
    _touchOverlayCoordinator.showOrUpdateMagnifier(info);
  }

  MagnifierInfo? _magnifierInfoAt(Offset globalPosition) {
    final candidates = <({Rect rect, _MountedSelectionHost host})>[];
    for (final host in _selectionHosts.values) {
      final rect = host.globalRect();
      if (rect != null) candidates.add((rect: rect, host: host));
    }
    if (candidates.isEmpty) return null;
    candidates.sort((a, b) => a.rect.top.compareTo(b.rect.top));
    var target = candidates.first;
    for (final candidate in candidates) {
      if (candidate.rect.contains(globalPosition)) {
        target = candidate;
        break;
      }
      if (globalPosition.dy >= candidate.rect.top) target = candidate;
    }
    final clamped = Offset(
      globalPosition.dx.clamp(target.rect.left, target.rect.right),
      globalPosition.dy.clamp(target.rect.top, target.rect.bottom),
    );
    return target.host.magnifierInfo(clamped);
  }

  HomericSelectionOverlayEndpoint? _touchOverlayEndpoint(
    HomericSelectionEndpointGeometry? endpoint,
  ) {
    final rect = endpoint?.globalRect;
    final link = endpoint?.layerLink;
    if (endpoint == null || rect == null || link == null) return null;
    return HomericSelectionOverlayEndpoint(
      globalRect: rect,
      layerLink: link,
      textDirection: endpoint.textDirection,
    );
  }

  bool _touchEndpointIsVisible(HomericSelectionEndpointGeometry endpoint) {
    final endpointRect = endpoint.globalRect;
    final render = context.findRenderObject();
    if (endpointRect == null ||
        render is! RenderBox ||
        !render.attached ||
        !render.hasSize) {
      return false;
    }
    final viewportRect = render.localToGlobal(Offset.zero) & render.size;
    return viewportRect.overlaps(endpointRect) ||
        viewportRect.contains(endpointRect.center);
  }

  void _showTouchToolbar() {
    final activeBlockId = widget.controller.activeBlockId;
    if (activeBlockId == null) return;
    _commandHosts[activeBlockId]?.showToolbar();
  }

  void _disposeTouchSelectionOverlay() {
    _touchOverlayCoordinator.hide();
  }

  /// Current mounted selection rectangles in global coordinates.
  ///
  /// Returns an empty list while any selected mounted fragment has stale
  /// layout geometry. Recycled off-screen blocks do not contribute until they
  /// are mounted; callers must treat this as an ephemeral viewport capability,
  /// not a complete document measurement.
  List<Rect> get globalSelectionRects {
    final selection = widget.controller.selection;
    if (selection == null || selection.isCollapsed) return const <Rect>[];
    final rects = <Rect>[];
    final mounted = <({int index, String blockId})>[];
    for (final blockId in _selectionHosts.keys) {
      final index = widget.controller.document.indexOfBlockId(blockId);
      if (index != null) mounted.add((index: index, blockId: blockId));
    }
    mounted.sort((left, right) => left.index.compareTo(right.index));
    for (final entry in mounted) {
      final host = _selectionHosts[entry.blockId]!;
      final fragment = selectionFragmentForBlock(entry.blockId);
      if (fragment == null || fragment.isCollapsed) continue;
      final current = host.globalRangeRects(
        BlockTextRange(fragment.start, fragment.end),
      );
      if (current == null) return const <Rect>[];
      rects.addAll(current);
    }
    return List<Rect>.unmodifiable(rects);
  }

  /// Whether both directional endpoints resolve inside one block.
  bool get selectionIsBlockLocal {
    final selection = widget.controller.selection;
    if (selection == null) return false;
    final document = widget.controller.document;
    final anchor = document.resolve(selection.anchor);
    final head = document.resolve(selection.head);
    return anchor is InlinePosition &&
        head is InlinePosition &&
        anchor.blockIndex == head.blockIndex;
  }

  /// Returns this row's directional intersection with the global selection.
  BlockTextSelection? selectionFragmentForBlock(String blockId) {
    final selection = widget.controller.selection;
    final document = widget.controller.document;
    final index = document.indexOfBlockId(blockId);
    if (selection == null || index == null) return null;
    final block = document.blocks[index];
    final contentStart = document.positionAt(index, 0);
    final contentEnd = document.positionAt(index, block.contentLength);
    if (selection.isCollapsed) {
      final head = document.resolve(selection.head);
      if (head is! InlinePosition || head.block.id != blockId) return null;
      return BlockTextSelection.collapsed(
        head.offset,
        affinity: selection.affinity,
      );
    }
    if (selection.end < contentStart || selection.start > contentEnd) {
      return null;
    }
    final localStart =
        (selection.start - contentStart).clamp(0, block.contentLength);
    final localEnd =
        (selection.end - contentStart).clamp(0, block.contentLength);
    if (localStart == localEnd &&
        !isBlockFullySelected(blockId) &&
        block.contentLength != 0) {
      final head = document.resolve(selection.head);
      if (head is! InlinePosition || head.block.id != blockId) return null;
      return BlockTextSelection.collapsed(
        head.offset,
        affinity: selection.affinity,
      );
    }
    return selection.anchor <= selection.head
        ? BlockTextSelection(
            anchor: localStart,
            head: localEnd,
            affinity: selection.affinity,
          )
        : BlockTextSelection(
            anchor: localEnd,
            head: localStart,
            affinity: selection.affinity,
          );
  }

  /// Whether the global range contains the complete structural block span.
  bool isBlockFullySelected(String blockId) {
    final selection = widget.controller.selection;
    final document = widget.controller.document;
    final index = document.indexOfBlockId(blockId);
    return selection != null &&
        !selection.isCollapsed &&
        index != null &&
        selection.start <= document.positionBeforeBlock(index) &&
        selection.end >= document.positionAfterBlock(index);
  }

  /// Moves or extends a cross-block selection from its logical head.
  bool moveDocumentSelection(
    CaretMovementDirection direction, {
    required bool extend,
  }) {
    final selection = widget.controller.selection;
    if (selection == null) return false;
    if (!extend && !selection.isCollapsed) {
      final target = direction == CaretMovementDirection.left ||
              direction == CaretMovementDirection.up
          ? selection.start
          : selection.end;
      return _setDocumentSelection(
        target,
        target,
        affinity: direction == CaretMovementDirection.left ||
                direction == CaretMovementDirection.up
            ? HomericCaretAffinity.upstream
            : HomericCaretAffinity.downstream,
        resetPreferredX: true,
      );
    }
    final head = widget.controller.document.resolve(selection.head);
    if (head is! InlinePosition) return false;
    return moveAcrossBlockBoundary(
      head.block.id,
      direction,
      extend: extend,
    );
  }

  /// Crosses from [blockId] to the adjacent block in [direction].
  bool moveAcrossBlockBoundary(
    String blockId,
    CaretMovementDirection direction, {
    required bool extend,
    double? preferredX,
  }) {
    final document = widget.controller.document;
    final sourceIndex = document.indexOfBlockId(blockId);
    final selection = widget.controller.selection;
    if (sourceIndex == null || selection == null) return false;
    final backward = direction == CaretMovementDirection.left ||
        direction == CaretMovementDirection.up;
    var targetIndex = sourceIndex + (backward ? -1 : 1);
    // Folded blocks are out of sight: the caret steps over them.
    while (targetIndex >= 0 &&
        targetIndex < document.blockCount &&
        isBlockHidden(document.blocks[targetIndex].id)) {
      targetIndex += backward ? -1 : 1;
    }
    if (targetIndex < 0 || targetIndex >= document.blockCount) return false;
    final targetBlock = document.blocks[targetIndex];
    var targetOffset = backward ? targetBlock.contentLength : 0;
    var affinity = backward
        ? HomericCaretAffinity.upstream
        : HomericCaretAffinity.downstream;
    final vertical = direction == CaretMovementDirection.up ||
        direction == CaretMovementDirection.down;
    var column = preferredX ?? widget.controller.preferredX;
    // Use the first/last visible line of a mounted neighbor. Keep the
    // desired column through short and empty blocks, even across indents.
    // An unmounted or non-text neighbor still has its canonical edge.
    if (vertical && column != null) {
      final from = _selectionHosts[blockId];
      final to = _selectionHosts[targetBlock.id];
      final origin = from?.globalRect();
      final dest = to?.globalRect();
      final sourceWidth = from?.blockGeometry?.call()?.blockRect?.width;
      final geometry = to?.blockGeometry?.call();
      final targetWidth = geometry?.blockRect?.width;
      final edge = geometry?.caretRect(targetOffset, affinity: affinity);
      if (origin != null &&
          dest != null &&
          edge != null &&
          sourceWidth != null &&
          sourceWidth > 0 &&
          targetWidth != null &&
          dest.width > 0) {
        final globalX = origin.left + column * origin.width / sourceWidth;
        column = (globalX - dest.left) * targetWidth / dest.width;
        final hit = geometry?.positionForPoint(Offset(column, edge.center.dy));
        if (hit != null) {
          targetOffset = hit.offset;
          affinity = hit.affinity;
        }
      }
    }
    final target = document.positionAt(targetIndex, targetOffset);
    return _setDocumentSelection(
      extend ? selection.anchor : target,
      target,
      affinity: affinity,
      preferredX: vertical ? column : null,
      resetPreferredX: !vertical,
    );
  }

  /// Moves only the global head to [offset] inside [blockId].
  bool setSelectionHead(
    String blockId,
    int offset, {
    required HomericCaretAffinity affinity,
    double? preferredX,
    bool resetPreferredX = false,
  }) {
    final selection = widget.controller.selection;
    final index = widget.controller.document.indexOfBlockId(blockId);
    if (selection == null || index == null) return false;
    return _setDocumentSelection(
      selection.anchor,
      widget.controller.document.positionAt(index, offset),
      affinity: affinity,
      preferredX: preferredX,
      resetPreferredX: resetPreferredX,
    );
  }

  /// Moves or extends to the canonical start/end of the whole document.
  bool moveToDocumentBoundary({
    required bool forward,
    required bool extend,
  }) {
    final selection = widget.controller.selection;
    if (selection == null) return false;
    final document = widget.controller.document;
    if (document.isEmpty) return false;
    final lastIndex = document.blockCount - 1;
    final target = forward
        ? document.positionAt(
            lastIndex,
            document.blocks[lastIndex].contentLength,
          )
        : document.positionAt(0, 0);
    return _setDocumentSelection(
      extend ? selection.anchor : target,
      target,
      affinity: forward
          ? HomericCaretAffinity.downstream
          : HomericCaretAffinity.upstream,
      resetPreferredX: true,
    );
  }

  /// Selects from the first block's start through the last block's end.
  bool selectAll() {
    final document = widget.controller.document;
    if (document.isEmpty) return false;
    return _setDocumentSelection(
      document.positionAt(0, 0),
      document.positionAt(
        document.blockCount - 1,
        document.blocks.last.contentLength,
      ),
      affinity: HomericCaretAffinity.downstream,
      resetPreferredX: true,
    );
  }

  bool _setDocumentSelection(
    int anchor,
    int head, {
    required HomericCaretAffinity affinity,
    double? preferredX,
    bool resetPreferredX = false,
  }) {
    final changed = widget.controller.setSelection(
      HomericSelection(anchor: anchor, head: head, affinity: affinity),
      navigation: true,
      preferredX: preferredX,
      resetPreferredX: resetPreferredX,
    );
    if (!changed) return false;
    final resolved = widget.controller.document.resolve(head);
    if (resolved is InlinePosition) _focusBlock(resolved.block.id);
    return true;
  }

  void _focusBlock(String blockId) {
    unawaited(settleFocusOnBlock(blockId));
  }

  /// Scrolls and settles focus on [blockId] without replacing editor state.
  Future<HomericFocusSettlementResult> settleFocusOnBlock(
    String blockId,
  ) async {
    if (widget.controller.document.indexOfBlockId(blockId) == null) {
      return HomericFocusSettlementResult.missing;
    }
    final generation = ++_focusRequestGeneration;
    // A folded row has no paragraph to take focus; the host unfolds first.
    if (isBlockHidden(blockId)) return HomericFocusSettlementResult.notReached;
    final mountedFocus = _mountedFocusNodes[blockId];
    if (mountedFocus != null) {
      mountedFocus.requestFocus();
      return HomericFocusSettlementResult.focused;
    }
    final result = await scrollToBlock(blockId);
    if (!mounted ||
        generation != _focusRequestGeneration ||
        widget.controller.document.indexOfBlockId(blockId) == null) {
      return HomericFocusSettlementResult.stale;
    }
    if (result != HomericScrollToBlockResult.reached) {
      return switch (result) {
        HomericScrollToBlockResult.missing =>
          HomericFocusSettlementResult.missing,
        HomericScrollToBlockResult.stale => HomericFocusSettlementResult.stale,
        _ => HomericFocusSettlementResult.notReached,
      };
    }
    final focusNode = _mountedFocusNodes[blockId];
    if (focusNode == null || isBlockHidden(blockId)) {
      return HomericFocusSettlementResult.notReached;
    }
    focusNode.requestFocus();
    return HomericFocusSettlementResult.focused;
  }

  /// Moves the active selection block by [delta] through the shared command.
  ///
  /// A selection over several lines moves every line it touches, as one
  /// run (see [moveSelectedBlocksBy]).
  bool moveActiveBlock(int delta) {
    final run = selectedBlockRun();
    // One line can be all that's left of a selection that crosses into
    // the next line's very start: it still moves as a run, since a single
    // line's move needs the selection inside that line.
    final selection = widget.controller.selection;
    final document = widget.controller.document;
    final anchor =
        selection == null ? null : document.resolve(selection.anchor);
    final head = selection == null ? null : document.resolve(selection.head);
    final crossesBlocks = anchor is InlinePosition &&
        head is InlinePosition &&
        anchor.blockIndex != head.blockIndex;
    if (run != null && (run.length > 1 || crossesBlocks)) {
      return moveSelectedBlocksBy(delta);
    }
    final blockId = widget.controller.activeBlockId;
    return blockId != null && moveBlockBy(blockId, delta);
  }

  /// The ids of the lines the selection touches, in document order; null
  /// without an inline selection. A selection that ends at the very start
  /// of a line (a triple-click, or a drag down to the next line's edge)
  /// leaves that line out.
  List<String>? selectedBlockRun() {
    final document = widget.controller.document;
    final selection = widget.controller.selection;
    if (selection == null) return null;
    final start = document.resolve(selection.start);
    final end = document.resolve(selection.end);
    if (start is! InlinePosition || end is! InlinePosition) return null;
    var last = end.blockIndex;
    if (last > start.blockIndex && end.offset == 0) last--;
    return <String>[
      for (var i = start.blockIndex; i <= last; i++) document.blocks[i].id,
    ];
  }

  static HomericSelection _selectionWithinRun(
    Document document,
    HomericSelection selection, {
    required int lastIndex,
  }) {
    final end = document.resolve(selection.end);
    if (end is! InlinePosition || end.blockIndex <= lastIndex) {
      return selection;
    }
    final runEnd = document.positionAt(
      lastIndex,
      document.blocks[lastIndex].contentLength,
    );
    return selection.isForward
        ? selection.copyWith(head: runEnd)
        : selection.copyWith(anchor: runEnd);
  }

  /// Moves every line the selection touches up ([delta] < 0) or down one
  /// step, as one undoable change that keeps the selection on the same
  /// words. Without a host [HomericEditableDocument.onMoveBlock], or when it
  /// leaves the move to Homeric, the run steps past one neighbouring line.
  bool moveSelectedBlocksBy(int delta) {
    final controller = widget.controller;
    final run = selectedBlockRun();
    if (run == null ||
        run.isEmpty ||
        delta == 0 ||
        controller.isReadOnly ||
        controller.composing != null) {
      return false;
    }
    final document = controller.document;
    final from = document.indexOfBlockId(run.first)!;
    final last = document.indexOfBlockId(run.last)!;
    final by = delta.sign;
    final neighbour = by < 0 ? from - 1 : last + 1;
    if (neighbour < 0 || neighbour >= document.blockCount) return false;
    final documentRevision = controller.documentRevision;
    final stateRevision = controller.stateRevision;
    final anchor = _captureViewportAnchor(run.first);
    // A selection ending at the very start of the line after the run ends
    // on that line, which stays: end it at the run's last letter instead,
    // so it travels with the run and never takes in the lines it passes.
    final selection =
        _selectionWithinRun(document, controller.selection!, lastIndex: last);
    bool isCurrent() =>
        mounted &&
        controller.stateRevision == stateRevision &&
        controller.documentRevision == documentRevision;
    Transaction plainStep() => Transaction(document)
      ..moveBlock(document.blocks[neighbour].id, by < 0 ? last : from);
    final handler = widget.onMoveBlock;
    var moved = false;
    void applyPlain() {
      final tx = plainStep();
      moved = controller.applyPreparedCommand(HomericPreparedCommand(
        stages: <Transaction>[tx],
        selection: HomericBlockMoveContext.runSelectionAfter(
          tx,
          selection,
          run,
        ),
      ));
    }

    if (handler == null) {
      applyPlain();
    } else {
      final result = handler(HomericBlockMoveContext._(
        document: document,
        selection: selection,
        composing: controller.composing,
        stateRevision: stateRevision,
        documentRevision: documentRevision,
        blockId: run.first,
        blockIds: List<String>.unmodifiable(run),
        targetIndex: from + by,
        isStep: true,
        isCurrent: isCurrent,
      ));
      if (controller.stateRevision != stateRevision) {
        throw StateError(
          'A Homeric block move handler must return before editor state '
          'changes.',
        );
      }
      if (!isCurrent()) return false;
      switch (result) {
        case HomericDocumentCommandIgnored():
          applyPlain();
        case HomericDocumentCommandPrepared(:final command):
          moved = controller.applyPreparedCommand(command);
        case HomericDocumentCommandHandled():
          moved = false;
        case HomericDocumentCommandRejected(
            :final reason,
            :final announcement,
          ):
          widget.onMoveRejected?.call(HomericBlockMoveRejection(
            reason: reason,
            announcement: announcement,
            blockId: run.first,
            documentRevision: documentRevision,
          ));
          // Flutter 3.24 does not yet expose the multi-view announcement API.
          // ignore: deprecated_member_use
          SemanticsService.announce(announcement, Directionality.of(context));
      }
    }
    if (!moved) return false;
    _restoreViewportAnchor(anchor);
    final activeBlockId = controller.activeBlockId;
    if (activeBlockId != null) _scheduleActiveHostSettlement(activeBlockId);
    // Flutter 3.24 does not yet expose the multi-view announcement API.
    // ignore: deprecated_member_use
    SemanticsService.announce(
      run.length == 1
          ? 'Moved block ${by < 0 ? 'up' : 'down'}'
          : 'Moved ${run.length} blocks ${by < 0 ? 'up' : 'down'}',
      Directionality.of(context),
    );
    return true;
  }

  /// Moves [blockId] by [delta] through one stale-safe controller request.
  bool moveBlockBy(String blockId, int delta) {
    if (!canReorderBlock(blockId) || delta == 0) return false;
    final document = widget.controller.document;
    final sourceIndex = document.indexOfBlockId(blockId);
    if (sourceIndex == null) return false;
    final targetIndex = delta.abs() == 1
        ? _visibleStep(sourceIndex, delta)
        : sourceIndex + delta;
    if (targetIndex == null ||
        targetIndex < 0 ||
        targetIndex >= document.blockCount) {
      return false;
    }
    return _moveBlock(
      _captureMoveWitness(sourceIndex),
      targetIndex,
      isStep: true,
    );
  }

  /// Where a one-place step from [index] lands, past folded rows as the
  /// writer sees them; null at the edge.
  int? _visibleStep(int index, int delta) {
    final document = widget.controller.document;
    var target = index + delta;
    while (target >= 0 &&
        target < document.blockCount &&
        isBlockHidden(document.blocks[target].id)) {
      target += delta;
    }
    return target < 0 || target >= document.blockCount ? null : target;
  }

  Future<HomericScrollToBlockResult> scrollToBlock(String blockId) =>
      _scrollToBlock(blockId);

  /// Scrolls to [blockId] while superseding any prior consumer request.
  Future<HomericScrollToBlockResult> scrollToBlockLatest(String blockId) {
    final generation = ++_consumerScrollGeneration;
    return _scrollToBlock(
      blockId,
      isCurrent: () => generation == _consumerScrollGeneration,
    );
  }

  Future<HomericScrollToBlockResult> _scrollToBlock(
    String blockId, {
    bool Function()? isCurrent,
  }) async {
    final revision = widget.controller.documentRevision;
    final index = widget.controller.document.indexOfBlockId(blockId);
    if (index == null) return HomericScrollToBlockResult.missing;
    if (!_scrollController.hasClients) {
      return HomericScrollToBlockResult.notReached;
    }
    for (var attempt = 0; attempt < 8; attempt++) {
      if ((isCurrent != null && !isCurrent()) ||
          revision != widget.controller.documentRevision) {
        return HomericScrollToBlockResult.stale;
      }
      if (!_scrollController.hasClients) {
        return HomericScrollToBlockResult.notReached;
      }
      final position = _scrollController.position;
      final target = _heightCache
          .offsetBefore(index)
          .clamp(position.minScrollExtent, position.maxScrollExtent);
      _scrollController.jumpTo(target);
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted ||
          (isCurrent != null && !isCurrent()) ||
          revision != widget.controller.documentRevision) {
        return HomericScrollToBlockResult.stale;
      }
      final rowContext = _mountedRows[blockId];
      if (rowContext != null && rowContext.mounted) {
        await Scrollable.ensureVisible(rowContext, alignment: 0.5);
        if (!mounted || (isCurrent != null && !isCurrent())) {
          return HomericScrollToBlockResult.stale;
        }
        _scheduleTypewriterFocus(force: true);
        return HomericScrollToBlockResult.reached;
      }
    }
    return HomericScrollToBlockResult.notReached;
  }

  /// Invalidates an in-flight [scrollToBlockLatest] request.
  void cancelPendingScrollToBlock() {
    _consumerScrollGeneration++;
  }

  void _controllerChanged() {
    if (_selectionDragAnchor != null &&
        widget.controller.documentRevision != _selectionDragDocumentRevision) {
      cancelPointerSelectionDrag();
    }
    final documentChanged =
        widget.controller.documentRevision != _heightOrderDocumentRevision;
    _syncOrder();
    final semanticsChanged = _captureSemanticsState();
    if ((documentChanged || semanticsChanged) && mounted) setState(() {});
    if (_touchSelectionRequested) _scheduleTouchSelectionSync();
    _scheduleTypewriterFocus();
    if (widget.controller.isReadOnly) {
      widget.inputSession.blur();
      return;
    }
    if (_selectionDragActive || !widget.inputSession.isAttached) return;
    final activeBlockId = widget.controller.activeBlockId;
    if (activeBlockId == widget.inputSession.activeBlockId) return;
    if (activeBlockId == null ||
        widget.controller.document.indexOfBlockId(activeBlockId) == null) {
      widget.inputSession.blur();
      return;
    }
    if (!_retargetActiveHost()) {
      // A structural command can make a not-yet-mounted trailing row active.
      // Retarget the canonical platform value immediately so characters that
      // arrive before the next frame cannot be dropped against the old block's
      // shadow value. The mounted row replaces the narrow temporary command
      // binding during settlement below.
      widget.inputSession.retarget(
        blockId: activeBlockId,
        commandDelegate: _PendingRowCommandDelegate(this, activeBlockId),
        geometryOwner: this,
      );
      _scheduleActiveHostSettlement(activeBlockId);
    }
  }

  /// Scrolls so the collapsed caret line stays at the typewriter anchor of
  /// the viewport when [HomericEditableDocument.typewriterFocus] is enabled.
  ///
  /// Otherwise, while platform input is attached, scrolls the minimum distance
  /// that keeps the caret line inside the viewport. Without it a Return near
  /// the bottom edge moved the caret off screen (on iPhone, under the
  /// keyboard chrome) and its row unmounted.
  void _scheduleTypewriterFocus({bool force = false}) {
    if (widget.blockBuilder == null) return;
    final selection = widget.controller.selection;
    final contentRevision = widget.controller.contentRevision;
    final changed = selection != _typewriterSelection ||
        contentRevision != _typewriterContentRevision;
    final previousRevision = _typewriterContentRevision;
    // Recorded even when nothing is revealed, so a later layout-only call
    // cannot mistake an old selection for a new one.
    _typewriterSelection = selection;
    _typewriterContentRevision = contentRevision;
    if (widget.typewriterFocus) {
      if (!force && !changed) return;
      if (widget.typewriterHoldsLine &&
          _pointerPlacesCaret &&
          changed &&
          contentRevision == previousRevision) {
        // A click or tap put the caret there: the line stays where it
        // landed, and that is the new held height.
        _typewriterFocusGeneration++;
        _cancelTypewriterScrollIdleWait();
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _holdCaretLine(report: true);
        });
        WidgetsBinding.instance.ensureVisualUpdate();
        return;
      }
    } else if (!changed || !widget.inputSession.isAttached) {
      // Outside typewriter mode only an edit or a selection change while
      // editing reveals the caret: forced layout updates (padding, height
      // corrections) must not pull back a caret the user scrolled away from.
      return;
    }
    _cancelTypewriterScrollIdleWait();
    _queueCaretReveal();
  }

  void _queueCaretReveal() {
    final generation = ++_typewriterFocusGeneration;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || generation != _typewriterFocusGeneration) return;
      _applyTypewriterFocus();
    });
    // A post-frame callback does not request a frame; an idle surface would
    // never run it.
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _applyTypewriterFocus({int attempt = 0}) {
    // Attachment is checked when the reveal is scheduled (an edit happened);
    // a retry must not give up because the row's connection moved since.
    if (widget.blockBuilder == null ||
        _selectionDragActive ||
        _selectionAutoScrollTimer != null ||
        !_scrollController.hasClients) {
      return;
    }
    final position = _scrollController.position;
    if (position.isScrollingNotifier.value) {
      _waitForTypewriterScrollIdle(position, attempt: attempt);
      return;
    }
    final selection = widget.controller.selection;
    if (selection == null || !selection.isCollapsed) return;
    final caret = activeCaretGeometry;
    if (caret == null) {
      // Geometry may arrive one frame after a recycled row mounts.
      if (attempt >= 2) {
        // Still none: the row is not mounted at all. Bring it in by block.
        _revealActiveBlockBounded();
        return;
      }
      final generation = _typewriterFocusGeneration;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || generation != _typewriterFocusGeneration) return;
        _applyTypewriterFocus(attempt: attempt + 1);
      });
      // A post-frame callback does not request a frame; without one an idle
      // surface never runs the retry.
      WidgetsBinding.instance.ensureVisualUpdate();
      return;
    }
    final render = context.findRenderObject();
    if (render is! RenderBox || !render.attached || !render.hasSize) return;
    final viewportHeight = render.size.height;
    if (viewportHeight <= 0) return;
    if (!caret.globalRect.isFinite) {
      // A kept-alive row far off screen paints through a zero transform.
      _revealActiveBlockBounded();
      return;
    }
    // In the viewport's own units. A host that scales the editor (an
    // app-wide zoom) makes window distances longer than local ones, and
    // the caret rect's size is already local.
    final caretRect =
        render.globalToLocal(caret.globalRect.topLeft) & caret.globalRect.size;
    final double delta;
    if (widget.typewriterFocus) {
      // Hold the caret line at the anchor. Near document edges, clamping
      // may leave it elsewhere until [padding]/[scrollPadding] creates room.
      delta = caretRect.center.dy - viewportHeight * _typewriterAnchor;
    } else {
      // Reveal with one caret line of breathing room, never more than a
      // quarter of the viewport.
      final margin = math.min(caretRect.height, viewportHeight / 4);
      if (caretRect.bottom + margin > viewportHeight) {
        delta = caretRect.bottom + margin - viewportHeight;
      } else if (caretRect.top - margin < 0) {
        delta = caretRect.top - margin;
      } else {
        return;
      }
    }
    if (delta.abs() < 0.5) return;
    final target = (_scrollController.offset + delta)
        .clamp(position.minScrollExtent, position.maxScrollExtent);
    if ((target - _scrollController.offset).abs() < 0.5) return;
    _scrollController.jumpTo(target);
  }

  double get _typewriterAnchor => widget.typewriterHoldsLine
      ? _heldTypewriterAnchor ?? widget.typewriterAnchor
      : widget.typewriterAnchor;

  /// Takes the caret line's height in the viewport as the one
  /// [HomericEditableDocument.typewriterHoldsLine] holds. A line out of
  /// view, or pressed against an edge, leaves the held height as it was.
  void _holdCaretLine({bool report = false}) {
    if (!widget.typewriterHoldsLine) return;
    final selection = widget.controller.selection;
    if (selection == null || !selection.isCollapsed) return;
    final caret = activeCaretGeometry;
    final render = context.findRenderObject();
    if (caret == null ||
        !caret.globalRect.isFinite ||
        render is! RenderBox ||
        !render.attached ||
        !render.hasSize ||
        render.size.height <= 0) {
      return;
    }
    final centre = render.globalToLocal(caret.globalRect.center).dy;
    final fraction = centre / render.size.height;
    if (fraction < 0.05 || fraction > 0.95) return;
    _heldTypewriterAnchor = fraction;
    if (report) widget.onTypewriterAnchorChanged?.call(fraction);
  }

  bool _typewriterScrollNotification(ScrollNotification notification) {
    if (notification.depth != 0) return false;
    if (notification is UserScrollNotification &&
        notification.direction != ScrollDirection.idle) {
      // Only a drag or a wheel says which way it goes; the editor's own
      // jumps never do.
      _writerScrolled = true;
    } else if (notification is ScrollEndNotification && _writerScrolled) {
      _writerScrolled = false;
      // The writer scrolled: the line stays where they left it, measured
      // once the scrolled frame is laid out.
      if (widget.typewriterFocus) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _holdCaretLine(report: true);
        });
        WidgetsBinding.instance.ensureVisualUpdate();
      }
    }
    return false;
  }

  void _typewriterPointerDown(PointerDownEvent _) {
    // Also before typewriter focus is on: a host may turn it on once the
    // click starts the writing.
    if (widget.typewriterHoldsLine) {
      _pointerPlacesCaret = true;
    }
  }

  void _typewriterPointerUp(PointerEvent _) {
    if (!_pointerPlacesCaret) return;
    // The tap's selection lands as the gesture arena settles, after this.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _pointerPlacesCaret = false;
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  /// Scrolls the active block into view when its caret geometry is missing or
  /// non-finite. `scrollToBlock` reports a kept-alive row as reached once it is
  /// mounted, which a stale height estimate can leave off screen, so allow a
  /// few passes per selection and content revision; the bound stops a block
  /// that never yields geometry from looping.
  void _revealActiveBlockBounded() {
    final blockId = widget.controller.activeBlockId;
    if (blockId == null) return;
    final key =
        (widget.controller.selection, widget.controller.contentRevision);
    if (key != _caretRevealFallbackKey) {
      _caretRevealFallbackKey = key;
      _caretRevealFallbackPasses = 0;
    }
    if (_caretRevealFallbackPasses >= _maxCaretRevealFallbackPasses) return;
    _caretRevealFallbackPasses++;
    // Reveal again from the scrolled position directly: outside typewriter
    // mode the forced reschedule inside scrollToBlock is ignored.
    unawaited(scrollToBlock(blockId).then((_) {
      if (mounted) _queueCaretReveal();
    }));
  }

  void _waitForTypewriterScrollIdle(
    ScrollPosition position, {
    required int attempt,
  }) {
    _cancelTypewriterScrollIdleWait();
    final generation = _typewriterFocusGeneration;
    late VoidCallback listener;
    listener = () {
      if (!mounted || generation != _typewriterFocusGeneration) {
        _cancelTypewriterScrollIdleWait();
        return;
      }
      if (position.isScrollingNotifier.value) return;
      _cancelTypewriterScrollIdleWait();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || generation != _typewriterFocusGeneration) return;
        _applyTypewriterFocus(attempt: attempt);
      });
    };
    position.isScrollingNotifier.addListener(listener);
    _removeTypewriterScrollIdleListener =
        () => position.isScrollingNotifier.removeListener(listener);
  }

  void _cancelTypewriterScrollIdleWait() {
    final remove = _removeTypewriterScrollIdleListener;
    _removeTypewriterScrollIdleListener = null;
    remove?.call();
  }

  // A pending row belongs to the document until a paragraph takes over.
  void _releasePendingInput(HomericTextInputSession session) {
    final id = session.activeBlockId;
    if (id != null &&
        session.geometryLeaseFor(blockId: id, owner: this) != null) {
      session.blur();
    }
  }

  void _scheduleActiveHostSettlement(String blockId) {
    final generation = ++_focusRequestGeneration;
    bool current() =>
        mounted &&
        generation == _focusRequestGeneration &&
        widget.controller.activeBlockId == blockId &&
        widget.inputSession.activeBlockId == blockId;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!current()) return;
      if (_retargetActiveHost()) {
        _scheduleTypewriterFocus(force: true);
        return;
      }
      final result = await scrollToBlock(blockId);
      if (!current()) return;
      // Typing while the new paragraph scrolls into view invalidates
      // the scroll's document revision, not our request to focus it.
      if (result == HomericScrollToBlockResult.stale) {
        _scheduleActiveHostSettlement(blockId);
        return;
      }
      if (result != HomericScrollToBlockResult.reached) return;
      _retargetActiveHost();
      _scheduleTypewriterFocus(force: true);
      // Outside typewriter mode the forced call above is ignored, and
      // scrollToBlock centres the row: a tall row can leave the caret out of
      // view, so reveal the caret itself.
      if (!widget.typewriterFocus && widget.inputSession.isAttached) {
        _queueCaretReveal();
      }
    });
    // A post-frame callback does not request a frame on its own.
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  bool _captureSemanticsState() {
    final selection = widget.controller.selection;
    final composing = widget.controller.composing;
    final canUndo = widget.controller.canUndo;
    final canRedo = widget.controller.canRedo;
    final readOnly = widget.controller.isReadOnly;
    final changed = selection != _semanticsSelection ||
        composing != _semanticsComposing ||
        canUndo != _semanticsCanUndo ||
        canRedo != _semanticsCanRedo ||
        readOnly != _semanticsReadOnly;
    _semanticsSelection = selection;
    _semanticsComposing = composing;
    _semanticsCanUndo = canUndo;
    _semanticsCanRedo = canRedo;
    _semanticsReadOnly = readOnly;
    return changed;
  }

  void _updatePointerSelectionHead(Offset globalPoint) {
    final anchor = _selectionDragAnchor;
    if (anchor == null) return;
    final candidates =
        <({String blockId, Rect rect, _MountedSelectionHost host})>[];
    for (final entry in _selectionHosts.entries) {
      final rect = entry.value.globalRect();
      if (rect != null) {
        candidates.add((blockId: entry.key, rect: rect, host: entry.value));
      }
    }
    if (candidates.isEmpty) return;
    candidates.sort((a, b) => a.rect.top.compareTo(b.rect.top));
    var target = candidates.first;
    for (final candidate in candidates) {
      if (candidate.rect.contains(globalPoint)) {
        target = candidate;
        break;
      }
      if (globalPoint.dy >= candidate.rect.top) target = candidate;
    }
    final clampedPoint = Offset(
      globalPoint.dx.clamp(target.rect.left, target.rect.right),
      globalPoint.dy.clamp(target.rect.top, target.rect.bottom),
    );
    final hit = target.host.hitTest(clampedPoint);
    if (hit == null) return;
    final wordAnchor = _selectionDragWordAnchor;
    if (wordAnchor != null) {
      final word = target.host.wordRangeAt(clampedPoint);
      if (word == null) return;
      final targetStart = widget.controller.globalPositionForBlockOffset(
        target.blockId,
        word.start,
      );
      final targetEnd = widget.controller.globalPositionForBlockOffset(
        target.blockId,
        word.end,
      );
      final before = targetEnd <= wordAnchor.start;
      widget.controller.setSelection(HomericSelection(
        anchor: before ? wordAnchor.end : wordAnchor.start,
        head: before ? targetStart : targetEnd,
        affinity: before
            ? HomericCaretAffinity.upstream
            : HomericCaretAffinity.downstream,
      ));
      return;
    }
    final head = widget.controller.globalPositionForBlockOffset(
      target.blockId,
      hit.offset,
    );
    widget.controller.setSelection(HomericSelection(
      anchor: anchor,
      head: head,
      affinity: hit.affinity,
    ));
  }

  void _syncSelectionAutoscroll(Offset globalPoint) {
    if (!_scrollController.hasClients) return;
    final render = context.findRenderObject();
    if (render is! RenderBox || !render.attached) return;
    // In the viewport's own units, so a scaled host keeps the edge bands
    // where they are drawn.
    final point = render.globalToLocal(globalPoint);
    const edge = 36.0;
    final direction = point.dy < edge
        ? -1
        : point.dy > render.size.height - edge
            ? 1
            : 0;
    if (direction == 0) {
      _stopSelectionAutoscroll();
      return;
    }
    if (_selectionAutoScrollTimer != null &&
        direction == _selectionAutoScrollDirection) {
      return;
    }
    _stopSelectionAutoscroll();
    final generation = _selectionDragGeneration;
    _selectionAutoScrollDirection = direction;
    _selectionAutoScrollTimer = Timer.periodic(
      const Duration(milliseconds: 16),
      (_) => _selectionAutoscrollTick(generation, direction),
    );
  }

  void _selectionAutoscrollTick(int generation, int direction) {
    if (!mounted ||
        generation != _selectionDragGeneration ||
        !_selectionDragActive ||
        !_scrollController.hasClients ||
        widget.controller.documentRevision != _selectionDragDocumentRevision) {
      _stopSelectionAutoscroll();
      return;
    }
    final position = _scrollController.position;
    final target = (_scrollController.offset + direction * 12)
        .clamp(position.minScrollExtent, position.maxScrollExtent);
    if ((target - _scrollController.offset).abs() < 0.5) {
      _stopSelectionAutoscroll();
      return;
    }
    _scrollController.jumpTo(target);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final pointer = _selectionDragPointer;
      if (!mounted ||
          generation != _selectionDragGeneration ||
          pointer == null) {
        return;
      }
      _updatePointerSelectionHead(pointer);
    });
  }

  void _stopSelectionAutoscroll() {
    _selectionAutoScrollTimer?.cancel();
    _selectionAutoScrollTimer = null;
    _selectionAutoScrollDirection = 0;
  }

  bool _retargetActiveHost() {
    final blockId = widget.controller.activeBlockId;
    if (blockId == null) return false;
    final delegate = _commandHosts[blockId];
    if (delegate == null) return false;
    _mountedFocusNodes[blockId]?.requestFocus();
    return widget.inputSession.retarget(
      blockId: blockId,
      commandDelegate: delegate,
    );
  }

  _BlockMoveWitness _captureMoveWitness(int sourceIndex) {
    final document = widget.controller.document;
    return _BlockMoveWitness(
      blockId: document.blocks[sourceIndex].id,
      documentRevision: widget.controller.documentRevision,
      previousBlockId:
          sourceIndex == 0 ? null : document.blocks[sourceIndex - 1].id,
      nextBlockId: sourceIndex == document.blockCount - 1
          ? null
          : document.blocks[sourceIndex + 1].id,
    );
  }

  void _reorderStarted(int index) {
    if (index < 0 || index >= widget.controller.document.blockCount) return;
    final witness = _captureMoveWitness(index);
    _dragMoveWitness = canReorderBlock(witness.blockId) ? witness : null;
    _reorderingBlockId.value = _dragMoveWitness?.blockId;
  }

  void _reorderEnded(int _) {
    _dragMoveWitness = null;
    _reorderingBlockId.value = null;
  }

  void _reorder(int oldIndex, int newIndex) {
    if (oldIndex < 0 || oldIndex >= widget.controller.document.blockCount) {
      _dragMoveWitness = null;
      return;
    }
    final witness = _dragMoveWitness ?? _captureMoveWitness(oldIndex);
    _dragMoveWitness = null;
    final targetIndex = newIndex > oldIndex ? newIndex - 1 : newIndex;
    _moveBlock(witness, targetIndex);
  }

  bool _moveBlock(
    _BlockMoveWitness witness,
    int targetIndex, {
    bool isStep = false,
  }) {
    if (!canReorderBlock(witness.blockId)) return false;
    final anchor = _captureViewportAnchor(witness.blockId);
    final request = BlockMoveRequest(
      blockId: witness.blockId,
      targetIndex: targetIndex,
      documentRevision: witness.documentRevision,
      previousBlockId: witness.previousBlockId,
      nextBlockId: witness.nextBlockId,
    );
    final handler = widget.onMoveBlock;
    var moved = false;
    if (handler == null) {
      moved = widget.controller.moveBlock(request);
    } else {
      final stateRevision = widget.controller.stateRevision;
      bool isCurrent() =>
          mounted &&
          widget.controller.stateRevision == stateRevision &&
          widget.controller.documentRevision == witness.documentRevision &&
          canReorderBlock(witness.blockId);
      final result = handler(HomericBlockMoveContext._(
        document: widget.controller.document,
        selection: widget.controller.selection,
        composing: widget.controller.composing,
        stateRevision: stateRevision,
        documentRevision: witness.documentRevision,
        blockId: witness.blockId,
        targetIndex: targetIndex,
        isStep: isStep,
        isCurrent: isCurrent,
      ));
      if (widget.controller.stateRevision != stateRevision) {
        throw StateError(
          'A Homeric block move handler must return before editor state '
          'changes.',
        );
      }
      if (!isCurrent()) {
        return false;
      }
      switch (result) {
        case HomericDocumentCommandIgnored():
          moved = widget.controller.moveBlock(request);
        case HomericDocumentCommandPrepared(:final command):
          moved = widget.controller.applyPreparedCommand(command);
        case HomericDocumentCommandHandled():
          moved = false;
        case HomericDocumentCommandRejected(
            :final reason,
            :final announcement,
          ):
          widget.onMoveRejected?.call(HomericBlockMoveRejection(
            reason: reason,
            announcement: announcement,
            blockId: witness.blockId,
            documentRevision: witness.documentRevision,
          ));
          // Flutter 3.24 does not yet expose the multi-view announcement API.
          // ignore: deprecated_member_use
          SemanticsService.announce(
            announcement,
            Directionality.of(context),
          );
      }
    }
    if (!moved) return false;
    _restoreViewportAnchor(anchor);
    // AppKit can deliver a block-move chord through the text-input selector
    // callback. Moving the active row during that callback may temporarily
    // release the native first responder even though the Flutter FocusNode is
    // retained. Settle the same stable block again after its new row position
    // mounts so subsequent platform input remains attached.
    _scheduleActiveHostSettlement(witness.blockId);
    final nextIndex =
        widget.controller.document.indexOfBlockId(witness.blockId);
    if (nextIndex != null) {
      // Flutter 3.24 does not yet expose the multi-view announcement API.
      // ignore: deprecated_member_use
      SemanticsService.announce(
        'Moved block to position ${nextIndex + 1}',
        Directionality.of(context),
      );
    }
    return true;
  }

  _ViewportAnchor? _captureViewportAnchor(String movingBlockId) {
    return _captureViewportAnchorIn(
      widget.controller.document,
      movingBlockId: movingBlockId,
    );
  }

  _ViewportAnchor? _captureViewportAnchorIn(
    Document document, {
    String? movingBlockId,
  }) {
    if (!_scrollController.hasClients) return null;
    final index = _heightCache.indexAtOffset(_scrollController.offset);
    if (index == null || index >= document.blockCount) return null;
    final blocks = document.blocks;
    var anchorIndex = index;
    if (movingBlockId != null &&
        blocks[index].id == movingBlockId &&
        blocks.length > 1) {
      anchorIndex = index + 1 < blocks.length ? index + 1 : index - 1;
    }
    return _ViewportAnchor(
      blocks[anchorIndex].id,
      _scrollController.offset - _heightCache.offsetBefore(anchorIndex),
    );
  }

  void _restoreViewportAnchor(_ViewportAnchor? anchor) {
    if (anchor == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      final index = widget.controller.document.indexOfBlockId(anchor.blockId);
      if (index == null) return;
      final position = _scrollController.position;
      final target =
          (_heightCache.offsetBefore(index) + anchor.intraBlockOffset)
              .clamp(position.minScrollExtent, position.maxScrollExtent);
      if ((_scrollController.offset - target).abs() > 0.5) {
        _scrollController.jumpTo(target);
      }
      _scheduleTypewriterFocus(force: true);
    });
  }

  GlobalKey _rowKeyFor(String blockId) {
    final existing = _rowKeys[blockId];
    if (existing != null) return existing;
    final key = GlobalKey(debugLabel: 'homeric-block-$blockId');
    _rowKeys[blockId] = key;
    _blockIdsByRowKey[key] = blockId;
    return key;
  }

  void _releaseRowKeyWhenUnused(String blockId) {
    final key = _rowKeys[blockId];
    if (key == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          !identical(_rowKeys[blockId], key) ||
          key.currentContext != null ||
          widget.controller.activeBlockId == blockId) {
        return;
      }
      _rowKeys.remove(blockId);
      _blockIdsByRowKey.remove(key);
    });
  }

  void _validateSession() {
    if (!identical(widget.controller, widget.inputSession.controller)) {
      throw ArgumentError('inputSession must observe controller');
    }
  }

  bool _syncOrder({bool force = false}) {
    final documentRevision = widget.controller.documentRevision;
    if (!force && documentRevision == _heightOrderDocumentRevision) {
      return false;
    }
    final document = widget.controller.document;
    final structureRevision = widget.controller.structureRevision;
    final previousDocument = _heightOrderDocument;
    _heightOrderDocumentRevision = documentRevision;
    _heightOrderDocument = document;
    if (!force && structureRevision == _heightOrderStructureRevision) {
      return false;
    }
    final viewportAnchor = !force && previousDocument != null
        ? _captureViewportAnchorIn(previousDocument)
        : null;
    _heightOrderStructureRevision = structureRevision;
    final blockIds = document.blocks.map((block) => block.id).toList();
    _heightCache.replaceOrder(blockIds);
    _assumeFoldedHeights();
    _paragraphLayoutCache.retainKeys(blockIds.toSet());
    _heightOrderRebuildCount++;
    _restoreViewportAnchor(viewportAnchor);
    return true;
  }

  void _recordHeight(BlockHeightWitness witness, double height) {
    final anchorIndex = _scrollController.hasClients
        ? _heightCache.indexAtOffset(_scrollController.offset)
        : null;
    final change = _heightCache.record(witness, height);
    if (change == null ||
        anchorIndex == null ||
        change.index >= anchorIndex ||
        !_scrollController.hasClients ||
        _scrollController.position.isScrollingNotifier.value) {
      return;
    }
    _pendingAnchorCorrection += change.delta;
    if (_anchorCorrectionScheduled) return;
    _anchorCorrectionScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _anchorCorrectionScheduled = false;
      final correction = _pendingAnchorCorrection;
      _pendingAnchorCorrection = 0;
      if (!mounted ||
          correction == 0 ||
          !_scrollController.hasClients ||
          _scrollController.position.isScrollingNotifier.value) {
        return;
      }
      final position = _scrollController.position;
      _scrollController.jumpTo(
        (_scrollController.offset + correction)
            .clamp(position.minScrollExtent, position.maxScrollExtent),
      );
      _scheduleTypewriterFocus(force: true);
    });
  }

  @override
  void dispose() {
    _reorderingBlockId.dispose();
    _stopSelectionAutoscroll();
    _cancelTypewriterScrollIdleWait();
    _touchOverlayCoordinator.dispose();
    WidgetsBinding.instance.removeObserver(this);
    FocusManager.instance.removeListener(_focusTreeChanged);
    widget.controller.removeListener(_controllerChanged);
    widget.scrollPadding?.removeListener(_scrollPaddingChanged);
    widget.hiddenBlockIds?.removeListener(_hiddenBlocksChanged);
    _releasePendingInput(widget.inputSession);
    if (_selectionDragActive) widget.inputSession.resumeDeltas();
    _commandHosts.clear();
    _mountedRows.clear();
    _mountedFocusNodes.clear();
    _selectionHosts.clear();
    _rowAnchors.clear();
    _documentGeometryChanges.dispose();
    _paragraphLayoutCache.dispose();
    _rowKeys.clear();
    _blockIdsByRowKey.clear();
    if (widget.scrollController == null) _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final child = widget.child;
    return _HomericEditableDocumentScope(
      state: this,
      touchSelectionConfiguration: widget.touchSelectionConfiguration,
      child: CompositedTransformTarget(
        link: _touchToolbarLayerLink,
        child: child ??
            LayoutBuilder(
              builder: (context, constraints) {
                final listenable = widget.scrollPadding;
                if (listenable == null) {
                  return _buildViewport(
                    context,
                    constraints,
                    widget.padding,
                  );
                }
                return ValueListenableBuilder<EdgeInsetsGeometry>(
                  valueListenable: listenable,
                  builder: (context, padding, _) =>
                      _buildViewport(context, constraints, padding),
                );
              },
            ),
      ),
    );
  }

  Widget _buildViewport(
    BuildContext context,
    BoxConstraints constraints,
    EdgeInsetsGeometry padding,
  ) {
    _layoutWidth = constraints.maxWidth;
    final globalLayoutSignature = (
      _layoutWidth,
      widget.layoutRevision,
      widget.blockGrabberCenterY,
      widget.blockGrabberStyle.alignment,
      widget.blockGrabberStyle.holdsRowHeight,
    );
    if (_globalLayoutSignature != globalLayoutSignature) {
      _globalLayoutSignature = globalLayoutSignature;
      _heightCache.invalidateAll();
      // Folded rows still take no room.
      _assumeFoldedHeights();
    }
    final document = widget.controller.document;
    final documentActions = <CustomSemanticsAction, VoidCallback>{
      if (widget.controller.selection != null &&
          widget.controller.composing == null)
        _documentSelectAllSemanticsAction: selectAll,
      if (!widget.controller.isReadOnly && widget.controller.canUndo)
        _documentUndoSemanticsAction: widget.controller.undo,
      if (!widget.controller.isReadOnly && widget.controller.canRedo)
        _documentRedoSemanticsAction: widget.controller.redo,
    };
    final viewport = Semantics(
      container: true,
      explicitChildNodes: true,
      label: 'Document editor, ${document.blockCount} blocks',
      customSemanticsActions: documentActions,
      child: CustomScrollView(
        controller: _scrollController,
        // Flutter 3.24 minimum predates scrollCacheExtent.
        // ignore: deprecated_member_use
        cacheExtent: widget.cacheExtent,
        slivers: <Widget>[
          SliverPadding(
            padding: padding,
            sliver: SliverReorderableList(
              itemCount: document.blockCount,
              findChildIndexCallback: (key) {
                final stableKey = key is GlobalObjectKey && key.value is Key
                    ? key.value as Key
                    : key;
                final blockId = stableKey is GlobalKey
                    ? _blockIdsByRowKey[stableKey]
                    : stableKey is ValueKey<String>
                        ? stableKey.value
                        : null;
                return blockId == null
                    ? null
                    : widget.controller.document.indexOfBlockId(blockId);
              },
              // Flutter 3.24 exposes only this callback.
              // ignore: deprecated_member_use
              onReorder: _reorder,
              onReorderStart: _reorderStarted,
              onReorderEnd: _reorderEnded,
              proxyDecorator: (child, _, __) => MouseRegion(
                cursor: SystemMouseCursors.grabbing,
                child: child,
              ),
              itemBuilder: (context, index) {
                final block = document.blocks[index];
                final hidden = isBlockHidden(block.id);
                final witness = _heightCache.prepareMeasurement(
                  blockId: block.id,
                  documentRevision: widget.controller.documentRevision,
                  layoutSignature: (
                    block,
                    _layoutWidth,
                    widget.layoutRevision,
                    widget.blockGrabberCenterY,
                    widget.blockGrabberWidth,
                    widget.blockGrabberStyle.alignment,
                    widget.blockGrabberStyle.holdsRowHeight,
                    hidden,
                  ),
                );
                return _DocumentBlockRow(
                  key: _rowKeyFor(block.id),
                  controller: widget.controller,
                  block: block,
                  hidden: hidden,
                  index: index,
                  totalCount: document.blockCount,
                  builder: widget.blockBuilder!,
                  paragraphLayoutCache: _paragraphLayoutCache,
                  witness: witness,
                  keepAlive: () =>
                      widget.controller.activeBlockId == block.id ||
                      (_selectionDragActive &&
                          widget.inputSession.activeBlockId == block.id),
                  canReorder: () => canReorderBlock(block.id),
                  grabberStyle: widget.blockGrabberStyle,
                  grabberWidth: widget.blockGrabberWidth,
                  grabberCenterY: widget.blockGrabberCenterY,
                  onMove: (delta) => moveBlockBy(block.id, delta),
                  canStep: (delta) => _visibleStep(index, delta) != null,
                  onHeight: _recordHeight,
                  onLayoutChanged: mountedGeometryChanged,
                  onMount: (row) {
                    _mountedRows[block.id] = row.context;
                    _mountedFocusNodes[block.id] = row._focusNode;
                    if (!identical(_rowAnchors[block.id], row)) {
                      _rowAnchors[block.id] = row;
                      mountedGeometryChanged();
                    }
                  },
                  onUnmount: (row) {
                    if (identical(_mountedRows[block.id], row.context)) {
                      _mountedRows.remove(block.id);
                    }
                    if (identical(
                        _mountedFocusNodes[block.id], row._focusNode)) {
                      _mountedFocusNodes.remove(block.id);
                    }
                    if (identical(_rowAnchors[block.id], row)) {
                      _rowAnchors.remove(block.id);
                      mountedGeometryChanged();
                    }
                    _releaseRowKeyWhenUnused(block.id);
                  },
                );
              },
            ),
          ),
        ],
      ),
    );
    // Always in the tree, so switching typewriter focus keeps the scroll
    // view (and its position) mounted.
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: _typewriterPointerDown,
      onPointerUp: _typewriterPointerUp,
      onPointerCancel: _typewriterPointerUp,
      child: NotificationListener<ScrollNotification>(
        onNotification: _typewriterScrollNotification,
        child: viewport,
      ),
    );
  }
}

final class _PendingRowCommandDelegate
    implements HomericTextInputCommandDelegate {
  const _PendingRowCommandDelegate(this.state, this.blockId);

  final HomericEditableDocumentState state;
  final String blockId;

  @override
  Object? invoke(Intent intent) {
    final controller = state.widget.controller;
    if (!state.mounted ||
        state._selectionDragActive ||
        controller.isReadOnly ||
        controller.composing != null ||
        controller.activeBlockId != blockId) {
      return false;
    }
    if (intent is HomericInsertParagraphBreakIntent) {
      return controller.insertParagraphBreak();
    }
    if (intent is DeleteCharacterIntent) {
      return intent.forward
          ? controller.deleteForward()
          : controller.deleteBackward();
    }
    return null;
  }

  @override
  void showToolbar() {}

  @override
  void showAutocorrectionPromptRect(TextRange range) {}

  @override
  void updateFloatingCursor(RawFloatingCursorPoint point) {}

  @override
  void cancelTransientInput() {}
}

class _HomericEditableDocumentScope extends InheritedWidget {
  const _HomericEditableDocumentScope({
    required this.state,
    required this.touchSelectionConfiguration,
    required super.child,
  });

  final HomericEditableDocumentState state;
  final HomericTouchSelectionConfiguration touchSelectionConfiguration;

  @override
  bool updateShouldNotify(_HomericEditableDocumentScope oldWidget) =>
      !identical(state, oldWidget.state) ||
      !identical(
        touchSelectionConfiguration,
        oldWidget.touchSelectionConfiguration,
      );
}

final class _BlockMoveWitness {
  const _BlockMoveWitness({
    required this.blockId,
    required this.documentRevision,
    required this.previousBlockId,
    required this.nextBlockId,
  });

  final String blockId;
  final int documentRevision;
  final String? previousBlockId;
  final String? nextBlockId;
}

final class _DocumentGeometryNotifier extends ChangeNotifier {
  void notify() => notifyListeners();
}

final class _MountedSelectionHost {
  const _MountedSelectionHost({
    required this.owner,
    required this.globalRect,
    required this.hitTest,
    required this.wordRangeAt,
    required this.globalRangeRects,
    required this.activeCaretGeometry,
    required this.magnifierInfo,
    required this.selectionEndpointGeometry,
    required this.blockLayerLink,
    required this.blockGeometry,
  });

  final Object owner;
  final Rect? Function() globalRect;
  final HomericDocumentSelectionHitTest hitTest;
  final BlockTextRange? Function(Offset globalPoint) wordRangeAt;
  final List<Rect>? Function(BlockTextRange range) globalRangeRects;
  final HomericActiveCaretGeometry? Function() activeCaretGeometry;
  final MagnifierInfo? Function(Offset globalPoint) magnifierInfo;
  final ({
    Rect globalRect,
    int layoutGeneration,
    LayerLink layerLink,
    TextDirection textDirection,
  })?
      Function(
    HomericSelectionEndpoint endpoint,
    int blockOffset,
    HomericCaretAffinity affinity,
  ) selectionEndpointGeometry;
  final LayerLink? blockLayerLink;
  final HomericEditableBlockGeometry? Function()? blockGeometry;
}

final class _ViewportAnchor {
  const _ViewportAnchor(this.blockId, this.intraBlockOffset);

  final String blockId;
  final double intraBlockOffset;
}

class _DocumentBlockRow extends StatefulWidget {
  const _DocumentBlockRow({
    super.key,
    required this.controller,
    required this.block,
    this.hidden = false,
    required this.index,
    required this.totalCount,
    required this.builder,
    required this.paragraphLayoutCache,
    required this.witness,
    required this.keepAlive,
    required this.canReorder,
    required this.grabberStyle,
    required this.grabberWidth,
    required this.grabberCenterY,
    required this.onMove,
    required this.canStep,
    required this.onHeight,
    required this.onLayoutChanged,
    required this.onMount,
    required this.onUnmount,
  });

  final HomericEditorController controller;
  final Block block;

  /// Folded out of sight by the host: no height, paint, focus or semantics.
  final bool hidden;
  final int index;
  final int totalCount;
  final HomericEditableBlockBuilder builder;
  final HomericParagraphLayoutCache paragraphLayoutCache;
  final BlockHeightWitness witness;
  final ValueGetter<bool> keepAlive;
  final ValueGetter<bool> canReorder;
  final HomericBlockGrabberStyle grabberStyle;
  final double grabberWidth;
  final double Function(BuildContext context, Block block)? grabberCenterY;
  final ValueChanged<int> onMove;

  /// Whether a one-place step either way has a visible row to pass.
  final bool Function(int delta) canStep;
  final void Function(BlockHeightWitness witness, double height) onHeight;
  final VoidCallback onLayoutChanged;
  final void Function(_DocumentBlockRowState row) onMount;
  final void Function(_DocumentBlockRowState row) onUnmount;

  @override
  State<_DocumentBlockRow> createState() => _DocumentBlockRowState();
}

class _DocumentBlockRowState extends State<_DocumentBlockRow>
    with AutomaticKeepAliveClientMixin<_DocumentBlockRow> {
  late final FocusNode _focusNode = FocusNode();
  ValueNotifier<bool>? _grabberHovered;

  /// Composited target at the top-left of the block builder's widget.
  final LayerLink layerLink = LayerLink();
  final GlobalKey _contentKey = GlobalKey();

  /// Laid-out size of the block builder's widget, when finite.
  Size? get contentSize {
    final render = _contentKey.currentContext?.findRenderObject();
    if (render is! RenderBox ||
        !render.attached ||
        !render.hasSize ||
        !render.size.isFinite) {
      return null;
    }
    return render.size;
  }

  /// Global position of the block builder's widget, when laid out.
  Offset? get contentGlobalOrigin {
    final render = _contentKey.currentContext?.findRenderObject();
    if (render is! RenderBox || !render.attached || !render.hasSize) {
      return null;
    }
    return render.localToGlobal(Offset.zero);
  }

  /// Whether the enclosing sliver lays this row out, rather than keeping it
  /// alive off-screen without layout or paint.
  bool get isLaidOut {
    RenderObject? node = context.findRenderObject();
    while (node != null) {
      final parentData = node.parentData;
      if (parentData is SliverMultiBoxAdaptorParentData) {
        return !parentData.keptAlive;
      }
      node = node.parent;
    }
    return true;
  }

  @override
  bool get wantKeepAlive => !widget.hidden && widget.keepAlive();

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_controllerChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    widget.onMount(this);
  }

  @override
  void didUpdateWidget(_DocumentBlockRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, widget.controller)) {
      oldWidget.controller.removeListener(_controllerChanged);
      widget.controller.addListener(_controllerChanged);
    }
    updateKeepAlive();
  }

  void _controllerChanged() {
    updateKeepAlive();
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    widget.onUnmount(this);
    widget.controller.removeListener(_controllerChanged);
    _grabberHovered?.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    if (widget.hidden) {
      return _MeasureNaturalHeight(
        witness: widget.witness,
        onHeight: widget.onHeight,
        onLayoutChanged: widget.onLayoutChanged,
        child: const SizedBox(width: double.infinity, height: 0),
      );
    }
    final grabberWidth = widget.grabberWidth;
    final content = CompositedTransformTarget(
      key: _contentKey,
      link: layerLink,
      child: HomericParagraphLayoutCacheScope(
        cache: widget.paragraphLayoutCache,
        cacheKey: widget.block.id,
        child: widget.builder(context, widget.block, _focusNode),
      ),
    );
    if (grabberWidth <= 0) {
      // Collapsed column: no layout slot, drag listener, or move semantics.
      return _MeasureNaturalHeight(
        witness: widget.witness,
        onHeight: widget.onHeight,
        onLayoutChanged: widget.onLayoutChanged,
        child: content,
      );
    }

    final inheritedColor =
        DefaultTextStyle.of(context).style.color ?? const Color(0xFF000000);
    final canReorder = widget.canReorder();
    final halfWidth = grabberWidth / 2;
    final centerY =
        widget.grabberCenterY?.call(context, widget.block) ?? halfWidth;
    assert(centerY.isFinite && centerY >= 0,
        'The block grabber center must be finite and nonnegative.');
    final hoverChangesOpacity =
        widget.grabberStyle.idleOpacity != widget.grabberStyle.hoverOpacity;
    final grabberTextStyle = TextStyle(
      color: inheritedColor.withAlpha(255),
    ).merge(widget.grabberStyle.textStyle);
    final canMoveUp = canReorder && widget.canStep(-1);
    final canMoveDown = canReorder && widget.canStep(1);
    final actions = <CustomSemanticsAction, VoidCallback>{
      if (canMoveUp)
        const CustomSemanticsAction(label: 'Move block up'): () {
          widget.onMove(-1);
        },
      if (canMoveDown)
        const CustomSemanticsAction(label: 'Move block down'): () {
          widget.onMove(1);
        },
    };
    final onLetters = widget.grabberStyle.alignment ==
        HomericBlockGrabberAlignment.firstLineLetters;
    Widget grabber;
    if (onLetters) {
      final letters = widget.grabberStyle.letterStyle?.call(widget.block) ??
          DefaultTextStyle.of(context).style;
      final scaler =
          MediaQuery.maybeTextScalerOf(context) ?? TextScaler.noScaling;
      grabber = Semantics(
        label: '⋮',
        child: ListenableBuilder(
          listenable: HomericLetterMetrics.changes,
          builder: (context, _) => _GrabberDots(
            key: const ValueKey<String>('homeric-grabber-glyph'),
            color: grabberTextStyle.color!,
            // Grows with the text it sits beside.
            size: scaler.scale(grabberTextStyle.fontSize ?? 14),
            midline: HomericLetterMetrics.midlineAboveBaseline(
              letters,
              textScaler: scaler,
            ),
          ),
        ),
      );
    } else {
      grabber = Text(
        '⋮',
        key: const ValueKey<String>('homeric-grabber-glyph'),
        style: grabberTextStyle,
      );
    }
    if (hoverChangesOpacity) {
      final hovered = _grabberHovered ??= ValueNotifier<bool>(false);
      grabber = ValueListenableBuilder<bool>(
        valueListenable: hovered,
        builder: (context, isHovered, child) => AnimatedOpacity(
          opacity: isHovered && canReorder
              ? widget.grabberStyle.hoverOpacity
              : widget.grabberStyle.idleOpacity,
          duration: widget.grabberStyle.fadeDuration,
          child: child,
        ),
        child: grabber,
      );
    } else if (widget.grabberStyle.idleOpacity != 1) {
      grabber = Opacity(
        opacity: widget.grabberStyle.idleOpacity,
        child: grabber,
      );
    }
    Widget grabberSlot({required bool shiftByCenter}) => Semantics(
          container: true,
          excludeSemantics: true,
          button: true,
          enabled: canReorder,
          label:
              'Move block, block ${widget.index + 1} of ${widget.totalCount}',
          customSemanticsActions: actions,
          child: Padding(
            padding: EdgeInsets.only(
              top: shiftByCenter && centerY > halfWidth
                  ? centerY - halfWidth
                  : 0,
            ),
            child: ReorderableDragStartListener(
              index: widget.index,
              enabled: canReorder,
              child: MouseRegion(
                cursor:
                    canReorder ? SystemMouseCursors.grab : MouseCursor.defer,
                child: SizedBox(
                  width: grabberWidth,
                  height: grabberWidth,
                  child: Center(
                    child: shiftByCenter
                        ? Transform.translate(
                            offset: Offset(
                              0,
                              centerY < halfWidth ? centerY - halfWidth : 0,
                            ),
                            child: grabber,
                          )
                        : grabber,
                  ),
                ),
              ),
            ),
          ),
        );
    final Widget row;
    final onBaseline = widget.grabberStyle.alignment ==
            HomericBlockGrabberAlignment.firstBaseline ||
        onLetters;
    if (onBaseline || !widget.grabberStyle.holdsRowHeight) {
      row = _BaselineGrabberRow(
        grabberWidth: grabberWidth,
        fallbackCenterY: centerY,
        onBaseline: onBaseline,
        holdsRowHeight: widget.grabberStyle.holdsRowHeight,
        textDirection: Directionality.maybeOf(context) ?? TextDirection.ltr,
        children: <Widget>[
          grabberSlot(shiftByCenter: false),
          content,
        ],
      );
    } else {
      row = Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          grabberSlot(shiftByCenter: true),
          Expanded(child: content),
        ],
      );
    }
    return _MeasureNaturalHeight(
      witness: widget.witness,
      onHeight: widget.onHeight,
      onLayoutChanged: widget.onLayoutChanged,
      child: hoverChangesOpacity
          ? MouseRegion(
              onEnter: (_) {
                _grabberHovered!.value = true;
              },
              onExit: (_) {
                if (_grabberHovered!.value) {
                  _grabberHovered!.value = false;
                }
              },
              child: row,
            )
          : row,
    );
  }
}

/// Three dots stacked, the grabber's glyph under
/// [HomericBlockGrabberAlignment.firstLineLetters]. It reports its baseline
/// [midline] below its middle, so a row that lines the grabber up with its
/// words by baseline centres the dots on the letters.
class _GrabberDots extends LeafRenderObjectWidget {
  const _GrabberDots({
    super.key,
    required this.color,
    required this.size,
    required this.midline,
  });

  final Color color;

  /// The glyph's text size; the dots span 0.8 of it.
  final double size;

  /// How far above the words' baseline the dots' middle sits.
  final double midline;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderGrabberDots(color, size, midline);

  @override
  void updateRenderObject(BuildContext context, _RenderGrabberDots render) {
    render
      ..color = color
      ..glyphSize = size
      ..midline = midline;
  }
}

class _RenderGrabberDots extends RenderBox {
  _RenderGrabberDots(this._color, this._glyphSize, this._midline);

  Color _color;
  set color(Color value) {
    if (value == _color) return;
    _color = value;
    markNeedsPaint();
  }

  double _glyphSize;
  set glyphSize(double value) {
    if (value == _glyphSize) return;
    _glyphSize = value;
    markNeedsLayout();
  }

  double _midline;
  set midline(double value) {
    if (value == _midline) return;
    _midline = value;
    markNeedsLayout();
  }

  Size get _box => Size(_glyphSize * 0.5, _glyphSize * 0.8);

  @override
  Size computeDryLayout(BoxConstraints constraints) =>
      constraints.constrain(_box);

  @override
  void performLayout() => size = constraints.constrain(_box);

  @override
  double? computeDistanceToActualBaseline(TextBaseline baseline) =>
      size.height / 2 + _midline;

  @override
  double? computeDryBaseline(
          BoxConstraints constraints, TextBaseline baseline) =>
      constraints.constrain(_box).height / 2 + _midline;

  @override
  void paint(PaintingContext context, Offset offset) {
    final radius = _glyphSize * 0.075;
    final paint = Paint()
      ..color = _color
      ..isAntiAlias = true;
    final center = offset + size.center(Offset.zero);
    final pitch = _glyphSize * 0.26;
    for (final dy in [-pitch, 0.0, pitch]) {
      context.canvas.drawCircle(center + Offset(0, dy), radius, paint);
    }
  }
}

/// Lays out a block row whose grabber sits on the content's first baseline.
///
/// The content is laid out first at its full column width and keeps its own
/// position; only the grabber moves, so switching alignment never reflows the
/// text. Children: `[grabber, content]`.
///
/// Without [onBaseline] the grabber is centred on [fallbackCenterY]; without
/// [holdsRowHeight] the row is only as tall as its content. As a [Row]
/// does, the grabber leads: on the right under [TextDirection.rtl].
class _BaselineGrabberRow extends MultiChildRenderObjectWidget {
  const _BaselineGrabberRow({
    required this.grabberWidth,
    required this.fallbackCenterY,
    required this.onBaseline,
    required this.holdsRowHeight,
    required this.textDirection,
    required super.children,
  }) : assert(children.length == 2);

  final double grabberWidth;
  final double fallbackCenterY;
  final bool onBaseline;
  final bool holdsRowHeight;
  final TextDirection textDirection;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderBaselineGrabberRow(grabberWidth, fallbackCenterY)
        ..onBaseline = onBaseline
        ..holdsRowHeight = holdsRowHeight
        ..textDirection = textDirection;

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderBaselineGrabberRow renderObject,
  ) {
    renderObject
      ..grabberWidth = grabberWidth
      ..fallbackCenterY = fallbackCenterY
      ..onBaseline = onBaseline
      ..holdsRowHeight = holdsRowHeight
      ..textDirection = textDirection;
  }
}

class _BaselineGrabberRowParentData extends ContainerBoxParentData<RenderBox> {}

class _RenderBaselineGrabberRow extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _BaselineGrabberRowParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox,
            _BaselineGrabberRowParentData> {
  _RenderBaselineGrabberRow(this._grabberWidth, this._fallbackCenterY);

  double _grabberWidth;
  set grabberWidth(double value) {
    if (value == _grabberWidth) return;
    _grabberWidth = value;
    markNeedsLayout();
  }

  double _fallbackCenterY;
  set fallbackCenterY(double value) {
    if (value == _fallbackCenterY) return;
    _fallbackCenterY = value;
    markNeedsLayout();
  }

  bool _onBaseline = true;
  set onBaseline(bool value) {
    if (value == _onBaseline) return;
    _onBaseline = value;
    markNeedsLayout();
  }

  bool _holdsRowHeight = true;
  set holdsRowHeight(bool value) {
    if (value == _holdsRowHeight) return;
    _holdsRowHeight = value;
    markNeedsLayout();
  }

  TextDirection _textDirection = TextDirection.ltr;
  set textDirection(TextDirection value) {
    if (value == _textDirection) return;
    _textDirection = value;
    markNeedsLayout();
  }

  /// The least height of a row: the grabber's square, or nothing.
  double get _floor => _holdsRowHeight ? _grabberWidth : 0;

  RenderBox get _grabber => firstChild!;
  RenderBox get _content => lastChild!;

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _BaselineGrabberRowParentData) {
      child.parentData = _BaselineGrabberRowParentData();
    }
  }

  @override
  double computeMinIntrinsicHeight(double width) => math.max(
        _content.getMinIntrinsicHeight(math.max(0, width - _grabberWidth)),
        _floor,
      );

  @override
  double computeMaxIntrinsicHeight(double width) => math.max(
        _content.getMaxIntrinsicHeight(math.max(0, width - _grabberWidth)),
        _floor,
      );

  @override
  double computeMinIntrinsicWidth(double height) =>
      _grabberWidth + _content.getMinIntrinsicWidth(height);

  @override
  double computeMaxIntrinsicWidth(double height) =>
      _grabberWidth + _content.getMaxIntrinsicWidth(height);

  @override
  double? computeDistanceToActualBaseline(TextBaseline baseline) {
    final data = _content.parentData! as _BaselineGrabberRowParentData;
    final distance = _content.getDistanceToActualBaseline(baseline);
    return distance == null ? null : distance + data.offset.dy;
  }

  @override
  Size computeDryLayout(BoxConstraints constraints) {
    final contentSize = _content.getDryLayout(BoxConstraints.tightFor(
      width: math.max(0, constraints.maxWidth - _grabberWidth),
    ));
    return constraints.constrain(Size(
      constraints.maxWidth,
      math.max(contentSize.height, _floor),
    ));
  }

  @override
  void performLayout() {
    final width = constraints.maxWidth;
    // Tight width, unbounded height: what `Expanded` hands the content in
    // the centred row, so both alignments lay the text out identically.
    _content.layout(
      BoxConstraints.tightFor(width: math.max(0, width - _grabberWidth)),
      parentUsesSize: true,
    );
    _grabber.layout(
      BoxConstraints.tightFor(width: _grabberWidth, height: _grabberWidth),
      parentUsesSize: true,
    );
    final contentBaseline =
        _content.getDistanceToBaseline(TextBaseline.alphabetic, onlyReal: true);
    final grabberBaseline =
        _grabber.getDistanceToBaseline(TextBaseline.alphabetic, onlyReal: true);
    final double grabberTop;
    if (_onBaseline && contentBaseline != null && grabberBaseline != null) {
      grabberTop = contentBaseline - grabberBaseline;
    } else {
      // A row too short to hold the glyph's centre centres it on the row,
      // so the glyph a pointer lands on belongs to its own row, not the
      // next. A row that holds it keeps it where the host put it.
      final rowHeight = _content.size.height;
      final centerY = _holdsRowHeight || _fallbackCenterY < rowHeight
          ? _fallbackCenterY
          : rowHeight / 2;
      grabberTop = centerY - _grabberWidth / 2;
    }
    final rtl = _textDirection == TextDirection.rtl;
    (_content.parentData! as _BaselineGrabberRowParentData).offset =
        Offset(rtl ? 0 : _grabberWidth, 0);
    // A grabber pushed above the row keeps its glyph on the baseline; only
    // the part of its hit box above the row stops taking pointers.
    (_grabber.parentData! as _BaselineGrabberRowParentData).offset =
        Offset(rtl ? width - _grabberWidth : 0, grabberTop);
    size = constraints.constrain(Size(
      width,
      _holdsRowHeight
          ? math.max(
              _content.size.height, math.max(0, grabberTop) + _grabberWidth)
          : _content.size.height,
    ));
  }

  @override
  void paint(PaintingContext context, Offset offset) =>
      defaultPaint(context, offset);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);
}

class _MeasureNaturalHeight extends SingleChildRenderObjectWidget {
  const _MeasureNaturalHeight({
    required this.witness,
    required this.onHeight,
    required this.onLayoutChanged,
    required super.child,
  });

  final BlockHeightWitness witness;
  final void Function(BlockHeightWitness witness, double height) onHeight;
  final VoidCallback onLayoutChanged;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderMeasureNaturalHeight(witness, onHeight, onLayoutChanged);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderMeasureNaturalHeight renderObject,
  ) {
    renderObject
      ..witness = witness
      ..onHeight = onHeight
      ..onLayoutChanged = onLayoutChanged;
  }
}

/// Measures one row and reports its geometry changes.
///
/// [onLayoutChanged] runs only from layout, attach and detach. Attach and
/// detach cover mount, unmount and keep-alive transitions; paint-only updates
/// and scrolling reach none of them, so they never signal.
class _RenderMeasureNaturalHeight extends RenderProxyBox {
  _RenderMeasureNaturalHeight(
      this._witness, this.onHeight, this.onLayoutChanged);

  BlockHeightWitness get witness => _witness;
  BlockHeightWitness _witness;
  set witness(BlockHeightWitness value) {
    if (identical(value, _witness)) return;
    _witness = value;
    // A fresh witness must hear a height even when the child is unchanged.
    markNeedsLayout();
  }

  void Function(BlockHeightWitness witness, double height) onHeight;
  VoidCallback onLayoutChanged;

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    onLayoutChanged();
  }

  @override
  void detach() {
    super.detach();
    onLayoutChanged();
  }

  @override
  void performLayout() {
    super.performLayout();
    onLayoutChanged();
    final currentWitness = witness;
    final height = size.height;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      onHeight(currentWitness, height);
    });
  }
}

/// Whether an editing host keeps its focus and platform input while the app
/// is inactive or in the background.
///
/// On iOS and Android, Flutter's own text fields keep both, so the keyboard
/// returns with the caret when the writer comes back. Keyboards that leave
/// the app to work (Wispr Flow opens its own app to record) insert into the
/// field they left, which must still be focused when they return. Desktop and
/// web blur instead; Flutter's FocusManager suspends focus there itself.
@internal
bool get homericKeepsFocusThroughLifecycle =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.iOS ||
        defaultTargetPlatform == TargetPlatform.android);
