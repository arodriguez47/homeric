/// Experimental epoch-bound platform text input for one canonical block.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../editing/editor_controller.dart';
import '../model/document.dart';
import '../model/position.dart';
import '../model/selection.dart';

/// Host-owned command boundary captured by one platform input epoch.
abstract interface class HomericTextInputCommandDelegate {
  /// Dispatches one standard Flutter editing [intent].
  Object? invoke(Intent intent);

  /// Requests the current host's editing toolbar.
  void showToolbar();

  /// Highlights the canonical block-local range targeted by iOS autocorrect.
  void showAutocorrectionPromptRect(TextRange range);

  /// Forwards one ordered platform floating-cursor callback.
  void updateFloatingCursor(RawFloatingCursorPoint point);

  /// Revokes host-owned transient input state before this epoch closes.
  void cancelTransientInput();
}

/// Requests a document-owned structural paragraph break.
final class HomericInsertParagraphBreakIntent extends Intent {
  /// Creates the structural break command.
  const HomericInsertParagraphBreakIntent();
}

/// Opaque capability for publishing platform caret and composing geometry.
///
/// A session replaces this object whenever its attached block or host command
/// capability changes. Consumers capture it with the geometry they measure;
/// stale rows can then be rejected without exposing or guessing epoch values.
final class HomericTextInputGeometryLease {
  HomericTextInputGeometryLease._();
}

/// Connects one focused canonical block to Flutter's delta text-input model.
///
/// This surface is experimental until a real Nexus consumer validates it. The
/// platform value always contains raw block text; projected view offsets never
/// cross this boundary.
///
/// On iOS the platform value also leads with one boundary sentinel, a line
/// break. UIKit's soft-keyboard Backspace sends no key event, and the engine's
/// `deleteBackward` sends no delta when the caret is at offset 0, so without a
/// character to delete the document could never join or remove the block.
/// Deleting the sentinel dispatches the host's document-level Backspace. A
/// line break, unlike a zero-width space, reads to UIKit as the paragraph
/// break it stands for, so the keyboard capitalizes a block's first word and
/// Smart Quotes open at a block start.
///
/// The default configuration turns UIKit's Smart Dashes off. Hyphens are
/// source here (`- ` list markers, a `---` divider, the writing layer's `--`
/// em dash), and UIKit rewriting them on an iPhone hides from those rules the
/// hyphens they match. It asks for sentence capitalization, as Notes and
/// Mail do; Flutter's default leaves the shift key off at a sentence start.
final class HomericTextInputSession extends ChangeNotifier {
  /// Creates a session that observes [controller].
  HomericTextInputSession({
    required this.controller,
    TextInputConfiguration configuration = defaultConfiguration,
  }) : _configuration = configuration {
    if (!configuration.enableDeltaModel) {
      throw ArgumentError.value(
        configuration,
        'configuration',
        'must enable the delta model',
      );
    }
    controller.addListener(_controllerChanged);
  }

  /// Plain text, Enter for a new line, deltas, sentence capitals, and no
  /// Smart Dashes.
  static const TextInputConfiguration defaultConfiguration =
      TextInputConfiguration(
    inputType: TextInputType.text,
    inputAction: TextInputAction.newline,
    enableDeltaModel: true,
    textCapitalization: TextCapitalization.sentences,
    smartDashesType: SmartDashesType.disabled,
  );

  /// The canonical editor state owned outside this platform adapter.
  final HomericEditorController controller;

  final TextInputConfiguration _configuration;
  Brightness? _keyboardAppearance;
  TextInputConnection? _connection;
  _EpochTextInputClient? _client;
  TextEditingValue? _shadowValue;
  String? _blockId;
  int _nextEpoch = 0;
  int? _currentEpoch;
  int? _geometryGeneration;
  HomericTextInputGeometryLease? _geometryLease;
  Object? _geometryOwner;
  HomericTextInputCommandDelegate? _commandDelegate;
  bool _applyingRemote = false;
  bool _deltasSuspended = false;
  // Fixed per attachment epoch so one platform value never changes shape.
  bool _boundarySentinel = false;
  bool _disposed = false;
  String? _suppressedSelector;
  Timer? _suppressedSelectorTimer;

  /// The keyboard's light or dark look, or null for the configuration's own.
  ///
  /// [TextInputConfiguration] defaults to [Brightness.light], so an app drawn
  /// dark gets a light iOS keyboard unless the host says otherwise. Editable
  /// paragraphs set this from their [Theme]; a change reaches a keyboard that
  /// is already up.
  Brightness? get keyboardAppearance => _keyboardAppearance;
  set keyboardAppearance(Brightness? value) {
    if (_disposed || _keyboardAppearance == value) return;
    _keyboardAppearance = value;
    if (isAttached) _connection!.updateConfig(_effectiveConfiguration);
  }

  /// The Flutter view the editor is drawn in, or null for the
  /// configuration's own.
  ///
  /// The Windows engine sends typed text only to a connection that names its
  /// view: with none, the caret blinks and every letter is dropped. Editable
  /// paragraphs set this from their [View], as [EditableText] does; a change
  /// reaches a connection that is already open.
  int? get viewId => _viewId;
  int? _viewId;
  set viewId(int? value) {
    if (_disposed || _viewId == value) return;
    _viewId = value;
    if (isAttached) _connection!.updateConfig(_effectiveConfiguration);
  }

  TextInputConfiguration get _effectiveConfiguration =>
      _keyboardAppearance == null && _viewId == null
          ? _configuration
          : _configuration.copyWith(
              keyboardAppearance: _keyboardAppearance,
              viewId: _viewId,
            );

  /// Whether this session currently owns Flutter's active input connection.
  bool get isAttached => _connection?.attached ?? false;

  /// Stable id of the block exposed to the platform, if connected.
  String? get activeBlockId => isAttached ? _blockId : null;

  /// Returns the current geometry capability only to its exact attached host.
  HomericTextInputGeometryLease? geometryLeaseFor({
    required String blockId,
    required Object owner,
  }) =>
      isAttached && _blockId == blockId && identical(_geometryOwner, owner)
          ? _geometryLease
          : null;

