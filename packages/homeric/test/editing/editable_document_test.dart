import 'package:flutter/cupertino.dart'
    show cupertinoTextSelectionHandleControls;
import 'package:flutter/foundation.dart'
    show ValueListenable, debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart'
    show
        AdaptiveTextSelectionToolbar,
        DefaultMaterialLocalizations,
        TextMagnifier,
        materialTextSelectionHandleControls;
import 'package:flutter/widgets.dart' hide Decoration;
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:homeric/homeric.dart';
import 'package:homeric/writing.dart' show HomericSmartPunctuation;

const _style = TextStyle(fontSize: 14);

final class _CutClipboard implements HomericClipboardAdapter {
  final writes = <String>[];

  @override
  Future<String?> readText() async => null;

  @override
  Future<void> writeText(String text) async => writes.add(text);
}

final class _DocumentCommandDispatcher extends ActionDispatcher {
  final keyResults = <KeyEventResult>[];

  @override
  (bool, Object?) invokeActionIfEnabled(Action<Intent> action, Intent intent,
      [BuildContext? context]) {
    final result = super.invokeActionIfEnabled(action, intent, context);
    if (result.$1 &&
        intent.runtimeType.toString() == '_DocumentCommandIntent') {
      keyResults.add(action.toKeyEventResult(intent, result.$2));
    }
    return result;
  }
}

