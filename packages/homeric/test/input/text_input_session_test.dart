import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:homeric/homeric.dart';
import 'package:homeric/writing.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final calls = <MethodCall>[];

  setUp(() {
    calls.clear();
    TextInputConnection.debugResetId();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.textInput,
      (call) async {
        calls.add(call);
        return null;
      },
    );
  });

  tearDown(() {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.textInput,
      null,
    );
  });

  test('ordered selectors and toolbar stay bound to their attachment epoch',
      () {
    final controller = HomericEditorController(
      document: _document('ab'),
      selection: const HomericSelection.collapsed(1),
    );
    final session = HomericTextInputSession(controller: controller);
    final oldDelegate = _FakeCommandDelegate();
    final currentDelegate = _FakeCommandDelegate();

    session.attach(blockId: 'a', commandDelegate: oldDelegate);
    final oldSelector = session.debugSelectorCallback!;
    final oldToolbar = session.debugToolbarCallback!;
    session.attach(blockId: 'a', commandDelegate: currentDelegate);

    oldSelector('copy:');
    oldToolbar();
    expect(oldDelegate.intents, isEmpty);
    expect(oldDelegate.toolbarCount, 0);

    final currentSelector = session.debugSelectorCallback!;
    currentSelector('moveRight:');
    currentSelector('moveRight:');
    currentSelector('deleteBackward:');
    session.debugToolbarCallback!();
    expect(currentDelegate.intents, hasLength(3));
    expect(currentDelegate.intents[0].runtimeType,
        currentDelegate.intents[1].runtimeType,
        reason: 'identical ordered selectors are never time-deduplicated');
    expect(currentDelegate.toolbarCount, 1);

    session.dispose();
    controller.dispose();
  });

  test('floating cursor callbacks stay ordered and bound to their epoch', () {
    final controller = HomericEditorController(
      document: _document('ab'),
      selection: const HomericSelection.collapsed(1),
    );
    final session = HomericTextInputSession(controller: controller);
    final oldDelegate = _FakeCommandDelegate();
    final currentDelegate = _FakeCommandDelegate();

    session.attach(blockId: 'a', commandDelegate: oldDelegate);
    final stale = session.debugFloatingCursorCallback!;
    session.attach(blockId: 'a', commandDelegate: currentDelegate);
    expect(oldDelegate.transientCancelCount, 1);
    stale(RawFloatingCursorPoint(state: FloatingCursorDragState.Start));
    expect(oldDelegate.floatingCursorPoints, isEmpty);

    final current = session.debugFloatingCursorCallback!;
    current(RawFloatingCursorPoint(state: FloatingCursorDragState.Start));
    current(RawFloatingCursorPoint(
      state: FloatingCursorDragState.Update,
      offset: const Offset(12, 4),
    ));
    current(RawFloatingCursorPoint(state: FloatingCursorDragState.End));
    expect(
      currentDelegate.floatingCursorPoints.map((point) => point.state),
      <FloatingCursorDragState>[
        FloatingCursorDragState.Start,
        FloatingCursorDragState.Update,
        FloatingCursorDragState.End,
      ],
    );

    session.blur();
    expect(currentDelegate.transientCancelCount, 1);
    current(RawFloatingCursorPoint(state: FloatingCursorDragState.Start));
    expect(currentDelegate.floatingCursorPoints, hasLength(3));
    session.dispose();
    controller.dispose();
  });

  test('autocorrection prompt ranges validate the current attachment epoch',
      () {
    final controller = HomericEditorController(
      document: _document('alpha'),
      selection: const HomericSelection.collapsed(2),
    );
    final session = HomericTextInputSession(controller: controller);
    final firstDelegate = _FakeCommandDelegate();
    final currentDelegate = _FakeCommandDelegate();

    session.attach(blockId: 'a', commandDelegate: firstDelegate);
    final stale = session.debugAutocorrectionPromptCallback!;
    stale(1, 4);

    expect(firstDelegate.autocorrectionPromptRanges, const <TextRange>[
      TextRange(start: 1, end: 4),
    ]);

    session.blur();
    session.attach(blockId: 'a', commandDelegate: currentDelegate);
    final current = session.debugAutocorrectionPromptCallback!;

    stale(0, 2);
    expect(firstDelegate.autocorrectionPromptRanges, hasLength(1));
    expect(currentDelegate.autocorrectionPromptRanges, isEmpty);

    current(-1, 2);
    current(2, 2);
    current(0, 6);
    expect(currentDelegate.autocorrectionPromptRanges, isEmpty);

    current(0, 5);
    expect(currentDelegate.autocorrectionPromptRanges, const <TextRange>[
      TextRange(start: 0, end: 5),
    ]);

    session.dispose();
    controller.dispose();
  });

  test('attaches a delta client over canonical block text before geometry', () {
    final document = _document('raw **text**');
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection.collapsed(document.positionAt(0, 4)),
    );
    final session = HomericTextInputSession(controller: controller);

    expect(session.attach(blockId: 'a'), isTrue);

    expect(session.isAttached, isTrue);
    expect(session.activeBlockId, 'a');
    expect(calls.map((call) => call.method), <String>[
      'TextInput.setClient',
      'TextInput.setEditingState',
      'TextInput.show',
    ]);
    expect(
      (calls.first.arguments as List<Object?>)[1],
      containsPair('enableDeltaModel', true),
    );
    expect(
      (calls.first.arguments as List<Object?>)[1],
      containsPair('inputAction', 'TextInputAction.newline'),
    );
    expect(
      (calls.first.arguments as List<Object?>)[1],
      containsPair('textCapitalization', 'TextCapitalization.sentences'),
      reason: 'the keyboard capitalizes a sentence start as Notes does',
    );
    expect(
      calls[1].arguments,
      containsPair('text', 'raw **text**'),
    );

    session.dispose();
    controller.dispose();
  });

  test('accepted insertion mutates once without an editing-state echo',
      () async {
    final document = _document('ab');
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection.collapsed(document.positionAt(0, 1)),
    );
    final session = HomericTextInputSession(controller: controller);
    var notifications = 0;
    controller.addListener(() => notifications++);
    session.attach(blockId: 'a');
    calls.clear();

    await _sendDeltas(binding, 1, <Map<String, Object?>>[
      _delta(
        oldText: 'ab',
        deltaText: 'X',
        start: 1,
        end: 1,
        selectionBase: 2,
        selectionExtent: 2,
      ),
    ]);

    expect(controller.document.blocks.single.text, 'aXb');
    expect(controller.selection, const HomericSelection.collapsed(3));
    expect(notifications, 1);
    expect(
      calls.where((call) => call.method == 'TextInput.setEditingState'),
      isEmpty,
    );

    session.dispose();
    controller.dispose();
  });

  test('ordered mixed deltas commit and undo as one controller boundary',
      () async {
    final document = _document('abcd');
    final initialSelection =
        HomericSelection.collapsed(document.positionAt(0, 1));
    final controller = HomericEditorController(
      document: document,
      selection: initialSelection,
    );
    final session = HomericTextInputSession(controller: controller);
    var notifications = 0;
    controller.addListener(() => notifications++);
    session.attach(blockId: 'a');
    calls.clear();

    await _sendDeltas(binding, 1, <Map<String, Object?>>[
      _delta(
        oldText: 'abcd',
        deltaText: 'XY',
        start: 1,
        end: 2,
        selectionBase: 3,
        selectionExtent: 3,
        composingBase: 1,
        composingExtent: 3,
      ),
      _delta(
        oldText: 'aXYcd',
        deltaText: '',
        start: -1,
        end: -1,
        selectionBase: 3,
        selectionExtent: 1,
        composingBase: 1,
        composingExtent: 3,
      ),
      _delta(
        oldText: 'aXYcd',
        deltaText: 'Z',
        start: 3,
        end: 4,
        selectionBase: 4,
        selectionExtent: 4,
      ),
    ]);

    expect(controller.document.blocks.single.text, 'aXYZd');
    expect(controller.selection, const HomericSelection.collapsed(5));
    expect(controller.composing, isNull);
    expect(notifications, 1);
    expect(controller.canUndo, isTrue);
    expect(
      calls.where((call) => call.method == 'TextInput.setEditingState'),
      isEmpty,
    );

    expect(controller.undo(), isTrue);
    expect(controller.document, same(document));
    expect(controller.selection, initialSelection);

    session.dispose();
    controller.dispose();
  });

  test('selection and composing-only delta preserves block-local direction',
      () async {
    final document = _document('abcd');
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection.collapsed(document.positionAt(0, 2)),
    );
    final session = HomericTextInputSession(controller: controller);
    session.attach(blockId: 'a');
    calls.clear();

    await _sendDeltas(binding, 1, <Map<String, Object?>>[
      _delta(
        oldText: 'abcd',
        deltaText: '',
        start: -1,
        end: -1,
        selectionBase: 4,
        selectionExtent: 1,
        selectionIsDirectional: true,
        composingBase: 1,
        composingExtent: 3,
      ),
    ]);

    expect(controller.selection!.anchor, document.positionAt(0, 4));
    expect(controller.selection!.head, document.positionAt(0, 1));
    expect(controller.selection!.isForward, isFalse);
    expect(
      controller.composing,
      HomericTextRange(
        document.positionAt(0, 1),
        document.positionAt(0, 3),
      ),
    );
    expect(calls, isEmpty);

    session.dispose();
    controller.dispose();
  });

  test('canonical platform offsets stay local to a later document block',
      () async {
    final document = _documents(<String>['first', 'second']);
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection(
        anchor: document.positionAt(1, 4),
        head: document.positionAt(1, 2),
        affinity: HomericCaretAffinity.upstream,
      ),
    );
    final session = HomericTextInputSession(controller: controller);

    expect(session.attach(blockId: 'b'), isTrue);
    expect(calls[1].arguments, containsPair('text', 'second'));
    expect(calls[1].arguments, containsPair('selectionBase', 4));
    expect(calls[1].arguments, containsPair('selectionExtent', 2));
    calls.clear();

    await _sendDeltas(binding, 1, <Map<String, Object?>>[
      _delta(
        oldText: 'second',
        deltaText: 'X',
        start: 2,
        end: 4,
        selectionBase: 3,
        selectionExtent: 3,
      ),
    ]);

    expect(controller.document.blocks[0].text, 'first');
    expect(controller.document.blocks[1].text, 'seXnd');
    expect(
      controller.selection,
      HomericSelection.collapsed(controller.document.positionAt(1, 3)),
    );
    expect(_editingStateCalls(calls), isEmpty);

    session.dispose();
    controller.dispose();
  });

  test('cross-block selection exposes one collapsed head-block shadow', () {
    final document = _documents(<String>['first', 'second']);
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection(
        anchor: document.positionAt(0, 2),
        head: document.positionAt(1, 3),
      ),
    );
    final session = HomericTextInputSession(controller: controller);

    expect(session.attach(blockId: 'b'), isTrue);
    expect(calls[1].arguments, containsPair('text', 'second'));
    expect(calls[1].arguments, containsPair('selectionBase', 3));
    expect(calls[1].arguments, containsPair('selectionExtent', 3));

    session.dispose();
    controller.dispose();
  });

  test('multi-line insertion replaces a cross-block selection', () async {
    final document = _documents(<String>['first', 'second']);
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection(
        anchor: document.positionAt(0, 2),
        head: document.positionAt(1, 3),
      ),
    );
    final session = HomericTextInputSession(controller: controller);
    session.attach(blockId: 'b');

    await _sendDeltas(binding, 1, <Map<String, Object?>>[
      _delta(
        oldText: 'second',
        deltaText: 'X\nY',
        start: 3,
        end: 3,
        selectionBase: 6,
        selectionExtent: 6,
      ),
    ]);

    expect(
      controller.document.blocks.map((block) => block.text),
      <String>['fiX', 'Yond'],
    );

    session.dispose();
    controller.dispose();
  });

  test('first composing delta replaces a cross-block selection once', () async {
    final document = _documents(<String>['abc', 'def']);
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection(
        anchor: document.positionAt(0, 1),
        head: document.positionAt(1, 2),
      ),
    );
    final session = HomericTextInputSession(controller: controller);
    final host = _FakeCommandDelegate();
    var notifications = 0;
    controller.addListener(() => notifications++);
    session.attach(blockId: 'b', commandDelegate: host);
    expect(
      session.geometryLeaseFor(blockId: 'b', owner: host),
      isNotNull,
    );
    calls.clear();

    await _sendDeltas(binding, 1, <Map<String, Object?>>[
      _delta(
        oldText: 'def',
        deltaText: 'X',
        start: 2,
        end: 2,
        selectionBase: 3,
        selectionExtent: 3,
        composingBase: 2,
        composingExtent: 3,
      ),
    ]);

    expect(
        controller.document.blocks.map((block) => block.text), <String>['aXf']);
    expect(controller.selection,
        HomericSelection.collapsed(controller.document.positionAt(0, 2)));
    expect(
      controller.composing,
      HomericTextRange(
        controller.document.positionAt(0, 1),
        controller.document.positionAt(0, 2),
      ),
    );
    expect(notifications, 1);
    expect(session.geometryLeaseFor(blockId: 'a', owner: host), isNull,
        reason: 'the surviving block has no mounted host capability yet');
    expect(_editingStateCalls(calls), hasLength(1));
    expect(_editingStateCalls(calls).single.arguments,
        containsPair('text', 'aXf'));
    expect(controller.canUndo, isFalse);

    calls.clear();
    await _sendDeltas(binding, 1, <Map<String, Object?>>[
      _delta(
        oldText: 'aXf',
        deltaText: '',
        start: -1,
        end: -1,
        selectionBase: 2,
        selectionExtent: 2,
      ),
    ]);
    expect(controller.composing, isNull);
    expect(controller.canUndo, isTrue);
    expect(controller.undo(), isTrue);
    expect(controller.document, same(document));
    expect(
      controller.selection,
      HomericSelection(
        anchor: document.positionAt(0, 1),
        head: document.positionAt(1, 2),
      ),
    );

    session.dispose();
    controller.dispose();
  });

  test('suspended deltas are inert and retarget reuses the connection',
      () async {
    final document = _documents(<String>['a', 'b', 'c']);
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection.collapsed(document.positionAt(0, 1)),
    );
    final session = HomericTextInputSession(controller: controller);
    session.attach(blockId: 'a');
    final setClientCount =
        calls.where((call) => call.method == 'TextInput.setClient').length;
    calls.clear();

    session.suspendDeltas();
    controller.setSelection(HomericSelection(
      anchor: document.positionAt(0, 1),
      head: document.positionAt(2, 1),
    ));
    await _sendDeltas(binding, 1, <Map<String, Object?>>[
      _delta(
        oldText: 'a',
        deltaText: 'X',
        start: 1,
        end: 1,
        selectionBase: 2,
        selectionExtent: 2,
      ),
    ]);
    expect(controller.document, same(document));

    expect(session.retarget(blockId: 'c'), isTrue);
    session.resumeDeltas();
    expect(session.activeBlockId, 'c');
    expect(
        calls.where((call) => call.method == 'TextInput.setClient'), isEmpty);
    expect(setClientCount, 1);
    expect(
      _editingStateCalls(calls).last.arguments,
      containsPair('text', 'c'),
    );
    expect(
      calls.where((call) => call.method == 'TextInput.show'),
      hasLength(1),
      reason: 'retargeting must reassert the native first responder',
    );

    session.dispose();
    controller.dispose();
  });

  test('uncoordinated active-block switch closes on the next microtask',
      () async {
    final document = _documents(<String>['a', 'b']);
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection.collapsed(document.positionAt(0, 1)),
    );
    final session = HomericTextInputSession(controller: controller);
    session.attach(blockId: 'a');
    calls.clear();

    controller.setSelection(
      HomericSelection.collapsed(document.positionAt(1, 1)),
    );
    expect(session.isAttached, isTrue,
        reason: 'a document coordinator may retarget synchronously');
    await Future<void>.delayed(Duration.zero);

    expect(session.isAttached, isFalse);
    expect(
      calls.where((call) => call.method == 'TextInput.clearClient'),
      hasLength(1),
    );
    session.dispose();
    controller.dispose();
  });

  test('stale old value and newline are corrected exactly once', () async {
    final document = _document('ab');
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection.collapsed(document.positionAt(0, 1)),
    );
    final session = HomericTextInputSession(controller: controller);
    session.attach(blockId: 'a');

    calls.clear();
    await _sendDeltas(binding, 1, <Map<String, Object?>>[
      _delta(
        oldText: 'zz',
        deltaText: 'X',
        start: 1,
        end: 1,
        selectionBase: 2,
        selectionExtent: 2,
      ),
    ]);
    expect(controller.document.blocks.single.text, 'ab');
    expect(_editingStateCalls(calls), hasLength(1));

    calls.clear();
    await _sendDeltas(binding, 1, <Map<String, Object?>>[
      _delta(
        oldText: 'ab',
        deltaText: '\n',
        start: 1,
        end: 1,
        selectionBase: 2,
        selectionExtent: 2,
      ),
    ]);
    expect(controller.document.blocks.single.text, 'ab');
    expect(_editingStateCalls(calls), hasLength(1));
    expect(
        _editingStateCalls(calls).single.arguments, containsPair('text', 'ab'));

    session.dispose();
    controller.dispose();
  });

  test('controller-originated edit synchronizes once', () {
    final document = _document('ab');
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection.collapsed(document.positionAt(0, 1)),
    );
    final session = HomericTextInputSession(controller: controller);
    session.attach(blockId: 'a');
    calls.clear();

    expect(controller.replaceSelection('X'), isTrue);

    expect(controller.document.blocks.single.text, 'aXb');
    expect(_editingStateCalls(calls), hasLength(1));
    expect(_editingStateCalls(calls).single.arguments,
        containsPair('text', 'aXb'));

    session.dispose();
    controller.dispose();
  });

  test('repeat attach reuses connection; blur and dispose close once', () {
    final document = _document('ab');
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection.collapsed(document.positionAt(0, 1)),
    );
    final session = HomericTextInputSession(controller: controller);

    expect(session.attach(blockId: 'a'), isTrue);
    calls.clear();
    expect(session.attach(blockId: 'a'), isTrue);
    expect(calls, isEmpty);

    session.blur();
    session.blur();
    expect(
      calls.where((call) => call.method == 'TextInput.clearClient'),
      hasLength(1),
    );
    expect(session.isAttached, isFalse);

    calls.clear();
    expect(session.attach(blockId: 'a'), isTrue);
    calls.clear();
    session.dispose();
    session.dispose();
    expect(
      calls.where((call) => call.method == 'TextInput.clearClient'),
      hasLength(1),
    );
    controller.dispose();
  });

  test('superseded epoch and post-blur callbacks cannot mutate', () async {
    final document = _document('ab');
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection.collapsed(document.positionAt(0, 1)),
    );
    final session = HomericTextInputSession(controller: controller);
    session.attach(blockId: 'a');
    final oldCallback = session.debugDeltaCallback!;
    expect(session.debugDeltaCallback, same(oldCallback));
    session.blur();
    session.attach(blockId: 'a');
    final currentCallback = session.debugDeltaCallback!;
    expect(currentCallback, isNot(same(oldCallback)));
    expect(session.debugDeltaCallback, same(currentCallback));
    calls.clear();

    oldCallback(<TextEditingDelta>[
      const TextEditingDeltaInsertion(
        oldText: 'ab',
        textInserted: 'X',
        insertionOffset: 1,
        selection: TextSelection.collapsed(offset: 2),
        composing: TextRange.empty,
      ),
    ]);
    expect(controller.document.blocks.single.text, 'ab');
    expect(_editingStateCalls(calls), hasLength(1));

    session.blur();
    calls.clear();
    await _sendDeltas(binding, 2, <Map<String, Object?>>[
      _delta(
        oldText: 'ab',
        deltaText: 'Y',
        start: 1,
        end: 1,
        selectionBase: 2,
        selectionExtent: 2,
      ),
    ]);
    expect(controller.document.blocks.single.text, 'ab');
    expect(_editingStateCalls(calls), isEmpty);

    session.dispose();
    calls.clear();
    oldCallback(<TextEditingDelta>[
      const TextEditingDeltaInsertion(
        oldText: 'ab',
        textInserted: 'Z',
        insertionOffset: 1,
        selection: TextSelection.collapsed(offset: 2),
        composing: TextRange.empty,
      ),
    ]);
    expect(controller.document.blocks.single.text, 'ab');
    expect(_editingStateCalls(calls), isEmpty);

    controller.dispose();
  });

  test('platform close finalizes composition and later callbacks are inert',
      () async {
    final document = _document('ab');
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection.collapsed(document.positionAt(0, 1)),
    );
    final session = HomericTextInputSession(controller: controller);
    session.attach(blockId: 'a');

    await _sendDeltas(binding, 1, <Map<String, Object?>>[
      _delta(
        oldText: 'ab',
        deltaText: 'X',
        start: 1,
        end: 1,
        selectionBase: 2,
        selectionExtent: 2,
        composingBase: 1,
        composingExtent: 2,
      ),
    ]);
    expect(controller.composing, isNotNull);
    calls.clear();

    await _sendConnectionClosed(binding, 1);

    expect(session.isAttached, isFalse);
    expect(controller.document.blocks.single.text, 'aXb');
    expect(controller.composing, isNull);
    expect(
      calls.where((call) => call.method == 'TextInput.clearClient'),
      isEmpty,
    );

    calls.clear();
    await _sendDeltas(binding, 1, <Map<String, Object?>>[
      _delta(
        oldText: 'aXb',
        deltaText: 'Y',
        start: 2,
        end: 2,
        selectionBase: 3,
        selectionExtent: 3,
      ),
    ]);
    expect(controller.document.blocks.single.text, 'aXb');
    expect(_editingStateCalls(calls), isEmpty);

    session.dispose();
    controller.dispose();
  });

  test('post-dispose callback cannot mutate', () async {
    final document = _document('ab');
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection.collapsed(document.positionAt(0, 1)),
    );
    final session = HomericTextInputSession(controller: controller);
    session.attach(blockId: 'a');
    session.dispose();
    calls.clear();

    await _sendDeltas(binding, 1, <Map<String, Object?>>[
      _delta(
        oldText: 'ab',
        deltaText: 'X',
        start: 1,
        end: 1,
        selectionBase: 2,
        selectionExtent: 2,
      ),
    ]);

    expect(controller.document, same(document));
    expect(_editingStateCalls(calls), isEmpty);
    controller.dispose();
  });

  test('perform action restores canonical state without structural intent',
      () async {
    final document = _document('ab');
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection.collapsed(document.positionAt(0, 1)),
    );
    final session = HomericTextInputSession(controller: controller);
    session.attach(blockId: 'a');
    calls.clear();

    await _sendAction(binding, 1, 'TextInputAction.newline');

    expect(controller.document, same(document));
    expect(_editingStateCalls(calls), hasLength(1));
    expect(
        _editingStateCalls(calls).single.arguments, containsPair('text', 'ab'));

    session.dispose();
    controller.dispose();
  });

  test('geometry accepts only the current document and monotonic generation',
      () {
    final document = _document('ab');
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection.collapsed(document.positionAt(0, 1)),
    );
    final session = HomericTextInputSession(controller: controller);
    final host = _FakeCommandDelegate();
    session.attach(blockId: 'a', commandDelegate: host);
    final geometryLease = session.geometryLeaseFor(
      blockId: 'a',
      owner: host,
    )!;
    calls.clear();

    expect(
      session.publishGeometry(
        lease: geometryLease,
        documentRevision: document,
        layoutGeneration: 5,
        editableSize: const Size(100, 20),
        transform: Matrix4.identity(),
        caretRect: const Rect.fromLTWH(10, 0, 1, 20),
        composingRect: const Rect.fromLTWH(5, 0, 20, 20),
      ),
      isTrue,
    );
    expect(
      calls.map((call) => call.method),
      containsAll(<String>[
        'TextInput.setEditableSizeAndTransform',
        'TextInput.setCaretRect',
        'TextInput.setMarkedTextRect',
      ]),
    );

    expect(
      controller.applyBlockEditBatch(
        blockId: 'a',
        edits: const <CanonicalTextEdit>[],
        selection: const BlockTextSelection.collapsed(1),
        composing: const BlockTextRange(0, 1),
      ),
      isTrue,
    );
    calls.clear();
    expect(
      session.publishGeometry(
        lease: geometryLease,
        documentRevision: controller.document,
        layoutGeneration: 6,
        editableSize: const Size(100, 20),
        transform: Matrix4.identity(),
        caretRect: const Rect.fromLTWH(10, 0, 1, 20),
      ),
      isTrue,
    );
    expect(
      calls.where((call) => call.method == 'TextInput.setMarkedTextRect'),
      isEmpty,
      reason: 'missing layout boxes must retain the last active marked rect',
    );

    expect(
      controller.interruptComposition(CompositionInterruption.blur),
      isTrue,
    );
    calls.clear();
    expect(
      session.publishGeometry(
        lease: geometryLease,
        documentRevision: controller.document,
        layoutGeneration: 7,
        editableSize: const Size(100, 20),
        transform: Matrix4.identity(),
        caretRect: const Rect.fromLTWH(10, 0, 1, 20),
      ),
      isTrue,
    );
    expect(
      calls
          .singleWhere(
            (call) => call.method == 'TextInput.setMarkedTextRect',
          )
          .arguments,
      <String, double>{'width': 0, 'height': 0, 'x': 0, 'y': 0},
      reason: 'ending composition must clear the platform marked rect',
    );

    expect(controller.replaceSelection('X'), isTrue);
    calls.clear();
    expect(
      session.publishGeometry(
        lease: geometryLease,
        documentRevision: document,
        layoutGeneration: 6,
        editableSize: const Size(100, 20),
        transform: Matrix4.identity(),
        caretRect: const Rect.fromLTWH(20, 0, 1, 20),
      ),
      isFalse,
    );
    expect(calls, isEmpty);

    expect(
      session.publishGeometry(
        lease: geometryLease,
        documentRevision: controller.document,
        layoutGeneration: 4,
        editableSize: const Size(100, 20),
        transform: Matrix4.identity(),
        caretRect: const Rect.fromLTWH(20, 0, 1, 20),
      ),
      isFalse,
    );
    expect(calls, isEmpty);

    session.dispose();
    controller.dispose();
  });

  test('delta replacement never splits a surrogate pair', () async {
    final document = _document('a😀');
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection.collapsed(document.positionAt(0, 3)),
    );
    final session = HomericTextInputSession(controller: controller);
    session.attach(blockId: 'a');
    calls.clear();

    await _sendDeltas(binding, 1, <Map<String, Object?>>[
      _delta(
        oldText: 'a😀',
        deltaText: '😁',
        start: 1,
        end: 3,
        selectionBase: 3,
        selectionExtent: 3,
      ),
    ]);

    expect(controller.document.blocks.single.text, 'a😁');
    expect(controller.document.blocks.single.text.runes, <int>[0x61, 0x1F601]);
    session.dispose();
    controller.dispose();
  });

  test('ownerless attachment cannot publish ambiguous platform geometry', () {
    final document = _document('ab');
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection.collapsed(document.positionAt(0, 1)),
    );
    final session = HomericTextInputSession(controller: controller);
    expect(session.attach(blockId: 'a'), isTrue);
    expect(
      session.geometryLeaseFor(blockId: 'a', owner: Object()),
      isNull,
    );

    final geometryOwner = Object();
    expect(
      session.attach(blockId: 'a', geometryOwner: geometryOwner),
      isTrue,
    );
    final lease = session.geometryLeaseFor(
      blockId: 'a',
      owner: geometryOwner,
    );
    expect(lease, isNotNull);
    calls.clear();
    expect(
      session.publishGeometry(
        lease: lease!,
        documentRevision: document,
        layoutGeneration: 1,
        editableSize: const Size(100, 20),
        transform: Matrix4.identity(),
        caretRect: const Rect.fromLTWH(10, 0, 1, 20),
      ),
      isTrue,
    );

    session.dispose();
    controller.dispose();
  });

  test('geometry is bound to the exact active block and host capability', () {
    final document = _documents(<String>['alpha', 'beta']);
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection.collapsed(document.positionAt(0, 1)),
    );
    final session = HomericTextInputSession(controller: controller);
    final firstHost = _FakeCommandDelegate();
    final replacementHost = _FakeCommandDelegate();
    final secondHost = _FakeCommandDelegate();
    expect(
      session.attach(blockId: 'a', commandDelegate: firstHost),
      isTrue,
    );
    final firstLease = session.geometryLeaseFor(
      blockId: 'a',
      owner: firstHost,
    )!;
    calls.clear();

    controller.setSelection(
      HomericSelection.collapsed(controller.document.positionAt(1, 1)),
    );
    calls.clear();
    expect(
      session.publishGeometry(
        lease: firstLease,
        documentRevision: controller.document,
        layoutGeneration: 19,
        editableSize: const Size(100, 20),
        transform: Matrix4.identity(),
        caretRect: const Rect.fromLTWH(5, 0, 1, 20),
      ),
      isFalse,
      reason: 'controller focus moved before the session retarget completed',
    );
    expect(calls, isEmpty);
    expect(
      session.retarget(blockId: 'b', commandDelegate: secondHost),
      isTrue,
    );
    final secondLease = session.geometryLeaseFor(
      blockId: 'b',
      owner: secondHost,
    )!;
    expect(
      session.geometryLeaseFor(blockId: 'a', owner: firstHost),
      isNull,
    );
    expect(secondLease, isNot(same(firstLease)));
    calls.clear();

    expect(
      session.publishGeometry(
        lease: firstLease,
        documentRevision: controller.document,
        layoutGeneration: 20,
        editableSize: const Size(100, 20),
        transform: Matrix4.identity(),
        caretRect: const Rect.fromLTWH(10, 0, 1, 20),
      ),
      isFalse,
      reason: 'a recycled prior row cannot position the current IME',
    );
    expect(calls, isEmpty);

    expect(
      session.retarget(blockId: 'b', commandDelegate: replacementHost),
      isTrue,
    );
    final replacementLease = session.geometryLeaseFor(
      blockId: 'b',
      owner: replacementHost,
    )!;
    expect(
      session.geometryLeaseFor(blockId: 'b', owner: secondHost),
      isNull,
    );
    expect(replacementLease, isNot(same(secondLease)));
    calls.clear();
    expect(
      session.publishGeometry(
        lease: firstLease,
        documentRevision: controller.document,
        layoutGeneration: 21,
        editableSize: const Size(100, 20),
        transform: Matrix4.identity(),
        caretRect: const Rect.fromLTWH(20, 0, 1, 20),
      ),
      isFalse,
      reason: 'a replaced same-block host cannot publish stale geometry',
    );
    expect(calls, isEmpty);

    expect(
      session.publishGeometry(
        lease: replacementLease,
        documentRevision: controller.document,
        layoutGeneration: 1,
        editableSize: const Size(100, 20),
        transform: Matrix4.identity(),
        caretRect: const Rect.fromLTWH(30, 0, 1, 20),
      ),
      isTrue,
    );
    expect(
      calls.map((call) => call.method),
      containsAll(<String>[
        'TextInput.setEditableSizeAndTransform',
        'TextInput.setCaretRect',
      ]),
    );

    session.dispose();
    controller.dispose();
  });

  group('iOS soft-keyboard block boundary', () {
    setUp(() => debugDefaultTargetPlatformOverride = TargetPlatform.iOS);
    tearDown(() => debugDefaultTargetPlatformOverride = null);

    test('platform value leads with a deletable boundary sentinel', () {
      final document = _document('ab');
      final controller = HomericEditorController(
        document: document,
        selection: HomericSelection.collapsed(document.positionAt(0, 1)),
      );
      final session = HomericTextInputSession(controller: controller);

      session.attach(blockId: 'a');

      final state = _editingStateCalls(calls).single.arguments as Map;
      expect(state['text'], '\nab',
          reason: 'UIKit deleteBackward sends nothing at offset 0, so the '
              'block start must sit after one platform-only character');
      expect(state['selectionBase'], 2);
      expect(state['selectionExtent'], 2);

      session.dispose();
      controller.dispose();
    });

    test('a typed line break is never block text beside the sentinel',
        () async {
      final document = _document('ab');
      final controller = HomericEditorController(
        document: document,
        selection: HomericSelection.collapsed(document.positionAt(0, 1)),
      );
      final session = HomericTextInputSession(controller: controller);
      final delegate = _FakeCommandDelegate();
      session.attach(blockId: 'a', commandDelegate: delegate);
      calls.clear();

      await _sendDeltas(binding, 1, <Map<String, Object?>>[
        _delta(
          oldText: '\nab',
          deltaText: '\n',
          start: 2,
          end: 2,
          selectionBase: 3,
          selectionExtent: 3,
        ),
      ]);

      expect(controller.document.blocks.single.text, 'ab',
          reason: 'Return reaches the document as performAction, not text');
      expect(_editingStateCalls(calls).last.arguments,
          containsPair('text', '\nab'));

      session.dispose();
      controller.dispose();
    });

    test('a keyboard inserting several lines splits them into blocks',
        () async {
      // Wispr Flow's keyboard inserts a whole multi-paragraph dictation with
      // one insertText, which reaches Homeric as one insertion delta.
      final document = _document('ab');
      final controller = HomericEditorController(
        document: document,
        selection: HomericSelection.collapsed(document.positionAt(0, 1)),
      );
      final session = HomericTextInputSession(controller: controller);
      session.attach(blockId: 'a', commandDelegate: _FakeCommandDelegate());

      await _sendDeltas(binding, 1, <Map<String, Object?>>[
        _delta(
          oldText: '\nab',
          deltaText: 'One.\n\nTwo.',
          start: 2,
          end: 2,
          selectionBase: 12,
          selectionExtent: 12,
        ),
      ]);

      expect(
        controller.document.blocks.map((block) => block.text),
        <String>['aOne.', '', 'Two.b'],
      );
      expect(controller.document.blocks.first.id, 'a');

      session.dispose();
      controller.dispose();
    });

    test('a multi-line replacement swaps the selected range for blocks',
        () async {
      final document = _document('abcd');
      final controller = HomericEditorController(
        document: document,
        selection: HomericSelection.collapsed(document.positionAt(0, 4)),
      );
      final session = HomericTextInputSession(controller: controller);
      session.attach(blockId: 'a', commandDelegate: _FakeCommandDelegate());

      await _sendDeltas(binding, 1, <Map<String, Object?>>[
        _delta(
          oldText: '\nabcd',
          deltaText: 'X\nY',
          start: 2,
          end: 4,
          selectionBase: 5,
          selectionExtent: 5,
        ),
      ]);

      expect(
        controller.document.blocks.map((block) => block.text),
        <String>['aX', 'Yd'],
      );

      session.dispose();
      controller.dispose();
    });

    test('deleting the sentinel dispatches document Backspace once', () async {
      final document = _documents(<String>['left', '']);
      final controller = HomericEditorController(
        document: document,
        selection: HomericSelection.collapsed(document.positionAt(1, 0)),
      );
      final session = HomericTextInputSession(controller: controller);
      final delegate = _FakeCommandDelegate();
      session.attach(blockId: 'b', commandDelegate: delegate);
      final revision = controller.documentRevision;

      await _sendDeltas(binding, 1, <Map<String, Object?>>[
        _delta(
          oldText: '\n',
          deltaText: '',
          start: 0,
          end: 1,
          selectionBase: 0,
          selectionExtent: 0,
        ),
      ]);

      expect(delegate.intents, hasLength(1));
      final intent = delegate.intents.single;
      expect(intent, isA<DeleteCharacterIntent>());
      expect((intent as DeleteCharacterIntent).forward, isFalse);
      expect(controller.documentRevision, revision,
          reason: 'the sentinel is never canonical text');
      expect(
        (_editingStateCalls(calls).last.arguments as Map)['text'],
        '\n',
        reason: 'an unhandled boundary Backspace restores the sentinel',
      );

      session.dispose();
      controller.dispose();
    });

    test('input reopened by a boundary Backspace hears the joined row',
        () async {
      final document = _documents(<String>['left', '']);
      final controller = HomericEditorController(
        document: document,
        selection: HomericSelection.collapsed(document.positionAt(1, 0)),
      );
      final session = HomericTextInputSession(controller: controller);
      // The host joins the rows, then focus reopens input on the survivor.
      final delegate = _JoiningDelegate(controller, session);
      session.attach(blockId: 'b', commandDelegate: delegate);
      calls.clear();

      await _sendDeltas(binding, 1, <Map<String, Object?>>[
        _delta(
          oldText: '\n',
          deltaText: '',
          start: 0,
          end: 1,
          selectionBase: 0,
          selectionExtent: 0,
        ),
      ]);

      expect(controller.document.blocks.map((b) => b.text), <String>['left']);
      expect(
        (_editingStateCalls(calls).last.arguments as Map)['text'],
        '\nleft',
        reason: 'the reopened connection is told what it holds',
      );

      session.dispose();
      controller.dispose();
    });

    test('batched keys replace a selection across paragraphs', () async {
      // iOS can deliver two keystrokes in one message while a selection
      // spans blocks. Both keys type over the whole selection.
      final document = _documents(<String>['first', 'second']);
      final controller = HomericEditorController(
        document: document,
        selection: HomericSelection(
          anchor: document.positionAt(0, 2),
          head: document.positionAt(1, 3),
        ),
      );
      final session = HomericTextInputSession(controller: controller);
      session.attach(blockId: 'b', commandDelegate: _FakeCommandDelegate());
      final state = _editingStateCalls(calls).last.arguments as Map;
      final text = state['text'] as String;
      final caret = state['selectionExtent'] as int;

      await _sendDeltas(binding, 1, <Map<String, Object?>>[
        _delta(
          oldText: text,
          deltaText: 'X',
          start: caret,
          end: caret,
          selectionBase: caret + 1,
          selectionExtent: caret + 1,
        ),
        _delta(
          oldText: text.replaceRange(caret, caret, 'X'),
          deltaText: 'Y',
          start: caret + 1,
          end: caret + 1,
          selectionBase: caret + 2,
          selectionExtent: caret + 2,
        ),
      ]);

      expect(
        controller.document.blocks.map((block) => block.text),
        <String>['fiXYond'],
      );

      session.dispose();
      controller.dispose();
    });

    /// Sends [keys] in one batch, typed at the shadow's caret, over a
    /// selection from "fi|rst" to "sec|ond".
    Future<String> typeOverSelection(
      List<String> keys, {
      bool smartPunctuation = false,
    }) async {
      calls.clear();
      TextInputConnection.debugResetId();
      final document = _documents(<String>['first', 'second']);
      final controller = HomericEditorController(
        document: document,
        selection: HomericSelection(
          anchor: document.positionAt(0, 2),
          head: document.positionAt(1, 3),
        ),
      );
      final uninstall = smartPunctuation
          ? const HomericSmartPunctuation().installOn(controller)
          : null;
      final session = HomericTextInputSession(controller: controller);
      session.attach(blockId: 'b', commandDelegate: _FakeCommandDelegate());
      final state = _editingStateCalls(calls).last.arguments as Map;
      var text = state['text'] as String;
      var caret = state['selectionExtent'] as int;
      final deltas = <Map<String, Object?>>[];
      for (final key in keys) {
        deltas.add(_delta(
          oldText: text,
          deltaText: key,
          start: caret,
          end: caret,
          selectionBase: caret + key.length,
          selectionExtent: caret + key.length,
        ));
        text = text.replaceRange(caret, caret, key);
        caret += key.length;
      }
      await _sendDeltas(binding, 1, deltas);
      final result =
          controller.document.blocks.map((block) => block.text).join('|');
      session.dispose();
      uninstall?.call();
      controller.dispose();
      return result;
    }

    for (final reopening in [false, true]) {
      test(
          'the keyboard hears only the value after the last batched key'
          '${reopening ? ' when focus reopens input' : ''}', () async {
        final document = _documents(<String>['first', 'second']);
        final controller = HomericEditorController(
          document: document,
          selection: HomericSelection(
            anchor: document.positionAt(0, 2),
            head: document.positionAt(1, 3),
          ),
        );
        final session = HomericTextInputSession(controller: controller);
        final host = _FakeCommandDelegate();
        // The document host moves input to the surviving row as the first
        // key lands: by retargeting, or by focus reopening it.
        final reopen = reopening;
        controller.addListener(() {
          if (controller.activeBlockId != 'a') return;
          if (reopen) {
            session.attach(blockId: 'a', commandDelegate: host);
          } else {
            session.retarget(blockId: 'a', commandDelegate: host);
          }
        });
        session.attach(blockId: 'b', commandDelegate: host);
        final state = _editingStateCalls(calls).last.arguments as Map;
        final text = state['text'] as String;
        final caret = state['selectionExtent'] as int;
        calls.clear();

        await _sendDeltas(binding, 1, <Map<String, Object?>>[
          _delta(
            oldText: text,
            deltaText: 'X',
            start: caret,
            end: caret,
            selectionBase: caret + 1,
            selectionExtent: caret + 1,
          ),
          _delta(
            oldText: text.replaceRange(caret, caret, 'X'),
            deltaText: 'Y',
            start: caret + 1,
            end: caret + 1,
            selectionBase: caret + 2,
            selectionExtent: caret + 2,
          ),
        ]);

        expect(controller.document.blocks.single.text, 'fiXYond');
        final sent = _editingStateCalls(calls);
        expect(sent, hasLength(1));
        expect((sent.single.arguments as Map)['text'], endsWith('fiXYond'));

        session.dispose();
        controller.dispose();
      });
    }

    test('input reopened by a later batched key hears the last value',
        () async {
      final document = _documents(<String>['first', 'second']);
      final controller = HomericEditorController(
        document: document,
        selection: HomericSelection(
          anchor: document.positionAt(0, 2),
          head: document.positionAt(1, 3),
        ),
      );
      final session = HomericTextInputSession(controller: controller);
      final host = _FakeCommandDelegate();
      controller.addListener(() {
        if (controller.activeBlockId != 'a') return;
        // A new command host takes the row once the second key lands.
        if (controller.document.blocks.first.text.contains('Y')) {
          session.attach(blockId: 'a', commandDelegate: _FakeCommandDelegate());
        }
      });
      session.attach(blockId: 'b', commandDelegate: host);
      final state = _editingStateCalls(calls).last.arguments as Map;
      final text = state['text'] as String;
      final caret = state['selectionExtent'] as int;
      calls.clear();

      await _sendDeltas(binding, 1, <Map<String, Object?>>[
        for (final (i, key) in ['X', 'Y', 'Z'].indexed)
          _delta(
            oldText: text.replaceRange(caret, caret, 'XYZ'.substring(0, i)),
            deltaText: key,
            start: caret + i,
            end: caret + i,
            selectionBase: caret + i + 1,
            selectionExtent: caret + i + 1,
          ),
      ]);

      final last = _editingStateCalls(calls).last.arguments as Map;
      expect(last['text'], endsWith(controller.document.blocks.single.text));
      expect(controller.document.blocks.single.text, startsWith('fiXY'));

      session.dispose();
      controller.dispose();
    });

    test('a key that repeats the next letter replaces the selection', () async {
      expect(await typeOverSelection(['o']), 'fioond');
      expect(await typeOverSelection(['o', 'n']), 'fionond');
    });

    test('batched keys over a selection each meet the typing rules', () async {
      expect(
        await typeOverSelection(['-', '-'], smartPunctuation: true),
        'fi—ond',
      );
    });

    test('ordinary deltas map through the sentinel offset', () async {
      final document = _document('ab');
      final controller = HomericEditorController(
        document: document,
        selection: HomericSelection.collapsed(document.positionAt(0, 1)),
      );
      final session = HomericTextInputSession(controller: controller);
      final delegate = _FakeCommandDelegate();
      session.attach(blockId: 'a', commandDelegate: delegate);
      calls.clear();

      await _sendDeltas(binding, 1, <Map<String, Object?>>[
        _delta(
          oldText: '\nab',
          deltaText: 'X',
          start: 2,
          end: 2,
          selectionBase: 3,
          selectionExtent: 3,
        ),
      ]);
      expect(controller.document.blocks.single.text, 'aXb');
      expect(controller.selection,
          HomericSelection.collapsed(controller.document.positionAt(0, 2)));
      expect(_editingStateCalls(calls), isEmpty);

      await _sendDeltas(binding, 1, <Map<String, Object?>>[
        _delta(
          oldText: '\naXb',
          deltaText: '',
          start: 1,
          end: 2,
          selectionBase: 1,
          selectionExtent: 1,
        ),
      ]);
      expect(controller.document.blocks.single.text, 'Xb');
      expect(controller.selection,
          HomericSelection.collapsed(controller.document.positionAt(0, 0)));
      expect(delegate.intents, isEmpty);

      await _sendDeltas(binding, 1, <Map<String, Object?>>[
        _delta(
          oldText: '\nXb',
          deltaText: 'Q',
          start: 0,
          end: 3,
          selectionBase: 1,
          selectionExtent: 1,
        ),
      ]);
      expect(controller.document.blocks.single.text, 'Q',
          reason: 'a platform range over the sentinel still edits the block');
      expect(delegate.intents, isEmpty);
      expect(_editingStateCalls(calls).last.arguments,
          containsPair('text', '\nQ'));

      // A caret placed before the sentinel inserts at offset 0, displacing
      // it; it must not become document text.
      await _sendDeltas(binding, 1, <Map<String, Object?>>[
        _delta(
          oldText: '\nQ',
          deltaText: 'Z',
          start: 0,
          end: 0,
          selectionBase: 1,
          selectionExtent: 1,
        ),
      ]);
      expect(controller.document.blocks.single.text, 'ZQ');
      expect(controller.selection,
          HomericSelection.collapsed(controller.document.positionAt(0, 1)));
      expect(_editingStateCalls(calls).last.arguments,
          containsPair('text', '\nZQ'));

      session.debugAutocorrectionPromptCallback!(1, 2);
      expect(delegate.autocorrectionPromptRanges, const <TextRange>[
        TextRange(start: 0, end: 1),
      ]);

      session.dispose();
      controller.dispose();
    });

    test('UIKit Smart Dashes stay off, so typed hyphens reach Homeric', () {
      final controller = HomericEditorController(
        document: _document(''),
        selection: const HomericSelection.collapsed(1),
      );
      final session = HomericTextInputSession(controller: controller);

      session.attach(blockId: 'a');

      final setClient =
          calls.firstWhere((call) => call.method == 'TextInput.setClient');
      final configuration =
          (setClient.arguments as List<Object?>)[1]! as Map<Object?, Object?>;
      expect(configuration['smartDashesType'],
          SmartDashesType.disabled.index.toString());

      session.dispose();
      controller.dispose();
    });

    test('the keyboard takes the light or dark look the host asks for', () {
      final controller = HomericEditorController(
        document: _document(''),
        selection: const HomericSelection.collapsed(1),
      );
      final session = HomericTextInputSession(controller: controller);
      Object? lastArguments(String method) =>
          calls.lastWhere((call) => call.method == method).arguments;

      session.keyboardAppearance = Brightness.dark;
      session.attach(blockId: 'a');
      final setClient = lastArguments('TextInput.setClient')! as List<Object?>;
      expect((setClient[1]! as Map<Object?, Object?>)['keyboardAppearance'],
          Brightness.dark.toString());

      session.keyboardAppearance = Brightness.light;
      final updated =
          lastArguments('TextInput.updateConfig')! as Map<Object?, Object?>;
      expect(updated['keyboardAppearance'], Brightness.light.toString());

      session.dispose();
      controller.dispose();
    });

    test('the connection names the view the host is drawn in', () {
      // Windows drops typed text for a connection with no view id.
      final controller = HomericEditorController(
        document: _document(''),
        selection: const HomericSelection.collapsed(1),
      );
      final session = HomericTextInputSession(controller: controller);
      Object? lastArguments(String method) =>
          calls.lastWhere((call) => call.method == method).arguments;

      session.viewId = 7;
      session.attach(blockId: 'a');
      final setClient = lastArguments('TextInput.setClient')! as List<Object?>;
      expect((setClient[1]! as Map<Object?, Object?>)['viewId'], 7);

      session.viewId = 3;
      final updated =
          lastArguments('TextInput.updateConfig')! as Map<Object?, Object?>;
      expect(updated['viewId'], 3);

      session.dispose();
      controller.dispose();
    });

    group('dashes typed at a line start on the soft keyboard', () {
      /// Types [typed] into an empty line one character at a time, as the
      /// iOS keyboard sends it: an insertion delta after the sentinel.
      Future<String> typeOnPhone(String typed) async {
        final controller = HomericEditorController(
          document: _document(''),
          selection: const HomericSelection.collapsed(1),
        );
        final uninstall = const HomericSmartPunctuation().installOn(controller);
        final session = HomericTextInputSession(controller: controller);
        session.attach(blockId: 'a', commandDelegate: _FakeCommandDelegate());
        for (final char in typed.split('')) {
          final text = controller.document.blocks.single.text;
          final caret = controller.blockOffsetForGlobalPosition(
              'a', controller.selection!.head);
          await _sendDeltas(binding, 1, <Map<String, Object?>>[
            _delta(
              oldText: '\n$text',
              deltaText: char,
              start: caret + 1,
              end: caret + 1,
              selectionBase: caret + 2,
              selectionExtent: caret + 2,
            ),
          ]);
        }
        final result = controller.document.blocks.single.text;
        session.dispose();
        uninstall();
        controller.dispose();
        return result;
      }

      for (final (typed, result) in <(String, String)>[
        ('--', '—'),
        ('-- ', '— '),
        ('---', '—-'),
        ('- ', '- '),
        ('- -', '—'),
        ('- --', '—-'),
        ('- item', '- item'),
      ]) {
        test('"$typed" makes "$result"', () async {
          expect(await typeOnPhone(typed), result);
          if (typed.endsWith('---') || typed == '- --') {
            expect(HomericDivider.isTyped(result), isTrue,
                reason: 'the host turns this line into a divider');
          }
        });
      }
    });
  });
}