  /// Captures the current adapter's epoch-bound delta callback for tests.
  ///
  /// The opaque callback proves that a superseded adapter cannot act as the
  /// current client without making the private adapter part of the API.
  @visibleForTesting
  ValueChanged<List<TextEditingDelta>>? get debugDeltaCallback {
    final client = _client;
    return client?.debugDeltaCallback;
  }

  /// Captures the current adapter's epoch-bound selector callback for tests.
  @visibleForTesting
  ValueChanged<String>? get debugSelectorCallback => _client?.performSelector;

  /// Dispatches one editing [intent] through the live host command delegate.
  ///
  /// Returns null when this session is disposed or no host currently owns the
  /// platform epoch. Menu, selector, and host-bridge callers share this path so
  /// stale/superseded hosts stay inert.
  Object? invokeCommand(Intent intent) {
    if (_disposed) return null;
    return _commandDelegate?.invoke(intent);
  }

  /// Captures the current adapter's epoch-bound toolbar callback for tests.
  @visibleForTesting
  VoidCallback? get debugToolbarCallback => _client?.showToolbar;

  /// Captures the current adapter's epoch-bound floating-cursor callback.
  @visibleForTesting
  ValueChanged<RawFloatingCursorPoint>? get debugFloatingCursorCallback =>
      _client?.updateFloatingCursor;

  /// Captures the current adapter's epoch-bound autocorrection callback.
  @visibleForTesting
  void Function(int start, int end)? get debugAutocorrectionPromptCallback =>
      _client?.showAutocorrectionPromptRect;

  /// Opens platform input for [blockId], or reuses its live connection.
  ///
  /// A valid canonical selection is sufficient; layout geometry may arrive
  /// later through [publishGeometry]. [geometryOwner] may identify a host that
  /// does not install a [commandDelegate]; without either owner, geometry
  /// publication stays disabled rather than accepting an ambiguous callback.
  bool attach({
    required String blockId,
    HomericTextInputCommandDelegate? commandDelegate,
    Object? geometryOwner,
  }) {
    final resolvedGeometryOwner = geometryOwner ?? commandDelegate;
    if (_disposed ||
        controller.isReadOnly ||
        controller.activeBlockId != blockId ||
        controller.document.indexOfBlockId(blockId) == null) {
      return false;
    }
    if (isAttached &&
        _blockId == blockId &&
        identical(_commandDelegate, commandDelegate) &&
        identical(_geometryOwner, resolvedGeometryOwner)) {
      return true;
    }

    _close(CompositionInterruption.activeBlockSwitch, notify: false);
    _boundarySentinel = !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;
    final value = _canonicalValue(blockId);
    if (value == null) return false;

    final epoch = ++_nextEpoch;
    final client = _EpochTextInputClient(this, epoch);
    final connection = TextInput.attach(client, _effectiveConfiguration);
    _currentEpoch = epoch;
    _client = client;
    _connection = connection;
    _blockId = blockId;
    _commandDelegate = commandDelegate;
    _geometryOwner = resolvedGeometryOwner;
    _shadowValue = value;
    _geometryGeneration = null;
    _geometryLease = resolvedGeometryOwner == null
        ? null
        : HomericTextInputGeometryLease._();
    // A focused row reopening input mid-batch hears the batch's last value.
    if (!_typingOverSelection) connection.setEditingState(value);
    connection.show();
    notifyListeners();
    return true;
  }

  /// Temporarily ignores platform deltas while a document gesture moves the
  /// logical head across blocks.
  void suspendDeltas() {
    if (_disposed) return;
    _inFlight.clear();
    _takeReturns();
    _deltasSuspended = true;
  }

  /// Resumes platform delta acceptance after the document host retargets.
  void resumeDeltas() {
    if (_disposed) return;
    _deltasSuspended = false;
  }

  /// Retargets the live platform capability without closing its connection.
  ///
  /// The platform receives a fresh block-local canonical value while the
  /// connection/client epoch remains intact. Host command callbacks are
  /// replaced atomically with [commandDelegate].
  bool retarget({
    required String blockId,
    HomericTextInputCommandDelegate? commandDelegate,
    Object? geometryOwner,
  }) {
    final resolvedGeometryOwner = geometryOwner ?? commandDelegate;
    if (_disposed ||
        controller.isReadOnly ||
        controller.activeBlockId != blockId) {
      return false;
    }
    if (!isAttached) {
      return attach(
        blockId: blockId,
        commandDelegate: commandDelegate,
        geometryOwner: geometryOwner,
      );
    }
    final value = _canonicalValue(blockId);
    if (value == null) return false;
    final blockChanged = _blockId != blockId;
    final hostChanged = !identical(_commandDelegate, commandDelegate) ||
        !identical(_geometryOwner, resolvedGeometryOwner);
    // Settling a pending row only changes its command host. Sending
    // UIKit a value it already owns can overwrite letters in flight.
    final publish = !_boundarySentinel ||
        blockChanged ||
        _deltasSuspended ||
        !_sameCanonicalValue(value, _shadowValue);
    _blockId = blockId;
    _commandDelegate = commandDelegate;
    _geometryOwner = resolvedGeometryOwner;
    _shadowValue = value;
    _geometryGeneration = null;
    if (blockChanged || hostChanged) {
      _geometryLease = resolvedGeometryOwner == null
          ? null
          : HomericTextInputGeometryLease._();
    }
    if (publish && !_applyingQueuedInput) _connection!.setEditingState(value);
    // Reassert the platform first responder as well as the canonical value.
    // AppKit may release it while a selector-triggered structural edit moves
    // the active row even though Flutter retains the same FocusNode.
    _connection!.show();
    if (blockChanged || hostChanged) notifyListeners();
    return true;
  }

  /// Ends focus ownership while preserving the controller's logical selection.
  void blur() => _close(CompositionInterruption.blur);