void main() {
  for (final composing in <bool>[false, true]) {
    for (final shortcut in const [
      SingleActivator(LogicalKeyboardKey.arrowUp),
      SingleActivator(LogicalKeyboardKey.arrowDown),
      SingleActivator(LogicalKeyboardKey.arrowUp, shift: true),
      SingleActivator(LogicalKeyboardKey.arrowDown, shift: true),
    ]) {
      testWidgets(
          'ignored arrow binding preserves fallback enabled state composing=$composing shortcut=$shortcut',
          (tester) async {
        final controller =
            HomericEditorController(document: _document(['alpha', 'beta']));
        final session = HomericTextInputSession(controller: controller);
        addTearDown(session.dispose);
        addTearDown(controller.dispose);
        var bindingCalls = 0;
        final dispatcher = _DocumentCommandDispatcher();
        await tester.pumpWidget(Actions(
            dispatcher: dispatcher,
            actions: const {},
            child: _editableDocument(controller, session, commandBindings: [
              HomericDocumentCommandBinding(
                shortcut: shortcut,
                onInvoke: (context) {
                  bindingCalls++;
                  return HomericDocumentCommandResult.ignored;
                },
              ),
            ])));
        await tester.pump();
        final startIndex =
            shortcut.trigger == LogicalKeyboardKey.arrowDown ? 0 : 1;
        tester
            .widget<HomericEditableParagraph>(
                find.byType(HomericEditableParagraph).at(startIndex))
            .focusNode!
            .requestFocus();
        await tester.pump();
        controller.setSelection(HomericSelection.collapsed(
            controller.document.positionAt(startIndex, 1)));
        if (composing) {
          expect(
              controller.applyBlockEditBatch(
                blockId: 'block-$startIndex',
                edits: const [CanonicalTextEdit(0, 0, 'X')],
                selection: const BlockTextSelection.collapsed(1),
                composing: const BlockTextRange(0, 1),
              ),
              isTrue);
        }
        await tester.pump();
        final selectionBefore = controller.selection;
        final documentBefore = controller.document;
        if (shortcut.shift) {
          await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        }
        await tester.sendKeyEvent(shortcut.trigger);
        if (shortcut.shift) {
          await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        }
        await tester.pump();
        expect(bindingCalls, 1);
        expect(dispatcher.keyResults,
            [composing ? KeyEventResult.ignored : KeyEventResult.handled],
            reason:
                'disabled IME fallback must return ignored; enabled movement consumes the key');
        expect(controller.document, same(documentBefore));
        if (composing) {
          expect(controller.selection, selectionBefore);
          expect(controller.composing, isNotNull);
        } else {
          expect(controller.activeBlockId, 'block-${1 - startIndex}');
          expect(controller.selection!.isCollapsed, !shortcut.shift);
        }
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }
  }

  testWidgets('Shift Delete preserves the platform cut clipboard',
      (tester) async {
    final clipboard = _CutClipboard();
    final document = _document(['left', 'right']);
    final controller = HomericEditorController(document: document);
    final session = HomericTextInputSession(controller: controller);
    addTearDown(session.dispose);
    addTearDown(controller.dispose);
    FocusNode? firstFocus;
    await tester.pumpWidget(_withOverlay(SizedBox(
      width: 500,
      height: 300,
      child: HomericEditableDocument.builder(
        controller: controller,
        inputSession: session,
        blockBuilder: (context, block, focusNode) {
          if (block.id == 'block-0') firstFocus = focusNode;
          return HomericEditableParagraph(
            controller: controller,
            inputSession: session,
            blockId: block.id,
            focusNode: focusNode,
            clipboard: clipboard,
            resolveStyle: (_) => _style,
          );
        },
      ),
    )));
    firstFocus!.requestFocus();
    await tester.pump();
    controller.setSelection(HomericSelection(
      anchor: document.positionAt(0, 0),
      head: document.positionAt(0, 4),
    ));
    await tester.pump();
    expect(controller.activeBlockId, 'block-0');
    expect(controller.selection?.isCollapsed, isFalse);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.delete);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump();
    expect(clipboard.writes, ['left'],
        reason: 'Shift Delete must copy before removing selected text');
    expect(controller.document.blocks.first.text, '');
    expect(controller.undo(), isTrue);
    expect(controller.document.blocks.first.text, 'left');
    await tester.pumpWidget(const SizedBox.shrink());
  },
      variant: const TargetPlatformVariant(
          {TargetPlatform.windows, TargetPlatform.linux}));
  for (final forward in [false, true]) {
    testWidgets('deletion waits for pointer selection drag forward=$forward',
        (tester) async {
      final document = _document(['left', 'right']);
      final controller = HomericEditorController(document: document);
      final session = HomericTextInputSession(controller: controller);
      final key = GlobalKey<HomericEditableDocumentState>();
      addTearDown(session.dispose);
      addTearDown(controller.dispose);
      await tester.pumpWidget(_editableDocument(controller, session, key: key));
      final focus = tester
          .widget<HomericEditableParagraph>(
              find.byType(HomericEditableParagraph).first)
          .focusNode!;
      focus.requestFocus();
      await tester.pump();
      key.currentState!.beginPointerSelectionDrag(document.positionAt(0, 0));
      controller.setSelection(HomericSelection(
        anchor: document.positionAt(0, 0),
        head: document.positionAt(0, 4),
      ));
      await tester.pump();
      final revision = controller.documentRevision;
      expect(focus.hasFocus, isTrue);
      expect(controller.activeBlockId, 'block-0');
      final deleteKey =
          forward ? LogicalKeyboardKey.delete : LogicalKeyboardKey.backspace;
      await tester.sendKeyEvent(deleteKey);
      await tester.pump();
      expect(controller.documentRevision, revision,
          reason: 'keyboard deletion must not mutate an active selection drag');
      expect(controller.document.blocks.first.text, 'left');
      expect(key.currentState!.pointerSelectionDragActive, isTrue);
      expect(controller.undo(), isFalse);
      key.currentState!.endPointerSelectionDrag();
      await tester.pump();
      await tester.sendKeyEvent(deleteKey);
      await tester.pump();
      expect(controller.document.blocks.first.text, '');
      expect(controller.undo(), isTrue);
      expect(controller.document.blocks.first.text, 'left');
      await tester.pumpWidget(const SizedBox.shrink());
    });
    testWidgets('platform Delete removes an empty block forward=$forward',
        (tester) async {
      final document = _document(['left', '', 'right']);
      final controller = HomericEditorController(document: document);
      final session = HomericTextInputSession(controller: controller);
      addTearDown(session.dispose);
      addTearDown(controller.dispose);
      await tester.pumpWidget(_editableDocument(controller, session));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('homeric-editable-block-1')));
      await tester.pump();
      await tester.sendKeyEvent(
          forward ? LogicalKeyboardKey.delete : LogicalKeyboardKey.backspace);
      await tester.pump();
      expect(controller.document.blocks.map((b) => b.text), ['left', 'right'],
          reason: 'an empty native text field must not swallow block deletion');
      expect(controller.undo(), isTrue);
      expect(
          controller.document.blocks.map((b) => b.text), ['left', '', 'right']);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
  for (final forward in [false, true]) {
    testWidgets(
        'iOS hardware delete inside a block goes to the platform input '
        'forward=$forward', (tester) async {
      // iOS repeats a held key only inside its own text input, so a
      // Backspace the framework handled deleted one letter on an iPad with
      // a hardware keyboard. Inside the words the key passes through; at a
      // block edge, which the platform cannot delete, the document takes it.
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      final document = _document(['left', 'right']);
      final controller = HomericEditorController(document: document);
      final session = HomericTextInputSession(controller: controller);
      addTearDown(session.dispose);
      addTearDown(controller.dispose);
      await tester.pumpWidget(_editableDocument(controller, session));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('homeric-editable-block-1')));
      await tester.pump();
      expect(session.isAttached, isTrue);
      final key =
          forward ? LogicalKeyboardKey.delete : LogicalKeyboardKey.backspace;

      controller.setSelection(
        HomericSelection.collapsed(controller.document.positionAt(1, 2)),
      );
      await tester.pump();
      expect(await tester.sendKeyEvent(key), isFalse,
          reason: 'inside the words the platform input deletes, and repeats');
      expect(controller.document.blocks.map((b) => b.text), ['left', 'right']);

      controller.setSelection(HomericSelection(
        anchor: controller.document.positionAt(1, 1),
        head: controller.document.positionAt(1, 3),
      ));
      await tester.pump();
      expect(await tester.sendKeyEvent(key), isFalse,
          reason: 'a selection inside the block is the platform input\'s too');
      expect(controller.document.blocks.map((b) => b.text), ['left', 'right']);

      controller.setSelection(HomericSelection.collapsed(
        controller.document.positionAt(1, forward ? 5 : 0),
      ));
      await tester.pump();
      expect(await tester.sendKeyEvent(key), isTrue,
          reason: 'at the block edge only the document can delete');
      await tester.pump();
      expect(
        controller.document.blocks.map((b) => b.text),
        forward ? ['left', 'right'] : ['leftright'],
      );
      await tester.pumpWidget(const SizedBox.shrink());
      debugDefaultTargetPlatformOverride = null;
    });
  }
  for (final empty in [true, false]) {
    testWidgets('iOS soft Backspace crosses the block start empty=$empty',
        (tester) async {
      final document = _document(['left', empty ? '' : 'right']);
      final controller = HomericEditorController(document: document);
      final session = HomericTextInputSession(controller: controller);
      final key = GlobalKey<HomericEditableDocumentState>();
      addTearDown(session.dispose);
      addTearDown(controller.dispose);
      await tester.pumpWidget(_editableDocument(controller, session, key: key));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('homeric-editable-block-1')));
      await tester.pump();
      controller.setSelection(
        HomericSelection.collapsed(controller.document.positionAt(1, 0)),
      );
      await tester.pump();
      final platformText = '\n${empty ? '' : 'right'}';
      expect(session.activeBlockId, 'block-1');

      // UIKit's deleteBackward removes the sentinel; no key event arrives.
      session.debugDeltaCallback!(<TextEditingDelta>[
        TextEditingDeltaDeletion(
          oldText: platformText,
          deletedRange: const TextRange(start: 0, end: 1),
          selection: const TextSelection.collapsed(offset: 0),
          composing: TextRange.empty,
        ),
      ]);
      await tester.pump();
      await tester.pump();

      expect(controller.document.blocks.map((b) => b.text),
          [empty ? 'left' : 'leftright']);
      expect(controller.selection,
          HomericSelection.collapsed(controller.document.positionAt(0, 4)));
      expect(session.activeBlockId, 'block-0');
      expect(key.currentState!.focusedBlockId, 'block-0');

      // The survivor keeps a sentinel, so typing still lands canonically.
      session.debugDeltaCallback!(<TextEditingDelta>[
        TextEditingDeltaInsertion(
          oldText: '\n${empty ? 'left' : 'leftright'}',
          textInserted: '!',
          insertionOffset: 5,
          selection: const TextSelection.collapsed(offset: 6),
          composing: TextRange.empty,
        ),
      ]);
      expect(controller.document.blocks.single.text,
          empty ? 'left!' : 'left!right');

      expect(controller.undo(), isTrue);
      expect(controller.undo(), isTrue);
      expect(controller.document.blocks.map((b) => b.text),
          ['left', empty ? '' : 'right']);
      await tester.pumpWidget(const SizedBox.shrink());
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
  }
  test('touch configuration resolves mobile defaults and explicit policy', () {
    const adaptive = HomericTouchSelectionConfiguration.adaptive();

    final ios = adaptive.resolve(TargetPlatform.iOS);
    final android = adaptive.resolve(TargetPlatform.android);
    expect(ios, isNotNull);
    expect(ios!.selectionControls, same(cupertinoTextSelectionHandleControls));
    expect(android, isNotNull);
    expect(
        android!.selectionControls, same(materialTextSelectionHandleControls));
    expect(ios.magnifierConfiguration,
        same(homericAdaptiveMagnifierConfiguration));
    expect(
      android.magnifierConfiguration,
      same(TextMagnifier.adaptiveMagnifierConfiguration),
    );
    expect(
        android.magnifierConfiguration.shouldDisplayHandlesInMagnifier, isFalse,
        reason: 'Android keeps its handles out of the lens');
    expect(adaptive.resolve(TargetPlatform.macOS), isNull);

    const disabled = HomericTouchSelectionConfiguration.disabled();
    expect(disabled.resolve(TargetPlatform.iOS), isNull);

    final desktop = HomericTouchSelectionConfiguration.adaptive(
      enableOnDesktop: true,
      selectionControls: materialTextSelectionHandleControls,
    );
    expect(
      desktop.resolve(TargetPlatform.macOS)!.selectionControls,
      same(materialTextSelectionHandleControls),
    );

    const withoutMagnifier = HomericTouchSelectionConfiguration.adaptive(
      magnifierConfiguration: TextMagnifierConfiguration.disabled,
    );
    expect(
      withoutMagnifier.resolve(TargetPlatform.android)!.magnifierConfiguration,
      same(TextMagnifierConfiguration.disabled),
    );
  });

  testWidgets('touch policy updates without replacing canonical ownership',
      (tester) async {
    final document = _document(const <String>['alpha']);
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection.collapsed(document.positionAt(0, 2)),
    );
    final session = HomericTextInputSession(controller: controller);
    final key = GlobalKey<HomericEditableDocumentState>();
    var configuration = const HomericTouchSelectionConfiguration.disabled();
    late StateSetter rebuild;
    addTearDown(session.dispose);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_withOverlay(StatefulBuilder(
      builder: (context, setState) {
        rebuild = setState;
        return SizedBox(
          width: 500,
          height: 300,
          child: HomericEditableDocument.builder(
            key: key,
            controller: controller,
            inputSession: session,
            touchSelectionConfiguration: configuration,
            cacheExtent: 0,
            blockBuilder: (context, block, focusNode) =>
                HomericEditableParagraph(
              controller: controller,
              inputSession: session,
              blockId: block.id,
              focusNode: focusNode,
              resolveStyle: (_) => _style,
            ),
          ),
        );
      },
    )));
    await tester.pump();
    final state = key.currentState;
    expect(state!.resolvedTouchSelectionConfiguration, isNull);
    expect(
      state.selectionEndpointGeometry(HomericSelectionEndpoint.start),
      isNull,
    );

    rebuild(() {
      configuration = const HomericTouchSelectionConfiguration.adaptive();
    });
    await tester.pump();
    expect(identical(key.currentState, state), isTrue);
    expect(identical(session.controller, controller), isTrue);
    expect(key.currentState!.resolvedTouchSelectionConfiguration, isNotNull);
    expect(
      key.currentState!
          .selectionEndpointGeometry(HomericSelectionEndpoint.start),
      isNotNull,
    );
    key.currentState!.showTouchSelectionChrome();
    await tester.pump();
    await tester.pump();
    expect(key.currentState!.touchSelectionChromeVisible, isTrue);

    rebuild(() {
      configuration = const HomericTouchSelectionConfiguration.disabled();
    });
    await tester.pump();
    expect(identical(key.currentState, state), isTrue);
    expect(key.currentState!.touchSelectionChromeVisible, isFalse);
  });

  testWidgets('touch tap shows document chrome while mouse click does not',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final document = _document(const <String>['alpha']);
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection.collapsed(document.positionAt(0, 1)),
    );
    final session = HomericTextInputSession(controller: controller);
    final key = GlobalKey<HomericEditableDocumentState>();
    addTearDown(session.dispose);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_editableDocument(controller, session, key: key));
    await tester.pump();
    expect(key.currentState!.touchSelectionChromeVisible, isFalse);
    final paragraph = find.byKey(const ValueKey('homeric-editable-block-0'));
    final point = tester.getTopLeft(paragraph) + const Offset(20, 8);

    final mouse = await tester.startGesture(
      point,
      kind: PointerDeviceKind.mouse,
    );
    await mouse.up();
    await tester.pump();
    expect(key.currentState!.touchSelectionChromeVisible, isFalse);

    final touch = await tester.startGesture(
      point,
      kind: PointerDeviceKind.touch,
    );
    await touch.up();
    await tester.pump();
    expect(key.currentState!.touchSelectionChromeVisible, isTrue);
    await tester.pump();
    expect(find.byType(CompositedTransformFollower), findsNWidgets(2));

    key.currentState!.hideTouchSelectionChrome();
    await tester.pump();
    expect(key.currentState!.touchSelectionChromeVisible, isFalse);
    expect(find.byType(CompositedTransformFollower), findsNothing);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('off-screen touch endpoints hide without pinning the span',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final document = _document(
      List<String>.generate(100, (index) => 'row $index'),
    );
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection(
        anchor: document.positionAt(0, 1),
        head: document.positionAt(99, 2),
      ),
    );
    final session = HomericTextInputSession(controller: controller);
    final key = GlobalKey<HomericEditableDocumentState>();
    addTearDown(session.dispose);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_editableDocument(controller, session, key: key));
    await tester.pump();
    key.currentState!.showTouchSelectionChrome();
    await tester.pump();
    await tester.pump();

    expect(key.currentState!.touchSelectionChromeVisible, isTrue);
    expect(key.currentState!.debugTouchStartHandleVisible, isTrue);
    expect(key.currentState!.debugTouchEndHandleVisible, isFalse);
    expect(
      find
          .byType(HomericEditableParagraph, skipOffstage: false)
          .evaluate()
          .length,
      lessThan(25),
    );

    final startTarget = tester.widget<CompositedTransformTarget>(find.byKey(
      const ValueKey<(HomericSelectionEndpoint, String)>(
        (HomericSelectionEndpoint.start, 'block-0'),
      ),
    ));
    final startHandle = find.byWidgetPredicate(
      (widget) =>
          widget is CompositedTransformFollower &&
          identical(widget.link, startTarget.link),
    );
    final drag = await tester.startGesture(
      tester.getCenter(find.descendant(
        of: startHandle,
        matching: find.byType(GestureDetector),
      )),
      kind: PointerDeviceKind.touch,
    );
    await drag.moveBy(const Offset(24, 24));
    await tester.pump();
    expect(key.currentState!.pointerSelectionDragActive, isTrue,
        reason: 'the canonical stationary endpoint stays usable off-screen');
    expect(key.currentState!.debugTouchMovingEndpoint,
        HomericSelectionEndpoint.start);
    await drag.up();
    await tester.pump();
    expect(key.currentState!.pointerSelectionDragActive, isFalse);

    final reached = key.currentState!.scrollToBlock('block-99');
    for (var frame = 0; frame < 10; frame++) {
      await tester.pump();
    }
    expect(await reached, HomericScrollToBlockResult.reached);
    await tester.pump();

    expect(key.currentState!.touchSelectionChromeVisible, isTrue);
    expect(key.currentState!.debugTouchStartHandleVisible, isFalse);
    expect(key.currentState!.debugTouchEndHandleVisible, isTrue);
    expect(
      find
          .byType(HomericEditableParagraph, skipOffstage: false)
          .evaluate()
          .length,
      lessThan(25),
    );
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('stationary host recycling preserves a canonical handle drag',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final document = _document(
      List<String>.generate(100, (index) => 'row $index'),
    );
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection(
        anchor: document.positionAt(0, 1),
        head: document.positionAt(99, 2),
      ),
    );
    final session = HomericTextInputSession(controller: controller);
    final key = GlobalKey<HomericEditableDocumentState>();
    final stationaryOwner = Object();
    final stationaryLink = LayerLink();
    addTearDown(session.dispose);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_editableDocument(controller, session, key: key));
    await tester.pump();
    key.currentState!.registerSelectionHost(
      'block-99',
      owner: stationaryOwner,
      globalRect: () => const Rect.fromLTWH(0, 10000, 100, 20),
      hitTest: (_) => null,
      wordRangeAt: (_) => null,
      globalRangeRects: (_) => null,
      activeCaretGeometry: () => null,
      magnifierInfo: (_) => null,
      selectionEndpointGeometry: (_, __, ___) => (
        globalRect: const Rect.fromLTWH(0, 10000, 1, 20),
        layoutGeneration: 1,
        layerLink: stationaryLink,
        textDirection: TextDirection.ltr,
      ),
    );
    key.currentState!.showTouchSelectionChrome();
    await tester.pump();
    await tester.pump(SelectionOverlay.fadeDuration);

    final startTarget = tester.widget<CompositedTransformTarget>(find.byKey(
      const ValueKey<(HomericSelectionEndpoint, String)>(
        (HomericSelectionEndpoint.start, 'block-0'),
      ),
    ));
    final startHandle = find.byWidgetPredicate(
      (widget) =>
          widget is CompositedTransformFollower &&
          identical(widget.link, startTarget.link),
    );
    final drag = await tester.startGesture(
      tester.getCenter(find.descendant(
        of: startHandle,
        matching: find.byType(GestureDetector),
      )),
      kind: PointerDeviceKind.touch,
    );
    await drag.moveBy(const Offset(24, 24));
    await tester.pump();
    expect(key.currentState!.pointerSelectionDragActive, isTrue);

    key.currentState!.unregisterSelectionHost('block-99', stationaryOwner);
    await tester.pump();
    expect(key.currentState!.pointerSelectionDragActive, isTrue,
        reason: 'row recycling must clear only the optional geometry witness');
    key.currentState!.selectionHostLayoutChanged(
      'block-99',
      owner: stationaryOwner,
      layoutGeneration: 2,
    );
    expect(key.currentState!.pointerSelectionDragActive, isTrue,
        reason: 'a detached host cannot revoke the canonical drag later');

    await drag.up();
    await tester.pump();
    expect(key.currentState!.pointerSelectionDragActive, isFalse);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('Android long press selects and extends by visible words',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final document = _document(const <String>['alpha beta']);
    final controller = HomericEditorController(document: document);
    final session = HomericTextInputSession(controller: controller);
    final key = GlobalKey<HomericEditableDocumentState>();
    addTearDown(session.dispose);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_editableDocument(controller, session, key: key));
    await tester.pump();
    final paragraph = find.byType(HomericParagraph);
    final geometry = ParagraphGeometry(
      tester.renderObject<RenderHomericParagraph>(paragraph),
    );
    final origin = tester.getTopLeft(paragraph);
    final alpha = origin +
        geometry
            .rectsForRange(
              DocRange(const DocOffset(0), const DocOffset(5)),
            )
            .value
            .first
            .toRect()
            .center;
    final beta = origin +
        geometry
            .rectsForRange(
              DocRange(const DocOffset(6), const DocOffset(10)),
            )
            .value
            .first
            .toRect()
            .center;
    expect(geometry.positionForPoint(beta - origin).value.value,
        greaterThanOrEqualTo(6));
    final gesture = await tester.startGesture(
      alpha,
      kind: PointerDeviceKind.touch,
    );
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 1));

    expect(
      key.currentState!.selectionFragmentForBlock('block-0'),
      const BlockTextSelection(anchor: 0, head: 5),
    );
    expect(key.currentState!.touchSelectionChromeVisible, isTrue);

    await gesture.moveTo(beta);
    await tester.pump();
    expect(key.currentState!.debugTouchMagnifierVisible, isTrue);
    final extended = key.currentState!.selectionFragmentForBlock('block-0')!;
    expect((extended.start, extended.end), (0, 10));
    await gesture.up();
    await tester.pump();
    expect(key.currentState!.pointerSelectionDragActive, isFalse);
    expect(key.currentState!.debugTouchMagnifierVisible, isFalse);

    final cancelled = await tester.startGesture(
      alpha,
      kind: PointerDeviceKind.touch,
    );
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 1));
    await cancelled.moveTo(beta);
    await tester.pump();
    expect(key.currentState!.pointerSelectionDragActive, isTrue);
    expect(key.currentState!.debugTouchMagnifierVisible, isTrue);
    final selectionBeforeCancel = controller.selection;
    await cancelled.cancel();
    await tester.pump();
    expect(key.currentState!.pointerSelectionDragActive, isFalse);
    expect(key.currentState!.debugTouchMagnifierVisible, isFalse);
    await cancelled.moveTo(alpha);
    await tester.pump();
    expect(controller.selection, selectionBeforeCancel,
        reason: 'retained movement after cancellation is inert');

    final interrupted = await tester.startGesture(
      alpha,
      kind: PointerDeviceKind.touch,
    );
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 1));
    await interrupted.moveTo(beta);
    await tester.pump();
    expect(key.currentState!.pointerSelectionDragActive, isTrue);
    expect(key.currentState!.debugTouchMagnifierVisible, isTrue);
    expect(session.isAttached, isTrue);
    final retainedSelection = controller.selection;

    tester.binding.handleAppLifecycleStateChanged(
      AppLifecycleState.inactive,
    );
    await tester.pump();
    expect(key.currentState!.pointerSelectionDragActive, isFalse);
    expect(key.currentState!.debugTouchMagnifierVisible, isFalse);
    expect(key.currentState!.touchSelectionChromeVisible, isFalse);
    // Like Flutter's own text fields on phones, the editor keeps focus and
    // platform input while backgrounded, so a keyboard that leaves the app
    // (Wispr Flow records in its own app) can insert on return.
    expect(key.currentState!.hasEditingFocus, isTrue);
    expect(session.isAttached, isTrue);

    tester.binding.handleAppLifecycleStateChanged(
      AppLifecycleState.resumed,
    );
    await interrupted.moveTo(alpha);
    await interrupted.up();
    await tester.pump();
    expect(controller.selection, retainedSelection,
        reason: 'the interrupted drag stays inert after resume');
    expect(session.isAttached, isTrue);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('touch start handle crosses its stationary endpoint',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final document = _document(const <String>['alpha beta']);
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection(
        anchor: document.positionAt(0, 0),
        head: document.positionAt(0, 5),
      ),
    );
    final session = HomericTextInputSession(controller: controller);
    final key = GlobalKey<HomericEditableDocumentState>();
    addTearDown(session.dispose);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_editableDocument(controller, session, key: key));
    await tester.pump();
    key.currentState!.showTouchSelectionChrome();
    await tester.pump();
    await tester.pump(SelectionOverlay.fadeDuration);
    final paragraph = find.byType(HomericParagraph);
    final geometry = ParagraphGeometry(
      tester.renderObject<RenderHomericParagraph>(paragraph),
    );
    final origin = tester.getTopLeft(paragraph);
    final beta = origin +
        geometry
            .rectsForRange(
              DocRange(const DocOffset(6), const DocOffset(10)),
            )
            .value
            .first
            .toRect()
            .center;
    final alpha = origin +
        geometry
            .rectsForRange(
              DocRange(const DocOffset(0), const DocOffset(5)),
            )
            .value
            .first
            .toRect()
            .centerLeft;
    final stationary = origin +
        geometry
            .caretRect(
              const DocOffset(5),
            )
            .value
            .center;
    final handles = find.byType(CompositedTransformFollower);
    expect(handles, findsNWidgets(2));
    final startTarget = tester.widget<CompositedTransformTarget>(find.byKey(
      const ValueKey<(HomericSelectionEndpoint, String)>(
        (HomericSelectionEndpoint.start, 'block-0'),
      ),
    ));
    final endTarget = tester.widget<CompositedTransformTarget>(find.byKey(
      const ValueKey<(HomericSelectionEndpoint, String)>(
        (HomericSelectionEndpoint.end, 'block-0'),
      ),
    ));
    final startHandle = find.byWidgetPredicate(
      (widget) =>
          widget is CompositedTransformFollower &&
          identical(widget.link, startTarget.link),
    );
    expect(startHandle, findsOneWidget);
    final startHandleGesture = find.descendant(
      of: startHandle,
      matching: find.byType(GestureDetector),
    );
    expect(startHandleGesture, findsOneWidget);
    final drag = await tester.startGesture(
      tester.getCenter(startHandleGesture),
      kind: PointerDeviceKind.touch,
    );
    await drag.moveBy(const Offset(0, 24));
    await tester.pump();
    expect(key.currentState!.pointerSelectionDragActive, isTrue);
    await drag.moveTo(stationary);
    await tester.pump();
    expect(controller.selection!.isCollapsed, isTrue);
    expect(key.currentState!.debugTouchStartHandleVisible, isTrue,
        reason: 'the moving physical start handle remains visible at crossing');
    expect(key.currentState!.debugTouchEndHandleVisible, isTrue,
        reason: 'both physical links stay mounted until the drag completes');
    await drag.moveTo(beta);
    await tester.pump();
    await tester.pump();

    var selection = key.currentState!.selectionFragmentForBlock('block-0')!;
    expect(selection.anchor, 5);
    expect(selection.head, greaterThan(5));
    final crossedStartTarget =
        tester.widget<CompositedTransformTarget>(find.byKey(
      const ValueKey<(HomericSelectionEndpoint, String)>(
        (HomericSelectionEndpoint.start, 'block-0'),
      ),
    ));
    final crossedEndTarget =
        tester.widget<CompositedTransformTarget>(find.byKey(
      const ValueKey<(HomericSelectionEndpoint, String)>(
        (HomericSelectionEndpoint.end, 'block-0'),
      ),
    ));
    expect(crossedStartTarget.link, same(endTarget.link),
        reason: 'the stationary endpoint keeps the physical end-handle link');
    expect(crossedEndTarget.link, same(startTarget.link),
        reason: 'the dragged physical start handle follows the moving head');
    expect(key.currentState!.debugTouchMagnifierVisible, isTrue);

    await drag.moveTo(alpha);
    await tester.pump();
    await tester.pump();
    selection = key.currentState!.selectionFragmentForBlock('block-0')!;
    expect(selection.anchor, 5);
    expect(selection.head, lessThan(5));
    expect(
      tester
          .widget<CompositedTransformTarget>(find.byKey(
            const ValueKey<(HomericSelectionEndpoint, String)>(
              (HomericSelectionEndpoint.start, 'block-0'),
            ),
          ))
          .link,
      same(startTarget.link),
      reason: 'crossing back restores the moving start-handle target',
    );
    await drag.up();
    await tester.pump();
    expect(key.currentState!.pointerSelectionDragActive, isFalse);
    expect(key.currentState!.debugTouchMagnifierVisible, isFalse);

    controller.setSelection(HomericSelection(
      anchor: controller.document.positionAt(0, 5),
      head: controller.document.positionAt(0, 10),
    ));
    await tester.pump();
    await tester.pump(SelectionOverlay.fadeDuration);
    final currentEndTarget =
        tester.widget<CompositedTransformTarget>(find.byKey(
      const ValueKey<(HomericSelectionEndpoint, String)>(
        (HomericSelectionEndpoint.end, 'block-0'),
      ),
    ));
    final endHandle = find.byWidgetPredicate(
      (widget) =>
          widget is CompositedTransformFollower &&
          identical(widget.link, currentEndTarget.link),
    );
    final endHandleGesture = find.descendant(
      of: endHandle,
      matching: find.byType(GestureDetector),
    );
    final reverseDrag = await tester.startGesture(
      tester.getCenter(endHandleGesture),
      kind: PointerDeviceKind.touch,
    );
    await reverseDrag.moveBy(const Offset(0, 24));
    await tester.pump();
    await reverseDrag.moveTo(stationary);
    await tester.pump();
    expect(controller.selection!.isCollapsed, isTrue);
    expect(key.currentState!.debugTouchStartHandleVisible, isTrue,
        reason: 'both physical links stay mounted until the drag completes');
    expect(key.currentState!.debugTouchEndHandleVisible, isTrue,
        reason: 'the moving physical end handle remains visible at crossing');
    await reverseDrag.moveTo(alpha);
    await tester.pump();
    await tester.pump();
    selection = key.currentState!.selectionFragmentForBlock('block-0')!;
    expect(selection.anchor, 5);
    expect(selection.head, lessThan(5));
    expect(
      tester
          .widget<CompositedTransformTarget>(find.byKey(
            const ValueKey<(HomericSelectionEndpoint, String)>(
              (HomericSelectionEndpoint.start, 'block-0'),
            ),
          ))
          .link,
      same(endTarget.link),
      reason: 'the dragged physical end handle follows the moving head',
    );
    expect(
      tester
          .widget<CompositedTransformTarget>(find.byKey(
            const ValueKey<(HomericSelectionEndpoint, String)>(
              (HomericSelectionEndpoint.end, 'block-0'),
            ),
          ))
          .link,
      same(startTarget.link),
      reason: 'the stationary endpoint keeps the physical start-handle link',
    );
    await reverseDrag.up();
    await tester.pump();
    expect(key.currentState!.pointerSelectionDragActive, isFalse);

    controller.setSelection(HomericSelection(
      anchor: controller.document.positionAt(0, 0),
      head: controller.document.positionAt(0, 5),
    ));
    await tester.pump();
    await tester.pump(SelectionOverlay.fadeDuration);
    final interrupted = await tester.startGesture(
      tester.getCenter(startHandleGesture),
      kind: PointerDeviceKind.touch,
    );
    await interrupted.moveBy(const Offset(0, 24));
    await tester.pump();
    expect(key.currentState!.pointerSelectionDragActive, isTrue);
    expect(key.currentState!.debugTouchMovingEndpoint,
        HomericSelectionEndpoint.start);
    expect(key.currentState!.debugTouchMagnifierVisible, isTrue);
    expect(controller.replaceSelection('X'), isTrue);
    await tester.pump();
    expect(key.currentState!.pointerSelectionDragActive, isFalse);
    expect(key.currentState!.debugTouchMovingEndpoint, isNull);
    expect(key.currentState!.debugTouchMagnifierVisible, isFalse);
    await interrupted.up();
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('touch handle release resyncs a collapsed single-child overlay',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final document = _document(const <String>['alpha beta']);
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection(
        anchor: document.positionAt(0, 0),
        head: document.positionAt(0, 5),
      ),
    );
    final session = HomericTextInputSession(controller: controller);
    final focusNode = FocusNode();
    final key = GlobalKey<HomericEditableDocumentState>();
    addTearDown(focusNode.dispose);
    addTearDown(session.dispose);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_withOverlay(SizedBox(
      width: 500,
      height: 300,
      child: HomericEditableDocument(
        key: key,
        controller: controller,
        inputSession: session,
        child: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: 500,
            child: HomericEditableParagraph(
              controller: controller,
              inputSession: session,
              blockId: 'block-0',
              focusNode: focusNode,
              resolveStyle: (_) => _style,
            ),
          ),
        ),
      ),
    )));
    await tester.pump();
    focusNode.requestFocus();
    await tester.pump();
    expect(session.activeBlockId, 'block-0');
    key.currentState!.showTouchSelectionChrome();
    await tester.pump();
    await tester.pump(SelectionOverlay.fadeDuration);

    final paragraph = find.byType(HomericParagraph);
    final geometry = ParagraphGeometry(
      tester.renderObject<RenderHomericParagraph>(paragraph),
    );
    final stationary = tester.getTopLeft(paragraph) +
        geometry.caretRect(const DocOffset(5)).value.center;
    final startTarget = tester.widget<CompositedTransformTarget>(find.byKey(
      const ValueKey<(HomericSelectionEndpoint, String)>(
        (HomericSelectionEndpoint.start, 'block-0'),
      ),
    ));
    final startHandle = find.byWidgetPredicate(
      (widget) =>
          widget is CompositedTransformFollower &&
          identical(widget.link, startTarget.link),
    );
    final rawHandle = tester.widget<RawGestureDetector>(find.descendant(
      of: startHandle,
      matching: find.byWidgetPredicate(
        (widget) =>
            widget is RawGestureDetector &&
            widget.gestures.containsKey(PanGestureRecognizer),
      ),
    ));
    final factory = rawHandle.gestures[PanGestureRecognizer]!;
    final recognizer = factory.constructor() as PanGestureRecognizer;
    factory.initializer(recognizer);
    addTearDown(recognizer.dispose);
    final handleCenter = tester.getCenter(startHandle);
    recognizer.onStart!(DragStartDetails(
      globalPosition: handleCenter,
      kind: PointerDeviceKind.touch,
    ));
    recognizer.onUpdate!(DragUpdateDetails(
      globalPosition: stationary,
      delta: stationary - handleCenter,
    ));
    await tester.pump();
    expect(key.currentState!.pointerSelectionDragActive, isTrue);
    expect(controller.selection!.isCollapsed, isTrue);
    expect(key.currentState!.debugTouchStartHandleVisible, isTrue);
    expect(key.currentState!.debugTouchEndHandleVisible, isTrue,
        reason: 'drag-time physical endpoint mapping remains until release');
    expect(find.byType(AdaptiveTextSelectionToolbar), findsNothing);

    recognizer.onEnd!(DragEndDetails());
    await tester.pump();
    await tester.pump();
    expect(key.currentState!.pointerSelectionDragActive, isFalse);
    expect(key.currentState!.debugTouchStartHandleVisible, isTrue);
    expect(key.currentState!.debugTouchEndHandleVisible, isFalse,
        reason: 'release must resync the collapsed caret overlay');
    expect(find.byType(AdaptiveTextSelectionToolbar), findsOneWidget,
        reason: 'letting go of a handle brings the edit menu back');
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets(
      'iOS keeps the caret through an app switch and takes a keyboard '
      'dictation of several paragraphs on return', (tester) async {
    // Wispr Flow's keyboard opens its own app to record, then inserts the
    // transcript into the field the writer left once they come back.
    TextInputConnection.debugResetId();
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final document = _document(const <String>['alpha beta']);
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection.collapsed(document.positionAt(0, 1)),
    );
    final session = HomericTextInputSession(controller: controller);
    final key = GlobalKey<HomericEditableDocumentState>();
    addTearDown(session.dispose);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_editableDocument(controller, session, key: key));
    await tester.pump();
    final paragraph = find.byKey(const ValueKey('homeric-editable-block-0'));
    await tester.tapAt(tester.getTopLeft(paragraph) + const Offset(15, 7));
    await tester.pump();
    expect(session.isAttached, isTrue);
    controller.setSelection(
      HomericSelection.collapsed(document.positionAt(0, 10)),
    );
    await tester.pump();

    for (final state in const <AppLifecycleState>[
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
      await tester.pump();
    }
    expect(key.currentState!.hasEditingFocus, isTrue);
    expect(session.isAttached, isTrue);

    final message = const JSONMessageCodec().encodeMessage(<String, Object?>{
      'method': 'TextInputClient.updateEditingStateWithDeltas',
      'args': <Object?>[
        1,
        <String, Object?>{
          'deltas': <Object?>[
            <String, Object?>{
              'oldText': '\nalpha beta',
              'deltaText': ' gamma.\n\nDelta.',
              'deltaStart': 11,
              'deltaEnd': 11,
              'selectionBase': 26,
              'selectionExtent': 26,
              'selectionAffinity': 'TextAffinity.downstream',
              'selectionIsDirectional': false,
              'composingBase': -1,
              'composingExtent': -1,
            },
          ],
        },
      ],
    });
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      'flutter/textinput',
      message,
      (_) {},
    );
    await tester.pump();
    await tester.pump();

    expect(
      controller.document.blocks.map((block) => block.text),
      <String>['alpha beta gamma.', '', 'Delta.'],
    );
    expect(session.isAttached, isTrue);
    expect(session.activeBlockId, controller.document.blocks.last.id,
        reason: 'typing continues after the inserted text');
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('desktop still blurs the editor when the app is backgrounded',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final document = _document(const <String>['alpha beta']);
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection.collapsed(document.positionAt(0, 1)),
    );
    final session = HomericTextInputSession(controller: controller);
    final key = GlobalKey<HomericEditableDocumentState>();
    addTearDown(session.dispose);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_editableDocument(controller, session, key: key));
    await tester.pump();
    final paragraph = find.byKey(const ValueKey('homeric-editable-block-0'));
    await tester.tapAt(tester.getTopLeft(paragraph) + const Offset(15, 7));
    await tester.pump();
    expect(session.isAttached, isTrue);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    expect(session.isAttached, isFalse);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('platform close revokes document drag while reattaching input',
      (tester) async {
    TextInputConnection.debugResetId();
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final document = _document(const <String>['alpha beta']);
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection.collapsed(document.positionAt(0, 1)),
    );
    final session = HomericTextInputSession(controller: controller);
    final key = GlobalKey<HomericEditableDocumentState>();
    addTearDown(session.dispose);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_editableDocument(controller, session, key: key));
    await tester.pump();
    final paragraph = find.byKey(const ValueKey('homeric-editable-block-0'));
    await tester.tapAt(tester.getTopLeft(paragraph) + const Offset(15, 7));
    await tester.pump();
    expect(session.isAttached, isTrue);
    controller.setSelection(HomericSelection(
      anchor: document.positionAt(0, 0),
      head: document.positionAt(0, 5),
    ));
    key.currentState!.showTouchSelectionChrome();
    await tester.pump();
    await tester.pump(SelectionOverlay.fadeDuration);

    final startTarget = tester.widget<CompositedTransformTarget>(find.byKey(
      const ValueKey<(HomericSelectionEndpoint, String)>(
        (HomericSelectionEndpoint.start, 'block-0'),
      ),
    ));
    final startHandle = find.byWidgetPredicate(
      (widget) =>
          widget is CompositedTransformFollower &&
          identical(widget.link, startTarget.link),
    );
    final handleGesture = find.descendant(
      of: startHandle,
      matching: find.byType(GestureDetector),
    );
    final drag = await tester.startGesture(
      tester.getCenter(handleGesture),
      kind: PointerDeviceKind.touch,
    );
    await drag.moveBy(const Offset(0, 24));
    await tester.pump();
    expect(key.currentState!.pointerSelectionDragActive, isTrue);
    expect(key.currentState!.debugTouchMovingEndpoint,
        HomericSelectionEndpoint.start);
    expect(key.currentState!.debugTouchMagnifierVisible, isTrue);
    final selectionBeforeClose = controller.selection;

    final message = const JSONMessageCodec().encodeMessage(<String, Object?>{
      'method': 'TextInputClient.onConnectionClosed',
      'args': <Object?>[1],
    });
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      'flutter/textinput',
      message,
      (_) {},
    );
    await tester.pump();

    expect(session.isAttached, isTrue);
    expect(key.currentState!.pointerSelectionDragActive, isFalse);
    expect(key.currentState!.debugTouchMovingEndpoint, isNull);
    expect(key.currentState!.debugTouchMagnifierVisible, isFalse);
    expect(key.currentState!.touchSelectionChromeVisible, isFalse);
    await drag.moveBy(const Offset(80, 0));
    await drag.up();
    await tester.pump();
    expect(controller.selection, selectionBeforeClose,
        reason: 'the retained physical drag is inert after platform close');
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('iOS handle drag outlives a relayout that moves nothing',
      (tester) async {
    // Sprintnotes lays a note out again whenever it rebuilds; a handle
    // touched then lost its drag, so a word could never grow on iPhone.
    final document = _document(const <String>['alpha beta gamma delta']);
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection(
        anchor: document.positionAt(0, 6),
        head: document.positionAt(0, 10),
      ),
    );
    final session = HomericTextInputSession(controller: controller);
    final key = GlobalKey<HomericEditableDocumentState>();
    addTearDown(session.dispose);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_editableDocument(controller, session, key: key));
    await tester.pump();
    key.currentState!.showTouchSelectionChrome();
    await tester.pump();
    await tester.pump(SelectionOverlay.fadeDuration);
    final paragraph = find.byType(HomericParagraph);
    final render = tester.renderObject<RenderHomericParagraph>(paragraph);
    final geometry = ParagraphGeometry(render);
    final origin = tester.getTopLeft(paragraph);
    Offset mid(int a, int b) =>
        origin +
        geometry
            .rectsForRange(DocRange(DocOffset(a), DocOffset(b)))
            .value
            .first
            .toRect()
            .center;
    expect(key.currentState!.debugTouchEndHandleVisible, isTrue);

    final endTarget = tester.widget<CompositedTransformTarget>(find.byKey(
      const ValueKey<(HomericSelectionEndpoint, String)>(
        (HomericSelectionEndpoint.end, 'block-0'),
      ),
    ));
    final endHandle = find.descendant(
      of: find.byWidgetPredicate((widget) =>
          widget is CompositedTransformFollower &&
          identical(widget.link, endTarget.link)),
      matching: find.byType(CustomPaint),
    );
    final handleAt = tester.getCenter(endHandle);
    final delta = mid(17, 22);
    final drag =
        await tester.startGesture(handleAt, kind: PointerDeviceKind.touch);
    await drag.moveBy(const Offset(4, 0));
    await tester.pump();
    expect(key.currentState!.pointerSelectionDragActive, isTrue);

    // The host rebuilds: the paragraph lays out again, the same.
    final generation = render.layoutGeneration;
    render.markNeedsLayout();
    await tester.pump();
    await tester.pump();
    expect(render.layoutGeneration, greaterThan(generation));
    expect(key.currentState!.pointerSelectionDragActive, isTrue);
    expect(key.currentState!.debugTouchEndHandleVisible, isTrue);

    await drag.moveTo(Offset(delta.dx, handleAt.dy));
    await tester.pump();
    await drag.up();
    await tester.pump();
    final fragment = key.currentState!.selectionFragmentForBlock('block-0')!;
    expect(fragment.start, 6);
    expect(fragment.end, greaterThan(17), reason: 'the drag grew the word');
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('iOS handles stand on the selected line', (tester) async {
    final document = _document(const <String>['alpha', 'beta gamma']);
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection(
        anchor: document.positionAt(1, 5),
        head: document.positionAt(1, 10),
      ),
    );
    final session = HomericTextInputSession(controller: controller);
    final key = GlobalKey<HomericEditableDocumentState>();
    addTearDown(session.dispose);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_editableDocument(controller, session, key: key));
    await tester.pump();
    key.currentState!.showTouchSelectionChrome();
    await tester.pump();
    await tester.pump(SelectionOverlay.fadeDuration);

    final paragraph = find.byType(HomericParagraph).at(1);
    final geometry = ParagraphGeometry(
      tester.renderObject<RenderHomericParagraph>(paragraph),
    );
    final origin = tester.getTopLeft(paragraph);
    Rect caret(int offset) =>
        geometry.caretRect(DocOffset(offset)).value.shift(origin);
    Rect handle(HomericSelectionEndpoint endpoint) {
      final target = tester.widget<CompositedTransformTarget>(find.byKey(
        ValueKey<(HomericSelectionEndpoint, String)>((endpoint, 'block-1')),
      ));
      return tester.getRect(find.descendant(
        of: find.byWidgetPredicate(
          (widget) =>
              widget is CompositedTransformFollower &&
              identical(widget.link, target.link),
        ),
        matching: find.byType(CustomPaint),
      ));
    }

    final start = caret(5);
    final end = caret(10);
    final startHandle = handle(HomericSelectionEndpoint.start);
    final endHandle = handle(HomericSelectionEndpoint.end);
    // The start handle's bar runs down the selected line to its foot, with
    // the knob above; the end handle's bar runs down to a knob below it.
    expect(startHandle.bottom, moreOrLessEquals(start.bottom, epsilon: 1));
    expect(startHandle.top, lessThan(start.top));
    expect(startHandle.center.dx, moreOrLessEquals(start.left, epsilon: 2));
    expect(endHandle.top, lessThanOrEqualTo(end.top + 1));
    expect(endHandle.bottom, greaterThan(end.bottom));
    expect(endHandle.center.dx, moreOrLessEquals(end.left, epsilon: 2));
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('touch handle keeps physical ownership across mounted rows',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final document = _document(const <String>['alpha', 'beta gamma']);
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection(
        anchor: document.positionAt(0, 0),
        head: document.positionAt(0, 5),
      ),
    );
    final session = HomericTextInputSession(controller: controller);
    final key = GlobalKey<HomericEditableDocumentState>();
    addTearDown(session.dispose);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_editableDocument(controller, session, key: key));
    await tester.pump();
    key.currentState!.showTouchSelectionChrome();
    await tester.pump();
    await tester.pump(SelectionOverlay.fadeDuration);

    final firstParagraph = find.byType(HomericParagraph).at(0);
    final secondParagraph = find.byType(HomericParagraph).at(1);
    final firstGeometry = ParagraphGeometry(
      tester.renderObject<RenderHomericParagraph>(firstParagraph),
    );
    final secondGeometry = ParagraphGeometry(
      tester.renderObject<RenderHomericParagraph>(secondParagraph),
    );
    final firstOrigin = tester.getTopLeft(firstParagraph);
    final secondOrigin = tester.getTopLeft(secondParagraph);
    final firstStart =
        firstOrigin + firstGeometry.caretRect(const DocOffset(0)).value.center;
    final secondWord = secondOrigin +
        secondGeometry
            .rectsForRange(
              DocRange(const DocOffset(5), const DocOffset(10)),
            )
            .value
            .first
            .toRect()
            .center;
    final startTarget = tester.widget<CompositedTransformTarget>(find.byKey(
      const ValueKey<(HomericSelectionEndpoint, String)>(
        (HomericSelectionEndpoint.start, 'block-0'),
      ),
    ));
    final startHandle = find.byWidgetPredicate(
      (widget) =>
          widget is CompositedTransformFollower &&
          identical(widget.link, startTarget.link),
    );
    final grip = tester.getCenter(find.descendant(
      of: startHandle,
      matching: find.byType(GestureDetector),
    ));
    final drag = await tester.startGesture(
      grip,
      kind: PointerDeviceKind.touch,
    );
    await drag.moveBy(const Offset(0, 24));
    await tester.pump();
    // The drag carries the selection point, which sits where the drag began
    // relative to the line, not under the fingertip.
    final held = grip.dy + 24 - firstStart.dy;
    await drag.moveTo(secondWord.translate(0, held));
    await tester.pump();
    await tester.pump();

    expect(key.currentState!.pointerSelectionDragActive, isTrue);
    final crossed = controller.document.resolve(controller.selection!.head);
    expect(crossed, isA<InlinePosition>());
    expect((crossed as InlinePosition).block.id, 'block-1');
    expect(
      tester
          .widget<CompositedTransformTarget>(find.byKey(
            const ValueKey<(HomericSelectionEndpoint, String)>(
              (HomericSelectionEndpoint.end, 'block-1'),
            ),
          ))
          .link,
      same(startTarget.link),
      reason: 'the moving physical handle retains one document-owned link',
    );

    await drag.moveTo(firstStart.translate(0, held));
    await tester.pump();
    await tester.pump();
    expect(controller.selection!.isCollapsed, isFalse);
    final returned = controller.document.resolve(controller.selection!.head);
    expect((returned as InlinePosition).block.id, 'block-0',
        reason: 'the original drag recognizer remains live after row crossing');
    await drag.up();
    await tester.pump();
    expect(key.currentState!.pointerSelectionDragActive, isFalse);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('platform close revokes paragraph drag while reattaching input',
      (tester) async {
    TextInputConnection.debugResetId();
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final document = _document(const <String>['alpha beta']);
    final controller = HomericEditorController(document: document);
    final session = HomericTextInputSession(controller: controller);
    final key = GlobalKey<HomericEditableDocumentState>();
    addTearDown(session.dispose);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_editableDocument(controller, session, key: key));
    await tester.pump();
    final paragraph = find.byType(HomericParagraph);
    final geometry = ParagraphGeometry(
      tester.renderObject<RenderHomericParagraph>(paragraph),
    );
    final origin = tester.getTopLeft(paragraph);
    final alpha = origin +
        geometry
            .rectsForRange(
              DocRange(const DocOffset(0), const DocOffset(5)),
            )
            .value
            .first
            .toRect()
            .center;
    final beta = origin +
        geometry
            .rectsForRange(
              DocRange(const DocOffset(6), const DocOffset(10)),
            )
            .value
            .first
            .toRect()
            .center;
    expect(
      await key.currentState!.settleFocusOnBlock('block-0'),
      HomericFocusSettlementResult.focused,
    );
    await tester.pump();
    expect(session.isAttached, isTrue);
    final gesture = await tester.startGesture(
      alpha,
      kind: PointerDeviceKind.touch,
    );
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 1));
    await gesture.moveTo(beta);
    await tester.pump();
    expect(key.currentState!.pointerSelectionDragActive, isTrue);
    expect(key.currentState!.debugTouchMagnifierVisible, isTrue);
    final selectionBeforeClose = controller.selection;

    final message = const JSONMessageCodec().encodeMessage(<String, Object?>{
      'method': 'TextInputClient.onConnectionClosed',
      'args': <Object?>[1],
    });
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      'flutter/textinput',
      message,
      (_) {},
    );
    await tester.pump();
    expect(session.isAttached, isTrue);
    expect(key.currentState!.pointerSelectionDragActive, isFalse);
    expect(key.currentState!.debugTouchMagnifierVisible, isFalse);

    await gesture.moveTo(alpha);
    await tester.pump();
    expect(controller.selection, selectionBeforeClose);
    expect(key.currentState!.debugTouchMagnifierVisible, isFalse);
    await gesture.up();
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('stationary endpoint relayout revokes document handle drag',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final document = _document(const <String>['alpha beta']);
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection(
        anchor: document.positionAt(0, 0),
        head: document.positionAt(0, 5),
      ),
    );
    final session = HomericTextInputSession(controller: controller);
    final key = GlobalKey<HomericEditableDocumentState>();
    addTearDown(session.dispose);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_editableDocument(controller, session, key: key));
    await tester.pump();
    key.currentState!.showTouchSelectionChrome();
    await tester.pump();
    await tester.pump(SelectionOverlay.fadeDuration);
    final startTarget = tester.widget<CompositedTransformTarget>(find.byKey(
      const ValueKey<(HomericSelectionEndpoint, String)>(
        (HomericSelectionEndpoint.start, 'block-0'),
      ),
    ));
    final startHandle = find.byWidgetPredicate(
      (widget) =>
          widget is CompositedTransformFollower &&
          identical(widget.link, startTarget.link),
    );
    final drag = await tester.startGesture(
      tester.getCenter(find.descendant(
        of: startHandle,
        matching: find.byType(GestureDetector),
      )),
      kind: PointerDeviceKind.touch,
    );
    await drag.moveBy(const Offset(0, 24));
    await tester.pump();
    expect(key.currentState!.pointerSelectionDragActive, isTrue);
    final selectionBeforeRelayout = controller.selection;

    await tester.pumpWidget(MediaQuery(
      data: const MediaQueryData(textScaler: TextScaler.linear(2)),
      child: _editableDocument(controller, session, key: key),
    ));
    await tester.pump();
    await tester.pump();
    expect(key.currentState!.pointerSelectionDragActive, isFalse);
    expect(key.currentState!.debugTouchMovingEndpoint, isNull);
    expect(key.currentState!.debugTouchMagnifierVisible, isFalse);
    await drag.moveBy(const Offset(80, 0));
    await tester.pump();
    expect(controller.selection, selectionBeforeRelayout,
        reason: 'the old handle capability is inert after relayout');
    await drag.up();
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('rotation revokes active document touch capabilities',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final document = _document(const <String>['alpha beta']);
    final controller = HomericEditorController(document: document);
    final session = HomericTextInputSession(controller: controller);
    final key = GlobalKey<HomericEditableDocumentState>();
    addTearDown(session.dispose);
    addTearDown(controller.dispose);
    tester.view
      ..physicalSize = const Size(500, 300)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(_editableDocument(controller, session, key: key));
    await tester.pump();
    final paragraph = find.byType(HomericParagraph);
    final geometry = ParagraphGeometry(
      tester.renderObject<RenderHomericParagraph>(paragraph),
    );
    final origin = tester.getTopLeft(paragraph);
    final alpha = origin +
        geometry
            .rectsForRange(
              DocRange(const DocOffset(0), const DocOffset(5)),
            )
            .value
            .first
            .toRect()
            .center;
    final beta = origin +
        geometry
            .rectsForRange(
              DocRange(const DocOffset(6), const DocOffset(10)),
            )
            .value
            .first
            .toRect()
            .center;
    final gesture = await tester.startGesture(
      alpha,
      kind: PointerDeviceKind.touch,
    );
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 1));
    await gesture.moveTo(beta);
    await tester.pump();
    expect(key.currentState!.pointerSelectionDragActive, isTrue);
    expect(key.currentState!.debugTouchMagnifierVisible, isTrue);
    final selectionBeforeRotation = controller.selection;

    tester.view.physicalSize = const Size(300, 500);
    await tester.pump();
    await tester.pump();
    expect(key.currentState!.pointerSelectionDragActive, isFalse);
    expect(key.currentState!.debugTouchMovingEndpoint, isNull);
    expect(key.currentState!.debugTouchMagnifierVisible, isFalse);
    await gesture.moveTo(alpha);
    await tester.pump();
    expect(key.currentState!.debugTouchMagnifierVisible, isFalse,
        reason: 'a retained long-press callback cannot revive the magnifier');
    await gesture.up();
    await tester.pump();
    expect(controller.selection, selectionBeforeRotation);
    debugDefaultTargetPlatformOverride = null;
  });

  for (final keyCase in <({String name, LogicalKeyboardKey key})>[
    (name: 'keyboard Enter', key: LogicalKeyboardKey.enter),
    (name: 'numpad Enter', key: LogicalKeyboardKey.numpadEnter),
  ]) {
    testWidgets('${keyCase.name} mounts and retargets the trailing block',
        (tester) async {
      await _expectBreakRetargetsAndAcceptsDelta(
        tester,
        trigger: () => tester.sendKeyEvent(keyCase.key),
      );
    });
  }

  testWidgets('TextInputAction.newline mounts and retargets the trailing block',
      (tester) async {
    TextInputConnection.debugResetId();
    final document = _document(<String>['alpha']);
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection.collapsed(document.positionAt(0, 2)),
    );
    final session = HomericTextInputSession(controller: controller);
    addTearDown(session.dispose);
    addTearDown(controller.dispose);

    final key = GlobalKey<HomericEditableDocumentState>();
    await tester.pumpWidget(_editableDocument(controller, session, key: key));
    await tester.pump();
    final paragraph = find.byKey(const ValueKey('homeric-editable-block-0'));
    await tester.tapAt(tester.getTopLeft(paragraph) + const Offset(15, 7));
    await tester.pump();
    controller.setSelection(
      HomericSelection.collapsed(controller.document.positionAt(0, 2)),
    );
    await _sendTextInputAction(
      tester.binding,
      1,
      'TextInputAction.newline',
    );
    expect(controller.document.blocks.map((block) => block.text),
        <String>['al', 'pha']);
    final trailingBlockId = controller.document.blocks.last.id;
    _insertAtStartThroughPlatform(session, oldText: 'pha', text: 'X');
    expect(controller.document.blocks.last.text, 'Xpha');
    await tester.pump();
    await tester.pump();

    expect(controller.document.blocks.map((block) => block.text),
        <String>['al', 'Xpha']);
    expect(controller.activeBlockId, trailingBlockId);
    expect(session.activeBlockId, trailingBlockId);
    expect(key.currentState!.focusedBlockId, trailingBlockId);
  });

  testWidgets('iOS Return keeps the typing client while the next row mounts',
      (tester) async {
    final key = GlobalKey<HomericEditableDocumentState>();
    final (controller, session) =
        await _focusFirstLine(tester, 'A letter', key: key);
    final client = session.debugDeltaCallback!;
    tester.testTextInput.log.clear();
    await _sendTextInputAction(tester.binding, 1, 'TextInputAction.newline');
    // iOS can follow the action with its delta for the same Return.
    // A second acknowledgement may race the next batch from UIKit.
    client([_typed('\nA letter', '\n')]);
    client([_typed('\n', 'I')]);
    await tester.pump();
    await tester.pump();
    client([_typed('\nI', ' remember')]);
    expect(controller.document.blocks.map((b) => b.text),
        ['A letter', 'I remember']);
    expect(session.debugDeltaCallback, same(client));
    final states = tester.testTextInput.log
        .where((call) => call.method == 'TextInput.setEditingState');
    expect(states.map((call) => (call.arguments as Map)['text']), ['\n']);
    expect(
      tester.testTextInput.log.map((call) => call.method),
      isNot(contains('TextInput.clearClient')),
    );
    expect(
        key.currentState!.focusedBlockId, controller.document.blocks.last.id);
    FocusManager.instance.primaryFocus!.unfocus();
    await tester.pump();
    expect(session.isAttached, isFalse);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('iOS preserves both sides of Return as rows scroll offscreen',
      (tester) async {
    final key = GlobalKey<HomericEditableDocumentState>();
    final (controller, session) =
        await _focusFirstLine(tester, 'Line 0', key: key);
    final client = session.debugDeltaCallback!;

    for (var i = 0; i < 32; i++) {
      final old = '\nLine $i';
      await _sendTextInputAction(tester.binding, 1, 'TextInputAction.newline');
      if (i.isEven) {
        client([
          _typed(old, '.'),
          _typed('$old.', '\n'),
          _typed('$old.\n', 'L'),
          _typed('$old.\nL', 'i'),
        ]);
        await tester.pump();
        client([_typed('\nLi', 'ne ${i + 1}')]);
      } else {
        client([_typed(old, '.'), _typed('$old.', '\n')]);
        // The keyboard sent Li before receiving the new block, then ne
        // before the editor could acknowledge Li.
        client([_typed('$old.\n', 'Li')]);
        await tester.pump();
        client([_typed('\n', 'ne')]);
        client([_typed('\nLine', ' ${i + 1}')]);
      }
      for (var frame = 0; frame < 8; frame++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(session.debugDeltaCallback, same(client), reason: 'Return $i');
      expect(controller.document.blocks.last.text, 'Line ${i + 1}');
    }
    expect(controller.document.blocks.map((b) => b.text),
        [for (var i = 0; i < 32; i++) 'Line $i.', 'Line 32']);
    expect(
        key.currentState!.focusedBlockId, controller.document.blocks.last.id);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(session.isAttached, isFalse);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('iOS types across a punctuation rewrite and a paragraph break',
      (tester) async {
    final (controller, session) = await _focusFirstLine(tester, 'How long..');
    const HomericSmartPunctuation().installOn(controller);
    final client = session.debugDeltaCallback!;
    client([_typed('\nHow long..', '.')]);
    expect(controller.document.blocks.single.text, 'How long…');
    await _sendTextInputAction(tester.binding, 1, 'TextInputAction.newline');
    // UIKit still holds three dots when Return lands. The first two
    // letters land after the ellipsis update but before the new block.
    client([_typed('\nHow long...', '\n')]);
    client([_typed('\nHow long…', 'S'), _typed('\nHow long…S', 'h')]);
    client([_typed('\n', 'e')]);
    client([_typed('\nShe', ' wrote')]);
    await tester.pump();
    expect(controller.document.blocks.map((b) => b.text),
        ['How long…', 'She wrote']);
    client([_typed('\nShe wrote', '-')]);
    client([_typed('\nShe wrote-', '-')]);
    client([_typed('\nShe wrote--', 'yes')]);
    expect(controller.document.blocks.last.text, 'She wrote—yes');
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('iOS joins once even with the first letters in the same batch',
      (tester) async {
    final (controller, session) = await _focusFirstLine(tester, 'Dawn.');
    final client = session.debugDeltaCallback!;
    await _sendTextInputAction(tester.binding, 1, 'TextInputAction.newline');
    client([_typed('\nDawn.', '\n')]);
    await tester.pump();
    await tester.pump();
    client([..._backspace('\n'), _typed('', ' ')]);
    client([_typed(' ', 'A')]);
    client([_typed('\nDawn. ', ' '), _typed('\nDawn.  ', 'c')]);
    client([_typed('\nDawn. A', 'old morning.')]);
    expect(controller.document.blocks.single.text, 'Dawn. A cold morning.');
    await tester.pump();
    await tester.pump();
    expect(session.debugDeltaCallback, same(client));
    await _sendTextInputAction(tester.binding, 1, 'TextInputAction.newline');
    await _sendTextInputAction(tester.binding, 1, 'TextInputAction.newline');
    client([
      _typed('\nDawn. A cold morning.', '\n'),
      _typed('\nDawn. A cold morning.\n', '\n')
    ]);
    client([
      ..._backspace('\nDawn. A cold morning.\n\n'),
      _typed('\nDawn. A cold morning.\n', 'Light.')
    ]);
    await tester.pump();
    expect(controller.document.blocks.map((b) => b.text),
        ['Dawn. A cold morning.', 'Light.']);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('iOS batches keep typing rules without echoing ordinary keys',
      (tester) async {
    final (controller, session) = await _focusFirstLine(tester, 'Wait.');
    const HomericSmartPunctuation().installOn(controller);
    final client = session.debugDeltaCallback!;
    tester.testTextInput.log.clear();
    client([_typed('\nWait.', '.'), _typed('\nWait..', '.')]);
    expect(controller.document.blocks.single.text, 'Wait…');
    client([_typed('\nWait…', ' '), _typed('\nWait… ', 'I')]);
    client([_typed('\nWait… I', "'"), _typed("\nWait… I'", 'm')]);
    expect(controller.document.blocks.single.text, 'Wait… I’m');
    final states = tester.testTextInput.log
        .where((call) => call.method == 'TextInput.setEditingState');
    expect(states.map((call) => (call.arguments as Map)['text']),
        ['\nWait…', '\nWait… I’m']);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('iOS Return replaces a selection and preserves the suffix',
      (tester) async {
    final (controller, session) = await _focusFirstLine(tester, 'A sea song');
    final doc = controller.document;
    controller.setSelection(HomericSelection(
      anchor: doc.positionAt(0, 1),
      head: doc.positionAt(0, 6),
    ));
    final client = session.debugDeltaCallback!;
    await _sendTextInputAction(tester.binding, 1, 'TextInputAction.newline');
    await _sendTextInputAction(tester.binding, 1, 'TextInputAction.newline');
    client([
      TextEditingDeltaReplacement(
        oldText: '\nA sea song',
        replacedRange: const TextRange(start: 2, end: 7),
        replacementText: '\n',
        selection: const TextSelection.collapsed(offset: 3),
        composing: TextRange.empty,
      ),
      _typed('\nA\nsong', '\n', at: 3),
      _typed('\nA\n\nsong', 'New ', at: 4),
    ]);
    await tester.pump();
    await tester.pump();
    expect(
        controller.document.blocks.map((b) => b.text), ['A', '', 'New song']);
    expect(session.debugDeltaCallback, same(client));
    // After a caret move, no event from the old paragraph may be replayed.
    controller.setSelection(
        HomericSelection.collapsed(controller.document.positionAt(2, 0)));
    client([_typed('\nA\n\nNew song', 'bad', at: 8)]);
    expect(controller.document.blocks.last.text, 'New song');
    client([_typed('\nNew song', 'A ', at: 1)]);
    expect(controller.document.blocks.last.text, 'A New song');
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('iOS Return cannot steal focus back after a blur',
      (tester) async {
    final (controller, session) = await _focusFirstLine(tester, 'End');
    await _sendTextInputAction(tester.binding, 1, 'TextInputAction.newline');
    session.debugDeltaCallback!([_typed('\nEnd', '\n')]);
    session.blur();
    await tester.pump();
    await tester.pump();
    expect(controller.document.blocks.map((b) => b.text), ['End', '']);
    expect(session.isAttached, isFalse);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('iOS typing can follow an action-only Return before its reply',
      (tester) async {
    final (controller, session) = await _focusFirstLine(tester, 'End');
    await _sendTextInputAction(tester.binding, 1, 'TextInputAction.newline');
    session.debugDeltaCallback!([_typed('\nEnd', 'B')]);
    await tester.pump();
    expect(controller.document.blocks.map((b) => b.text), ['End', 'B']);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('an iOS action without a text event expires with its client',
      (tester) async {
    final (controller, session) = await _focusFirstLine(tester, 'One');
    await _sendTextInputAction(tester.binding, 1, 'TextInputAction.newline');
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump();
    expect(controller.document.blocks.map((b) => b.text), ['One', '']);
    await _sendTextInputAction(tester.binding, 1, 'TextInputAction.newline');
    session.blur();
    await tester.pump(const Duration(milliseconds: 100));
    expect(controller.document.blocks.map((b) => b.text), ['One', '']);
    expect(session.isAttached, isFalse);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('two immediate newline actions survive pending-row settlement',
      (tester) async {
    TextInputConnection.debugResetId();
    final document = _document(<String>['alpha']);
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection.collapsed(document.positionAt(0, 2)),
    );
    final session = HomericTextInputSession(controller: controller);
    addTearDown(session.dispose);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_editableDocument(controller, session));
    await tester.pump();
    final paragraph = find.byKey(const ValueKey('homeric-editable-block-0'));
    await tester.tapAt(tester.getTopLeft(paragraph) + const Offset(15, 7));
    await tester.pump();
    controller.setSelection(
      HomericSelection.collapsed(controller.document.positionAt(0, 2)),
    );

    await _sendTextInputAction(
      tester.binding,
      1,
      'TextInputAction.newline',
    );
    await _sendTextInputAction(
      tester.binding,
      1,
      'TextInputAction.newline',
    );

    expect(controller.document.blocks.map((block) => block.text),
        <String>['al', '', 'pha']);
    expect(
      session.activeBlockId,
      controller.document.blocks.last.id,
      reason: 'each synchronous break must advance the platform shadow to '
          'the newest trailing block',
    );
    expect(controller.undo(), isTrue);
    expect(controller.document.blocks.map((block) => block.text),
        <String>['al', 'pha']);
    expect(controller.undo(), isTrue);
    expect(controller.document.blocks.map((block) => block.text),
        <String>['alpha']);
    expect(controller.undo(), isFalse);
  });

  testWidgets('two immediate hardware Enters survive pending-row settlement',
      (tester) async {
    final document = _document(<String>['alpha']);
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection.collapsed(document.positionAt(0, 2)),
    );
    final session = HomericTextInputSession(controller: controller);
    addTearDown(session.dispose);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_editableDocument(controller, session));
    await tester.pump();
    final paragraph = find.byKey(const ValueKey('homeric-editable-block-0'));
    await tester.tapAt(tester.getTopLeft(paragraph) + const Offset(15, 7));
    await tester.pump();
    controller.setSelection(
      HomericSelection.collapsed(controller.document.positionAt(0, 2)),
    );

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);

    expect(
      controller.document.blocks.map((block) => block.text),
      <String>['al', '', 'pha'],
      reason: 'a second physical Return must not disappear while the first '
          'split waits for its new row host',
    );
    expect(controller.undo(), isTrue);
    expect(controller.document.blocks.map((block) => block.text),
        <String>['al', 'pha']);
    expect(controller.undo(), isTrue);
    expect(controller.document.blocks.map((block) => block.text),
        <String>['alpha']);
    expect(controller.undo(), isFalse);
  });

  testWidgets(
      'Backspace at a new-block start joins before the trailing row mounts',
      (tester) async {
    // HOM-27: after Enter, caret sits at the start of the trailing block while
    // the platform connection is still on the pending-row delegate. Backspace
    // must join into the previous block and land the caret at its final step.
    final document = _document(<String>['alpha']);
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection.collapsed(document.positionAt(0, 2)),
    );
    final session = HomericTextInputSession(controller: controller);
    addTearDown(session.dispose);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_editableDocument(controller, session));
    await tester.pump();
    final paragraph = find.byKey(const ValueKey('homeric-editable-block-0'));
    await tester.tapAt(tester.getTopLeft(paragraph) + const Offset(15, 7));
    await tester.pump();
    controller.setSelection(
      HomericSelection.collapsed(controller.document.positionAt(0, 2)),
    );

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(
      controller.document.blocks.map((block) => block.text),
      <String>['al', 'pha'],
    );
    expect(
      controller.selection,
      HomericSelection.collapsed(controller.document.positionAt(1, 0)),
    );

    await tester.sendKeyEvent(LogicalKeyboardKey.backspace);

    expect(
      controller.document.blocks.map((block) => block.text),
      <String>['alpha'],
      reason: 'start-of-block Backspace during pending-row settlement must '
          'join into the previous block',
    );
    expect(
      controller.selection,
      HomericSelection.collapsed(controller.document.positionAt(0, 2)),
      reason: 'caret must land at the final step of the surviving block',
    );
  });

  testWidgets('pending-row newline stays inert during document drag',
      (tester) async {
    TextInputConnection.debugResetId();
    final document = _document(<String>['alpha']);
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection.collapsed(document.positionAt(0, 2)),
    );
    final session = HomericTextInputSession(controller: controller);
    final key = GlobalKey<HomericEditableDocumentState>();
    addTearDown(session.dispose);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_editableDocument(controller, session, key: key));
    await tester.pump();
    final paragraph = find.byKey(const ValueKey('homeric-editable-block-0'));
    await tester.tapAt(tester.getTopLeft(paragraph) + const Offset(15, 7));
    await tester.pump();
    controller.setSelection(
      HomericSelection.collapsed(controller.document.positionAt(0, 2)),
    );

    await _sendTextInputAction(
      tester.binding,
      1,
      'TextInputAction.newline',
    );
    final pendingBlockId = controller.document.blocks.last.id;
    key.currentState!.beginSelectionDrag();
    await _sendTextInputAction(
      tester.binding,
      1,
      'TextInputAction.newline',
    );

    expect(controller.document.blocks.map((block) => block.text),
        <String>['al', 'pha']);
    expect(session.activeBlockId, pendingBlockId);
    expect(session.isAttached, isTrue);
    expect(controller.undo(), isTrue);
    expect(controller.document.blocks.map((block) => block.text),
        <String>['alpha']);
    expect(controller.undo(), isFalse);
  });

  testWidgets('document drag suspends input and retargets only on release',
      (tester) async {
    final document = _document(List<String>.generate(50, (index) => '$index'));
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection.collapsed(document.positionAt(0, 1)),
    );
    final session = HomericTextInputSession(controller: controller);
    final key = GlobalKey<HomericEditableDocumentState>();
    addTearDown(session.dispose);
    addTearDown(controller.dispose);

    await tester.pumpWidget(Directionality(
      textDirection: TextDirection.ltr,
      child: HomericEditableDocument(
        key: key,
        controller: controller,
        inputSession: session,
        child: const SizedBox(),
      ),
    ));
    final firstDelegate = _CommandDelegate();
    final lastDelegate = _CommandDelegate();
    key.currentState!.registerCommandHost('block-0', firstDelegate);
    key.currentState!.registerCommandHost('block-49', lastDelegate);
    expect(session.attach(blockId: 'block-0', commandDelegate: firstDelegate),
        isTrue);

    key.currentState!.beginSelectionDrag();
    for (var index = 1; index < document.blockCount; index++) {
      controller.setSelection(HomericSelection(
        anchor: document.positionAt(0, 1),
        head: document.positionAt(index, 1),
      ));
      expect(session.activeBlockId, 'block-0');
    }

    expect(key.currentState!.endSelectionDrag(), isTrue);
    expect(session.activeBlockId, 'block-49');
    session.debugSelectorCallback!('moveRight:');
    expect(firstDelegate.invocations, 0);
    expect(lastDelegate.invocations, 1);
  });

  testWidgets('removing the composing block closes it before host retarget',
      (tester) async {
    final document = _document(<String>['a', 'b']);
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection.collapsed(document.positionAt(1, 1)),
    );
    final session = HomericTextInputSession(controller: controller);
    final key = GlobalKey<HomericEditableDocumentState>();
    addTearDown(session.dispose);
    addTearDown(controller.dispose);

    await tester.pumpWidget(Directionality(
      textDirection: TextDirection.ltr,
      child: HomericEditableDocument(
        key: key,
        controller: controller,
        inputSession: session,
        child: const SizedBox(),
      ),
    ));
    final leadingDelegate = _CommandDelegate();
    final removedDelegate = _CommandDelegate();
    key.currentState!
      ..registerCommandHost('block-0', leadingDelegate)
      ..registerCommandHost('block-1', removedDelegate);
    expect(
      session.attach(blockId: 'block-1', commandDelegate: removedDelegate),
      isTrue,
    );
    expect(
      controller.applyBlockEditBatch(
        blockId: 'block-1',
        edits: const <CanonicalTextEdit>[
          CanonicalTextEdit(1, 1, 'X'),
        ],
        selection: const BlockTextSelection.collapsed(2),
        composing: const BlockTextRange(1, 2),
      ),
      isTrue,
    );
    expect(controller.composing, isNotNull);

    final transaction = Transaction(controller.document)
      ..joinBlocks(controller.document.positionAfterBlock(0));
    expect(controller.applyTransaction(transaction), isTrue);

    expect(controller.composing, isNull);
    expect(controller.document.blocks.single.text, 'abX');
    expect(session.activeBlockId, 'block-0');
    session.debugSelectorCallback!('moveRight:');
    expect(removedDelegate.invocations, 0);
    expect(leadingDelegate.invocations, 1);
  });

  testWidgets('builder mounts a bounded natural-height window', (tester) async {
    final document = _document(
      List<String>.generate(3500, (index) => 'row $index'),
    );
    final controller = HomericEditorController(document: document);
    final session = HomericTextInputSession(controller: controller);
    addTearDown(session.dispose);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_withOverlay(
      SizedBox(
        width: 500,
        height: 300,
        child: HomericEditableDocument.builder(
          controller: controller,
          inputSession: session,
          cacheExtent: 100,
          estimatedBlockHeight: 30,
          blockBuilder: (context, block, focusNode) => SizedBox(
            key: ValueKey('content-${block.id}'),
            height: block.id == 'block-0' ? 70 : 30,
          ),
        ),
      ),
    ));

    expect(tester.getSize(find.byKey(const ValueKey('content-block-0'))).height,
        70);
    expect(find.byKey(const ValueKey('content-block-3499')), findsNothing);
    expect(find.byType(SizedBox).evaluate().length, lessThan(40));
  });

  testWidgets('grabber resolver changes invalidate off-screen row heights',
      (tester) async {
    final document =
        _document(List<String>.generate(40, (index) => 'row $index'));
    final controller = HomericEditorController(document: document);
    final session = HomericTextInputSession(controller: controller);
    final scrollController = ScrollController();
    final key = GlobalKey<HomericEditableDocumentState>();
    addTearDown(scrollController.dispose);
    addTearDown(session.dispose);
    addTearDown(controller.dispose);
    double initialCenter(BuildContext context, Block block) => 66;
    double changedCenter(BuildContext context, Block block) => 88;
    var resolver = initialCenter;
    late StateSetter rebuild;
    Widget build(double Function(BuildContext, Block) resolver) => SizedBox(
          width: 500,
          height: 180,
          child: HomericEditableDocument.builder(
            key: key,
            controller: controller,
            inputSession: session,
            scrollController: scrollController,
            cacheExtent: 0,
            estimatedBlockHeight: 44,
            blockGrabberCenterY: resolver,
            blockBuilder: (_, block, __) => SizedBox(
              key: ValueKey('height-content-${block.id}'),
              height: 30,
            ),
          ),
        );

    await tester.pumpWidget(_withOverlay(StatefulBuilder(
      builder: (_, setState) {
        rebuild = setState;
        return build(resolver);
      },
    )));
    await tester.pump();
    expect(key.currentState!.debugCachedBlockHeight(0), 88);
    expect(key.currentState!.debugCachedBlockHeight(1), 88);
    scrollController.jumpTo(1000);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('height-content-block-0')), findsNothing);
    rebuild(() {});
    await tester.pump();
    expect(key.currentState!.debugCachedBlockHeight(0), 88,
        reason: 'the same resolver must retain off-screen measurements');
    rebuild(() => resolver = changedCenter);
    await tester.pump();
    expect(key.currentState!.debugCachedBlockHeight(0), 44,
        reason: 'a changed resolver must discard stale off-screen heights');
    expect(key.currentState!.debugCachedBlockHeight(1), 44);
    final mountedContent = find.byWidgetPredicate((widget) =>
        widget is SizedBox &&
        widget.key is ValueKey<String> &&
        (widget.key! as ValueKey<String>).value.startsWith('height-content-'));
    expect(mountedContent, findsWidgets);
    for (final element in mountedContent.evaluate()) {
      final blockId = (element.widget.key! as ValueKey<String>)
          .value
          .replaceFirst('height-content-', '');
      final index = document.indexOfBlockId(blockId)!;
      expect(key.currentState!.debugCachedBlockHeight(index), 110,
          reason: 'mounted rows must record the new resolver geometry');
    }
  });

  testWidgets(
      'recycled unchanged paragraphs reuse layout while changed content misses',
      (tester) async {
    final document = _document(List<String>.generate(
      40,
      (index) => 'row $index with enough text to exercise paragraph layout',
    ));
    final controller = HomericEditorController(document: document);
    final session = HomericTextInputSession(controller: controller);
    final scrollController = ScrollController();
    addTearDown(scrollController.dispose);
    addTearDown(session.dispose);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_withOverlay(SizedBox(
      width: 500,
      height: 180,
      child: HomericEditableDocument.builder(
        controller: controller,
        inputSession: session,
        scrollController: scrollController,
        cacheExtent: 0,
        estimatedBlockHeight: 44,
        layoutRevision: const ('test-style', 14.0),
        blockBuilder: (context, block, focusNode) => HomericEditableParagraph(
          controller: controller,
          inputSession: session,
          blockId: block.id,
          focusNode: focusNode,
          resolveStyle: (_) => _style,
        ),
      ),
    )));
    await tester.pump();

    scrollController.jumpTo(scrollController.position.maxScrollExtent);
    await tester.pump();
    final unchangedProbe = HomericParagraphLayoutProbe.start();
    scrollController.jumpTo(0);
    await tester.pump();
    final unchanged = unchangedProbe.stop();
    expect(unchanged.countFor(HomericParagraphLayoutCategory.live), 0,
        reason: 'unchanged recycled rows should reclaim shaped paragraphs');

    scrollController.jumpTo(scrollController.position.maxScrollExtent);
    await tester.pump();
    expect(
      controller.applyBlockEditBatch(
        blockId: 'block-0',
        edits: const <CanonicalTextEdit>[CanonicalTextEdit(0, 0, 'changed ')],
        selection: const BlockTextSelection.collapsed(8),
        composing: null,
      ),
      isTrue,
    );
    final changedProbe = HomericParagraphLayoutProbe.start();
    scrollController.jumpTo(0);
    await tester.pump();
    final changed = changedProbe.stop();
    expect(changed.countFor(HomericParagraphLayoutCategory.live), 1,
        reason: 'the changed block must not reuse its stale paragraph');
  });

  testWidgets('deleting a mounted block cannot reinsert its detached shape',
      (tester) async {
    final document = _document(<String>['first', 'removed', 'last']);
    final controller = HomericEditorController(document: document);
    final session = HomericTextInputSession(controller: controller);
    final key = GlobalKey<HomericEditableDocumentState>();
    addTearDown(session.dispose);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_editableDocument(controller, session, key: key));
    await tester.pump();
    expect(
      find.byKey(const ValueKey('homeric-editable-block-1')),
      findsOneWidget,
    );
    expect(key.currentState!.debugParagraphLayoutCacheEntries, 0);

    final transaction = Transaction(controller.document)
      ..joinBlocks(controller.document.positionAfterBlock(0));
    expect(controller.applyTransaction(transaction), isTrue);
    await tester.pump();

    expect(
      find.byKey(const ValueKey('homeric-editable-block-1')),
      findsNothing,
    );
    expect(key.currentState!.debugParagraphLayoutCacheEntries, 0,
        reason: 'a deleted mounted row is no longer an allowed cache key');
  });

  testWidgets('far scroll reaches a stable block without eager mounting',
      (tester) async {
    final document = _document(
      List<String>.generate(1000, (index) => 'row $index'),
    );
    final controller = HomericEditorController(document: document);
    final session = HomericTextInputSession(controller: controller);
    final key = GlobalKey<HomericEditableDocumentState>();
    addTearDown(session.dispose);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_withOverlay(
      SizedBox(
        width: 500,
        height: 300,
        child: HomericEditableDocument.builder(
          key: key,
          controller: controller,
          inputSession: session,
          cacheExtent: 100,
          estimatedBlockHeight: 30,
          blockBuilder: (context, block, focusNode) => SizedBox(
            key: ValueKey('content-${block.id}'),
            height: 30,
          ),
        ),
      ),
    ));

    final result = key.currentState!.scrollToBlock('block-900');
    for (var frame = 0; frame < 10; frame++) {
      await tester.pump();
    }
    expect(await result, HomericScrollToBlockResult.reached);
    expect(find.byKey(const ValueKey('content-block-900')), findsOneWidget);
    expect(find.byKey(const ValueKey('content-block-0')), findsNothing);
  });

  testWidgets('debugMountedRowCount tracks lazy sliver rows without finders',
      (tester) async {
    final document = _document(
      List<String>.generate(700, (index) => 'row $index'),
    );
    final controller = HomericEditorController(document: document);
    final session = HomericTextInputSession(controller: controller);
    final key = GlobalKey<HomericEditableDocumentState>();
    addTearDown(session.dispose);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_withOverlay(SizedBox(
      width: 500,
      height: 300,
      child: HomericEditableDocument.builder(
        key: key,
        controller: controller,
        inputSession: session,
        cacheExtent: 100,
        estimatedBlockHeight: 30,
        blockBuilder: (context, block, focusNode) => SizedBox(
          key: ValueKey('content-${block.id}'),
          height: 30,
        ),
      ),
    )));
    await tester.pump();

    int mountedBlockRows() {
      var count = 0;
      for (var index = 0; index < document.blockCount; index++) {
        if (find
            .byKey(
              ValueKey('content-block-$index'),
              skipOffstage: false,
            )
            .evaluate()
            .isNotEmpty) {
          count++;
        }
      }
      return count;
    }

    expect(key.currentState!.debugMountedRowCount, lessThan(50));
    expect(key.currentState!.debugMountedRowCount, mountedBlockRows());

    final scrollable = tester.widget<Scrollable>(find.byType(Scrollable));
    scrollable.controller!
        .jumpTo(scrollable.controller!.position.maxScrollExtent);
    await tester.pump();
    expect(key.currentState!.debugMountedRowCount, lessThan(50));
    expect(key.currentState!.debugMountedRowCount, mountedBlockRows());
  });

  testWidgets('newer and cancelled block scrolls invalidate older requests',
      (tester) async {
    final document = _document(
      List<String>.generate(1000, (index) => 'row $index'),
    );
    final controller = HomericEditorController(document: document);
    final session = HomericTextInputSession(controller: controller);
    final key = GlobalKey<HomericEditableDocumentState>();
    addTearDown(session.dispose);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_withOverlay(SizedBox(
      width: 500,
      height: 300,
      child: HomericEditableDocument.builder(
        key: key,
        controller: controller,
        inputSession: session,
        cacheExtent: 100,
        estimatedBlockHeight: 30,
        blockBuilder: (context, block, focusNode) => SizedBox(
          key: ValueKey('content-${block.id}'),
          height: 30,
        ),
      ),
    )));

    final older = key.currentState!.scrollToBlockLatest('block-900');
    final newer = key.currentState!.scrollToBlockLatest('block-100');
    for (var frame = 0; frame < 10; frame++) {
      await tester.pump();
    }
    expect(await older, HomericScrollToBlockResult.stale);
    expect(await newer, HomericScrollToBlockResult.reached);

    final cancelled = key.currentState!.scrollToBlockLatest('block-800');
    key.currentState!.cancelPendingScrollToBlock();
    for (var frame = 0; frame < 3; frame++) {
      await tester.pump();
    }
    expect(await cancelled, HomericScrollToBlockResult.stale);
  });

  testWidgets('newer off-screen selection wins overlapping focus requests',
      (tester) async {
    final document = _document(
      List<String>.generate(100, (index) => 'row $index'),
    );
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection.collapsed(document.positionAt(50, 0)),
    );
    final session = HomericTextInputSession(controller: controller);
    final key = GlobalKey<HomericEditableDocumentState>();
    addTearDown(session.dispose);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_withOverlay(SizedBox(
      width: 500,
      height: 180,
      child: HomericEditableDocument.builder(
        key: key,
        controller: controller,
        inputSession: session,
        cacheExtent: 0,
        estimatedBlockHeight: 44,
        blockBuilder: (context, block, focusNode) => Focus(
          focusNode: focusNode,
          child: SizedBox(
            key: ValueKey('content-${block.id}'),
            height: 44,
          ),
        ),
      ),
    )));
    final middle = key.currentState!.scrollToBlock('block-50');
    for (var frame = 0; frame < 10; frame++) {
      await tester.pump();
    }
    expect(await middle, HomericScrollToBlockResult.reached);

    expect(
      key.currentState!.moveToDocumentBoundary(
        forward: true,
        extend: false,
      ),
      isTrue,
    );
    expect(
      key.currentState!.moveToDocumentBoundary(
        forward: false,
        extend: false,
      ),
      isTrue,
    );
    for (var frame = 0; frame < 20; frame++) {
      await tester.pump();
    }

    expect(controller.activeBlockId, 'block-0');
    expect(key.currentState!.focusedBlockId, 'block-0');
  });

  testWidgets('deep typing skips order rebuilds while structure updates them',
      (tester) async {
    final document = _document(
      List<String>.generate(1000, (index) => 'row $index'),
    );
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection.collapsed(document.positionAt(900, 3)),
    );
    final session = HomericTextInputSession(controller: controller);
    final key = GlobalKey<HomericEditableDocumentState>();
    addTearDown(session.dispose);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_withOverlay(SizedBox(
      width: 500,
      height: 180,
      child: HomericEditableDocument.builder(
        key: key,
        controller: controller,
        inputSession: session,
        cacheExtent: 0,
        estimatedBlockHeight: 44,
        blockBuilder: (context, block, focusNode) => const SizedBox(height: 44),
      ),
    )));
    final initialRebuilds = key.currentState!.debugHeightOrderRebuildCount;

    expect(
      controller.applyBlockEditBatch(
        blockId: 'block-900',
        edits: const <CanonicalTextEdit>[CanonicalTextEdit(3, 3, 'X')],
        selection: const BlockTextSelection.collapsed(4),
        composing: null,
      ),
      isTrue,
    );
    expect(key.currentState!.debugHeightOrderRebuildCount, initialRebuilds);

    expect(
      controller.insertParagraphBreak(trailingBlockId: 'split-block'),
      isTrue,
    );
    expect(
      key.currentState!.debugHeightOrderRebuildCount,
      initialRebuilds + 1,
    );

    expect(controller.deleteBackward(), isTrue);
    expect(
      key.currentState!.debugHeightOrderRebuildCount,
      initialRebuilds + 2,
    );

    expect(key.currentState!.moveBlockBy('block-900', -1), isTrue);
    expect(
      key.currentState!.debugHeightOrderRebuildCount,
      initialRebuilds + 3,
    );
  });

  testWidgets('external replacement outside active block preserves order cache',
      (tester) async {
    final document = _document(<String>['alpha', 'beta', 'gamma']);
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection.collapsed(document.positionAt(2, 2)),
    );
    final session = HomericTextInputSession(controller: controller);
    final key = GlobalKey<HomericEditableDocumentState>();
    addTearDown(session.dispose);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_withOverlay(SizedBox(
      width: 500,
      height: 180,
      child: HomericEditableDocument.builder(
        key: key,
        controller: controller,
        inputSession: session,
        cacheExtent: 0,
        estimatedBlockHeight: 44,
        blockBuilder: (context, block, focusNode) => SizedBox(
          height: 44,
          child: Text(block.text, key: ValueKey('text-${block.id}')),
        ),
      ),
    )));
    final initialRebuilds = key.currentState!.debugHeightOrderRebuildCount;
    final originalIds = controller.document.blocks.map((block) => block.id);
    final transaction = Transaction(controller.document)
      ..insertText(controller.document.positionAt(0, 5), '!');

    expect(controller.applyTransaction(transaction), isTrue);
    await tester.pump();

    expect(controller.document.blocks.map((block) => block.id), originalIds);
    expect(controller.activeBlockId, 'block-2');
    expect(
      key.currentState!.debugHeightOrderRebuildCount,
      initialRebuilds,
    );
    expect(find.text('alpha!'), findsOneWidget);
  });

  testWidgets('only the active off-screen row remains kept alive',
      (tester) async {
    final document = _document(
      List<String>.generate(100, (index) => 'row $index'),
    );
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection.collapsed(document.positionAt(0, 0)),
    );
    final session = HomericTextInputSession(controller: controller);
    final key = GlobalKey<HomericEditableDocumentState>();
    addTearDown(session.dispose);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_withOverlay(SizedBox(
      width: 500,
      height: 300,
      child: HomericEditableDocument.builder(
        key: key,
        controller: controller,
        inputSession: session,
        cacheExtent: 0,
        estimatedBlockHeight: 30,
        blockBuilder: (context, block, focusNode) => SizedBox(
          key: ValueKey('content-${block.id}'),
          height: 30,
        ),
      ),
    )));

    final result = key.currentState!.scrollToBlock('block-80');
    for (var frame = 0; frame < 10; frame++) {
      await tester.pump();
    }
    expect(await result, HomericScrollToBlockResult.reached);
    expect(
      find.byKey(
        const ValueKey('content-block-0'),
        skipOffstage: false,
      ),
      findsOneWidget,
    );
    expect(
      find.byKey(
        const ValueKey('content-block-1'),
        skipOffstage: false,
      ),
      findsNothing,
    );

    controller.setSelection(
      HomericSelection.collapsed(document.positionAt(80, 0)),
    );
    await tester.pump();
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -1));
    await tester.pump();
    expect(
      find.byKey(
        const ValueKey('content-block-0'),
        skipOffstage: false,
      ),
      findsNothing,
    );
  });

  testWidgets('one measured change above the viewport corrects its anchor once',
      (tester) async {
    final document = _document(
      List<String>.generate(60, (index) => 'row $index'),
    );
    final controller = HomericEditorController(document: document);
    final session = HomericTextInputSession(controller: controller);
    final scrollController = ScrollController();
    final changedHeight = ValueNotifier<double>(30);
    final key = GlobalKey<HomericEditableDocumentState>();
    addTearDown(changedHeight.dispose);
    addTearDown(scrollController.dispose);
    addTearDown(session.dispose);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_withOverlay(SizedBox(
      width: 500,
      height: 300,
      child: HomericEditableDocument.builder(
        key: key,
        controller: controller,
        inputSession: session,
        scrollController: scrollController,
        cacheExtent: 600,
        estimatedBlockHeight: 30,
        blockBuilder: (context, block, focusNode) => block.id == 'block-9'
            ? ValueListenableBuilder<double>(
                valueListenable: changedHeight,
                builder: (_, height, __) => SizedBox(
                  key: const ValueKey('content-block-9'),
                  height: height,
                ),
              )
            : const SizedBox(height: 30),
      ),
    )));
    final result = key.currentState!.scrollToBlock('block-20');
    for (var frame = 0; frame < 10; frame++) {
      await tester.pump();
    }
    expect(await result, HomericScrollToBlockResult.reached);
    expect(
      find.byKey(
        const ValueKey('content-block-9'),
        skipOffstage: false,
      ),
      findsOneWidget,
    );
    final before = scrollController.offset;

    changedHeight.value = 80;
    await tester.pump();
    await tester.pump();

    // The always-visible 44px reorder target is now the row's minimum height.
    expect(scrollController.offset, closeTo(before + 36, 0.01));
  });

  testWidgets('reorder preserves an unaffected visible viewport anchor',
      (tester) async {
    final document = _document(
      List<String>.generate(60, (index) => 'row $index'),
    );
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection.collapsed(document.positionAt(20, 0)),
    );
    final session = HomericTextInputSession(controller: controller);
    final key = GlobalKey<HomericEditableDocumentState>();
    addTearDown(session.dispose);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_withOverlay(SizedBox(
      width: 500,
      height: 300,
      child: HomericEditableDocument.builder(
        key: key,
        controller: controller,
        inputSession: session,
        cacheExtent: 100,
        estimatedBlockHeight: 44,
        blockBuilder: (context, block, focusNode) => SizedBox(
          key: ValueKey('content-${block.id}'),
          height: 30,
        ),
      ),
    )));
    final result = key.currentState!.scrollToBlock('block-20');
    for (var frame = 0; frame < 10; frame++) {
      await tester.pump();
    }
    expect(await result, HomericScrollToBlockResult.reached);
    final anchor = find.byKey(const ValueKey('content-block-20'));
    final beforeTop = tester.getTopLeft(anchor).dy;

    expect(key.currentState!.moveBlockBy('block-0', 59), isTrue);
    await tester.pump();
    await tester.pump();

    expect(tester.getTopLeft(anchor).dy, closeTo(beforeTop, 0.5));
    expect(controller.document.blocks.last.id, 'block-0');
  });

  testWidgets('structural rebuild preserves a stable visible viewport anchor',
      (tester) async {
    final document = _document(
      List<String>.generate(60, (index) => 'row $index'),
    );
    final controller = HomericEditorController(document: document);
    final session = HomericTextInputSession(controller: controller);
    final key = GlobalKey<HomericEditableDocumentState>();
    addTearDown(session.dispose);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_withOverlay(SizedBox(
      width: 500,
      height: 300,
      child: HomericEditableDocument.builder(
        key: key,
        controller: controller,
        inputSession: session,
        cacheExtent: 100,
        estimatedBlockHeight: 44,
        blockBuilder: (context, block, focusNode) => SizedBox(
          key: ValueKey('content-${block.id}'),
          height: 30,
        ),
      ),
    )));
    final result = key.currentState!.scrollToBlock('block-20');
    for (var frame = 0; frame < 10; frame++) {
      await tester.pump();
    }
    expect(await result, HomericScrollToBlockResult.reached);
    final anchor = find.byKey(const ValueKey('content-block-20'));
    final beforeTop = tester.getTopLeft(anchor).dy;

    final split = Transaction(controller.document)
      ..splitBlock(
        controller.document.positionAt(0, 0),
        trailingBlockId: 'inserted-above',
      );
    expect(controller.applyTransaction(split), isTrue);
    await tester.pump();
    await tester.pump();

    expect(tester.getTopLeft(anchor).dy, closeTo(beforeTop, 0.5));
    expect(controller.document.blocks[1].id, 'inserted-above');
  });

  testWidgets('global selection exposes directional fragments and empty wash',
      (tester) async {
    final document = _document(<String>['ab', '', 'cd']);
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection(
        anchor: document.positionAt(0, 1),
        head: document.positionAt(2, 1),
      ),
    );
    final session = HomericTextInputSession(controller: controller);
    final key = GlobalKey<HomericEditableDocumentState>();
    addTearDown(session.dispose);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_editableDocument(controller, session, key: key));
    await tester.pump();

    expect(
      key.currentState!.selectionFragmentForBlock('block-0'),
      const BlockTextSelection(anchor: 1, head: 2),
    );
    expect(
      key.currentState!.selectionFragmentForBlock('block-1'),
      const BlockTextSelection(anchor: 0, head: 0),
    );
    expect(
      key.currentState!.selectionFragmentForBlock('block-2'),
      const BlockTextSelection(anchor: 0, head: 1),
    );
    expect(key.currentState!.isBlockFullySelected('block-1'), isTrue);
    final blank = find.byKey(const ValueKey('homeric-empty-selection-block-1'));
    expect(blank, findsOneWidget);
    final blankSize = tester.getSize(blank);
    expect(blankSize.width, greaterThan(0));
    expect(blankSize.width, lessThanOrEqualTo(blankSize.height),
        reason: 'one selected line break should not tint the entire column');

    controller.setSelection(HomericSelection(
      anchor: document.positionAt(2, 1),
      head: document.positionAt(0, 1),
      affinity: HomericCaretAffinity.upstream,
    ));
    await tester.pump();
    expect(
      key.currentState!.selectionFragmentForBlock('block-0'),
      const BlockTextSelection(
        anchor: 2,
        head: 1,
        affinity: HomericCaretAffinity.upstream,
      ),
    );
    expect(
      key.currentState!.selectionFragmentForBlock('block-2'),
      const BlockTextSelection(
        anchor: 1,
        head: 0,
        affinity: HomericCaretAffinity.upstream,
      ),
    );
  });

  testWidgets('arrows and Shift arrows cross blocks without losing the anchor',
      (tester) async {
    final document = _document(<String>['ab', 'cd']);
    final controller = HomericEditorController(document: document);
    final session = HomericTextInputSession(controller: controller);
    final key = GlobalKey<HomericEditableDocumentState>();
    addTearDown(session.dispose);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_editableDocument(controller, session, key: key));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('homeric-editable-block-0')));
    controller.setSelection(
      HomericSelection.collapsed(controller.document.positionAt(0, 2)),
    );
    await tester.pump();

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    _expectSelectionHead(controller, blockId: 'block-1', offset: 0);
    expect(session.activeBlockId, 'block-1');
    expect(key.currentState!.focusedBlockId, 'block-1');

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump();
    _expectSelectionHead(controller, blockId: 'block-0', offset: 2);

    await _sendShiftArrow(tester, LogicalKeyboardKey.arrowRight);
    await tester.pump();
    final anchor = controller.document.positionAt(0, 2);
    expect(controller.selection?.anchor, anchor);
    _expectSelectionHead(controller, blockId: 'block-1', offset: 0);

    await _sendShiftArrow(tester, LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(controller.selection?.anchor, anchor);
    _expectSelectionHead(controller, blockId: 'block-1', offset: 1);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(controller.selection?.isCollapsed, isTrue);
    _expectSelectionHead(controller, blockId: 'block-1', offset: 1);
  });

  testWidgets('hidden blocks take no room and arrows step over them',
      (tester) async {
    final controller = HomericEditorController(
      document: _document(<String>['ab', 'hidden one', 'hidden two', 'cd']),
    );
    final session = HomericTextInputSession(controller: controller);
    final hidden = ValueNotifier<Set<String>>({'block-1', 'block-2'});
    addTearDown(session.dispose);
    addTearDown(controller.dispose);
    addTearDown(hidden.dispose);

    await tester.pumpWidget(
      _editableDocument(controller, session, hiddenBlockIds: hidden),
    );
    await tester.pump();
    expect(
        find.byKey(const ValueKey('homeric-editable-block-1')), findsNothing);
    expect(
        find.byKey(const ValueKey('homeric-editable-block-2')), findsNothing);
    final first =
        tester.getRect(find.byKey(const ValueKey('homeric-editable-block-0')));
    final last =
        tester.getRect(find.byKey(const ValueKey('homeric-editable-block-3')));
    // The last row stands one row below the first: the two hidden rows
    // hold no height.
    expect(last.top - first.top, moreOrLessEquals(kHomericBlockGrabberWidth));

    await tester.tap(find.byKey(const ValueKey('homeric-editable-block-0')));
    controller.setSelection(
      HomericSelection.collapsed(controller.document.positionAt(0, 1)),
    );
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    _expectSelectionHead(controller, blockId: 'block-3', offset: 1);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    _expectSelectionHead(controller, blockId: 'block-0', offset: 1);
    controller.setSelection(
      HomericSelection.collapsed(controller.document.positionAt(0, 2)),
    );
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    _expectSelectionHead(controller, blockId: 'block-3', offset: 0);

    // A step passes folded rows: the visible order changes by one place.
    final key = find.byType(HomericEditableDocument).evaluate().single
        as StatefulElement;
    final state = key.state as HomericEditableDocumentState;
    expect(state.moveBlockBy('block-3', -1), isTrue);
    await tester.pump();
    expect([for (final b in controller.document.blocks) b.id],
        ['block-3', 'block-0', 'block-1', 'block-2']);
    expect(state.moveBlockBy('block-3', 1), isTrue);
    await tester.pump();
    expect([for (final b in controller.document.blocks) b.id],
        ['block-0', 'block-3', 'block-1', 'block-2']);
    expect(controller.undo(), isTrue);
    expect(controller.undo(), isTrue);
    await tester.pump();

    // Revealed, the rows come back with their words.
    hidden.value = const {};
    await tester.pump();
    expect(
      find.byKey(const ValueKey('homeric-editable-block-1')),
      findsOneWidget,
    );
    expect(controller.document.blocks[1].text, 'hidden one');
  });

  for (final extend in [false, true]) {
    testWidgets(
        'vertical arrows cross single-line blocks and retain preferred x (extend=$extend)',
        (tester) async {
      final document = _document(<String>['ab', 'cd']);
      final controller = HomericEditorController(document: document);
      final session = HomericTextInputSession(controller: controller);
      addTearDown(session.dispose);
      addTearDown(controller.dispose);

      await tester.pumpWidget(_editableDocument(controller, session));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('homeric-editable-block-0')));
      controller.setSelection(
        HomericSelection.collapsed(controller.document.positionAt(0, 1)),
      );
      await tester.pump();

      final anchor = controller.selection!.anchor;
      if (extend) {
        await _sendShiftArrow(tester, LogicalKeyboardKey.arrowDown);
      } else {
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      }
      await tester.pump();
      _expectSelectionHead(controller, blockId: 'block-1', offset: 1);
      expect(controller.selection!.isCollapsed, !extend);
      if (extend) expect(controller.selection!.anchor, anchor);
      final preferredX = controller.preferredX;
      expect(preferredX, isNotNull);

      if (extend) {
        await _sendShiftArrow(tester, LogicalKeyboardKey.arrowUp);
      } else {
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      }
      await tester.pump();
      _expectSelectionHead(controller, blockId: 'block-0', offset: 1);
      expect(controller.selection!.isCollapsed, isTrue);
      expect(controller.preferredX, preferredX);
      if (extend) expect(controller.selection!.anchor, anchor);
    });
  }

  for (final extend in [false, true]) {
    testWidgets(
        'vertical arrows traverse consecutive empty blocks (extend=$extend)',
        (tester) async {
      final controller = HomericEditorController(
        document: _document(<String>['ab', '', '', 'cd']),
      );
      final session = HomericTextInputSession(controller: controller);
      addTearDown(session.dispose);
      addTearDown(controller.dispose);
      await tester.pumpWidget(_editableDocument(controller, session,
          baseStyle: const TextStyle(fontSize: 16, height: 1.7),
          paragraphSpec: const BlockParagraphSpec(lineHeight: 1.7)));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('homeric-editable-block-0')));
      controller.setSelection(HomericSelection.collapsed(
        controller.document.positionAt(0, 1),
      ));
      await tester.pump();
      final anchor = controller.selection!.anchor;
      for (final index in [1, 2, 3, 2, 1, 0]) {
        final current = controller.document.resolve(controller.selection!.head)
            as InlinePosition;
        final down =
            controller.document.indexOfBlockId(current.block.id)! < index;
        final key =
            down ? LogicalKeyboardKey.arrowDown : LogicalKeyboardKey.arrowUp;
        if (extend) {
          await _sendShiftArrow(tester, key);
        } else {
          await tester.sendKeyEvent(key);
        }
        await tester.pump();
        _expectSelectionHead(controller,
            blockId: 'block-$index', offset: index == 0 || index == 3 ? 1 : 0);
        if (extend) expect(controller.selection!.anchor, anchor);
      }
    });
  }

  testWidgets(
      'vertical movement restores the original column after a short line',
      (tester) async {
    final document = _document(['abcdef', 'x', 'ghijkl']);
    final controller = HomericEditorController(document: document);
    final session = HomericTextInputSession(controller: controller);
    addTearDown(session.dispose);
    addTearDown(controller.dispose);
    await tester.pumpWidget(_editableDocument(controller, session));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('homeric-editable-block-0')));
    controller
        .setSelection(HomericSelection.collapsed(document.positionAt(0, 4)));
    await tester.pump();
    for (final (index, offset) in [(1, 1), (2, 4), (1, 1), (0, 4)]) {
      final down = controller.selection!.head < document.positionAt(index, 0);
      await tester.sendKeyEvent(
          down ? LogicalKeyboardKey.arrowDown : LogicalKeyboardKey.arrowUp);
      await tester.pump();
      _expectSelectionHead(controller, blockId: 'block-$index', offset: offset);
    }
  });

  testWidgets('Down leaves a fully hidden paragraph from its canonical end',
      (tester) async {
    final document = _document(<String>['hidden', 'after']);
    final controller = HomericEditorController(
      document: document,
      decorations: DecorationSet.of([
        Decoration.replace('block-0', 0, 6, replacementLength: 0),
      ]),
    );
    final session = HomericTextInputSession(controller: controller);
    addTearDown(session.dispose);
    addTearDown(controller.dispose);
    await tester.pumpWidget(_withOverlay(SizedBox(
      width: 500,
      height: 300,
      child: HomericEditableDocument.builder(
        controller: controller,
        inputSession: session,
        blockBuilder: (context, block, focusNode) => ConstrainedBox(
          // A minimum row height reproduces the caret/layout mismatch without
          // relying on platform font metrics or a downloaded font fixture.
          constraints: const BoxConstraints(minHeight: 40),
          child: HomericEditableParagraph(
            controller: controller,
            inputSession: session,
            blockId: block.id,
            focusNode: focusNode,
            baseStyle: const TextStyle(fontSize: 8, height: 1),
            paragraphSpec: const BlockParagraphSpec(lineHeight: 1.7),
            resolveStyle: (_) => _style,
          ),
        ),
      ),
    )));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('homeric-editable-block-1')));
    controller.setSelection(
      HomericSelection.collapsed(document.positionAt(1, 0)),
    );
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pumpAndSettle();
    _expectSelectionHead(controller, blockId: 'block-0', offset: 6);
    final render = tester.renderObject<RenderHomericParagraph>(
      find.byType(HomericParagraph).first,
    );
    expect(render.source.viewText, isEmpty);
    expect(render.layoutParagraph.numberOfLines, 0);
    expect(render.size.height, greaterThan(render.preferredLineHeight));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    _expectSelectionHead(controller, blockId: 'block-1', offset: 0);
    expect(controller.document, same(document));
    expect(controller.canUndo, isFalse);
  });

  testWidgets('document Select All and boundary commands own global positions',
      (tester) async {
    final document = _document(<String>['ab', 'cd']);
    final controller = HomericEditorController(document: document);
    final session = HomericTextInputSession(controller: controller);
    final key = GlobalKey<HomericEditableDocumentState>();
    addTearDown(session.dispose);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_editableDocument(controller, session, key: key));
    await tester.pump();
    final paragraph = find.byKey(const ValueKey('homeric-editable-block-0'));
    await tester.tap(paragraph);
    controller.setSelection(
      HomericSelection.collapsed(controller.document.positionAt(0, 1)),
    );
    await tester.pump();

    expect(key.currentState!.selectAll(), isTrue);
    await tester.pump();
    expect(
      controller.selection,
      HomericSelection(
        anchor: controller.document.positionAt(0, 0),
        head: controller.document.positionAt(1, 2),
      ),
    );

    controller.setSelection(
      HomericSelection.collapsed(controller.document.positionAt(0, 1)),
    );
    await tester.pump();
    expect(
      key.currentState!.moveToDocumentBoundary(
        forward: true,
        extend: true,
      ),
      isTrue,
    );
    await tester.pump();
    expect(controller.selection?.anchor, controller.document.positionAt(0, 1));
    expect(controller.selection?.head, controller.document.positionAt(1, 2));
  });

  testWidgets(
      'stationary edge drag autoscrolls through recycled rows and retargets once',
      (tester) async {
    final document = _document(
      List<String>.generate(80, (index) => 'row $index content'),
    );
    final controller = HomericEditorController(document: document);
    final session = HomericTextInputSession(controller: controller);
    final scrollController = ScrollController();
    final key = GlobalKey<HomericEditableDocumentState>();
    addTearDown(scrollController.dispose);
    addTearDown(session.dispose);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_withOverlay(SizedBox(
      width: 500,
      height: 180,
      child: HomericEditableDocument.builder(
        key: key,
        controller: controller,
        inputSession: session,
        scrollController: scrollController,
        cacheExtent: 0,
        estimatedBlockHeight: 44,
        blockBuilder: (context, block, focusNode) => HomericEditableParagraph(
          controller: controller,
          inputSession: session,
          blockId: block.id,
          focusNode: focusNode,
          resolveStyle: (_) => _style,
        ),
      ),
    )));
    await tester.pump();

    final paragraph = find.byKey(
      const ValueKey<String>('homeric-editable-block-0'),
    );
    final viewport = tester.getRect(find.byType(CustomScrollView));
    final start = tester.getCenter(paragraph);
    await tester.tap(paragraph);
    await tester.pump(kDoubleTapTimeout + const Duration(milliseconds: 1));
    key.currentState!.beginPointerSelectionDrag(document.positionAt(0, 2));
    key.currentState!.updatePointerSelectionDrag(
      Offset(start.dx, viewport.bottom + 20),
    );
    for (var tick = 0; tick < 24; tick++) {
      await tester.pump(const Duration(milliseconds: 16));
    }

    expect(key.currentState!.pointerSelectionDragActive, isTrue);
    expect(scrollController.offset, greaterThan(0));
    expect(session.activeBlockId, 'block-0');
    final selection = controller.selection!;
    final anchor =
        controller.document.resolve(selection.anchor) as InlinePosition;
    final head = controller.document.resolve(selection.head) as InlinePosition;
    expect(anchor.block.id, 'block-0');
    expect(controller.document.indexOfBlockId(head.block.id), greaterThan(0));

    expect(key.currentState!.endPointerSelectionDrag(), isTrue);
    await tester.pump();
    expect(key.currentState!.pointerSelectionDragActive, isFalse);
    expect(session.activeBlockId, head.block.id);
    final stoppedOffset = scrollController.offset;
    await tester.pump(const Duration(milliseconds: 80));
    expect(scrollController.offset, stoppedOffset);
  });

  testWidgets('selection autoscroll reverses from bottom edge to top edge',
      (tester) async {
    final document = _document(
      List<String>.generate(80, (index) => 'row $index content'),
    );
    final controller = HomericEditorController(document: document);
    final session = HomericTextInputSession(controller: controller);
    final scrollController = ScrollController();
    final key = GlobalKey<HomericEditableDocumentState>();
    addTearDown(scrollController.dispose);
    addTearDown(session.dispose);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_withOverlay(SizedBox(
      width: 500,
      height: 180,
      child: HomericEditableDocument.builder(
        key: key,
        controller: controller,
        inputSession: session,
        scrollController: scrollController,
        cacheExtent: 0,
        estimatedBlockHeight: 44,
        blockBuilder: (context, block, focusNode) => HomericEditableParagraph(
          controller: controller,
          inputSession: session,
          blockId: block.id,
          focusNode: focusNode,
          resolveStyle: (_) => _style,
        ),
      ),
    )));
    final middle = key.currentState!.scrollToBlock('block-30');
    for (var frame = 0; frame < 10; frame++) {
      await tester.pump();
    }
    expect(await middle, HomericScrollToBlockResult.reached);
    final viewport = tester.getRect(find.byType(CustomScrollView));
    final startOffset = scrollController.offset;

    key.currentState!.beginPointerSelectionDrag(document.positionAt(30, 2));
    key.currentState!.updatePointerSelectionDrag(
      Offset(viewport.center.dx, viewport.bottom + 20),
    );
    for (var tick = 0; tick < 4; tick++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    final afterDownwardTicks = scrollController.offset;
    expect(afterDownwardTicks, greaterThan(startOffset));

    key.currentState!.updatePointerSelectionDrag(
      Offset(viewport.center.dx, viewport.top - 20),
    );
    for (var tick = 0; tick < 4; tick++) {
      await tester.pump(const Duration(milliseconds: 16));
    }

    expect(scrollController.offset, lessThan(afterDownwardTicks));
    key.currentState!.cancelPointerSelectionDrag();
  });

  testWidgets('document mutation cancels selection autoscroll immediately',
      (tester) async {
    final document = _document(
      List<String>.generate(40, (index) => 'row $index content'),
    );
    final controller = HomericEditorController(document: document);
    final session = HomericTextInputSession(controller: controller);
    final scrollController = ScrollController();
    final key = GlobalKey<HomericEditableDocumentState>();
    addTearDown(scrollController.dispose);
    addTearDown(session.dispose);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_withOverlay(SizedBox(
      width: 500,
      height: 180,
      child: HomericEditableDocument.builder(
        key: key,
        controller: controller,
        inputSession: session,
        scrollController: scrollController,
        cacheExtent: 0,
        estimatedBlockHeight: 44,
        blockBuilder: (context, block, focusNode) => HomericEditableParagraph(
          controller: controller,
          inputSession: session,
          blockId: block.id,
          focusNode: focusNode,
          resolveStyle: (_) => _style,
        ),
      ),
    )));
    await tester.pump();

    final paragraph = find.byKey(
      const ValueKey<String>('homeric-editable-block-0'),
    );
    final viewport = tester.getRect(find.byType(CustomScrollView));
    final start = tester.getCenter(paragraph);
    await tester.tap(paragraph);
    await tester.pump(kDoubleTapTimeout + const Duration(milliseconds: 1));
    key.currentState!.beginPointerSelectionDrag(document.positionAt(0, 2));
    key.currentState!.updatePointerSelectionDrag(
      Offset(start.dx, viewport.bottom + 20),
    );
    await tester.pump(const Duration(milliseconds: 32));
    expect(key.currentState!.pointerSelectionDragActive, isTrue);

    expect(
      controller.applyBlockEditBatch(
        blockId: 'block-0',
        edits: const <CanonicalTextEdit>[CanonicalTextEdit(0, 0, 'X')],
        selection: const BlockTextSelection.collapsed(1),
        composing: null,
      ),
      isTrue,
    );
    await tester.pump();
    expect(key.currentState!.pointerSelectionDragActive, isFalse);
    final stoppedOffset = scrollController.offset;
    await tester.pump(const Duration(milliseconds: 80));
    // The drag's downward autoscroll stops. The edit may still reveal its
    // caret, which here sits above the autoscrolled viewport.
    expect(scrollController.offset, lessThanOrEqualTo(stoppedOffset));
  });

  testWidgets('focus leaving every editor row cancels a live pointer drag',
      (tester) async {
    final document = _document(
      List<String>.generate(40, (index) => 'row $index content'),
    );
    final controller = HomericEditorController(document: document);
    final session = HomericTextInputSession(controller: controller);
    final key = GlobalKey<HomericEditableDocumentState>();
    final outsideFocus = FocusNode();
    final scrollController = ScrollController();
    addTearDown(scrollController.dispose);
    addTearDown(outsideFocus.dispose);
    addTearDown(session.dispose);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_withOverlay(Column(children: <Widget>[
      SizedBox(
        width: 500,
        height: 180,
        child: HomericEditableDocument.builder(
          key: key,
          controller: controller,
          inputSession: session,
          scrollController: scrollController,
          cacheExtent: 0,
          estimatedBlockHeight: 44,
          blockBuilder: (context, block, focusNode) => HomericEditableParagraph(
            controller: controller,
            inputSession: session,
            blockId: block.id,
            focusNode: focusNode,
            resolveStyle: (_) => _style,
          ),
        ),
      ),
      Focus(
          focusNode: outsideFocus, child: const SizedBox(width: 1, height: 1)),
    ])));
    await tester.pump();
    final paragraph = find.byKey(const ValueKey('homeric-editable-block-0'));
    await tester.tapAt(tester.getTopLeft(paragraph) + const Offset(15, 7));
    await tester.pump();
    expect(session.isAttached, isTrue);
    key.currentState!.beginPointerSelectionDrag(document.positionAt(0, 2));
    final viewport = tester.getRect(find.byType(CustomScrollView));
    key.currentState!.updatePointerSelectionDrag(
      Offset(viewport.center.dx, viewport.bottom + 20),
    );
    await tester.pump(const Duration(milliseconds: 32));
    expect(key.currentState!.pointerSelectionDragActive, isTrue);
    expect(scrollController.offset, greaterThan(0));

    outsideFocus.requestFocus();
    await tester.pump();
    await tester.pump();

    expect(key.currentState!.pointerSelectionDragActive, isFalse);
    expect(FocusManager.instance.primaryFocus, same(outsideFocus));
    expect(session.isAttached, isFalse);
    final stoppedOffset = scrollController.offset;
    await tester.pump(const Duration(milliseconds: 80));
    expect(scrollController.offset, stoppedOffset);
    expect(FocusManager.instance.primaryFocus, same(outsideFocus));
  });

  testWidgets('edge grabber is visible, opaque, and reorders only by its drag',
      (tester) async {
    final document = _document(<String>['alpha', 'beta', 'gamma']);
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection.collapsed(document.positionAt(1, 1)),
    );
    final session = HomericTextInputSession(controller: controller);
    addTearDown(session.dispose);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_editableDocument(controller, session));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('homeric-editable-block-1')));
    controller.setSelection(
      HomericSelection.collapsed(controller.document.positionAt(1, 2)),
    );
    await tester.pump();

    final handles = find.text('⋮');
    expect(handles, findsNWidgets(3));
    final firstHandle = handles.at(0);
    expect(tester.getSize(firstHandle).width, lessThanOrEqualTo(44));
    final handleTarget = find.ancestor(
      of: firstHandle,
      matching: find.byWidgetPredicate(
        (widget) =>
            widget is SizedBox && widget.width == 44 && widget.height == 44,
      ),
    );
    expect(handleTarget, findsOneWidget);
    final handleText = tester.widget<Text>(firstHandle);
    // `Color.a` postdates Homeric's Flutter 3.24 minimum.
    // ignore: deprecated_member_use
    expect(handleText.style?.color?.alpha, 255);
    expect(
      find.ancestor(
        of: firstHandle,
        matching: find.byType(AnimatedOpacity),
      ),
      findsNothing,
      reason: 'the always-visible default must not mount hover animation work',
    );
    final mouseRegion = find.ancestor(
      of: firstHandle,
      matching: find.byType(MouseRegion),
    );
    expect(
      tester
          .widgetList<MouseRegion>(mouseRegion)
          .where((region) => region.cursor == SystemMouseCursors.grab),
      hasLength(1),
      reason: 'only the 44px drag target owns the grab cursor',
    );

    final focusedNode = FocusManager.instance.primaryFocus;
    expect(focusedNode, isNotNull);
    final inputEpoch = session.debugDeltaCallback;
    expect(inputEpoch, isNotNull);
    final gesture = await tester.startGesture(tester.getCenter(firstHandle));
    await tester.pump();
    expect(
      tester
          .widgetList<MouseRegion>(find.byType(MouseRegion))
          .any((region) => region.cursor == SystemMouseCursors.grabbing),
      isTrue,
    );
    await gesture.moveBy(const Offset(0, 70));
    await gesture.up();
    await tester.pumpAndSettle();

    expect(
      controller.document.blocks.map((block) => block.id),
      <String>['block-1', 'block-2', 'block-0'],
    );
    expect(FocusManager.instance.primaryFocus, same(focusedNode));
    expect(controller.activeBlockId, 'block-1');
    final resolvedHead =
        controller.document.resolve(controller.selection!.head);
    expect(resolvedHead, isA<InlinePosition>());
    expect((resolvedHead as InlinePosition).block.id, 'block-1');
    expect(resolvedHead.offset, 2);
    inputEpoch!(<TextEditingDelta>[
      const TextEditingDeltaInsertion(
        oldText: 'beta',
        textInserted: 'X',
        insertionOffset: 2,
        selection: TextSelection.collapsed(offset: 3),
        composing: TextRange.empty,
      ),
    ]);
    await tester.pump();
    expect(
      controller.document.blocks
          .singleWhere((block) => block.id == 'block-1')
          .text,
      'beXta',
    );
  });

  for (final centerY in <double?>[null, 14, 66]) {
    testWidgets('consumer positions grabber center at $centerY',
        (tester) async {
      final document = _document(<String>['alpha']);
      final controller = HomericEditorController(
        document: document,
        selection: HomericSelection.collapsed(document.positionAt(0, 0)),
      );
      final session = HomericTextInputSession(controller: controller);
      addTearDown(session.dispose);
      addTearDown(controller.dispose);
      await tester.pumpWidget(_editableDocument(
        controller,
        session,
        blockGrabberCenterY: centerY == null ? null : (_, __) => centerY,
      ));
      final glyph = find.text('⋮');
      final row = find.ancestor(of: glyph, matching: find.byType(Row)).first;
      final target = find.ancestor(
        of: glyph,
        matching: find.byWidgetPredicate((widget) =>
            widget is SizedBox && widget.width == 44 && widget.height == 44),
      );
      expect(target, findsOneWidget);
      expect(tester.getSize(target), const Size(44, 44));
      expect(tester.getCenter(glyph).dy - tester.getTopLeft(row).dy,
          closeTo(centerY ?? 22, 0.001));
      expect(tester.getRect(target).contains(tester.getCenter(glyph)), isTrue);
    });
  }

  testWidgets('consumer can hide the grabber until its row is hovered',
      (tester) async {
    final document = _document(<String>['alpha', 'beta']);
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection.collapsed(document.positionAt(0, 0)),
    );
    final session = HomericTextInputSession(controller: controller);
    final semantics = tester.ensureSemantics();
    addTearDown(session.dispose);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_editableDocument(
      controller,
      session,
      blockGrabberStyle: const HomericBlockGrabberStyle(
        idleOpacity: 0,
        hoverOpacity: 0.96,
        fadeDuration: Duration.zero,
        textStyle: TextStyle(
          color: Color(0xFF12AB34),
          fontSize: 20,
          fontWeight: FontWeight.w700,
        ),
      ),
    ));
    await tester.pump();

    final firstGrabber = find.text('⋮').first;
    final opacity = find.ancestor(
      of: firstGrabber,
      matching: find.byType(AnimatedOpacity),
    );
    expect(tester.widget<AnimatedOpacity>(opacity).opacity, 0,
        reason: 'a hover-only consumer must not paint grabbers at rest');
    final target = find.ancestor(
      of: firstGrabber,
      matching: find.byWidgetPredicate(
        (widget) =>
            widget is SizedBox && widget.width == 44 && widget.height == 44,
      ),
    );
    expect(tester.getSize(target), const Size(44, 44),
        reason: 'paint-only hiding must retain the physical drag target');
    final semanticsNode = tester.getSemantics(
      find.bySemanticsLabel('Move block, block 1 of 2'),
    );
    // `flagsCollection` postdates Homeric's Flutter 3.24 minimum.
    // ignore: deprecated_member_use
    expect(semanticsNode.hasFlag(SemanticsFlag.isButton), isTrue);
    // ignore: deprecated_member_use
    expect(semanticsNode.hasFlag(SemanticsFlag.isEnabled), isTrue);
    final moveDownId = CustomSemanticsAction.getIdentifier(
      const CustomSemanticsAction(label: 'Move block down'),
    );
    expect(
      semanticsNode.getSemanticsData().customSemanticsActionIds,
      contains(moveDownId),
      reason: 'an invisible glyph must retain the accessible move command',
    );

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: const Offset(-100, -100));
    await mouse.moveTo(tester.getCenter(
      find.byKey(const ValueKey('homeric-editable-block-0')),
    ));
    await tester.pump();

    expect(tester.widget<AnimatedOpacity>(opacity).opacity, 0.96,
        reason: 'hovering the row handle must reveal the configured grabber');
    final text = tester.widget<Text>(firstGrabber);
    expect(text.style?.color, const Color(0xFF12AB34));
    expect(text.style?.fontWeight, FontWeight.w700);

    await mouse.moveTo(tester.getCenter(
      find.byKey(const ValueKey('homeric-editable-block-1')),
    ));
    await tester.pump();
    expect(tester.widget<AnimatedOpacity>(opacity).opacity, 0,
        reason: 'leaving a row must hide only its own grabber again');

    // `rootPipelineOwner` postdates Homeric's Flutter 3.24 minimum.
    // ignore: deprecated_member_use
    tester.binding.pipelineOwner.semanticsOwner!.performAction(
      semanticsNode.id,
      SemanticsAction.customAction,
      moveDownId,
    );
    await tester.pumpAndSettle();
    expect(
      controller.document.blocks.map((block) => block.id),
      <String>['block-1', 'block-0'],
      reason: 'the idle hidden target must move the block exactly once',
    );
    semantics.dispose();
  });

  testWidgets('edge grabber can apply one consumer-prepared grouped move',
      (tester) async {
    final document = _document(<String>['alpha', 'beta', 'gamma', 'delta']);
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection.collapsed(document.positionAt(1, 1)),
    );
    final session = HomericTextInputSession(controller: controller);
    addTearDown(session.dispose);
    addTearDown(controller.dispose);
    var handlerCalls = 0;
    var commits = 0;
    final subscription = controller.committedChanges.listen((_) => commits++);
    addTearDown(subscription.cancel);

    await tester.pumpWidget(_editableDocument(
      controller,
      session,
      onMoveBlock: (context) {
        handlerCalls++;
        expect(context.blockId, 'block-1');
        expect(context.isCurrent, isTrue);
        final transaction = Transaction(context.document)
          ..moveBlock('block-1', 3)
          ..moveBlock('block-2', 3);
        return HomericDocumentCommandResult.prepared(HomericPreparedCommand(
          stages: <Transaction>[transaction],
          selection: context.selection?.map(transaction.mapping),
        ));
      },
    ));
    await tester.pump();
    final handle = find.text('⋮').at(1);
    await tester.drag(handle, const Offset(0, 80));
    await tester.pumpAndSettle();

    expect(handlerCalls, 1);
    expect(commits, 1);
    expect(
      controller.document.blocks.map((block) => block.id),
      <String>['block-0', 'block-3', 'block-1', 'block-2'],
    );
    expect(controller.activeBlockId, 'block-1');
    expect(controller.undo(), isTrue);
    expect(
      controller.document.blocks.map((block) => block.id),
      <String>['block-0', 'block-1', 'block-2', 'block-3'],
    );
  });

  testWidgets('a selection over several blocks moves them all one step',
      (tester) async {
    final document = _document(<String>['alpha', 'beta', 'gamma', 'delta']);
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection(
        anchor: document.positionAt(1, 2),
        head: document.positionAt(2, 3),
      ),
    );
    final session = HomericTextInputSession(controller: controller);
    final key = GlobalKey<HomericEditableDocumentState>();
    addTearDown(session.dispose);
    addTearDown(controller.dispose);
    final runs = <List<String>>[];
    await tester.pumpWidget(_editableDocument(
      controller,
      session,
      key: key,
      onMoveBlock: (context) {
        runs.add(context.blockIds);
        expect(context.isStep, isTrue);
        expect(context.blockId, 'block-1');
        return HomericDocumentCommandResult.ignored;
      },
    ));
    await tester.pump();

    expect(key.currentState!.moveActiveBlock(1), isTrue);
    expect(runs, <List<String>>[
      <String>['block-1', 'block-2'],
    ]);
    expect(
      controller.document.blocks.map((block) => block.id),
      <String>['block-0', 'block-3', 'block-1', 'block-2'],
    );
    final start = controller.document.resolve(controller.selection!.start);
    final end = controller.document.resolve(controller.selection!.end);
    expect((start as InlinePosition).block.id, 'block-1');
    expect(start.offset, 2);
    expect((end as InlinePosition).block.id, 'block-2');
    expect(end.offset, 3);
    expect(key.currentState!.moveActiveBlock(1), isFalse,
        reason: 'the run is already last');
    expect(controller.undo(), isTrue);
    expect(
      controller.document.blocks.map((block) => block.id),
      <String>['block-0', 'block-1', 'block-2', 'block-3'],
    );
  });

  testWidgets('a move handler can tell a grabber drop from a one-line step',
      (tester) async {
    final document = _document(<String>['alpha', 'beta', 'gamma']);
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection.collapsed(document.positionAt(0, 1)),
    );
    final session = HomericTextInputSession(controller: controller);
    final key = GlobalKey<HomericEditableDocumentState>();
    addTearDown(session.dispose);
    addTearDown(controller.dispose);
    final steps = <bool>[];
    await tester.pumpWidget(_editableDocument(
      controller,
      session,
      key: key,
      onMoveBlock: (context) {
        steps.add(context.isStep);
        return HomericDocumentCommandResult.handled;
      },
    ));
    await tester.pump();
    key.currentState!.moveBlockBy('block-0', 1);
    await tester.drag(find.text('⋮').at(0), const Offset(0, 80));
    await tester.pumpAndSettle();
    expect(steps, <bool>[true, false]);
  });

  testWidgets('reorder handler cannot mutate the controller before returning',
      (tester) async {
    final document = _document(<String>['alpha', 'beta']);
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection.collapsed(document.positionAt(0, 1)),
    );
    final session = HomericTextInputSession(controller: controller);
    final key = GlobalKey<HomericEditableDocumentState>();
    addTearDown(session.dispose);
    addTearDown(controller.dispose);
    await tester.pumpWidget(_editableDocument(
      controller,
      session,
      key: key,
      onMoveBlock: (_) {
        controller.setSelection(
          HomericSelection.collapsed(controller.document.positionAt(0, 2)),
        );
        return HomericDocumentCommandResult.handled;
      },
    ));
    await tester.pump();

    expect(
      () => key.currentState!.moveBlockBy('block-0', 1),
      throwsA(isA<StateError>()),
    );
    expect(controller.document, same(document));
  });

  testWidgets('rejected reorder reports and announces without a host epoch',
      (tester) async {
    final document = _document(<String>['alpha', 'beta']);
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection.collapsed(document.positionAt(0, 1)),
    );
    final session = HomericTextInputSession(controller: controller);
    final key = GlobalKey<HomericEditableDocumentState>();
    final rejections = <HomericBlockMoveRejection>[];
    final announcements = <Map<dynamic, dynamic>>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockDecodedMessageHandler<dynamic>(
      SystemChannels.accessibility,
      (message) async {
        announcements.add(message as Map<dynamic, dynamic>);
      },
    );
    addTearDown(() => TestDefaultBinaryMessengerBinding
        .instance.defaultBinaryMessenger
        .setMockDecodedMessageHandler<dynamic>(
            SystemChannels.accessibility, null));
    addTearDown(session.dispose);
    addTearDown(controller.dispose);
    await tester.pumpWidget(_editableDocument(
      controller,
      session,
      key: key,
      onMoveBlock: (_) => HomericDocumentCommandResult.rejected(
        #privateGroup,
        announcement: 'This group cannot move there',
      ),
      onMoveRejected: rejections.add,
    ));
    await tester.pump();

    expect(key.currentState!.moveBlockBy('block-0', 1), isFalse);
    await tester.pump();

    expect(rejections, hasLength(1));
    expect(rejections.single.documentRevision, 0);
    expect(rejections.single.reason, #privateGroup);
    expect(
      announcements.where((message) => message['type'] == 'announce').map(
            (message) => (message['data'] as Map<dynamic, dynamic>)['message'],
          ),
      contains('This group cannot move there'),
    );
  });

  testWidgets('Cmd Shift arrows move a focused block once and edge is a no-op',
      (tester) async {
    final document = _document(<String>['alpha', 'beta', 'gamma']);
    final controller = HomericEditorController(document: document);
    final session = HomericTextInputSession(controller: controller);
    addTearDown(session.dispose);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_editableDocument(controller, session));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('homeric-editable-block-1')));
    controller.setSelection(
      HomericSelection.collapsed(controller.document.positionAt(1, 2)),
    );
    await tester.pump();
    final focusedNode = FocusManager.instance.primaryFocus;
    expect(focusedNode, isNotNull);

    var notifications = 0;
    controller.addListener(() => notifications++);
    await _sendBlockMoveShortcut(tester, LogicalKeyboardKey.arrowUp);
    await tester.pump();

    expect(notifications, 1);
    expect(
      controller.document.blocks.map((block) => block.id),
      <String>['block-1', 'block-0', 'block-2'],
    );
    expect(controller.activeBlockId, 'block-1');
    expect(FocusManager.instance.primaryFocus, same(focusedNode));
    expect(controller.canUndo, isTrue);

    notifications = 0;
    await _sendBlockMoveShortcut(tester, LogicalKeyboardKey.arrowUp);
    await tester.pump();
    expect(notifications, 0);
    expect(
      controller.document.blocks.map((block) => block.id),
      <String>['block-1', 'block-0', 'block-2'],
    );

    expect(controller.undo(), isTrue);
    expect(
      controller.document.blocks.map((block) => block.id),
      <String>['block-0', 'block-1', 'block-2'],
    );
  });

  testWidgets('Cmd Shift Down moves a focused block once', (tester) async {
    final document = _document(<String>['alpha', 'beta', 'gamma']);
    final controller = HomericEditorController(document: document);
    final session = HomericTextInputSession(controller: controller);
    addTearDown(session.dispose);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_editableDocument(controller, session));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('homeric-editable-block-1')));
    controller.setSelection(
      HomericSelection.collapsed(controller.document.positionAt(1, 2)),
    );
    await tester.pump();

    var notifications = 0;
    controller.addListener(() => notifications++);
    await _sendBlockMoveShortcut(tester, LogicalKeyboardKey.arrowDown);
    await tester.pump();

    expect(notifications, 1);
    expect(
      controller.document.blocks.map((block) => block.id),
      <String>['block-0', 'block-2', 'block-1'],
    );
    expect(controller.activeBlockId, 'block-1');
  });

  testWidgets('macOS document-boundary selectors move the focused block',
      (tester) async {
    final document = _document(<String>['alpha', 'beta', 'gamma']);
    final controller = HomericEditorController(document: document);
    final session = HomericTextInputSession(controller: controller);
    addTearDown(session.dispose);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_editableDocument(controller, session));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('homeric-editable-block-1')));
    controller.setSelection(
      HomericSelection.collapsed(controller.document.positionAt(1, 2)),
    );
    await tester.pump();
    final focusedNode = FocusManager.instance.primaryFocus;
    expect(focusedNode, isNotNull);

    session.debugSelectorCallback!(
      'moveToBeginningOfDocumentAndModifySelection:',
    );
    await tester.pump();
    expect(controller.document.blocks.map((block) => block.id),
        <String>['block-1', 'block-0', 'block-2']);
    expect(controller.activeBlockId, 'block-1');
    expect(FocusManager.instance.primaryFocus, same(focusedNode));
    expect(session.activeBlockId, 'block-1');

    session.debugSelectorCallback!('moveToEndOfDocumentAndModifySelection:');
    await tester.pump();
    expect(controller.document.blocks.map((block) => block.id),
        <String>['block-0', 'block-1', 'block-2']);
    expect(controller.activeBlockId, 'block-1');
    expect(FocusManager.instance.primaryFocus, same(focusedNode));
    expect(session.activeBlockId, 'block-1');
  });

  testWidgets(
      'ordered document shortcuts use one current host and fall through to built-ins',
      (tester) async {
    final document = _document(<String>['alpha', 'beta', 'gamma']);
    final controller = HomericEditorController(document: document);
    final session = HomericTextInputSession(controller: controller);
    final order = <String>[];
    HomericDocumentCommandContext? firstContext;
    const shortcut = SingleActivator(
      LogicalKeyboardKey.arrowUp,
      meta: true,
      shift: true,
    );
    final bindings = <HomericDocumentCommandBinding>[
      HomericDocumentCommandBinding(
        shortcut: shortcut,
        onInvoke: (context) {
          order.add('first');
          firstContext = context;
          return HomericDocumentCommandResult.ignored;
        },
      ),
      HomericDocumentCommandBinding(
        shortcut: shortcut,
        onInvoke: (context) {
          order.add('second');
          return HomericDocumentCommandResult.ignored;
        },
      ),
    ];
    addTearDown(session.dispose);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_editableDocument(
      controller,
      session,
      commandBindings: bindings,
    ));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('homeric-editable-block-1')));
    controller.setSelection(
      HomericSelection.collapsed(controller.document.positionAt(1, 2)),
    );
    await tester.pump();
    final documentBefore = controller.document;
    final selectionBefore = controller.selection;
    final stateRevisionBefore = controller.stateRevision;
    final documentRevisionBefore = controller.documentRevision;

    await _sendBlockMoveShortcut(tester, LogicalKeyboardKey.arrowUp);
    await tester.pump();

    expect(order, <String>['first', 'second']);
    expect(controller.document.blocks.map((block) => block.id),
        <String>['block-1', 'block-0', 'block-2']);
    expect(firstContext!.isCurrent, isTrue);
    expect(firstContext!.document, same(documentBefore));
    expect(firstContext!.selection, selectionBefore);
    expect(firstContext!.composing, isNull);
    expect(firstContext!.stateRevision, stateRevisionBefore);
    expect(firstContext!.documentRevision, documentRevisionBefore);
    expect(
      () => (firstContext! as dynamic).controller,
      throwsNoSuchMethodError,
      reason:
          'the command context is a read-only snapshot, not a mutation owner',
    );

    await tester.tap(find.byKey(const ValueKey('homeric-editable-block-2')));
    controller.setSelection(
      HomericSelection.collapsed(controller.document.positionAt(2, 1)),
    );
    await tester.pump();
    expect(firstContext!.isCurrent, isFalse,
        reason: 'the captured command belongs to the old focused host epoch');
  });

  testWidgets('rejected document shortcut reports and announces once',
      (tester) async {
    final document = _document(<String>['alpha']);
    final controller = HomericEditorController(document: document);
    final session = HomericTextInputSession(controller: controller);
    final rejections = <HomericDocumentCommandRejection>[];
    final announcements = <Map<dynamic, dynamic>>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockDecodedMessageHandler<dynamic>(
      SystemChannels.accessibility,
      (message) async {
        announcements.add(message as Map<dynamic, dynamic>);
      },
    );
    addTearDown(() => TestDefaultBinaryMessengerBinding
        .instance.defaultBinaryMessenger
        .setMockDecodedMessageHandler<dynamic>(
            SystemChannels.accessibility, null));
    addTearDown(session.dispose);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_editableDocument(
      controller,
      session,
      commandBindings: <HomericDocumentCommandBinding>[
        HomericDocumentCommandBinding(
          shortcut: const SingleActivator(LogicalKeyboardKey.f2),
          onInvoke: (_) => HomericDocumentCommandResult.rejected(
            #opaque,
            announcement: 'This block cannot be changed',
          ),
        ),
      ],
      onCommandRejected: rejections.add,
    ));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('homeric-editable-block-0')));
    controller.setSelection(
      HomericSelection.collapsed(controller.document.positionAt(0, 2)),
    );
    await tester.pump();
    final beforeRevision = controller.stateRevision;

    await tester.sendKeyEvent(LogicalKeyboardKey.f2);
    await tester.pump();

    expect(controller.stateRevision, beforeRevision);
    expect(rejections, hasLength(1));
    expect(rejections.single.reason, #opaque);
    expect(rejections.single.blockId, 'block-0');
    expect(
      announcements.where((message) => message['type'] == 'announce').map(
            (message) => (message['data'] as Map<dynamic, dynamic>)['message'],
          ),
      contains('This block cannot be changed'),
    );
  });

  testWidgets('handled document shortcut stops later registrations',
      (tester) async {
    final document = _document(<String>['alpha']);
    final controller = HomericEditorController(document: document);
    final session = HomericTextInputSession(controller: controller);
    var invocations = 0;
    addTearDown(session.dispose);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_editableDocument(
      controller,
      session,
      commandBindings: <HomericDocumentCommandBinding>[
        HomericDocumentCommandBinding(
          shortcut: const SingleActivator(LogicalKeyboardKey.f3),
          onInvoke: (_) {
            invocations++;
            return HomericDocumentCommandResult.handled;
          },
        ),
        HomericDocumentCommandBinding(
          shortcut: const SingleActivator(LogicalKeyboardKey.f3),
          onInvoke: (_) {
            invocations += 100;
            return HomericDocumentCommandResult.handled;
          },
        ),
      ],
    ));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('homeric-editable-block-0')));
    controller.setSelection(
      HomericSelection.collapsed(controller.document.positionAt(0, 2)),
    );
    await tester.pump();

    await tester.sendKeyEvent(LogicalKeyboardKey.f3);
    await tester.pump();

    expect(invocations, 1);
  });

  testWidgets(
      'handled Cmd Shift shortcut suppresses its AppKit follow-up selector',
      (tester) async {
    TextInputConnection.debugResetId();
    final document = _document(<String>['alpha', 'beta', 'gamma']);
    final controller = HomericEditorController(document: document);
    final session = HomericTextInputSession(controller: controller);
    var callbacks = 0;
    addTearDown(session.dispose);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_editableDocument(
      controller,
      session,
      commandBindings: <HomericDocumentCommandBinding>[
        HomericDocumentCommandBinding(
          shortcut: const SingleActivator(
            LogicalKeyboardKey.arrowUp,
            meta: true,
            shift: true,
          ),
          onInvoke: (_) {
            callbacks++;
            return HomericDocumentCommandResult.handled;
          },
        ),
      ],
    ));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('homeric-editable-block-1')));
    controller.setSelection(
      HomericSelection.collapsed(controller.document.positionAt(1, 2)),
    );
    await tester.pump();
    final selectionBefore = controller.selection;
    final revisionBefore = controller.stateRevision;

    await _sendBlockMoveShortcut(tester, LogicalKeyboardKey.arrowUp);
    await tester.pump();
    await _sendSelectors(
      tester.binding,
      1,
      const <String>['moveToBeginningOfDocumentAndModifySelection:'],
    );
    await tester.pump();

    expect(callbacks, 1);
    expect(controller.document, same(document));
    expect(controller.selection, selectionBefore);
    expect(controller.stateRevision, revisionBefore);
  });

  testWidgets(
      'rejected Cmd Shift shortcut suppresses its AppKit follow-up selector',
      (tester) async {
    TextInputConnection.debugResetId();
    final document = _document(<String>['alpha', 'beta', 'gamma']);
    final controller = HomericEditorController(document: document);
    final session = HomericTextInputSession(controller: controller);
    final rejections = <HomericDocumentCommandRejection>[];
    addTearDown(session.dispose);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_editableDocument(
      controller,
      session,
      commandBindings: <HomericDocumentCommandBinding>[
        HomericDocumentCommandBinding(
          shortcut: const SingleActivator(
            LogicalKeyboardKey.arrowDown,
            meta: true,
            shift: true,
          ),
          onInvoke: (_) => HomericDocumentCommandResult.rejected(
            #opaque,
            announcement: 'This block cannot be moved',
          ),
        ),
      ],
      onCommandRejected: rejections.add,
    ));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('homeric-editable-block-1')));
    controller.setSelection(
      HomericSelection.collapsed(controller.document.positionAt(1, 2)),
    );
    await tester.pump();
    final selectionBefore = controller.selection;
    final revisionBefore = controller.stateRevision;

    await _sendBlockMoveShortcut(tester, LogicalKeyboardKey.arrowDown);
    await tester.pump();
    await _sendSelectors(
      tester.binding,
      1,
      const <String>['moveToEndOfDocumentAndModifySelection:'],
    );
    await tester.pump();

    expect(rejections, hasLength(1));
    expect(controller.document, same(document));
    expect(controller.selection, selectionBefore);
    expect(controller.stateRevision, revisionBefore);
  });

  testWidgets(
      'prepared document command mutates only after its handler returns',
      (tester) async {
    final document = _document(<String>['alpha', 'beta', 'gamma']);
    final controller = HomericEditorController(document: document);
    final session = HomericTextInputSession(controller: controller);
    var inHandler = false;
    var notifications = 0;
    controller.addListener(() {
      expect(inHandler, isFalse);
      notifications++;
    });
    addTearDown(session.dispose);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_editableDocument(
      controller,
      session,
      commandBindings: <HomericDocumentCommandBinding>[
        HomericDocumentCommandBinding(
          shortcut: const SingleActivator(LogicalKeyboardKey.f4),
          onInvoke: (context) {
            inHandler = true;
            try {
              final transaction = Transaction(context.document)
                ..moveBlock(context.blockId, 0);
              return HomericDocumentCommandResult.prepared(
                HomericPreparedCommand(
                  stages: <Transaction>[transaction],
                  selection: HomericSelection.collapsed(
                    transaction.doc.positionAt(0, 2),
                  ),
                ),
              );
            } finally {
              inHandler = false;
            }
          },
        ),
      ],
    ));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('homeric-editable-block-1')));
    controller.setSelection(
      HomericSelection.collapsed(controller.document.positionAt(1, 2)),
    );
    await tester.pump();
    notifications = 0;

    await tester.sendKeyEvent(LogicalKeyboardKey.f4);
    await tester.pump();

    expect(controller.document.blocks.map((block) => block.id),
        <String>['block-1', 'block-0', 'block-2']);
    expect(controller.activeBlockId, 'block-1');
    expect(notifications, 1);
  });

  testWidgets(
      'unrelated selector does not consume the matching block-move duplicate',
      (tester) async {
    final document = _document(<String>['alpha', 'beta', 'gamma', 'delta']);
    final controller = HomericEditorController(document: document);
    final session = HomericTextInputSession(controller: controller);
    addTearDown(session.dispose);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_editableDocument(controller, session));
    await tester.pump();
    final paragraph = find.byKey(const ValueKey('homeric-editable-block-2'));
    await tester.tapAt(tester.getTopLeft(paragraph) + const Offset(15, 7));
    controller.setSelection(
      HomericSelection.collapsed(controller.document.positionAt(2, 2)),
    );
    await tester.pump();
    await _sendBlockMoveShortcut(tester, LogicalKeyboardKey.arrowUp);
    await tester.pump();
    session.debugSelectorCallback!('moveRight:');
    await tester.pump();
    final selectionAfterUnrelatedSelector = controller.selection;
    session.debugSelectorCallback!(
      'moveToBeginningOfDocumentAndModifySelection:',
    );
    await tester.pump();

    expect(controller.document.blocks.map((block) => block.id),
        <String>['block-0', 'block-2', 'block-1', 'block-3']);
    expect(
      selectionAfterUnrelatedSelector,
      HomericSelection.collapsed(controller.document.positionAt(1, 3)),
      reason: 'the unrelated selector must execute normally',
    );
    expect(controller.selection, selectionAfterUnrelatedSelector);
  });

  testWidgets('document semantics expose one active editable field',
      (tester) async {
    final semantics = tester.ensureSemantics();
    final document = _document(<String>['alpha', 'beta', 'gamma']);
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection.collapsed(document.positionAt(1, 2)),
    );
    final session = HomericTextInputSession(controller: controller);
    addTearDown(session.dispose);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_editableDocument(controller, session));
    await tester.pump();

    expect(find.bySemanticsLabel('Document editor, 3 blocks'), findsOneWidget);
    final documentData = tester
        .getSemantics(find.bySemanticsLabel('Document editor, 3 blocks'))
        .getSemanticsData();
    final selectAllActionId = CustomSemanticsAction.getIdentifier(
      const CustomSemanticsAction(label: 'Select all document text'),
    );
    expect(documentData.customSemanticsActionIds, contains(selectAllActionId));
    final paragraphs = find.byType(HomericEditableParagraph);
    var editableCount = 0;
    for (var index = 0; index < paragraphs.evaluate().length; index++) {
      final data = tester.getSemantics(paragraphs.at(index)).getSemanticsData();
      // ignore: deprecated_member_use
      if (data.hasFlag(SemanticsFlag.isTextField)) editableCount++;
    }
    expect(editableCount, 1);
    final activeData = tester.getSemantics(paragraphs.at(1)).getSemanticsData();
    // ignore: deprecated_member_use
    expect(activeData.hasFlag(SemanticsFlag.isTextField), isTrue);
    semantics.dispose();
  });

  testWidgets('document semantics rebuild for selection and composition only',
      (tester) async {
    final semantics = tester.ensureSemantics();
    final document = _document(<String>['alpha']);
    final controller = HomericEditorController(document: document);
    final session = HomericTextInputSession(controller: controller);
    addTearDown(session.dispose);
    addTearDown(controller.dispose);
    final selectAllActionId = CustomSemanticsAction.getIdentifier(
      const CustomSemanticsAction(label: 'Select all document text'),
    );

    await tester.pumpWidget(_editableDocument(controller, session));
    await tester.pump();
    SemanticsData documentSemantics() => tester
        .getSemantics(find.bySemanticsLabel('Document editor, 1 blocks'))
        .getSemanticsData();
    expect(
      documentSemantics().customSemanticsActionIds,
      isNot(contains(selectAllActionId)),
    );

    final paragraph = find.byKey(const ValueKey('homeric-editable-block-0'));
    await tester.tapAt(tester.getTopLeft(paragraph) + const Offset(15, 7));
    await tester.pump();
    expect(controller.selection, isNotNull);
    expect(
      documentSemantics().customSemanticsActionIds,
      contains(selectAllActionId),
    );

    expect(
      controller.applyBlockEditBatch(
        blockId: 'block-0',
        edits: const <CanonicalTextEdit>[CanonicalTextEdit(0, 0, 'X')],
        selection: const BlockTextSelection.collapsed(1),
        composing: const BlockTextRange(0, 1),
      ),
      isTrue,
    );
    await tester.pump();
    expect(
      documentSemantics().customSemanticsActionIds,
      isNot(contains(selectAllActionId)),
    );

    expect(
      controller
          .interruptComposition(CompositionInterruption.pointerRelocation),
      isTrue,
    );
    await tester.pump();
    expect(
      documentSemantics().customSemanticsActionIds,
      contains(selectAllActionId),
    );
    semantics.dispose();
  });

  testWidgets('handle accessibility action uses the same one-move command',
      (tester) async {
    final document = _document(<String>['alpha', 'beta', 'gamma']);
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection.collapsed(document.positionAt(1, 2)),
    );
    final session = HomericTextInputSession(controller: controller);
    addTearDown(session.dispose);
    addTearDown(controller.dispose);
    final semantics = tester.ensureSemantics();

    await tester.pumpWidget(_editableDocument(controller, session));
    await tester.pump();
    final node = tester.getSemantics(
      find.bySemanticsLabel('Move block, block 2 of 3'),
    );
    final actionId = CustomSemanticsAction.getIdentifier(
      const CustomSemanticsAction(label: 'Move block down'),
    );
    expect(
        node.getSemanticsData().customSemanticsActionIds, contains(actionId));

    var notifications = 0;
    controller.addListener(() => notifications++);
    // `rootPipelineOwner` postdates Homeric's Flutter 3.24 minimum.
    // ignore: deprecated_member_use
    tester.binding.pipelineOwner.semanticsOwner!.performAction(
      node.id,
      SemanticsAction.customAction,
      actionId,
    );
    await tester.pumpAndSettle();

    expect(notifications, 1);
    expect(
      controller.document.blocks.map((block) => block.id),
      <String>['block-0', 'block-2', 'block-1'],
    );
    expect(controller.activeBlockId, 'block-1');
    semantics.dispose();
  });

  testWidgets('all reorder surfaces disable for cross-block selection',
      (tester) async {
    final document = _document(<String>['alpha', 'beta', 'gamma']);
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection(
        anchor: document.positionAt(0, 1),
        head: document.positionAt(1, 2),
      ),
    );
    final session = HomericTextInputSession(controller: controller);
    addTearDown(session.dispose);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_editableDocument(
      controller,
      session,
      blockGrabberStyle: const HomericBlockGrabberStyle(
        idleOpacity: 0,
        hoverOpacity: 1,
        fadeDuration: Duration.zero,
      ),
    ));
    await tester.pump();

    final before = controller.document;
    final handle = find.text('⋮').at(1);
    final opacity = find.ancestor(
      of: handle,
      matching: find.byType(AnimatedOpacity),
    );
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: const Offset(-100, -100));
    await mouse.moveTo(tester.getCenter(
      find.byKey(const ValueKey('homeric-editable-block-1')),
    ));
    await tester.pump();
    expect(tester.widget<AnimatedOpacity>(opacity).opacity, 0,
        reason:
            'hover must not advertise a reorder that is currently disabled');
    await tester.drag(handle, const Offset(0, -70));
    await _sendBlockMoveShortcut(tester, LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();

    expect(identical(controller.document, before), isTrue);
    final semantics = tester.getSemantics(
      find.ancestor(
        of: handle,
        matching: find.bySemanticsLabel('Move block, block 2 of 3'),
      ),
    );
    // `flagsCollection` postdates Homeric's Flutter 3.24 minimum.
    // ignore: deprecated_member_use
    expect(semantics.hasFlag(SemanticsFlag.isEnabled), isFalse);

    controller.setSelection(
      HomericSelection.collapsed(controller.document.positionAt(1, 2)),
    );
    await tester.pump();
    expect(tester.widget<AnimatedOpacity>(opacity).opacity, 1,
        reason: 'the same hovered row reveals once reordering is available');
    final enabledSemantics = tester.getSemantics(
      find.bySemanticsLabel('Move block, block 2 of 3'),
    );
    // `flagsCollection` postdates Homeric's Flutter 3.24 minimum.
    // ignore: deprecated_member_use
    expect(enabledSemantics.hasFlag(SemanticsFlag.isEnabled), isTrue);
  });

  testWidgets('composition disables handle and both move shortcuts',
      (tester) async {
    final document = _document(<String>['alpha', 'beta', 'gamma']);
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection.collapsed(document.positionAt(1, 1)),
    );
    final session = HomericTextInputSession(controller: controller);
    addTearDown(session.dispose);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_editableDocument(controller, session));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('homeric-editable-block-1')));
    expect(
      controller.applyBlockEditBatch(
        blockId: 'block-1',
        edits: const <CanonicalTextEdit>[
          CanonicalTextEdit(1, 1, 'X'),
        ],
        selection: const BlockTextSelection.collapsed(2),
        composing: const BlockTextRange(1, 2),
      ),
      isTrue,
    );
    await tester.pump();
    final before = controller.document;

    final handle = find.text('⋮').at(1);
    await tester.drag(handle, const Offset(0, -70));
    await _sendBlockMoveShortcut(tester, LogicalKeyboardKey.arrowUp);
    await _sendBlockMoveShortcut(tester, LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();

    expect(identical(controller.document, before), isTrue);
    final semantics = tester.getSemantics(
      find.bySemanticsLabel('Move block, block 2 of 3'),
    );
    // `flagsCollection` postdates Homeric's Flutter 3.24 minimum.
    // ignore: deprecated_member_use
    expect(semantics.hasFlag(SemanticsFlag.isEnabled), isFalse);
  });

  testWidgets('drag witness goes stale when the document changes mid-drag',
      (tester) async {
    final document = _document(<String>['alpha', 'beta', 'gamma']);
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection.collapsed(document.positionAt(1, 1)),
    );
    final session = HomericTextInputSession(controller: controller);
    addTearDown(session.dispose);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_editableDocument(controller, session));
    await tester.pump();
    final handle = find.text('⋮').first;
    final gesture = await tester.startGesture(tester.getCenter(handle));
    await tester.pump();
    expect(controller.replaceSelection('X'), isTrue);
    await tester.pump();

    await gesture.moveBy(const Offset(0, 70));
    await gesture.up();
    await tester.pumpAndSettle();

    expect(
      controller.document.blocks.map((block) => block.id),
      <String>['block-0', 'block-1', 'block-2'],
    );
    expect(controller.document.blocks[1].text, 'bXeta');
  });

  testWidgets(
      'consumer geometry, active caret, and live scroll padding stay current',
      (tester) async {
    final document = _document(<String>['alpha', 'beta']);
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection.collapsed(document.positionAt(0, 1)),
    );
    final session = HomericTextInputSession(controller: controller);
    final key = GlobalKey<HomericEditableDocumentState>();
    final padding = ValueNotifier<EdgeInsetsGeometry>(EdgeInsets.zero);
    HomericEditableBlockGeometry? firstGeometry;
    HomericEditableBlockGeometry? latestGeometry;
    addTearDown(padding.dispose);
    addTearDown(session.dispose);
    addTearDown(controller.dispose);

    Widget build(double width) => _withOverlay(SizedBox(
          width: width,
          height: 240,
          child: HomericEditableDocument.builder(
            key: key,
            controller: controller,
            inputSession: session,
            scrollPadding: padding,
            cacheExtent: 0,
            blockBuilder: (context, block, focusNode) =>
                HomericEditableParagraph(
              controller: controller,
              inputSession: session,
              blockId: block.id,
              focusNode: focusNode,
              resolveStyle: (_) => _style,
              overlayBuilder: (context, geometry) {
                if (block.id != 'block-0') return const <Widget>[];
                firstGeometry ??= geometry;
                latestGeometry = geometry;
                final caret = geometry.caretRect(1);
                return <Widget>[
                  if (caret != null)
                    Positioned.fromRect(
                      rect: caret,
                      child: const SizedBox(
                        key: ValueKey('consumer-caret-overlay'),
                      ),
                    ),
                ];
              },
            ),
          ),
        ));

    await tester.pumpWidget(build(320));
    await tester.pump();
    final initial = key.currentState!.activeCaretGeometry;
    expect(initial, isNotNull);
    expect(firstGeometry!.isCurrent, isTrue);
    expect(firstGeometry!.documentRevision, controller.documentRevision);
    expect(firstGeometry!.lineBoundaryAt(1), const BlockTextRange(0, 5));
    expect(
        find.byKey(const ValueKey('consumer-caret-overlay')), findsOneWidget);

    padding.value = const EdgeInsets.only(top: 48);
    await tester.pump();
    final padded = key.currentState!.activeCaretGeometry;
    expect(padded, isNotNull);
    expect(padded!.globalRect.top, closeTo(initial!.globalRect.top + 48, 0.01));
    expect(identical(session.controller, controller), isTrue);

    final render = tester.renderObject<RenderHomericParagraph>(
      find.byKey(const ValueKey('homeric-editable-block-0')),
    );
    final generationBeforeRenderOnlyLayout = render.layoutGeneration;
    render.markNeedsLayout();
    await tester.pump();
    expect(
      render.layoutGeneration,
      greaterThan(generationBeforeRenderOnlyLayout),
    );
    expect(firstGeometry!.isCurrent, isFalse);
    expect(
      key.currentState!.activeCaretGeometry,
      isNotNull,
      reason: 'selection-host callbacks must resolve the current render '
          'generation even when the paragraph widget did not rebuild',
    );

    expect(controller.replaceSelection('X'), isTrue);
    expect(firstGeometry!.isCurrent, isFalse,
        reason: 'document revision invalidates geometry before the next frame');
    expect(firstGeometry!.lineBoundaryAt(1), isNull,
        reason: 'line focus must never retain stale layout geometry');
    expect(key.currentState!.activeCaretGeometry, isNull);
    await tester.pumpWidget(build(180));
    await tester.pump();
    expect(firstGeometry!.isCurrent, isFalse);
    expect(latestGeometry!.layoutGeneration,
        greaterThan(firstGeometry!.layoutGeneration));
    expect(key.currentState!.activeCaretGeometry, isNotNull);
  });

  testWidgets('consumer overlay stays mounted in the frame a keystroke lands',
      (tester) async {
    // HOM-46: footnote markers blinked on every keystroke because the
    // overlay plane was dropped until the relayout's geometry notice.
    const markerKey = ValueKey('consumer-marker-overlay');
    final document = _document(<String>['alpha']);
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection.collapsed(document.positionAt(0, 5)),
    );
    final session = HomericTextInputSession(controller: controller);
    addTearDown(session.dispose);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_withOverlay(SizedBox(
      width: 320,
      height: 240,
      child: HomericEditableDocument.builder(
        controller: controller,
        inputSession: session,
        blockBuilder: (context, block, focusNode) => HomericEditableParagraph(
          controller: controller,
          inputSession: session,
          blockId: block.id,
          focusNode: focusNode,
          resolveStyle: (_) => _style,
          // Consumers like the Histos footnote marker only paint from
          // current geometry; stale block geometry answers null.
          overlayBuilder: (context, geometry) => <Widget>[
            if (geometry.rectsForRange(const BlockTextRange(0, 1))
                case final rects? when rects.isNotEmpty)
              Positioned.fromRect(
                rect: rects.first,
                child: const SizedBox(key: markerKey),
              ),
          ],
        ),
      ),
    )));
    await tester.pump();
    expect(find.byKey(markerKey), findsOneWidget);

    expect(controller.replaceSelection('X'), isTrue);
    await tester.pump();
    expect(find.byKey(markerKey), findsOneWidget,
        reason: 'the relayout frame must keep the consumer overlay painted');

    await tester.pump();
    await tester.pump();
    expect(find.byKey(markerKey), findsOneWidget,
        reason: 'the marker must survive once the geometry notice settles');
    expect(controller.document.blocks.single.text, 'alphaX');
  });

  testWidgets('document host exposes mounted global selection rectangles',
      (tester) async {
    final document = _document(const ['alpha beta', 'gamma delta']);
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection(
        anchor: document.positionAt(0, 2),
        head: document.positionAt(1, 5),
      ),
    );
    final session = HomericTextInputSession(controller: controller);
    final key = GlobalKey<HomericEditableDocumentState>();
    addTearDown(session.dispose);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_editableDocument(controller, session, key: key));
    await tester.pump();

    final start = key.currentState!
        .selectionEndpointGeometry(HomericSelectionEndpoint.start);
    final end = key.currentState!
        .selectionEndpointGeometry(HomericSelectionEndpoint.end);
    expect(start, isNotNull);
    expect(start!.blockId, 'block-0');
    expect(start.globalPosition, document.positionAt(0, 2));
    expect(start.globalRect, isNotNull);
    expect(start.lineHeight, greaterThan(0));
    expect(start.layerLink, isNotNull);
    expect(end, isNotNull);
    expect(end!.blockId, 'block-1');
    expect(end.globalPosition, document.positionAt(1, 5));
    expect(end.globalRect, isNotNull);
    expect(end.lineHeight, greaterThan(0));
    expect(end.layerLink, isNotNull);

    final rects = key.currentState!.globalSelectionRects;
    expect(rects, hasLength(greaterThanOrEqualTo(2)));
    expect(rects.every((rect) => rect.width >= 0 && rect.height > 0), isTrue);
    expect(
      rects.first.top,
      lessThan(rects.last.top),
      reason: 'each mounted block contributes its global painted selection',
    );

    expect(
      controller.applyBlockEditBatch(
        blockId: 'block-0',
        edits: const <CanonicalTextEdit>[CanonicalTextEdit(0, 0, 'X')],
        selection: const BlockTextSelection.collapsed(1),
      ),
      isTrue,
    );
    expect(start.isCurrent, isFalse);
    expect(start.globalRect, isNull);
    expect(start.lineHeight, isNull);
    expect(start.layerLink, isNull);
    expect(key.currentState!.globalSelectionRects, isEmpty,
        reason: 'stale layout generations must fail closed before relayout');
  });

  testWidgets('endpoint geometry preserves reverse head affinity',
      (tester) async {
    final document = _document(const <String>['alpha', 'beta']);
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection(
        anchor: document.positionAt(1, 3),
        head: document.positionAt(0, 1),
        affinity: HomericCaretAffinity.upstream,
      ),
    );
    final session = HomericTextInputSession(controller: controller);
    final key = GlobalKey<HomericEditableDocumentState>();
    addTearDown(session.dispose);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_editableDocument(controller, session, key: key));
    await tester.pump();
    final start = key.currentState!
        .selectionEndpointGeometry(HomericSelectionEndpoint.start);
    final end = key.currentState!
        .selectionEndpointGeometry(HomericSelectionEndpoint.end);
    expect(start, isNotNull);
    expect(start!.blockId, 'block-0');
    expect(start.affinity, HomericCaretAffinity.upstream);
    expect(end, isNotNull);
    expect(end!.blockId, 'block-1');
    expect(end.affinity, HomericCaretAffinity.upstream);

    controller
        .setSelection(HomericSelection.collapsed(document.positionAt(1, 1)));
    expect(start.isCurrent, isFalse);
    expect(end.isCurrent, isFalse);
  });

  testWidgets('public focus settlement reaches an off-screen stable block',
      (tester) async {
    final document = _document(List<String>.generate(40, (index) => '$index'));
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection.collapsed(document.positionAt(0, 0)),
    );
    final session = HomericTextInputSession(controller: controller);
    final key = GlobalKey<HomericEditableDocumentState>();
    addTearDown(session.dispose);
    addTearDown(controller.dispose);
    await tester.pumpWidget(_editableDocument(controller, session, key: key));
    await tester.pump();

    final pending = key.currentState!.settleFocusOnBlock('block-30');
    await tester.pumpAndSettle();
    expect(await pending, HomericFocusSettlementResult.focused);
    expect(key.currentState!.focusedBlockId, 'block-30');
    expect(key.currentState!.hasEditingFocus, isTrue);
    expect(controller.activeBlockId, 'block-30');
    key.currentState!.blurEditingFocus();
    await tester.pump();
    expect(key.currentState!.hasEditingFocus, isFalse);
    expect(session.isAttached, isFalse);
    expect(
      await key.currentState!.settleFocusOnBlock('missing'),
      HomericFocusSettlementResult.missing,
    );
  });

  testWidgets(
      'typewriter focus keeps the caret line in the middle third while typing',
      (tester) async {
    final document = _document(
      List<String>.generate(60, (index) => 'line-$index'),
    );
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection.collapsed(document.positionAt(0, 0)),
    );
    final session = HomericTextInputSession(controller: controller);
    final key = GlobalKey<HomericEditableDocumentState>();
    final scrollController = ScrollController();
    final livePadding = ValueNotifier<EdgeInsetsGeometry>(
      const EdgeInsets.symmetric(vertical: 200),
    );
    var activeController = controller;
    var activeSession = session;
    var typewriterFocusEnabled = true;
    addTearDown(scrollController.dispose);
    addTearDown(livePadding.dispose);
    addTearDown(session.dispose);
    addTearDown(controller.dispose);

    Widget documentWidget(ScrollController activeScrollController) => SizedBox(
          width: 500,
          height: 300,
          child: HomericEditableDocument.builder(
            key: key,
            controller: activeController,
            inputSession: activeSession,
            scrollController: activeScrollController,
            typewriterFocus: typewriterFocusEnabled,
            // Room to center near edges without fighting scroll extent.
            scrollPadding: livePadding,
            cacheExtent: 250,
            estimatedBlockHeight: 44,
            blockBuilder: (context, block, focusNode) =>
                HomericEditableParagraph(
              controller: activeController,
              inputSession: activeSession,
              blockId: block.id,
              focusNode: focusNode,
              resolveStyle: (_) => _style,
            ),
          ),
        );

    var activeScrollController = scrollController;
    late StateSetter rebuildDocument;
    await tester.pumpWidget(_withOverlay(StatefulBuilder(
      builder: (context, setState) {
        rebuildDocument = setState;
        return documentWidget(activeScrollController);
      },
    )));
    await tester.pump();

    Future<void> expectCaretInMiddleThird() async {
      double? lastRelativeY;
      double? lastViewportHeight;
      for (var frame = 0; frame < 12; frame++) {
        await tester.pump();
        final caret = key.currentState!.activeCaretGeometry;
        if (caret == null) continue;
        final documentBox = tester.renderObject(
          find.byType(HomericEditableDocument),
        ) as RenderBox;
        final viewportTop = documentBox.localToGlobal(Offset.zero).dy;
        final viewportHeight = documentBox.size.height;
        final relativeY = caret.globalRect.center.dy - viewportTop;
        lastRelativeY = relativeY;
        lastViewportHeight = viewportHeight;
        if ((relativeY - viewportHeight / 2).abs() < 0.5) {
          return;
        }
      }
      fail(
        'caret Y=$lastRelativeY must reach the viewport center for '
        'viewportHeight=$lastViewportHeight within 12 frames',
      );
    }

    // Mount a mid-document block, then let typewriter pin the caret line.
    final focusPending = key.currentState!.settleFocusOnBlock('block-20');
    await tester.pumpAndSettle();
    expect(await focusPending, HomericFocusSettlementResult.focused);
    controller.setSelection(
      HomericSelection.collapsed(controller.document.positionAt(
        controller.document.indexOfBlockId('block-20')!,
        5,
      )),
    );
    await expectCaretInMiddleThird();
    final caretYBefore =
        key.currentState!.activeCaretGeometry!.globalRect.center.dy;
    final scrollBefore = scrollController.offset;

    final scrollAway = scrollController.animateTo(
      (scrollController.offset + 80).clamp(
        scrollController.position.minScrollExtent,
        scrollController.position.maxScrollExtent,
      ),
      duration: const Duration(milliseconds: 300),
      curve: Curves.linear,
    );
    await tester.pump(const Duration(milliseconds: 50));
    expect(scrollController.position.isScrollingNotifier.value, isTrue);
    expect(controller.replaceSelection('Y'), isTrue);
    for (var frame = 0; frame < 8; frame++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    await scrollAway;
    await expectCaretInMiddleThird();

    expect(controller.replaceSelection('X'), isTrue);
    await expectCaretInMiddleThird();

    // Paragraph breaks push the logical caret down; the page should move so
    // the caret line remains in the middle third.
    for (var i = 0; i < 8; i++) {
      expect(controller.insertParagraphBreak(), isTrue);
      await expectCaretInMiddleThird();
    }

    final caretYAfter =
        key.currentState!.activeCaretGeometry!.globalRect.center.dy;
    expect(
      caretYAfter,
      closeTo(caretYBefore, 24),
      reason: 'typewriter keeps caret Y stable; the page moves instead',
    );
    expect(scrollController.offset, greaterThan(scrollBefore));

    // A consumer can replace its external controller while typewriter is
    // waiting for the old position to become idle. The pending listener must
    // be detached and centering must resume against the replacement.
    final oldScroll = scrollController.animateTo(
      (scrollController.offset + 80).clamp(
        scrollController.position.minScrollExtent,
        scrollController.position.maxScrollExtent,
      ),
      duration: const Duration(milliseconds: 300),
      curve: Curves.linear,
    );
    await tester.pump(const Duration(milliseconds: 50));
    expect(scrollController.position.isScrollingNotifier.value, isTrue);
    expect(controller.replaceSelection('Z'), isTrue);
    await tester.pump();

    final replacementScrollController = ScrollController();
    addTearDown(replacementScrollController.dispose);
    rebuildDocument(() {
      activeScrollController = replacementScrollController;
    });
    await tester.pumpAndSettle();
    await expectCaretInMiddleThird();
    expect(replacementScrollController.hasClients, isTrue);

    for (var frame = 0; frame < 8; frame++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    await oldScroll;
    await expectCaretInMiddleThird();

    // Re-enabling the feature must center the unchanged logical caret.
    rebuildDocument(() {
      typewriterFocusEnabled = false;
    });
    await tester.pump();
    replacementScrollController.jumpTo(
      (replacementScrollController.offset + 80).clamp(
        replacementScrollController.position.minScrollExtent,
        replacementScrollController.position.maxScrollExtent,
      ),
    );
    await tester.pump();
    rebuildDocument(() {
      typewriterFocusEnabled = true;
    });
    await expectCaretInMiddleThird();

    // A replacement editor controller can have the same selection and
    // revision values; its identity change must still force centering.
    replacementScrollController.jumpTo(
      (replacementScrollController.offset + 80).clamp(
        replacementScrollController.position.minScrollExtent,
        replacementScrollController.position.maxScrollExtent,
      ),
    );
    await tester.pump();
    final replacementController = HomericEditorController(
      document: controller.document,
      selection: controller.selection,
    );
    final replacementSession =
        HomericTextInputSession(controller: replacementController);
    addTearDown(replacementSession.dispose);
    addTearDown(replacementController.dispose);
    rebuildDocument(() {
      activeController = replacementController;
      activeSession = replacementSession;
    });
    await expectCaretInMiddleThird();

    // Live viewport inset changes must re-center an unchanged logical caret.
    replacementScrollController.jumpTo(
      (replacementScrollController.offset + 80).clamp(
        replacementScrollController.position.minScrollExtent,
        replacementScrollController.position.maxScrollExtent,
      ),
    );
    await tester.pump();
    livePadding.value = const EdgeInsets.symmetric(vertical: 240);
    await expectCaretInMiddleThird();
  });

  testWidgets('turning typewriter holding on keeps the line where it is',
      (tester) async {
    final document = _document(
      List<String>.generate(40, (index) => 'line-$index'),
    );
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection.collapsed(document.positionAt(0, 0)),
    );
    final session = HomericTextInputSession(controller: controller);
    final key = GlobalKey<HomericEditableDocumentState>();
    addTearDown(session.dispose);
    addTearDown(controller.dispose);
    const height = 300.0;
    var on = false;

    late StateSetter rebuild;
    await tester.pumpWidget(_withOverlay(StatefulBuilder(
      builder: (context, setState) {
        rebuild = setState;
        return Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: 500,
            height: height,
            child: HomericEditableDocument.builder(
              key: key,
              controller: controller,
              inputSession: session,
              typewriterFocus: on,
              typewriterHoldsLine: true,
              padding: const EdgeInsets.symmetric(vertical: 20),
              estimatedBlockHeight: 44,
              blockBuilder: (context, block, focusNode) =>
                  HomericEditableParagraph(
                controller: controller,
                inputSession: session,
                blockId: block.id,
                focusNode: focusNode,
                resolveStyle: (_) => _style,
              ),
            ),
          ),
        );
      },
    )));
    await tester.pump();

    double caretY() {
      final caret = key.currentState!.activeCaretGeometry!;
      final box = tester.renderObject(find.byType(HomericEditableDocument))
          as RenderBox;
      return caret.globalRect.center.dy - box.localToGlobal(Offset.zero).dy;
    }

    Future<void> settle() async {
      for (var frame = 0; frame < 8; frame++) {
        await tester.pump();
      }
    }

    final focused = key.currentState!.settleFocusOnBlock('block-1');
    await tester.pumpAndSettle();
    expect(await focused, HomericFocusSettlementResult.focused);
    await settle();
    final before = caretY();
    expect(before, lessThan(height / 2 - 20));

    rebuild(() => on = true);
    await settle();
    expect(caretY(), closeTo(before, 0.5));
    controller.insertParagraphBreak();
    await settle();
    expect(caretY(), closeTo(before, 0.5));
  });

  testWidgets('typewriter holding keeps the line where the writer left it',
      (tester) async {
    final document = _document(
      List<String>.generate(40, (index) => 'line-$index'),
    );
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection.collapsed(document.positionAt(0, 0)),
    );
    final session = HomericTextInputSession(controller: controller);
    final key = GlobalKey<HomericEditableDocumentState>();
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    addTearDown(session.dispose);
    addTearDown(controller.dispose);
    const height = 300.0;
    final reported = <double>[];

    await tester.pumpWidget(_withOverlay(Align(
      alignment: Alignment.topLeft,
      child: SizedBox(
        width: 500,
        height: height,
        child: HomericEditableDocument.builder(
          key: key,
          controller: controller,
          inputSession: session,
          scrollController: scroll,
          typewriterFocus: true,
          typewriterHoldsLine: true,
          onTypewriterAnchorChanged: reported.add,
          // Room to hold the line anywhere, from the first line on.
          padding: const EdgeInsets.symmetric(vertical: height * 0.9),
          estimatedBlockHeight: 44,
          blockBuilder: (context, block, focusNode) => HomericEditableParagraph(
            controller: controller,
            inputSession: session,
            blockId: block.id,
            focusNode: focusNode,
            resolveStyle: (_) => _style,
          ),
        ),
      ),
    )));
    await tester.pump();

    double caretY() {
      final caret = key.currentState!.activeCaretGeometry!;
      final box = tester.renderObject(find.byType(HomericEditableDocument))
          as RenderBox;
      return caret.globalRect.center.dy - box.localToGlobal(Offset.zero).dy;
    }

    Future<void> settle() async {
      for (var frame = 0; frame < 8; frame++) {
        await tester.pump();
      }
    }

    final focused = key.currentState!.settleFocusOnBlock('block-10');
    await tester.pumpAndSettle();
    expect(await focused, HomericFocusSettlementResult.focused);
    controller.setSelection(HomericSelection.collapsed(
      controller.document.positionAt(
        controller.document.indexOfBlockId('block-10')!,
        2,
      ),
    ));
    await settle();
    // Before the writer moves it, the line starts in the middle.
    expect(caretY(), closeTo(height / 2, 0.5));

    // A click on another line keeps it where it is on screen.
    final target = find.byWidgetPredicate(
      (widget) =>
          widget is HomericEditableParagraph && widget.blockId == 'block-8',
    );
    final clickY = tester.getTopLeft(target).dy + 7;
    await tester.tapAt(Offset(tester.getTopLeft(target).dx + 15, clickY));
    await settle();
    expect(
      controller.selection!.head,
      greaterThanOrEqualTo(controller.document.positionAt(
        controller.document.indexOfBlockId('block-8')!,
        0,
      )),
    );
    final heldAfterClick = caretY();
    expect(heldAfterClick, lessThan(height / 2 - 10));
    expect(reported.last, closeTo(heldAfterClick / height, 0.01));

    // Return and typing scroll the page under that height.
    controller.insertParagraphBreak();
    await settle();
    expect(caretY(), closeTo(heldAfterClick, 0.5));
    controller.replaceSelection('new words');
    await settle();
    expect(caretY(), closeTo(heldAfterClick, 0.5));

    // A scroll by the writer moves the held height with the line.
    await tester.drag(
      find.byType(HomericEditableDocument),
      const Offset(0, 60),
    );
    await tester.pumpAndSettle();
    final heldAfterScroll = caretY();
    expect(heldAfterScroll, greaterThan(heldAfterClick + 30));
    controller.insertParagraphBreak();
    await settle();
    expect(caretY(), closeTo(heldAfterScroll, 0.5));
    expect(reported.last, closeTo(heldAfterScroll / height, 0.01));
  });

  testWidgets(
      'typewriter anchor holds the caret line there from the first line on',
      (tester) async {
    final document = _document(
      List<String>.generate(40, (index) => 'line-$index'),
    );
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection.collapsed(document.positionAt(0, 0)),
    );
    final session = HomericTextInputSession(controller: controller);
    final key = GlobalKey<HomericEditableDocumentState>();
    addTearDown(session.dispose);
    addTearDown(controller.dispose);
    const height = 300.0;
    var anchor = 1 / 3;

    late StateSetter rebuild;
    await tester.pumpWidget(_withOverlay(StatefulBuilder(
      builder: (context, setState) {
        rebuild = setState;
        // Loose, so the document is the given height, not the window's.
        return Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: 500,
            height: height,
            child: HomericEditableDocument.builder(
              key: key,
              controller: controller,
              inputSession: session,
              typewriterFocus: true,
              typewriterAnchor: anchor,
              // The room the anchor needs above and below.
              padding: EdgeInsets.only(
                top: height * anchor,
                bottom: height * (1 - anchor),
              ),
              estimatedBlockHeight: 44,
              blockBuilder: (context, block, focusNode) =>
                  HomericEditableParagraph(
                controller: controller,
                inputSession: session,
                blockId: block.id,
                focusNode: focusNode,
                resolveStyle: (_) => _style,
              ),
            ),
          ),
        );
      },
    )));
    await tester.pump();

    Future<void> expectCaretAt(double fraction) async {
      double? lastY;
      for (var frame = 0; frame < 12; frame++) {
        await tester.pump();
        final caret = key.currentState!.activeCaretGeometry;
        if (caret == null) continue;
        final box = tester.renderObject(find.byType(HomericEditableDocument))
            as RenderBox;
        lastY = caret.globalRect.center.dy - box.localToGlobal(Offset.zero).dy;
        if ((lastY - height * fraction).abs() < 0.5) return;
      }
      fail('caret Y=$lastY must reach ${height * fraction}');
    }

    final focused = key.currentState!.settleFocusOnBlock('block-0');
    await tester.pumpAndSettle();
    expect(await focused, HomericFocusSettlementResult.focused);
    controller.setSelection(
      HomericSelection.collapsed(controller.document.positionAt(0, 2)),
    );
    // The first line already sits at the anchor.
    await expectCaretAt(anchor);

    controller.setSelection(HomericSelection.collapsed(
      controller.document.positionAt(
        controller.document.indexOfBlockId('block-20')!,
        3,
      ),
    ));
    await expectCaretAt(anchor);

    // Moving the anchor moves the line without a new selection.
    rebuild(() => anchor = 2 / 3);
    await expectCaretAt(anchor);
  });

  testWidgets('default scrolling keeps the editing caret inside the viewport',
      (tester) async {
    final document = _document(
      List<String>.generate(40, (index) => 'line-$index'),
    );
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection.collapsed(document.positionAt(0, 0)),
    );
    final session = HomericTextInputSession(controller: controller);
    final key = GlobalKey<HomericEditableDocumentState>();
    addTearDown(session.dispose);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_editableDocument(controller, session, key: key));
    await tester.pump();
    final paragraph = find.byKey(const ValueKey('homeric-editable-block-0'));
    await tester.tapAt(tester.getTopLeft(paragraph) + const Offset(15, 7));
    await tester.pump();
    final documentBox = tester.renderObject(
      find.byType(HomericEditableDocument),
    ) as RenderBox;
    final viewport = documentBox.localToGlobal(Offset.zero) & documentBox.size;
    final position = tester
        .state<ScrollableState>(find.descendant(
          of: find.byType(HomericEditableDocument),
          matching: find.byType(Scrollable),
        ))
        .position;

    // Leave one row straddling the bottom edge: mounted, so no pending-row
    // settlement scrolls it in (iPhone: the line after a Return sat half
    // under the Journal's bottom chrome).
    position.jumpTo(20);
    await tester.pump();
    final row = find.byKey(const ValueKey('homeric-editable-block-14'));
    expect(tester.getRect(row).top, lessThan(viewport.bottom));
    expect(tester.getRect(row).bottom, greaterThan(viewport.bottom));
    controller.setSelection(
      HomericSelection.collapsed(controller.document.positionAt(14, 2)),
    );
    for (var frame = 0; frame < 4; frame++) {
      await tester.pump();
    }

    final caret = key.currentState!.activeCaretGeometry?.globalRect;
    expect(caret, isNotNull);
    expect(caret!.bottom, lessThanOrEqualTo(viewport.bottom),
        reason: 'a caret moved below the viewport must be revealed');
    expect(caret.top, greaterThanOrEqualTo(viewport.top));
    expect(position.pixels, greaterThan(20));

    // Scrolling away from the caret is the user's choice; only edits and
    // selection changes reveal it.
    position.jumpTo(0);
    await tester.pump();
    await tester.pump();
    expect(position.pixels, 0);
  });

  testWidgets('an edit brings back a caret scrolled far out of view',
      (tester) async {
    final document = _document(
      List<String>.generate(60, (index) => 'line-$index'),
    );
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection.collapsed(document.positionAt(0, 0)),
    );
    final session = HomericTextInputSession(controller: controller);
    final key = GlobalKey<HomericEditableDocumentState>();
    addTearDown(session.dispose);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_editableDocument(controller, session, key: key));
    await tester.pump();
    final paragraph = find.byKey(const ValueKey('homeric-editable-block-0'));
    await tester.tapAt(tester.getTopLeft(paragraph) + const Offset(15, 7));
    await tester.pump();
    final documentBox = tester.renderObject(
      find.byType(HomericEditableDocument),
    ) as RenderBox;
    final viewport = documentBox.localToGlobal(Offset.zero) & documentBox.size;
    final position = tester
        .state<ScrollableState>(find.descendant(
          of: find.byType(HomericEditableDocument),
          matching: find.byType(Scrollable),
        ))
        .position;

    // The active row may stay alive off screen, where its caret geometry is
    // null or non-finite (a zero paint transform).
    position.jumpTo(position.maxScrollExtent);
    await tester.pump();
    await tester.pump();
    expect(controller.activeBlockId, 'block-0');

    _insertAtStartThroughPlatform(session, oldText: 'line-0', text: 'X');
    for (var frame = 0; frame < 12; frame++) {
      await tester.pump();
    }

    expect(controller.document.blocks.first.text, 'Xline-0');
    final caret = key.currentState!.activeCaretGeometry?.globalRect;
    expect(caret, isNotNull,
        reason: 'the edited row must be scrolled back into view');
    expect(caret!.isFinite, isTrue);
    expect(viewport.contains(caret.center), isTrue);
  });

  testWidgets('a visible caret follows reflow unless the writer scrolled away',
      (tester) async {
    final doc = _document(
      List<String>.generate(
          36, (i) => 'Line $i. The last of the fishing boats came in.'),
    );
    final controller = HomericEditorController(
      document: doc,
      selection: HomericSelection.collapsed(doc.positionAt(0, 0)),
    );
    final session = HomericTextInputSession(controller: controller);
    final key = GlobalKey<HomericEditableDocumentState>();
    final room = ValueNotifier(const Size(300, 350));
    addTearDown(room.dispose);
    addTearDown(session.dispose);
    addTearDown(controller.dispose);
    await tester.pumpWidget(_withOverlay(Center(
      child: ValueListenableBuilder<Size>(
        valueListenable: room,
        builder: (_, size, child) =>
            SizedBox.fromSize(size: size, child: child),
        child: HomericEditableDocument.builder(
          key: key,
          controller: controller,
          inputSession: session,
          blockBuilder: (context, block, focusNode) => HomericEditableParagraph(
            controller: controller,
            inputSession: session,
            blockId: block.id,
            focusNode: focusNode,
            resolveStyle: (_) => _style,
          ),
        ),
      ),
    )));
    Future<void> settle() async {
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
    }

    await settle();
    final first = find.byKey(const ValueKey('homeric-editable-block-0'));
    await tester.tapAt(tester.getTopLeft(first) + const Offset(16, 7));
    await tester.pump();
    final at = HomericSelection.collapsed(doc.positionAt(22, 19));
    controller.setSelection(at);
    await settle();
    final state = key.currentState!;
    final docView = find.byKey(key);
    final scroll = tester
        .state<ScrollableState>(
          find.descendant(of: docView, matching: find.byType(Scrollable)),
        )
        .position;
    void visible() {
      final cursor = state.activeCaretGeometry!.globalRect;
      final view = tester.getRect(docView);
      expect(cursor.top, greaterThanOrEqualTo(view.top - 0.5));
      expect(cursor.bottom, lessThanOrEqualTo(view.bottom + 0.5));
      expect(controller.selection, at);
    }

    visible();
    for (final size in [const Size(652, 80), const Size(300, 250)]) {
      state.preserveVisibleCaret();
      room.value = size;
      await settle();
      visible();
    }
    scroll.jumpTo(0);
    await settle();
    state.preserveVisibleCaret();
    room.value = const Size(300, 90);
    await settle();
    expect(scroll.pixels, 0);
    expect(controller.selection, at);
  });

  testWidgets('layout-only changes never pull back a caret the user left',
      (tester) async {
    final document = _document(
      List<String>.generate(40, (index) => 'line-$index'),
    );
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection.collapsed(document.positionAt(0, 0)),
    );
    final session = HomericTextInputSession(controller: controller);
    final padding =
        ValueNotifier<EdgeInsetsGeometry>(const EdgeInsets.only(bottom: 20));
    addTearDown(padding.dispose);
    addTearDown(session.dispose);
    addTearDown(controller.dispose);

    await tester.pumpWidget(
        _editableDocument(controller, session, scrollPadding: padding));
    await tester.pump();
    final paragraph = find.byKey(const ValueKey('homeric-editable-block-0'));
    await tester.tapAt(tester.getTopLeft(paragraph) + const Offset(15, 7));
    await tester.pump();
    expect(session.isAttached, isTrue);
    final position = tester
        .state<ScrollableState>(find.descendant(
          of: find.byType(HomericEditableDocument),
          matching: find.byType(Scrollable),
        ))
        .position;

    position.jumpTo(600);
    await tester.pump();
    padding.value = const EdgeInsets.only(bottom: 40);
    for (var frame = 0; frame < 12; frame++) {
      await tester.pump();
    }
    expect(position.pixels, 600,
        reason: 'only edits and selection changes reveal the caret; a '
            'padding or height update must not undo the user\'s scroll');
  });

  testWidgets('moving the caret into a tall unmounted row lands it in view',
      (tester) async {
    final tall = List<String>.filled(400, 'word').join(' ');
    final document = _document(<String>[
      ...List<String>.generate(30, (index) => 'line-$index'),
      tall,
      'after',
    ]);
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection.collapsed(document.positionAt(0, 0)),
    );
    final session = HomericTextInputSession(controller: controller);
    final key = GlobalKey<HomericEditableDocumentState>();
    addTearDown(session.dispose);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_editableDocument(controller, session, key: key));
    await tester.pump();
    final paragraph = find.byKey(const ValueKey('homeric-editable-block-0'));
    await tester.tapAt(tester.getTopLeft(paragraph) + const Offset(15, 7));
    await tester.pump();
    final documentBox = tester.renderObject(
      find.byType(HomericEditableDocument),
    ) as RenderBox;
    final viewport = documentBox.localToGlobal(Offset.zero) & documentBox.size;

    // Pending-row settlement centres the tall row, which alone can leave a
    // caret near its end outside the viewport.
    controller.setSelection(HomericSelection.collapsed(
      controller.document.positionAt(30, tall.length - 3),
    ));
    for (var frame = 0; frame < 20; frame++) {
      await tester.pump();
    }

    final caret = key.currentState!.activeCaretGeometry?.globalRect;
    expect(caret, isNotNull);
    expect(caret!.isFinite, isTrue);
    expect(viewport.contains(caret.center), isTrue,
        reason: 'the caret, not just its row, must end up visible');
  });

  testWidgets('typewriter focus is opt-in; default scrolling leaves caret free',
      (tester) async {
    final document = _document(
      List<String>.generate(40, (index) => 'line-$index'),
    );
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection.collapsed(document.positionAt(0, 0)),
    );
    final session = HomericTextInputSession(controller: controller);
    final key = GlobalKey<HomericEditableDocumentState>();
    addTearDown(session.dispose);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_editableDocument(controller, session, key: key));
    await tester.pump();

    final paragraph = find.byKey(const ValueKey('homeric-editable-block-0'));
    await tester.tapAt(tester.getTopLeft(paragraph) + const Offset(15, 7));
    await tester.pump();
    final documentBox = tester.renderObject(
      find.byType(HomericEditableDocument),
    ) as RenderBox;
    final viewportTop = documentBox.localToGlobal(Offset.zero).dy;
    final before = key.currentState!.activeCaretGeometry!.globalRect.center.dy;

    for (var i = 0; i < 12; i++) {
      expect(controller.insertParagraphBreak(), isTrue);
      await tester.pump();
      await tester.pump();
    }

    final after = key.currentState!.activeCaretGeometry!.globalRect.center.dy;
    final relativeY = after - viewportTop;
    expect(after, greaterThan(before));
    expect(
      relativeY > documentBox.size.height * 2 / 3 ||
          relativeY < documentBox.size.height / 3,
      isTrue,
      reason: 'default path must not pin caret into the middle third',
    );
  });
}

