import 'package:flutter_test/flutter_test.dart';
import 'package:homeric/homeric.dart';
import 'package:homeric/writing.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const syntax = HomericSyntax(linkWordsOnly: true);

  /// An editor over [marked] (a block per line) with `^` where the caret
  /// is, or `^` twice around a selection.
  HomericEditorController editor(
    String marked, {
    HomericSyntax using = syntax,
    bool Function()? active,
    int? Function(String)? openAt,
    List<HomericWritingFeature> first = const [],
    HomericMutationPolicy? policy,
  }) {
    final marks = <(int, int)>[];
    final blocks = <Block>[];
    for (final (i, line) in marked.split('\n').indexed) {
      var text = line;
      while (text.contains('^')) {
        marks.add((i, text.indexOf('^')));
        text = text.replaceFirst('^', '');
      }
      blocks.add(Block(id: 'b$i', type: 'paragraph', runs: [InlineRun(text)]));
    }
    final document = Document(blocks);
    int at((int, int) mark) => document.positionAt(mark.$1, mark.$2);
    final controller = HomericEditorController(
      navigateVisibleText: true,
      document: document,
      mutationPolicy: policy,
      selection:
          HomericSelection(anchor: at(marks.first), head: at(marks.last)),
    );
    addTearDown(controller.dispose);
    for (final feature in [
      ...first,
      HomericLinkWords(syntax: using, isActive: active, openLinkAt: openAt),
      const HomericQuoteContinuation(),
      HomericMarkDeletes(syntax: using, isActive: active, openLinkAt: openAt),
    ]) {
      addTearDown(feature.installOn(controller));
    }
    return controller;
  }

  /// An [editor] whose lines are one block.
  HomericEditorController softBroken(String marked) {
    final at = marked.indexOf('^');
    final c = editor('^');
    final text = marked.replaceFirst('^', '');
    final tx = Transaction(c.document)
      ..insertText(c.document.positionAt(0, 0), text);
    expect(c.applyTransaction(tx), isTrue);
    c.setSelection(HomericSelection.collapsed(c.document.positionAt(0, at)));
    return c;
  }

  /// The document as [editor] reads it.
  String shown(HomericEditorController c) {
    final head = c.document.resolve(c.selection!.head) as InlinePosition;
    return [
      for (final (i, b) in c.document.blocks.indexed)
        i == head.blockIndex
            ? b.text.replaceRange(head.offset, head.offset, '^')
            : b.text,
    ].join('\n');
  }

  void key(HomericEditorController c, {bool forward = false}) {
    final at = c.document.resolve(c.selection!.head) as InlinePosition;
    final from = forward ? at.offset : at.offset - 1;
    c.applyBlockEditBatch(
      blockId: at.block.id,
      edits: [CanonicalTextEdit(from, from + 1, '')],
      selection: BlockTextSelection.collapsed(from),
    );
  }

  List<String> hidden(String text, {int? caret, HomericSyntax using = syntax}) {
    final block = Block(id: 'b', type: 'paragraph', runs: [InlineRun(text)]);
    return [
      for (final d in using.decorationsFor(block, caret: caret))
        if (isSealedMarkHideDecoration(d)) text.substring(d.start, d.end),
    ];
  }

  group('what shows', () {
    test('the target and brackets stay hidden with the caret in the words', () {
      const text = 'a [[70160a1e|old lamp]] b';
      for (final caret in [null, 0, 14, 17, 23]) {
        expect(hidden(text, caret: caret), ['[[70160a1e|', ']]']);
      }
      final block = Block(id: 'b', type: 'paragraph', runs: [InlineRun(text)]);
      final view =
          deriveViewText(block, syntax.decorationsFor(block, caret: 16));
      expect(view.viewText, 'a old lamp b');
    });

    test('a link with no words of its own still opens as typed', () {
      expect(hidden('a [[Old lamp]]', caret: 8), isEmpty);
    });

    test('off, the source opens as before', () {
      expect(
        hidden('a [[id|lamp]]', caret: 9, using: const HomericSyntax()),
        isEmpty,
      );
    });
  });

  group('typing', () {
    void types(String before, String text, String after) =>
        test('$text in $before', () {
          final c = editor(before);
          c.replaceSelection(text);
          expect(shown(c), after);
        });

    types('a [[id|lam^p]]', 'x', 'a [[id|lamx^p]]');
    types('a [[id|lam^p]]', ' ', 'a [[id|lam ^p]]');
    types('a [[id|lamp^]]', 's', 'a [[id|lamps^]]');
    types('a [[id|lamp^]]', ' ', 'a [[id|lamp]] ^');
    types('a [[id|lamp]^]', 's', 'a [[id|lamps^]]');
    types('a [[id|lamp]]^', 's', 'a [[id|lamp]]s^');
    types('[[id|^lamp]]', ' ', ' ^[[id|lamp]]');
    types('[[^id|lamp]]', 'c', '[[id|c^lamp]]');
    types('^[[id|lamp]]', 'c', 'c^[[id|lamp]]');
    // Brackets never land in the words.
    types('[[id|la^mp]]', '[', '[[id|la^mp]]');
    types('[[id|l^am^p]]', ']', '[[id|lam^p]]');
    types('[[id|lamp^]]', '[', '[[id|lamp]][^');
    types('[[id|^lamp]]', '[', '[^[[id|lamp]]');
    types('[[id|la^mp]]', 'a [b](c)', '[[id|laa b(c)^mp]]');
    // Over a selection.
    types('[[id|^lamp^]]', 'wick', '[[id|wick^]]');
    types('[[id|^lamp^]]', 'wick ', '[[id|wick]] ^');
    types('[[id|^lamp^]]', ' ', ' ^');
    types('[[id|la^mp^]]', 'mb ', '[[id|lamb]] ^');

    test('stays as typed in source mode', () {
      final c = editor('[[id|lamp^]]', active: () => false);
      c.replaceSelection(' ');
      expect(shown(c), '[[id|lamp ^]]');
    });
  });

  test('a link whose target is being typed is left as typed', () {
    final c = editor('a [[g^|atlas]]', openAt: (_) => 2);
    final block = c.document.blocks.single;
    expect(
      syntax
          .decorationsFor(block, caret: 5, openLinkAt: 2)
          .where(isSealedMarkHideDecoration),
      isEmpty,
    );
    c.replaceSelection('r');
    expect(shown(c), 'a [[gr^|atlas]]');
    key(c);
    key(c);
    expect(shown(c), 'a [[^|atlas]]');
  });

  group('Backspace and Delete', () {
    test('take letters, stay with the words, and take the link last', () {
      final c = editor('a [[id|abc]]^ d');
      key(c);
      expect(shown(c), 'a [[id|ab^]] d');
      c.replaceSelection('x');
      expect(shown(c), 'a [[id|abx^]] d');
      key(c);
      key(c);
      expect(shown(c), 'a [[id|a^]] d');
      key(c);
      expect(shown(c), 'a ^ d');
      c.undo();
      expect(shown(c), contains('[[id|a'));
    });

    test('the last letter of a mark that is all of the words takes both', () {
      for (final words in ['**a**', '==a==', '==**a**==']) {
        for (final forward in [false, true]) {
          final c =
              editor(forward ? 'x ^[[id|$words]] y' : 'x [[id|$words]]^ y');
          key(c, forward: forward);
          expect(shown(c), 'x ^ y', reason: '$words, forward: $forward');
        }
      }
      final c = editor('x [[id|b **a**]]^ y');
      key(c);
      expect(shown(c), startsWith('x [[id|b '));
      expect(shown(c), isNot(contains('*')));
    });

    test('from the front', () {
      final c = editor('a ^[[id|abc]] d');
      key(c, forward: true);
      expect(shown(c), 'a [[id|^bc]] d');
      c.replaceSelection('A');
      expect(shown(c), 'a [[id|A^bc]] d');
    });

    test('step out of the words onto the text beside them', () {
      final c = editor('a [[id|^bc]] d');
      key(c);
      expect(shown(c), 'a^[[id|bc]] d');
    });
  });

  group('Return', () {
    void breaks(String before, String after) => test(before, () {
          final c = editor(before);
          c.insertParagraphBreak();
          expect(shown(c), after);
          final split = c.document;
          c.undo();
          expect(c.document.blockCount, before.split('\n').length);
          expect(c.document.blocks.first.text,
              before.split('\n').first.replaceAll('^', ''));
          c.redo();
          expect(c.document, split);
        });

    breaks('a [[id|foo^bar]] b', 'a [[id|foo]]\n^bar b');
    breaks('a [[id|foobar^]] b', 'a [[id|foobar]]\n^ b');
    breaks('a [[id|foobar]]^ b', 'a [[id|foobar]]\n^ b');
    breaks('[[id|foobar^]]', '[[id|foobar]]\n^');
    breaks('a ^[[id|foobar]] b', 'a \n^[[id|foobar]] b');
    breaks('- a [[id|foo^bar]] b', '- a [[id|foo]]\n- ^bar b');
    breaks('1. [[id|foo^bar]]', '1. [[id|foo]]\n2. ^bar');
    breaks('> [[id|foobar^]]', '> [[id|foobar]]\n> ^');
    breaks(
        '[[a|x]] [[id|foo^bar]] [[b|y]]', '[[a|x]] [[id|foo]]\n^bar [[b|y]]');
    breaks('[[id|fo^ob^ar]]', '[[id|fo]]\n^ar');

    test('before the first word keeps the link whole below', () {
      final c = editor('a [[id|^foobar]] b');
      c.insertParagraphBreak();
      expect(c.document.blocks.map((b) => b.text), ['a ', '[[id|foobar]] b']);
    });

    test('in source mode breaks the source', () {
      final c = editor('[[id|foo^bar]]', active: () => false);
      c.insertParagraphBreak();
      expect(shown(c), '[[id|foo\n^bar]]');
    });

    test('pasted lines split the words the same way', () {
      final c = editor('[[id|foo^bar]] b');
      c.replaceSelectionStructurally('one\ntwo\nthree');
      expect(shown(c), '[[id|foo]]one\ntwo\nthree^bar b');
    });
  });

  test('a selection over blocks leaves whole links behind', () {
    final c = editor('a [[id|foo^bar]]\nmiddle\n[[ie|baz^qux]] b');
    c.replaceSelectionStructurally('');
    expect(shown(c), 'a [[id|foo]]^qux b');
  });

  test('a list numbered again before the links are looked at', () {
    for (final (before, after) in [
      ('1. [[id|foo^bar]]\n2. next', '1. [[id|foo]]\n2. ^bar\n3. next'),
      (
        '1. a\n2. [[id|foo^bar]]\n3. [[ie|next]]',
        '1. a\n2. [[id|foo]]\n3. ^bar\n4. [[ie|next]]'
      ),
    ]) {
      final c = editor(before, first: [const HomericListNumbering()]);
      c.insertParagraphBreak();
      expect(shown(c), after);
    }
  });

  group('letters that repeat over the cut stay in their own link:', () {
    for (final (before, after) in [
      ('[[a|fo^o]]\n[[b|f^oo]]', '[[a|fo]]^oo'),
      ('[[a|f^oo]]\n[[b|fo^o]]', '[[a|f]]^o'),
      // Reads as the first block did before.
      ('[[a|he^re]]\n[[b|he^re]]', '[[a|he]]^re'),
      ('x\n[[a|he^re]]\n[[b|he^re]]\ny', 'x\n[[a|he]]^re\ny'),
      ('[[a|fo^o]]\n^oo', '[[a|fo]]^oo'),
      ('oo^\n[[b|o^o]]', 'oo^o'),
    ]) {
      test(before.replaceAll('\n', ' / '), () {
        final c = editor(before);
        c.replaceSelectionStructurally('');
        expect(shown(c), after);
      });
    }
  });

  test('Return inside a soft-broken quote', () {
    for (final (before, after) in [
      ('a [[id|foo^bar]] b', 'a [[id|foo]]\n> ^bar b'),
      ('a [[id|foobar^]] b', 'a [[id|foobar]]\n> ^ b'),
      ('a [[id|foobar]]^ b', 'a [[id|foobar]]\n> ^ b'),
      ('a b^ [[id|foobar]]', 'a b\n> ^ [[id|foobar]]'),
    ]) {
      final c = softBroken('> $before\n> next');
      final start = c.document;
      c.insertParagraphBreak();
      expect(shown(c), '> $after\n> next');
      c.undo();
      expect(c.document, start);
    }
    final c = softBroken('> a [[id|^foobar]] b\n> next');
    c.insertParagraphBreak();
    expect(c.document.blocks.single.text, '> a \n> [[id|foobar]] b\n> next');
  });

  test('what an input method commits keeps the link whole, in one undo step',
      () {
    for (final (before, typed, after) in [
      ('[[id|la^mp]] b', 'e', '[[id|lae^mp]] b'),
      ('[[id|la^mp]] b', '[', '[[id|la^mp]] b'),
      ('[[id|la^mp]] b', 'x]y', '[[id|laxy^mp]] b'),
      ('[[id|lamp^]] b', 'x[y', '[[id|lampx]][y^ b'),
      ('[[id|^lamp]] b', '[', '[[[id|^lamp]] b'),
      ('[[id|^lamp]] b', ' ', ' [[id|^lamp]] b'),
      ('[[id|lamp^]]', ' ', '[[id|lamp]] ^'),
      ('[[id|lamp^]] b', 's ', '[[id|lamps]] ^ b'),
      ('[[id|la^mp]] b', ' ', '[[id|la ^mp]] b'),
      ('[[id|^lamp^]] b', ' ', ' ^ b'),
      ('[[id|^lamp^]] b', '[', '[^ b'),
      ('[[id|lamp^]] b', ']x', '[[id|lamp]]]x^ b'),
      ('[[id|lamp]]^ b', 'x]]', '[[id|lamp]]x]]^ b'),
      ('[[id|^lamp]] b', '[x', '[x[[id|^lamp]] b'),
      ('[[id|^ lamp]] b', ' ', ' [[id|^ lamp]] b'),
      ('[[id|^lamp^]] b', 'lamp ', '[[id|lamp]] ^ b'),
      ('[[id|la^m^p]] b', '[', '[[id|la^p]] b'),
      ('[[id|lam^p^]] b', ' ', '[[id|lam]] ^ b'),
      ('[[id|^lamp^]] b', ' ]y', '[[id| y^]] b'),
      ('[[id|la^m^p]] b', 'm', '[[id|lam^p]] b'),
    ]) {
      // Committed by a last edit, the same value again, a blur, a tap, or
      // the editor going read-only.
      for (final end in ['edit', 'value', 'blur', 'tap', 'readOnly']) {
        final c = editor(before);
        final start = c.document;
        final id = c.document.blocks.single.id;
        final from = before.indexOf('^');
        final to = before.replaceFirst('^', '').lastIndexOf('^');
        void put(int a, int b, String text, {bool composing = true}) =>
            c.applyBlockEditBatch(
              blockId: id,
              edits: [CanonicalTextEdit(a, b, text)],
              selection: BlockTextSelection.collapsed(a + text.length),
              composing: composing ? BlockTextRange(a, a + text.length) : null,
            );
        final last = to > from ? to : from;
        if (end == 'edit') {
          put(from, last, 'q');
          put(from, from + 1, typed, composing: false);
        } else {
          put(from, last, typed);
          if (end == 'blur') {
            c.interruptComposition(CompositionInterruption.blur);
          } else if (end == 'tap') {
            c.relocateSelection(c.selection!);
          } else if (end == 'readOnly') {
            c.setReadOnly(true);
            c.setReadOnly(false);
          } else {
            c.applyBlockEditBatch(
              blockId: id,
              edits: const [],
              selection: BlockTextSelection.collapsed(from + typed.length),
            );
          }
        }
        expect(c.composing, isNull);
        expect(shown(c), after, reason: '$before, $typed, by $end');
        c.undo();
        expect(c.document, start, reason: '$before, $typed, by $end');
      }
    }
  });

  test('an edit in another block tidies what was composed before it', () {
    final c = editor('[[id|la^mp]]\nnext');
    c.applyBlockEditBatch(
      blockId: 'b0',
      edits: const [CanonicalTextEdit(7, 7, '[')],
      selection: const BlockTextSelection.collapsed(8),
      composing: const BlockTextRange(7, 8),
    );
    expect(
      c.applyBlockEditBatch(
        blockId: 'b1',
        edits: const [CanonicalTextEdit(4, 4, '!')],
        selection: const BlockTextSelection.collapsed(5),
      ),
      isTrue,
    );
    expect(shown(c), '[[id|lamp]]\nnext!^');
    c.undo();
    expect(c.document.blocks.map((b) => b.text), ['[[id|lamp]]', 'next']);
  });

  test('a refused edit elsewhere leaves no composition half finished', () {
    final c = editor(
      '[[id|la^mp]]\nnext',
      policy: (request) => !request.after.blocks[1].text.contains('!'),
    );
    c.applyBlockEditBatch(
      blockId: 'b0',
      edits: const [CanonicalTextEdit(7, 7, '[')],
      selection: const BlockTextSelection.collapsed(8),
      composing: const BlockTextRange(7, 8),
    );
    expect(
      c.applyBlockEditBatch(
        blockId: 'b1',
        edits: const [CanonicalTextEdit(4, 4, '!')],
        selection: const BlockTextSelection.collapsed(5),
      ),
      isFalse,
    );
    expect(shown(c), '[[id|la^mp]]\nnext');
    expect(c.canUndo, isTrue);
    expect(c.setSelection(HomericSelection.collapsed(c.selection!.head - 1)),
        isTrue);
  });

  test('an edit from outside may change a link\'s hidden source', () {
    for (final (from, to, after) in [
      (3, 4, '[[ac|words]]'),
      (2, 3, '[[bc|words]]'),
      (1, 2, '[abc|words]]'),
      (5, 6, '[[abcwords]]'),
      (11, 12, '[[abc|words]'),
    ]) {
      final c = editor('^[[abc|words]]');
      final tx = Transaction(c.document)
        ..deleteRange(
          c.document.positionAt(0, from),
          c.document.positionAt(0, to),
        );
      expect(c.applyTransaction(tx), isTrue);
      expect(c.document.blocks.single.text, after);
    }
  });

  test('syntaxes that show links otherwise are not equal', () {
    expect(syntax, isNot(const HomericSyntax()));
    expect(syntax, const HomericSyntax(linkWordsOnly: true));
  });

  test('blocks moved whole keep their links', () {
    final c = editor('[[a|one^]]\n[[b plain\n[[b|two]]');
    final move = Transaction(c.document)..moveBlock('b0', 2);
    expect(
      c.applyPreparedCommand(HomericPreparedCommand(
        stages: [move],
        selection: c.selection!.map(move.mapping),
      )),
      isTrue,
    );
    expect(c.document.blocks.map((b) => b.text),
        ['[[b plain', '[[b|two]]', '[[a|one]]']);
  });

  test('joining blocks and rewriting links elsewhere mends nothing', () {
    final c = editor('a [[id|foo]]\n^[[ie|bar]] b');
    c.deleteBackward();
    expect(shown(c), 'a [[id|foo]]^[[ie|bar]] b');
  });
}