  /// Publishes current-layout platform geometry for the connected block.
  ///
  /// [lease] is the opaque attachment witness captured with the geometry. A
  /// recycled row or replaced same-block host therefore cannot position the
  /// current platform caret or IME candidate window.
  ///
  /// [documentRevision] is an identity witness: geometry from any prior
  /// immutable [Document] is rejected. A regressing [layoutGeneration] is also
  /// rejected, allowing the host to race layout safely without pausing input.
  ///
  /// [selectionRects], one per character at its block offset in the same
  /// space as [caretRect], let an iPad's Scribble place handwriting, scratch
  /// words out, and select by circling. Null keeps the rects last sent.
  bool publishGeometry({
    required HomericTextInputGeometryLease lease,
    required Document documentRevision,
    required int layoutGeneration,
    required Size editableSize,
    required Matrix4 transform,
    required Rect caretRect,
    Rect? composingRect,
    List<SelectionRect>? selectionRects,
  }) {
    final connection = _connection;
    if (_disposed ||
        connection == null ||
        !connection.attached ||
        !identical(_geometryLease, lease) ||
        controller.activeBlockId != _blockId ||
        controller.isReadOnly ||
        !identical(documentRevision, controller.document) ||
        (_geometryGeneration != null &&
            layoutGeneration < _geometryGeneration!)) {
      return false;
    }
    _geometryGeneration = layoutGeneration;
    connection.setEditableSizeAndTransform(editableSize, transform);
    connection.setCaretRect(caretRect);
    if (composingRect != null) {
      connection.setComposingRect(composingRect);
    } else if (controller.composing == null) {
      connection.setComposingRect(Rect.zero);
    }
    if (selectionRects != null) {
      final prefix = _sentinelLength;
      // The platform text starts with the sentinel, so every block offset
      // sits one further along there.
      connection.setSelectionRects(<SelectionRect>[
        for (final rect in selectionRects)
          SelectionRect(
            position: rect.position + prefix,
            bounds: rect.bounds,
            direction: rect.direction,
          ),
      ]);
    }
    return true;
  }

  void _controllerChanged() {
    if (_applyingQueuedInput) return;
    if (_inFlight.isNotEmpty) _inFlight.clear();
    if (_pendingReturns != 0) _takeReturns();
    if (_disposed || _applyingRemote || _deltasSuspended || !isAttached) {
      return;
    }
    if (controller.isReadOnly) {
      _close(CompositionInterruption.platformClose);
      return;
    }
    if (controller.activeBlockId != _blockId) {
      final epoch = _currentEpoch;
      scheduleMicrotask(() {
        if (!_disposed &&
            epoch == _currentEpoch &&
            isAttached &&
            controller.activeBlockId != _blockId) {
          _close(CompositionInterruption.activeBlockSwitch);
        }
      });
      return;
    }
    _syncCanonical(force: false);
  }

  TextEditingValue? _canonicalValue(String blockId) {
    final index = controller.document.indexOfBlockId(blockId);
    final selection = controller.selection;
    if (index == null || selection == null) return null;
    int anchor;
    int head;
    try {
      anchor = controller.blockOffsetForGlobalPosition(
        blockId,
        selection.anchor,
      );
      head = controller.blockOffsetForGlobalPosition(blockId, selection.head);
    } on ArgumentError {
      if (controller.activeBlockId != blockId) return null;
      final resolvedHead = controller.document.resolve(selection.head);
      if (resolvedHead is! InlinePosition || resolvedHead.block.id != blockId) {
        return null;
      }
      anchor = resolvedHead.offset;
      head = resolvedHead.offset;
    }
    final composing = controller.composing;
    var composingRange = TextRange.empty;
    if (composing != null) {
      try {
        composingRange = TextRange(
          start: controller.blockOffsetForGlobalPosition(
            blockId,
            composing.start,
          ),
          end: controller.blockOffsetForGlobalPosition(
            blockId,
            composing.end,
          ),
        );
      } on ArgumentError {
        return null;
      }
    }
    final prefix = _sentinelLength;
    return TextEditingValue(
      text: '${prefix == 0 ? '' : _boundarySentinelText}'
          '${controller.document.blocks[index].text}',
      selection: TextSelection(
        baseOffset: anchor + prefix,
        extentOffset: head + prefix,
        affinity: selection.affinity == HomericCaretAffinity.upstream
            ? TextAffinity.upstream
            : TextAffinity.downstream,
        // Anchor and head already preserve direction. Flutter's independent
        // flag describes how the platform formed the selection, which the
        // canonical model intentionally does not own.
        isDirectional: false,
      ),
      composing: composingRange.isValid
          ? TextRange(
              start: composingRange.start + prefix,
              end: composingRange.end + prefix,
            )
          : composingRange,
    );
  }

  static const String _boundarySentinelText = '\n';

  int get _sentinelLength => _boundarySentinel ? 1 : 0;

  /// Strips the platform-only sentinel, or returns null when it is missing.
  TextEditingValue? _localValue(TextEditingValue platform) {
    final prefix = _sentinelLength;
    if (prefix == 0) return platform;
    if (!platform.text.startsWith(_boundarySentinelText)) return null;
    final composing = platform.composing;
    if (composing.isValid && composing.start < prefix) return null;
    final selection = platform.selection;
    // A caret placed before the sentinel is the block start.
    int local(int offset) => offset < prefix ? 0 : offset - prefix;
    return TextEditingValue(
      text: platform.text.substring(prefix),
      selection: selection.copyWith(
        baseOffset: local(selection.baseOffset),
        extentOffset: local(selection.extentOffset),
      ),
      composing: composing.isValid
          ? TextRange(
              start: composing.start - prefix,
              end: composing.end - prefix,
            )
          : composing,
    );
  }

  TextEditingValue _insertAfterSentinel(
    TextEditingValue shadow,
    TextEditingDeltaInsertion delta,
  ) {
    final prefix = _sentinelLength;
    final inserted = delta.textInserted.length;
    // Delta offsets up to the inserted text's end move past the sentinel;
    // later ones already sit after it.
    int map(int offset) => offset <= inserted ? offset + prefix : offset;
    final selection = delta.selection;
    final composing = delta.composing;
    return TextEditingValue(
      text: shadow.text.substring(0, prefix) +
          delta.textInserted +
          shadow.text.substring(prefix),
      selection: selection.copyWith(
        baseOffset: map(selection.baseOffset),
        extentOffset: map(selection.extentOffset),
      ),
      composing: composing.isValid
          ? TextRange(start: map(composing.start), end: map(composing.end))
          : composing,
    );
  }