Widget _editableDocument(
  HomericEditorController controller,
  HomericTextInputSession session, {
  Key? key,
  List<HomericDocumentCommandBinding> commandBindings =
      const <HomericDocumentCommandBinding>[],
  HomericBlockMoveHandler? onMoveBlock,
  ValueChanged<HomericBlockMoveRejection>? onMoveRejected,
  ValueChanged<HomericDocumentCommandRejection>? onCommandRejected,
  HomericBlockGrabberStyle blockGrabberStyle = const HomericBlockGrabberStyle(),
  double Function(BuildContext, Block)? blockGrabberCenterY,
  TextStyle? baseStyle,
  BlockParagraphSpec paragraphSpec = const BlockParagraphSpec(),
  ValueListenable<EdgeInsetsGeometry>? scrollPadding,
  ValueListenable<Set<String>>? hiddenBlockIds,
}) =>
    _withOverlay(SizedBox(
      width: 500,
      height: 300,
      child: HomericEditableDocument.builder(
        key: key,
        controller: controller,
        inputSession: session,
        commandBindings: commandBindings,
        onMoveBlock: onMoveBlock,
        onMoveRejected: onMoveRejected,
        onCommandRejected: onCommandRejected,
        blockGrabberStyle: blockGrabberStyle,
        blockGrabberCenterY: blockGrabberCenterY,
        cacheExtent: 0,
        estimatedBlockHeight: 44,
        scrollPadding: scrollPadding,
        hiddenBlockIds: hiddenBlockIds,
        blockBuilder: (context, block, focusNode) => HomericEditableParagraph(
          controller: controller,
          inputSession: session,
          blockId: block.id,
          focusNode: focusNode,
          baseStyle: baseStyle,
          paragraphSpec: paragraphSpec,
          resolveStyle: (_) => _style,
        ),
      ),
    ));

