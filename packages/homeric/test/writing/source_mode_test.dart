// Source mode: every mark in a block shows as typed at once, whatever the
// caret, so a writer can audit the syntax behind a card. Nothing folds,
// nothing goes into a slot; what live preview would fold carries a
// HomericSourceMarkSpec for the host to set apart. Keys beside marks then
// edit one character at a time, and the caret may rest in a marker.

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' hide Decoration;
import 'package:flutter_test/flutter_test.dart';
import 'package:homeric/homeric.dart';
import 'package:homeric/writing.dart';

const _syntax = HomericSyntax(
  hangingLists: true,
  hangingTodos: true,
  hangingIndents: true,
);

Block _block(String text, {String id = 'b'}) =>
    Block(id: id, type: 'paragraph', runs: [InlineRun(text)]);

void main() {
  setUp(TextInputConnection.debugResetId);

  Future<String> viewText(
    WidgetTester tester,
    String text, {
    required bool source,
  }) async {
    final controller = HomericEditorController(
      document: Document([_block(text)]),
    );
    final session = HomericTextInputSession(controller: controller);
    addTearDown(session.dispose);
    addTearDown(controller.dispose);
    await tester.pumpWidget(Directionality(
      textDirection: TextDirection.ltr,
      child: SizedBox(
        width: 2000,
        child: HomericEditableParagraph(
          controller: controller,
          inputSession: session,
          blockId: 'b',
          resolveStyle: (_) => const TextStyle(fontSize: 14),
          deriveDecorations: (b) => _syntax.decorationsFor(
            b,
            source: source,
            dropCap: const HomericDropCapLayout(indent: 40, lineTwo: 20),
          ),
        ),
      ),
    ));
    await tester.pump();
    return tester
        .renderObject<RenderHomericParagraph>(find.byType(HomericParagraph))
        .source
        .viewText
        // `++` is drawn joined, so a line never breaks inside it.
        .replaceAll('\u2060', '');
  }

  // Every form a note can hold, as typed.
  const every = [
    '## A heading',
    '**bold** and *italic* and `code`',
    'a ==highlight== and ~~struck~~ and ++aside++',
    '{{passage|its note}} then',
    'a link to [[Another note]] and @[[A hub]]',
    'a footnote^[the note] here',
    'a reference[^1] here',
    '[^1]: the reference note',
    '%% a note to self',
    '> a quote',
    '- a bullet',
    '1. a number',
    '  - nested',
    '- [ ] a to-do',
    '- [x] done',
    '^^Drop cap paragraph',
    '(img cat.png|a cat)',
    '---',
    'a [label](https://example.com) link',
    '  indented paragraph',
  ];

  group('source mode shows every mark as typed', () {
    for (final text in every) {
      testWidgets(text, (tester) async {
        expect(await viewText(tester, text, source: true), text);
      });
    }
  });

  testWidgets('live preview still folds them', (tester) async {
    expect(await viewText(tester, '**bold** [[x]]', source: false),
        isNot('**bold** [[x]]'));
  });

  test('no widget survives, and only `++` is replaced (joined)', () {
    for (final text in every) {
      for (final d in _syntax.decorationsFor(_block(text), source: true)) {
        if (d.kind == DecorationKind.replace) {
          expect(text.substring(d.start, d.end + 1), '++', reason: text);
          expect((d.spec! as ReplacementContent).text, '+\u2060');
        } else {
          expect(d.kind, DecorationKind.inline, reason: text);
        }
      }
    }
  });

  test('asSource keeps the joined `++` when a host converts again', () {
    final once = _syntax.decorationsFor(_block('a ++b++ c'), source: true);
    expect(HomericSyntax.asSource(once), once);
  });

  test('the caret still stops between the two `+` of a joined `++`', () {
    final block = _block('a ++b++ c');
    final view = deriveViewText(
      block,
      _syntax.decorationsFor(block, source: true),
    );
    for (final offset in [2, 3, 4, 6, 7]) {
      expect(view.viewMap.isInsideReplacedSpan(offset), isFalse,
          reason: '$offset');
    }
    expect(view.viewMap.docToView(3), 4);
    expect(view.viewMap.viewToDoc(4), 3);
  });

  test('marks inside a fold keep their styles', () {
    final kinds = [
      for (final d in _syntax.decorationsFor(
        _block('see^[**bold** note] and {{a *b*|note}}'),
        source: true,
      ))
        if (d.spec case HomericMarkSpec(:final kind)) kind,
    ];
    expect(kinds, containsAll([HomericMarkKind.bold, HomericMarkKind.italic]));
  });

  test('what live preview folds is marked as source', () {
    List<(int, int)> sourceRuns(String text) => [
          for (final d in _syntax.decorationsFor(_block(text), source: true))
            if (d.spec == HomericSourceMarkSpec.instance) (d.start, d.end),
        ]..sort((a, b) => a.$1.compareTo(b.$1));

    expect(sourceRuns('**bold**'), [(0, 2), (6, 8)]);
    expect(sourceRuns('## Title'), [(0, 3)]);
    expect(sourceRuns('- [ ] task'), [(0, 6)]);
    expect(sourceRuns('plain words'), isEmpty);
  });

  test('styles stay, so bold still reads bold between its marks', () {
    final kinds = [
      for (final d in _syntax.decorationsFor(
        _block('**bold** ## and ==hi=='),
        source: true,
      ))
        if (d.spec case HomericMarkSpec(:final kind)) kind,
    ];
    expect(
        kinds, containsAll([HomericMarkKind.bold, HomericMarkKind.highlight]));
  });

  test('a drop cap is not raised in source mode', () {
    final specs = [
      for (final d in _syntax.decorationsFor(_block('^^Once'), source: true))
        d.spec,
    ];
    expect(
      specs.whereType<HomericMarkSpec>().map((s) => s.kind),
      isNot(contains(HomericMarkKind.dropCap)),
    );
  });

  test('nothing hangs in source mode', () {
    expect(_syntax.listHangFor(_block('- a')), isNotNull);
    expect(_syntax.listHangFor(_block('- a'), source: true), isNull);
    expect(_syntax.listHangFor(_block('  words'), source: true), isNull);
  });

  test('asSource converts a host\'s own decorations', () {
    final out = HomericSyntax.asSource([
      Decoration.replace('b', 0, 2, replacementLength: 5, spec: 'host'),
      Decoration.replace('b', 3, 3, replacementLength: 0),
      Decoration.widget('b', 4, spec: 'slot'),
      Decoration.inline('b', 4, 6, spec: 'ink'),
    ]);
    expect(out, hasLength(2));
    expect(out.first.spec, HomericSourceMarkSpec.instance);
    expect((out.first.start, out.first.end), (0, 2));
    expect(out.last.spec, 'ink');
  });

  group('editing in source mode', () {
    test('Backspace after a shown ** takes one *', () {
      final document = Document([_block('a **b** c')]);
      final controller = HomericEditorController(
        document: document,
        selection: HomericSelection.collapsed(document.positionAt(0, 7)),
      );
      var source = true;
      final stop = HomericMarkDeletes(
        syntax: _syntax,
        isActive: () => !source,
      ).installOn(controller);
      addTearDown(() {
        stop();
        controller.dispose();
      });
      controller.deleteBackward();
      expect(controller.document.blocks.single.text, 'a **b* c');
      // Back in live preview, a shown pair goes as a pair again.
      source = false;
      controller.undo();
      expect(controller.document.blocks.single.text, 'a **b** c');
    });

    test('the caret may rest in a list marker', () async {
      final document =
          Document([_block('words', id: 'l0'), _block('- two', id: 'l1')]);
      final controller = HomericEditorController(
        document: document,
        selection: HomericSelection.collapsed(document.positionAt(1, 5)),
      );
      final stop = HomericListNesting(
        hangingLists: true,
        isActive: () => false,
      ).installOn(controller);
      addTearDown(() {
        stop();
        controller.dispose();
      });
      controller.setSelection(
        HomericSelection.collapsed(document.positionAt(1, 0)),
      );
      await Future<void>.delayed(Duration.zero);
      expect(controller.selection!.head, document.positionAt(1, 0));
    });
  });
}