  TextEditingValue _withSentinel(TextEditingValue value) {
    final prefix = _sentinelLength;
    final composing = value.composing;
    return TextEditingValue(
      text: '$_boundarySentinelText${value.text}',
      selection: value.selection.copyWith(
        baseOffset: value.selection.baseOffset + prefix,
        extentOffset: value.selection.extentOffset + prefix,
      ),
      composing: composing.isValid
          ? TextRange(
              start: composing.start + prefix,
              end: composing.end + prefix,
            )
          : composing,
    );
  }

  bool _deletesBoundarySentinel(TextEditingDelta delta) =>
      _boundarySentinel &&
      delta is TextEditingDeltaDeletion &&
      delta.deletedRange.start == 0 &&
      delta.deletedRange.end == _sentinelLength;

  void _syncCanonical({required bool force}) {
    if (_applyingQueuedInput) return;
    final connection = _connection;
    final blockId = _blockId;
    if (connection == null || !connection.attached || blockId == null) return;
    final canonical = _canonicalValue(blockId);
    if (canonical == null) {
      _close(CompositionInterruption.activeBlockSwitch);
      return;
    }
    if (force || !_sameCanonicalValue(canonical, _shadowValue)) {
      _shadowValue = canonical;
      connection.setEditingState(canonical);
    }
  }

  void _updateWithDeltas(int epoch, List<TextEditingDelta> deltas) {
    if (_disposed || epoch != _currentEpoch || !isAttached) {
      _syncCanonical(force: true);
      return;
    }
    if (_deltasSuspended) return;
    final initial = _shadowValue;
    final blockId = _blockId;
    if (initial == null || blockId == null) return;

    if (_boundarySentinel && deltas.isNotEmpty) {
      if (deltas.first.oldText == initial.text) _inFlight.clear();
      if (_pendingReturns > 0 ||
          _inFlight.isNotEmpty ||
          deltas.any(_deletesBoundarySentinel)) {
        _deliverQueuedInput(epoch, deltas);
        return;
      }
      // iOS can batch several keystrokes into one message. A typing
      // rule must see the same keys it sees on a quieter run loop.
      // Keep IME edits, replacements and dictation on the batch path.
      if (deltas.length > 1 &&
          deltas.every((d) =>
              d is TextEditingDeltaInsertion && d.textInserted.length == 1)) {
        final values = [initial];
        final keys = _typedKeys(values, deltas, 0);
        if (keys != null && keys.every((key) => key.$1 == null)) {
          // The shadow shows only the head block's caret of a selection
          // across paragraphs: the first key replaces the selection,
          // and the rest are typed at the caret, each through the rules.
          if (_selectionSpansBlocks(blockId)) {
            _typeOverDocumentSelection(epoch, [for (final key in keys) key.$2]);
            return;
          }
          _applyKeys(epoch, keys, values);
          return;
        }
      }
    }

    if (deltas.length == 1 && _insertsLines(deltas.single, initial)) {
      _insertLinesStructurally(blockId, deltas.single);
      return;
    }

    var shadow = initial;
    var sentinelRestored = false;
    final edits = <CanonicalTextEdit>[];
    try {
      for (final delta in deltas) {
        if (delta.oldText != shadow.text) {
          _syncCanonical(force: true);
          return;
        }
        var next = delta.apply(shadow);
        if (!_validValue(next)) {
          _syncCanonical(force: true);
          return;
        }
        final before = _localValue(shadow);
        if (_boundarySentinel &&
            delta is TextEditingDeltaInsertion &&
            delta.insertionOffset == 0 &&
            delta.textInserted.isNotEmpty) {
          // A caret placed before the sentinel inserts at 0 and displaces it;
          // apply the text after the sentinel instead.
          next = _insertAfterSentinel(shadow, delta);
          sentinelRestored = true;
        } else if (before != null &&
            _boundarySentinel &&
            !next.text.startsWith(_boundarySentinelText)) {
          // A platform range that swallowed the sentinel still edits the
          // block; only an exact sentinel deletion is a boundary Backspace.
          next = _withSentinel(next);
          sentinelRestored = true;
        }
        final after = _localValue(next);
        // Checked without the sentinel, which is itself a line break.
        if (before == null || after == null || _containsNewline(after.text)) {
          _syncCanonical(force: true);
          return;
        }
        final edit = _singleEdit(before.text, after.text);
        if (edit != null) edits.add(edit);
        shadow = next;
      }
    } on AssertionError {
      _syncCanonical(force: true);
      return;
    } on ArgumentError {
      _syncCanonical(force: true);
      return;
    }

    final localInitial = _localValue(initial);
    final local = _localValue(shadow);
    if (localInitial == null ||
        local == null ||
        !_validValue(shadow) ||
        _containsNewline(local.text)) {
      _syncCanonical(force: true);
      return;
    }
    final composing = local.composing.isValid && !local.composing.isCollapsed
        ? BlockTextRange(local.composing.start, local.composing.end)
        : null;
    if (_selectionSpansBlocks(blockId)) {
      _applyDocumentSelectionDelta(
        initial: localInitial,
        shadow: local,
      );
      return;
    }
    _applyingRemote = true;
    try {
      controller.applyBlockEditBatch(
        blockId: blockId,
        edits: edits,
        selection: BlockTextSelection(
          anchor: local.selection.baseOffset,
          head: local.selection.extentOffset,
          affinity: local.selection.affinity == TextAffinity.upstream
              ? HomericCaretAffinity.upstream
              : HomericCaretAffinity.downstream,
        ),
        composing: composing,
      );
    } finally {
      _applyingRemote = false;
    }

    final canonical = _canonicalValue(blockId);
    if (!sentinelRestored && _sameCanonicalValue(canonical, shadow)) {
      _shadowValue = shadow;
      return;
    }
    // A typing rule can rewrite the platform's last key (e.g. three
    // dots become an ellipsis). A following key may already be on its
    // way against the spelling UIKit still holds. Keep only the exact
    // post-insertion value, never an old selection or composing range.
    if (_boundarySentinel &&
        !sentinelRestored &&
        canonical != null &&
        canonical.text != shadow.text &&
        canonical.selection.isCollapsed &&
        shadow.selection.isCollapsed &&
        !canonical.composing.isValid &&
        !shadow.composing.isValid &&
        deltas.lastOrNull is TextEditingDeltaInsertion) {
      _inFlight.add(shadow);
    }
    _syncCanonical(force: true);
  }