void _expectSelectionHead(
  HomericEditorController controller, {
  required String blockId,
  required int offset,
}) {
  final selection = controller.selection;
  expect(selection, isNotNull);
  final resolved = controller.document.resolve(selection!.head);
  expect(resolved, isA<InlinePosition>());
  expect((resolved as InlinePosition).block.id, blockId);
  expect(resolved.offset, offset);
}

Future<(HomericEditorController, HomericTextInputSession)> _focusFirstLine(
  WidgetTester tester,
  String line, {
  GlobalKey<HomericEditableDocumentState>? key,
}) async {
  TextInputConnection.debugResetId();
  final doc = _document([line]);
  final controller = HomericEditorController(document: doc);
  final session = HomericTextInputSession(controller: controller);
  addTearDown(session.dispose);
  addTearDown(controller.dispose);
  await tester.pumpWidget(_editableDocument(controller, session, key: key));
  await tester.pump();
  await tester.tap(find.byKey(const ValueKey('homeric-editable-block-0')));
  await tester.pump();
  controller
      .setSelection(HomericSelection.collapsed(doc.positionAt(0, line.length)));
  return (controller, session);
}

List<TextEditingDelta> _backspace(String text) => [
      TextEditingDeltaNonTextUpdate(
        oldText: text,
        selection: TextSelection(
            baseOffset: text.length - 1, extentOffset: text.length),
        composing: TextRange.empty,
      ),
      TextEditingDeltaDeletion(
        oldText: text,
        deletedRange: TextRange(start: text.length - 1, end: text.length),
        selection: TextSelection.collapsed(offset: text.length - 1),
        composing: TextRange.empty,
      ),
    ];