Document _document(String text) => Document(<Block>[
      Block(
        id: 'a',
        type: 'paragraph',
        runs: <InlineRun>[InlineRun(text)],
      ),
    ]);

Document _documents(List<String> texts) => Document(<Block>[
      for (var index = 0; index < texts.length; index++)
        Block(
          id: String.fromCharCode('a'.codeUnitAt(0) + index),
          type: 'paragraph',
          runs: <InlineRun>[InlineRun(texts[index])],
        ),
    ]);

Map<String, Object?> _delta({
  required String oldText,
  required String deltaText,
  required int start,
  required int end,
  required int selectionBase,
  required int selectionExtent,
  int composingBase = -1,
  int composingExtent = -1,
  bool selectionIsDirectional = false,
}) =>
    <String, Object?>{
      'oldText': oldText,
      'deltaText': deltaText,
      'deltaStart': start,
      'deltaEnd': end,
      'selectionBase': selectionBase,
      'selectionExtent': selectionExtent,
      'selectionAffinity': 'TextAffinity.downstream',
      'selectionIsDirectional': selectionIsDirectional,
      'composingBase': composingBase,
      'composingExtent': composingExtent,
    };

Future<void> _sendDeltas(
  TestWidgetsFlutterBinding binding,
  int clientId,
  List<Map<String, Object?>> deltas,
) async {
  final message = const JSONMessageCodec().encodeMessage(<String, Object?>{
    'method': 'TextInputClient.updateEditingStateWithDeltas',
    'args': <Object?>[
      clientId,
      <String, Object?>{'deltas': deltas},
    ],
  });
  await binding.defaultBinaryMessenger.handlePlatformMessage(
    'flutter/textinput',
    message,
    (_) {},
  );
}