  /// Whether [delta] inserts text holding line breaks into the block, as a
  /// keyboard extension does with a multi-paragraph dictation (Wispr Flow's
  /// `insertText`). A lone line break is the Return key, which arrives as
  /// [TextInputAction.newline] as well and stays on that path.
  bool _insertsLines(TextEditingDelta delta, TextEditingValue shadow) {
    if (delta.oldText != shadow.text || controller.composing != null) {
      return false;
    }
    final text = switch (delta) {
      TextEditingDeltaInsertion(:final textInserted) => textInserted,
      TextEditingDeltaReplacement(:final replacementText) => replacementText,
      _ => null,
    };
    return text != null &&
        _containsNewline(text) &&
        text != '\n' &&
        text != '\r' &&
        text != '\r\n';
  }

  /// Applies a multi-line platform insertion as one structural edit, the
  /// way a paste of the same text splits into blocks.
  void _insertLinesStructurally(String blockId, TextEditingDelta delta) {
    final prefix = _sentinelLength;
    final (start, end, text) = switch (delta) {
      TextEditingDeltaInsertion(:final insertionOffset, :final textInserted) =>
        (insertionOffset, insertionOffset, textInserted),
      TextEditingDeltaReplacement(
        :final replacedRange,
        :final replacementText,
      ) =>
        (replacedRange.start, replacedRange.end, replacementText),
      _ => throw StateError('not a line insertion'),
    };
    int local(int offset) => offset < prefix ? 0 : offset - prefix;
    final block = controller.document.blockById(blockId);
    if (block == null ||
        local(start) > local(end) ||
        local(end) > block.contentLength) {
      _syncCanonical(force: true);
      return;
    }
    if (_selectionSpansBlocks(blockId)) {
      // The platform sees only a collapsed caret for a cross-block
      // selection; text typed there replaces the whole selection.
      final caret = _shadowValue == null ? null : _localValue(_shadowValue!);
      if (caret == null ||
          local(start) != caret.selection.extentOffset ||
          local(end) != caret.selection.extentOffset ||
          !controller.replaceSelectionStructurally(text)) {
        _syncCanonical(force: true);
      }
      return;
    }
    final target = HomericSelection(
      anchor: controller.globalPositionForBlockOffset(blockId, local(start)),
      head: controller.globalPositionForBlockOffset(blockId, local(end)),
    );
    final selection = controller.selection;
    final inPlace = selection != null &&
        selection.start == target.start &&
        selection.end == target.end;
    if (!inPlace && !controller.setSelection(target)) {
      _syncCanonical(force: true);
      return;
    }
    // Controller listeners retarget or reopen platform input when the edit
    // moves the caret into a new block, as they do after a paste.
    if (!controller.replaceSelectionStructurally(text)) {
      _syncCanonical(force: true);
    }
  }

  bool _selectionSpansBlocks(String blockId) {
    final selection = controller.selection;
    if (selection == null) return false;
    try {
      controller.blockOffsetForGlobalPosition(blockId, selection.anchor);
      controller.blockOffsetForGlobalPosition(blockId, selection.head);
      return false;
    } on ArgumentError {
      return controller.activeBlockId == blockId;
    }
  }

  void _applyDocumentSelectionDelta({
    required TextEditingValue initial,
    required TextEditingValue shadow,
  }) {
    var edit = _singleEdit(initial.text, shadow.text);
    final insertionOffset = initial.selection.extentOffset;
    // The shortest diff can place letters that repeat the text after the
    // caret further along ("sec|ond" + "o" reads as an insertion at 4).
    // Typing at the caret explains the same change: take that reading.
    final grown = shadow.text.length - initial.text.length;
    if (edit != null &&
        grown > 0 &&
        (edit.start != insertionOffset || edit.end != insertionOffset) &&
        insertionOffset + grown <= shadow.text.length) {
      final typed =
          shadow.text.substring(insertionOffset, insertionOffset + grown);
      if (initial.text.replaceRange(insertionOffset, insertionOffset, typed) ==
          shadow.text) {
        edit = CanonicalTextEdit(insertionOffset, insertionOffset, typed);
      }
    }
    if (edit == null ||
        edit.start != insertionOffset ||
        edit.end != insertionOffset ||
        shadow.selection.baseOffset < insertionOffset ||
        shadow.selection.extentOffset < insertionOffset ||
        (shadow.composing.isValid &&
            (shadow.composing.start < insertionOffset ||
                shadow.composing.end < insertionOffset))) {
      _syncCanonical(force: true);
      return;
    }
    final localSelection = BlockTextSelection(
      anchor: shadow.selection.baseOffset - insertionOffset,
      head: shadow.selection.extentOffset - insertionOffset,
      affinity: shadow.selection.affinity == TextAffinity.upstream
          ? HomericCaretAffinity.upstream
          : HomericCaretAffinity.downstream,
    );
    final localComposing =
        shadow.composing.isValid && !shadow.composing.isCollapsed
            ? BlockTextRange(
                shadow.composing.start - insertionOffset,
                shadow.composing.end - insertionOffset,
              )
            : null;
    _applyingRemote = true;
    late final bool changed;
    try {
      changed = controller.applyDocumentSelectionTextInput(
        text: edit.text,
        selection: localSelection,
        composing: localComposing,
      );
    } finally {
      _applyingRemote = false;
    }
    if (!changed) {
      _syncCanonical(force: true);
      return;
    }
    _adoptSurvivor();
  }