TextEditingDelta _typed(String old, String text, {int? at}) =>
    TextEditingDeltaInsertion(
      oldText: old,
      textInserted: text,
      insertionOffset: at ?? old.length,
      selection:
          TextSelection.collapsed(offset: (at ?? old.length) + text.length),
      composing: TextRange.empty,
    );

Future<void> _expectBreakRetargetsAndAcceptsDelta(
  WidgetTester tester, {
  required Future<void> Function() trigger,
}) async {
  TextInputConnection.debugResetId();
  final document = _document(<String>['alpha']);
  final controller = HomericEditorController(
    document: document,
    selection: HomericSelection.collapsed(document.positionAt(0, 2)),
  );
  final session = HomericTextInputSession(controller: controller);
  final key = GlobalKey<HomericEditableDocumentState>();
  addTearDown(session.dispose);
  addTearDown(controller.dispose);

  await tester.pumpWidget(_editableDocument(controller, session, key: key));
  await tester.pump();
  final paragraph = find.byKey(const ValueKey('homeric-editable-block-0'));
  await tester.tapAt(tester.getTopLeft(paragraph) + const Offset(15, 7));
  await tester.pump();
  controller.setSelection(
    HomericSelection.collapsed(controller.document.positionAt(0, 2)),
  );

  await trigger();
  expect(controller.document.blocks.map((block) => block.text),
      <String>['al', 'pha']);
  final trailingBlockId = controller.document.blocks.last.id;
  expect(controller.activeBlockId, trailingBlockId);
  _insertAtStartThroughPlatform(session, oldText: 'pha', text: 'X');
  expect(
    controller.document.blocks.last.text,
    'Xpha',
    reason: 'the first platform delta after Enter must not wait for the new '
        'row to mount',
  );
  await tester.pump();
  await tester.pump();

  expect(controller.document.blocks.map((block) => block.text),
      <String>['al', 'Xpha']);
  expect(controller.activeBlockId, trailingBlockId);
  expect(session.activeBlockId, trailingBlockId);
  expect(key.currentState!.focusedBlockId, trailingBlockId);
}

