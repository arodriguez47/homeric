import 'package:flutter_test/flutter_test.dart';
import 'package:homeric/homeric.dart';

/// Text corrected under the writer: `OLD` becomes `NEWER` in the document
/// and in all that Undo and Redo hold, and is no step of its own.
void main() {
  HomericEditorController editor(
    String text, {
    HomericMutationPolicy? policy,
  }) {
    final document = Document([
      for (final (i, line) in text.split('\n').indexed)
        Block(id: 'b$i', type: 'paragraph', runs: [InlineRun(line)]),
    ]);
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection.collapsed(document.positionAt(0, 0)),
      mutationPolicy: policy,
    );
    addTearDown(controller.dispose);
    return controller;
  }

  void put(
    HomericEditorController c,
    int start,
    int end,
    String text, {
    bool composing = false,
  }) =>
      expect(
        c.applyBlockEditBatch(
          blockId: 'b0',
          edits: [CanonicalTextEdit(start, end, text)],
          selection: BlockTextSelection.collapsed(start + text.length),
          composing:
              composing ? BlockTextRange(start, start + text.length) : null,
        ),
        isTrue,
      );

  void correct(Transaction tx) {
    for (var i = tx.doc.blockCount - 1; i >= 0; i--) {
      final found = 'OLD'.allMatches(tx.doc.blocks[i].text).toList();
      for (final m in found.reversed) {
        final at = tx.doc.positionAt(i, m.start);
        tx
          ..deleteRange(at, tx.doc.positionAt(i, m.end))
          ..insertText(at, 'NEWER');
      }
    }
  }

  /// The text with `^` at the caret.
  String shown(HomericEditorController c) {
    final head = c.document.resolve(c.selection!.head) as InlinePosition;
    return [
      for (final (i, b) in c.document.blocks.indexed)
        i == head.blockIndex
            ? b.text.replaceRange(head.offset, head.offset, '^')
            : b.text,
    ].join('\n');
  }

  test('every state undo and redo bring back is corrected, none is lost', () {
    final c = editor('x');
    put(c, 0, 0, '(OLD) ');
    put(c, 0, 0, 'a ');
    c.insertParagraphBreak(trailingBlockId: 'b9');
    put(c, 0, 0, 'b ');
    put(c, 0, 0, 'c ');
    c
      ..undo()
      ..undo();
    final before = c.document;
    final heard = <HomericCommittedChange>[];
    final sub = c.committedChanges.listen(heard.add);
    addTearDown(sub.cancel);

    expect(c.rewriteThroughHistory(correct), isTrue);
    expect(shown(c), 'a \n^(NEWER) x');
    const states = ['^x', '(NEWER) ^x', 'a ^(NEWER) x', 'a \n^(NEWER) x'];
    const later = ['b ^a \n(NEWER) x', 'c ^b a \n(NEWER) x'];
    for (var round = 0; round < 2; round++) {
      for (final state in states.reversed.skip(1)) {
        expect(c.undo(), isTrue);
        expect(shown(c), state);
      }
      expect(c.canUndo, isFalse);
      for (final state in [...states.skip(1), ...later]) {
        expect(c.redo(), isTrue);
        expect(shown(c), state);
      }
      expect(c.canRedo, isFalse);
      c
        ..undo()
        ..undo();
    }
    return Future<void>.delayed(Duration.zero, () {
      expect(heard.first.origin, HomericCommitOrigin.externalTransaction);
      expect(heard.first.before, same(before));
      // Each mapping still leads from one document into the next.
      for (final change in heard) {
        expect(
          change.mapping.map(change.before.size, assoc: 1),
          change.after.size,
        );
      }
    });
  });

  test('a place inside corrected text holds through undo and redo', () async {
    final c = editor('(OLD) (OLD) x');
    put(c, 13, 13, '!');
    put(c, 0, 0, 'ab');
    put(c, 8, 8, 'cd');
    // One of the two goes.
    put(c, 10, 15, '');
    for (var i = 0; i < 2; i++) {
      c.undo();
    }
    final heard = <HomericCommittedChange>[];
    final sub = c.committedChanges.listen(heard.add);
    addTearDown(sub.cancel);
    expect(c.rewriteThroughHistory(correct), isTrue);
    for (var i = 0; i < 2; i++) {
      c
        ..undo()
        ..undo()
        ..redo()
        ..redo()
        ..redo()
        ..redo()
        ..undo()
        ..undo();
    }
    await Future<void>.delayed(Duration.zero);
    for (final change in heard.skip(1)) {
      final from = change.before.blocks.single.text;
      final to = change.after.blocks.single.text;
      final was = 'NEWER'.allMatches(from).toList();
      final now = 'NEWER'.allMatches(to).toList();
      // The first is always there; the second, but for one step.
      for (var k = 0; k < was.length && k < now.length; k++) {
        for (var i = 0; i < 5; i++) {
          final result = change.mapping.mapResult(
            change.before.positionAt(0, was[k].start + i),
          );
          expect(
            (result.pos, result.deleted),
            (change.after.positionAt(0, now[k].start + i), false),
            reason: '$from -> $to, the letter $i of ${k + 1}',
          );
        }
      }
    }
  });

  test('and through a block that moved', () async {
    final c = editor('OLD a\nOLD b\nOLD c');
    expect(
      c.applyTransaction(Transaction(c.document)..moveBlock('b2', 0)),
      isTrue,
    );
    expect(c.rewriteThroughHistory(correct), isTrue);
    final heard = <HomericCommittedChange>[];
    final sub = c.committedChanges.listen(heard.add);
    addTearDown(sub.cancel);
    c
      ..undo()
      ..redo()
      ..undo();
    await Future<void>.delayed(Duration.zero);
    expect(heard, hasLength(3));
    for (final change in heard) {
      for (final id in ['b0', 'b1', 'b2']) {
        for (var i = 0; i < 5; i++) {
          final result = change.mapping.mapResult(
            change.before.positionAt(change.before.indexOfBlockId(id)!, i),
          );
          expect(
            (result.pos, result.deleted),
            (
              change.after.positionAt(change.after.indexOfBlockId(id)!, i),
              false,
            ),
            reason: '$id, $i',
          );
        }
      }
    }
  });

  test('only history holds it: the document is untouched, undo is right', () {
    final c = editor('(OLD) x');
    put(c, 0, 6, '');
    final before = c.document;
    expect(c.rewriteThroughHistory(correct), isTrue);
    expect(c.document, same(before));
    c.undo();
    expect(c.document.blocks.single.text, '(NEWER) x');
  });

  test('nothing to correct changes nothing', () {
    final c = editor('x');
    put(c, 0, 0, 'a');
    final revision = c.stateRevision;
    expect(c.rewriteThroughHistory(correct), isFalse);
    expect(c.stateRevision, revision);
  });

  test('an open composition is committed first, one step to take back', () {
    final c = editor('(OLD) x');
    put(c, 0, 0, 'e', composing: true);
    put(c, 0, 1, 'é', composing: true);
    expect(c.rewriteThroughHistory(correct), isTrue);
    expect(c.composing, isNull);
    expect(shown(c), 'é^(NEWER) x');
    c.undo();
    expect(shown(c), '^(NEWER) x');
    expect(c.canUndo, isFalse);
  });

  test('a policy sees history too, and refuses the whole of it', () {
    HomericMutationRequest? asked;
    final c = editor('(OLD) x', policy: (request) {
      if (request.origin != HomericCommitOrigin.externalTransaction) {
        return true;
      }
      asked = request;
      return false;
    });
    put(c, 0, 6, '');
    expect(c.rewriteThroughHistory(correct), isFalse);
    expect(
      asked!.retainedHistoryMutations.single.after.blocks.single.text,
      '(NEWER) x',
    );
    c.undo();
    expect(c.document.blocks.single.text, '(OLD) x');
  });

  test('refused when it would do more than change text, or read-only', () {
    final c = editor('(OLD) x\ny');
    for (final more in <void Function(Transaction)>[
      (tx) => tx.setBlockType('b0', 'heading'),
      (tx) => tx.setBlockAttributes('b0', const {'level': 1}),
      (tx) => tx.toggleMark(
            tx.doc.positionAt(0, 0),
            tx.doc.positionAt(0, 2),
            'bold',
            true,
          ),
    ]) {
      expect(
        c.rewriteThroughHistory((tx) {
          correct(tx);
          more(tx);
        }),
        isFalse,
      );
    }
    expect(
      c.rewriteThroughHistory(
        (tx) =>
            tx.deleteRange(tx.doc.positionAt(0, 1), tx.doc.positionAt(1, 0)),
      ),
      isFalse,
    );
    c.setReadOnly(true);
    expect(c.rewriteThroughHistory(correct), isFalse);
    expect(shown(c), '^(OLD) x\ny');
  });
}