  /// [keys] typed over a selection across paragraphs, in one batch. The
  /// keyboard hears only the value after the last key, and a session
  /// stopped or moved on by an earlier key takes no more of them.
  void _typeOverDocumentSelection(int epoch, List<String> keys) {
    // The first key can retarget the session to the surviving block,
    // which starts a new epoch that belongs to this batch.
    int? batchEpoch = epoch;
    bool live() =>
        !_disposed &&
        batchEpoch == _currentEpoch &&
        isAttached &&
        !_deltasSuspended;
    var changed = false;
    _applyingQueuedInput = true;
    _typingOverSelection = true;
    try {
      _applyingRemote = true;
      try {
        changed = controller.applyDocumentSelectionTextInput(
          text: keys.first,
          selection: BlockTextSelection.collapsed(keys.first.length),
        );
      } finally {
        _applyingRemote = false;
      }
      if (changed) {
        batchEpoch = _currentEpoch;
        for (final text in keys.skip(1)) {
          if (!live() || !controller.replaceSelection(text)) break;
        }
      }
    } finally {
      _applyingQueuedInput = false;
      _typingOverSelection = false;
    }
    // Whichever connection is open now hears the batch's last value,
    // even one a later key's listener opened.
    if (_disposed || !isAttached) return;
    if (!changed) {
      _syncCanonical(force: true);
      return;
    }
    // A host retargeted mid-batch recorded a value it never sent.
    _shadowValue = null;
    _adoptSurvivor();
  }

  /// After a document selection was replaced, the session follows the
  /// block that holds the caret and hands the keyboard its value.
  void _adoptSurvivor() {
    final survivorId = controller.activeBlockId;
    if (survivorId == null) {
      _syncCanonical(force: true);
      return;
    }
    final canonical = _canonicalValue(survivorId);
    if (canonical == null) {
      _close(CompositionInterruption.activeBlockSwitch);
      return;
    }
    if (_blockId == survivorId &&
        _sameCanonicalValue(_shadowValue, canonical)) {
      return;
    }
    final blockChanged = _blockId != survivorId;
    _blockId = survivorId;
    if (blockChanged) {
      _commandDelegate = null;
      _geometryOwner = null;
      _geometryLease = null;
    }
    _shadowValue = canonical;
    _geometryGeneration = null;
    _connection?.setEditingState(canonical);
    if (blockChanged) notifyListeners();
  }

  void _legacyUpdate(int epoch, TextEditingValue value) {
    _resyncIfCurrent(epoch);
  }

  // On iOS the Return action is synchronous, but the text deltas are
  // batched on the UIKit queue. The key before it (often punctuation)
  // and the key after it can arrive in the same batch as the newline.
  // Split at the newline's place in that batch. An action-only keyboard
  // gets a fallback if there is no accompanying text event.
  int _pendingReturns = 0;
  Timer? _returnFallback;

  int _takeReturns() {
    _returnFallback?.cancel();
    _returnFallback = null;
    final count = _pendingReturns;
    _pendingReturns = 0;
    return count;
  }

  void _performAction(int epoch, TextInputAction action) {
    if (epoch != _currentEpoch || _disposed) return;
    if (action != TextInputAction.newline || controller.composing != null) {
      _syncCanonical(force: true);
      return;
    }
    if (!_boundarySentinel) {
      _insertReturn();
      return;
    }
    if (_deltasSuspended || _commandDelegate == null) {
      _syncCanonical(force: true);
      return;
    }
    _pendingReturns++;
    _returnFallback?.cancel();
    _returnFallback = Timer(const Duration(milliseconds: 80), () {
      final count = _takeReturns();
      if (epoch != _currentEpoch || !isAttached || _deltasSuspended) return;
      for (var i = 0; i < count; i++) {
        if (!_insertReturn()) break;
      }
    });
  }

  bool _insertReturn() {
    final before = _blockId;
    final previous = _boundarySentinel ? _shadowValue : null;
    final epoch = _currentEpoch;
    final handled = _commandDelegate?.invoke(
          const HomericInsertParagraphBreakIntent(),
        ) ==
        true;
    // An action-only keyboard can send the first letter against the
    // unsplit block before receiving our acknowledgement.
    if (handled &&
        previous != null &&
        epoch == _currentEpoch &&
        !_deltasSuspended) {
      _inFlight.add(previous);
    }
    // Retarget already sent the new paragraph.
    if (!_boundarySentinel || !handled || before == _blockId) {
      _syncCanonical(force: true);
    }
    return handled;
  }

  bool _isReturn(TextEditingDelta delta) => switch (delta) {
        TextEditingDeltaInsertion(textInserted: '\n') ||
        TextEditingDeltaReplacement(replacementText: '\n') =>
          true,
        _ => false,
      };

  // UIKit can type against the preceding paragraph or spelling until
  // our update crosses the platform channel. Keep those exact values in
  // delivery order, only until the keyboard uses the latest value. A
  // gesture, external edit, focus change or closed session revokes them.
  final _inFlight = <TextEditingValue>[];
  bool _applyingQueuedInput = false;

  /// Set while keys typed over a selection across paragraphs land. That
  /// batch always publishes its last value, so input reopened by focus
  /// meanwhile waits for it; other batches publish as before.
  bool _typingOverSelection = false;

  void _deliverQueuedInput(int epoch, List<TextEditingDelta> deltas) {
    final count = _takeReturns();
    final boundary = deltas.indexWhere(_isReturn);
    if (count > 0 && boundary < 0) {
      // An action-only keyboard has already moved to the next paragraph.
      for (var i = 0; i < count; i++) {
        if (!_insertReturn()) return;
      }
      _updateWithDeltas(epoch, deltas);
      return;
    }
    if (boundary > 0 && deltas.first.oldText == _shadowValue?.text) {
      _updateWithDeltas(epoch, deltas.sublist(0, boundary));
      deltas = deltas.sublist(boundary);
    }
    final initial = _shadowValue;
    if (initial == null || epoch != _currentEpoch) return;
    final values = [..._inFlight, initial];
    _inFlight.clear();
    final keys = _typedKeys(values, deltas, count);
    if (keys == null) {
      _syncCanonical(force: true);
      return;
    }
    _applyKeys(epoch, keys, values);
  }