void _insertAtStartThroughPlatform(
  HomericTextInputSession session, {
  required String oldText,
  required String text,
}) {
  session.debugDeltaCallback!(<TextEditingDelta>[
    TextEditingDeltaInsertion(
      oldText: oldText,
      textInserted: text,
      insertionOffset: 0,
      selection: TextSelection.collapsed(offset: text.length),
      composing: TextRange.empty,
    ),
  ]);
}

Future<void> _sendShiftArrow(
  WidgetTester tester,
  LogicalKeyboardKey arrow,
) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
  try {
    await tester.sendKeyEvent(arrow);
  } finally {
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
  }
}

Future<void> _sendBlockMoveShortcut(
  WidgetTester tester,
  LogicalKeyboardKey arrow,
) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
  await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
  try {
    await tester.sendKeyEvent(arrow);
  } finally {
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
  }
}

Future<void> _sendTextInputAction(
  TestWidgetsFlutterBinding binding,
  int clientId,
  String action,
) async {
  final message = const JSONMessageCodec().encodeMessage(<String, Object?>{
    'method': 'TextInputClient.performAction',
    'args': <Object?>[clientId, action],
  });
  await binding.defaultBinaryMessenger.handlePlatformMessage(
    'flutter/textinput',
    message,
    (_) {},
  );
}