Future<void> _sendAction(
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

Future<void> _sendConnectionClosed(
  TestWidgetsFlutterBinding binding,
  int clientId,
) async {
  final message = const JSONMessageCodec().encodeMessage(<String, Object?>{
    'method': 'TextInputClient.onConnectionClosed',
    'args': <Object?>[clientId],
  });
  await binding.defaultBinaryMessenger.handlePlatformMessage(
    'flutter/textinput',
    message,
    (_) {},
  );
}

List<MethodCall> _editingStateCalls(List<MethodCall> calls) =>
    calls.where((call) => call.method == 'TextInput.setEditingState').toList();

final class _FakeCommandDelegate implements HomericTextInputCommandDelegate {
  final List<Intent> intents = <Intent>[];
  final List<RawFloatingCursorPoint> floatingCursorPoints =
      <RawFloatingCursorPoint>[];
  final List<TextRange> autocorrectionPromptRanges = <TextRange>[];
  int toolbarCount = 0;
  int transientCancelCount = 0;

  @override
  Object? invoke(Intent intent) {
    intents.add(intent);
    return null;
  }

  @override
  void showToolbar() => toolbarCount++;

  @override
  void updateFloatingCursor(RawFloatingCursorPoint point) {
    floatingCursorPoints.add(point);
  }

  @override
  void showAutocorrectionPromptRect(TextRange range) {
    autocorrectionPromptRanges.add(range);
  }

  @override
  void cancelTransientInput() => transientCancelCount++;
}

/// Joins the caret's row into the one above on Backspace, as the document
/// host does, then reopens input on the joined row.
final class _JoiningDelegate extends _FakeCommandDelegate {
  _JoiningDelegate(this.controller, this.session);

  final HomericEditorController controller;
  final HomericTextInputSession session;

  @override
  Object? invoke(Intent intent) {
    super.invoke(intent);
    if (intent is! DeleteCharacterIntent || intent.forward) return null;
    final document = controller.document;
    controller.setSelection(HomericSelection(
      anchor: document.positionAt(0, document.blocks.first.text.length),
      head: document.positionAt(1, 0),
    ));
    if (!controller.replaceSelectionStructurally('')) return false;
    session.attach(blockId: controller.activeBlockId!, commandDelegate: this);
    return true;
  }
}