  void _applyKeys(
      int epoch, List<(Intent?, String)> keys, List<TextEditingValue> values) {
    // The keyboard receives one final state for the batch, even when
    // it contains multiple Returns and their first letters.
    _applyingQueuedInput = true;
    var publish = true;
    try {
      for (final (action, text) in keys) {
        if (epoch != _currentEpoch || _deltasSuspended || !isAttached) return;
        if (action != null && _commandDelegate?.invoke(action) != true) return;
        if (text.isNotEmpty && !controller.replaceSelection(text)) return;
      }
      if (epoch != _currentEpoch || _deltasSuspended) return;
      final block = _blockId;
      if (block != null &&
          values.length == 1 &&
          _sameCanonicalValue(_canonicalValue(block), values.single)) {
        _shadowValue = values.single;
        publish = false;
      } else {
        _inFlight.addAll(values);
      }
    } finally {
      _applyingQueuedInput = false;
      if (publish && epoch == _currentEpoch) _syncCanonical(force: true);
    }
  }

  // Validate the whole batch before mutating the document. The only
  // supported changes to an in-flight value are ordinary typing at the
  // caret, a paired Return and Backspace over a paragraph boundary.
  List<(Intent?, String)>? _typedKeys(
    List<TextEditingValue> values,
    List<TextEditingDelta> deltas,
    int returns,
  ) {
    final keys = <(Intent?, String)>[];
    for (var index = 0; index < deltas.length; index++) {
      final delta = deltas[index];
      final i = values.lastIndexWhere((v) => v.text == delta.oldText);
      if (i < 0 || delta.composing.isValid) return null;
      final state = values[i];
      if (state.composing.isValid) return null;
      final caret = state.selection.extentOffset;
      // UIKit selects the character immediately before the caret in
      // the same batch as its deletion. This is not a caret move.
      if (delta is TextEditingDeltaNonTextUpdate &&
          index + 1 < deltas.length &&
          deltas[index + 1].oldText == state.text &&
          deltas[index + 1] is TextEditingDeltaDeletion &&
          delta.selection.start == caret - 1 &&
          delta.selection.end == caret) {
        continue;
      }
      if (!delta.selection.isCollapsed) return null;
      if (delta is TextEditingDeltaDeletion &&
          state.selection.isCollapsed &&
          caret > 0 &&
          delta.deletedRange == TextRange(start: caret - 1, end: caret) &&
          delta.selection.extentOffset == caret - 1 &&
          state.text[caret - 1] == '\n') {
        keys.add((const DeleteCharacterIntent(forward: false), ''));
      } else if (_isReturn(delta) &&
          returns > 0 &&
          delta.selection.extentOffset == state.selection.start + 1 &&
          switch (delta) {
            TextEditingDeltaInsertion(:final insertionOffset) =>
              state.selection.isCollapsed && insertionOffset == caret,
            TextEditingDeltaReplacement(:final replacedRange) =>
              replacedRange.start == state.selection.start &&
                  replacedRange.end == state.selection.end,
            _ => false,
          }) {
        keys.add((const HomericInsertParagraphBreakIntent(), ''));
        returns--;
      } else if (delta is TextEditingDeltaInsertion &&
          state.selection.isCollapsed &&
          delta.insertionOffset == caret &&
          delta.selection.extentOffset == caret + delta.textInserted.length &&
          !_containsNewline(delta.textInserted)) {
        keys.add((null, delta.textInserted));
      } else {
        return null;
      }
      values.removeRange(0, i);
      values[0] = delta.apply(state);
    }
    return returns == 0 ? keys : null;
  }

  /// Suppresses the one AppKit selector that may follow a handled shortcut.
  void suppressNextSelector(String selectorName) {
    if (_disposed) return;
    _suppressedSelector = selectorName;
    _suppressedSelectorTimer?.cancel();
    _suppressedSelectorTimer = Timer(const Duration(milliseconds: 100), () {
      _suppressedSelector = null;
      _suppressedSelectorTimer = null;
    });
  }

  bool _consumeSuppressedSelector(String selectorName) {
    final suppressed = _suppressedSelector;
    if (suppressed != selectorName) return false;
    _suppressedSelector = null;
    _suppressedSelectorTimer?.cancel();
    _suppressedSelectorTimer = null;
    return true;
  }

  void _resyncIfCurrent(int epoch) {
    if (epoch != _currentEpoch || _disposed) return;
    _syncCanonical(force: true);
  }

  void _platformClosed(int epoch) {
    if (_disposed || epoch != _currentEpoch) return;
    _commandDelegate?.cancelTransientInput();
    final closedBlockId = _blockId;
    _invalidateEpoch();
    _connection?.connectionClosedReceived();
    _connection = null;
    _client = null;
    _blockId = null;
    _shadowValue = null;
    _geometryGeneration = null;
    _geometryLease = null;
    _geometryOwner = null;
    _commandDelegate = null;
    final compositionChanged =
        controller.interruptComposition(CompositionInterruption.platformClose);
    // When no composition was open, interruptComposition is a no-op and hosts
    // never hear about the closed epoch. Ping the controller so a still-focused
    // paragraph can reopen input without treating host-initiated blur the same.
    if (!compositionChanged &&
        !_disposed &&
        closedBlockId != null &&
        controller.activeBlockId == closedBlockId &&
        !controller.isReadOnly) {
      controller.notifyListeners();
    }
    notifyListeners();
  }

  void _close(
    CompositionInterruption interruption, {
    bool notify = true,
  }) {
    final connection = _connection;
    final hadAttachment =
        _currentEpoch != null || _blockId != null || connection != null;
    _commandDelegate?.cancelTransientInput();
    _invalidateEpoch();
    _connection = null;
    _client = null;
    _blockId = null;
    _shadowValue = null;
    _geometryGeneration = null;
    _geometryLease = null;
    _geometryOwner = null;
    _commandDelegate = null;
    _deltasSuspended = false;
    _suppressedSelector = null;
    _suppressedSelectorTimer?.cancel();
    _suppressedSelectorTimer = null;
    controller.interruptComposition(interruption);
    connection?.close();
    if (notify && hadAttachment) notifyListeners();
  }

  void _invalidateEpoch() {
    _inFlight.clear();
    _takeReturns();
    _currentEpoch = null;
  }

  static bool _containsNewline(String text) =>
      text.contains('\n') || text.contains('\r');