Future<void> _sendSelectors(
  TestWidgetsFlutterBinding binding,
  int clientId,
  List<String> selectors,
) async {
  final message = const JSONMessageCodec().encodeMessage(<String, Object?>{
    'method': 'TextInputClient.performSelectors',
    'args': <Object?>[clientId, selectors],
  });
  await binding.defaultBinaryMessenger.handlePlatformMessage(
    'flutter/textinput',
    message,
    (_) {},
  );
}

Widget _withOverlay(Widget child) => Directionality(
      textDirection: TextDirection.ltr,
      child: Localizations(
        locale: const Locale('en'),
        delegates: const <LocalizationsDelegate<dynamic>>[
          DefaultWidgetsLocalizations.delegate,
          // Touch gestures open the edit menu, which labels its buttons.
          DefaultMaterialLocalizations.delegate,
        ],
        child: Overlay(
          initialEntries: <OverlayEntry>[
            OverlayEntry(builder: (_) => child),
          ],
        ),
      ),
    );

Document _document(List<String> texts) => Document(<Block>[
      for (var index = 0; index < texts.length; index++)
        Block(
          id: 'block-$index',
          type: 'paragraph',
          runs: <InlineRun>[InlineRun(texts[index])],
        ),
    ]);

final class _CommandDelegate implements HomericTextInputCommandDelegate {
  int invocations = 0;

  @override
  Object? invoke(Intent intent) {
    invocations++;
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