  static bool _sameCanonicalValue(
    TextEditingValue? left,
    TextEditingValue? right,
  ) =>
      left != null &&
      right != null &&
      left.text == right.text &&
      left.selection.baseOffset == right.selection.baseOffset &&
      left.selection.extentOffset == right.selection.extentOffset &&
      left.selection.affinity == right.selection.affinity &&
      left.composing == right.composing;

  static bool _validValue(TextEditingValue value) {
    final selection = value.selection;
    if (!selection.isValid || selection.end > value.text.length) {
      return false;
    }
    final composing = value.composing;
    return !composing.isValid || composing.end <= value.text.length;
  }

  static CanonicalTextEdit? _singleEdit(String before, String after) {
    if (before == after) return null;
    var start = 0;
    final shortest =
        before.length < after.length ? before.length : after.length;
    while (start < shortest &&
        before.codeUnitAt(start) == after.codeUnitAt(start)) {
      start++;
    }
    if (start > 0 &&
        start < before.length &&
        _isHighSurrogate(before.codeUnitAt(start - 1)) &&
        _isLowSurrogate(before.codeUnitAt(start))) {
      start--;
    }
    var beforeEnd = before.length;
    var afterEnd = after.length;
    while (beforeEnd > start &&
        afterEnd > start &&
        before.codeUnitAt(beforeEnd - 1) == after.codeUnitAt(afterEnd - 1)) {
      beforeEnd--;
      afterEnd--;
    }
    if (beforeEnd > start &&
        beforeEnd < before.length &&
        afterEnd < after.length &&
        _isHighSurrogate(before.codeUnitAt(beforeEnd - 1)) &&
        _isLowSurrogate(before.codeUnitAt(beforeEnd))) {
      beforeEnd++;
      afterEnd++;
    }
    return CanonicalTextEdit(
        start, beforeEnd, after.substring(start, afterEnd));
  }

  static bool _isHighSurrogate(int codeUnit) =>
      codeUnit >= 0xD800 && codeUnit <= 0xDBFF;

  static bool _isLowSurrogate(int codeUnit) =>
      codeUnit >= 0xDC00 && codeUnit <= 0xDFFF;

  /// Invalidates and closes the live connection exactly once.
  @override
  void dispose() {
    if (_disposed) return;
    controller.removeListener(_controllerChanged);
    _suppressedSelectorTimer?.cancel();
    _close(CompositionInterruption.disposal, notify: false);
    _disposed = true;
    super.dispose();
  }
}

final class _EpochTextInputClient with DeltaTextInputClient {
  _EpochTextInputClient(this.session, this.epoch);

  final HomericTextInputSession session;
  final int epoch;

  /// Stable test capability whose identity changes only with the client epoch.
  late final ValueChanged<List<TextEditingDelta>> debugDeltaCallback =
      updateEditingValueWithDeltas;

  @override
  TextEditingValue? get currentTextEditingValue =>
      epoch == session._currentEpoch ? session._shadowValue : null;

  @override
  AutofillScope? get currentAutofillScope => null;

  @override
  void updateEditingValueWithDeltas(List<TextEditingDelta> textEditingDeltas) =>
      session._updateWithDeltas(epoch, textEditingDeltas);

  @override
  void updateEditingValue(TextEditingValue value) =>
      session._legacyUpdate(epoch, value);

  @override
  void performAction(TextInputAction action) =>
      session._performAction(epoch, action);

  @override
  void connectionClosed() => session._platformClosed(epoch);

  @override
  void performPrivateCommand(String action, Map<String, dynamic> data) {}

  @override
  void updateFloatingCursor(RawFloatingCursorPoint point) {
    if (epoch != session._currentEpoch || session._disposed) return;
    session._commandDelegate?.updateFloatingCursor(point);
  }

  @override
  void showAutocorrectionPromptRect(int start, int end) {
    final value = session._shadowValue;
    final prefix = session._sentinelLength;
    if (epoch != session._currentEpoch ||
        session._disposed ||
        value == null ||
        start < prefix ||
        end <= start ||
        end > value.text.length) {
      return;
    }
    session._commandDelegate?.showAutocorrectionPromptRect(
      TextRange(start: start - prefix, end: end - prefix),
    );
  }

  // Flutter added this optional hook after Homeric's 3.24 minimum.
  // ignore: annotate_overrides
  bool onFocusReceived() => false;

  @override
  void insertContent(KeyboardInsertedContent content) {}

  @override
  void didChangeInputControl(
    TextInputControl? oldControl,
    TextInputControl? newControl,
  ) {}

  @override
  void showToolbar() {
    if (epoch != session._currentEpoch || session._disposed) return;
    session._commandDelegate?.showToolbar();
  }

  @override
  void insertTextPlaceholder(Size size) {}

  @override
  void removeTextPlaceholder() {}

  @override
  void performSelector(String selectorName) {
    if (epoch != session._currentEpoch || session._disposed) return;
    if (session._consumeSuppressedSelector(selectorName)) return;
    final intent = homericIntentForMacOSSelector(selectorName);
    if (intent != null) session._commandDelegate?.invoke(intent);
  }
}

/// Maps an AppKit selector onto Homeric's standard editing intents.
///
/// Flutter's [intentForMacOSSelector] omits `undo:` / `redo:`. On macOS those
/// selectors are the native command path for Cmd+Z / Cmd+Shift+Z once
/// `NSTextInputContext` consumes the key equivalent, so Homeric must recognize
/// them or physical undo/redo never reaches controller history.
Intent? homericIntentForMacOSSelector(String selectorName) {
  switch (selectorName) {
    case 'undo:':
      return const UndoTextIntent(SelectionChangedCause.keyboard);
    case 'redo:':
      return const RedoTextIntent(SelectionChangedCause.keyboard);
    // Ctrl+K. Flutter leaves the Emacs kill unmapped; Homeric deletes to the
    // end of the visual line, which is the paragraph end for unwrapped text.
    case 'deleteToEndOfParagraph:':
      return const DeleteToLineBreakIntent(forward: true);
    default:
      return intentForMacOSSelector(selectorName);
  }
}
