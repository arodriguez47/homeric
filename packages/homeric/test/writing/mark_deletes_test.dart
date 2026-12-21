import 'package:flutter_test/flutter_test.dart';
import 'package:homeric/homeric.dart';
import 'package:homeric/writing.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const syntax = HomericSyntax();

  /// A controller over one paragraph of [text] with the caret at [caret],
  /// running mark deletes that reveal source with [revealCaret].
  HomericEditorController controllerFor(
    String text,
    int caret, {
    int? Function(String blockId)? revealCaret,
    bool visible = false,
    bool Function()? noteMarkers,
    bool Function()? active,
  }) {
    final document = Document([
      Block(id: 'b', type: 'paragraph', runs: [InlineRun(text)]),
    ]);
    final controller = HomericEditorController(
      navigateVisibleText: visible,
      document: document,
      selection: HomericSelection.collapsed(document.positionAt(0, caret)),
    );
    addTearDown(controller.dispose);
    addTearDown(
      HomericMarkDeletes(
        syntax: syntax,
        revealCaret: revealCaret,
        noteMarkers: noteMarkers,
        isActive: active,
      ).installOn(controller),
    );
    return controller;
  }

  String textOf(HomericEditorController controller) =>
      controller.document.blocks.single.text;

  int caretOf(HomericEditorController controller) =>
      controller.selection!.head - controller.document.positionAt(0, 0);

  group('visible text editing', () {
    test('each visible subrange can be replaced or erased and undone', () {
      for (final mark in [
        '==ab cd==',
        '++ab cd++',
        '~~ab cd~~',
        '{{ab cd|Remember}}',
        '{{ab cd}}',
        '**ab cd**',
        '*ab cd*',
        '`ab cd`',
        'ab^[Remember]cd',
        '[^x]ab[^y]',
        '==ab== ++cd++',
        '{{**ab** cd|Why}}',
        '++ab **cd**++',
        '++**ab cd**++',
        '~~==ab cd==~~',
        '**++ab cd++**',
        '++==**ab cd**==++',
        '~~**ab  cd**~~',
        '++**ab cd** ef++',
        '++ef **ab cd**++',
        '{{++**ab cd**++|Why}}',
        '{{ab ++cd++|Why}}',
        '++ab++ ==cd==',
        '%% ab cd',
      ]) {
        final text = mark.startsWith('%%') ? mark : 'Q $mark Z';
        final editor = controllerFor(text, 0, visible: true);
        DerivedViewText visible() {
          final block = editor.document.blocks.single;
          return deriveViewText(block, syntax.decorationsFor(block));
        }

        final base = editor.document.positionAt(0, 0);
        final view = visible();
        final words = view.viewText;
        for (var a = 0; a < words.length; a++) {
          for (var b = a + 1; b <= words.length; b++) {
            for (final insert in ['X', '']) {
              final reason = '$text [$a,$b) with "$insert"';
              editor.setSelection(
                  HomericSelection(
                    anchor: base + view.viewMap.viewToDoc(a),
                    head: base + view.viewMap.viewToDoc(b, assoc: -1),
                  ),
                  navigation: true);
              expect(editor.replaceSelection(insert), isTrue, reason: reason);
              var expected = words.replaceRange(a, b, insert);
              // Removing the entire passage removes its note. Replacing
              // just its words leaves the note attached to their successor.
              if (mark.startsWith('{{') &&
                  mark.contains('|') &&
                  a <= 2 &&
                  b == 7 &&
                  (a < 2 || insert.isEmpty)) {
                expected =
                    expected.replaceFirst(objectReplacementCharacter, '');
              }
              expect(visible().viewText, expected, reason: reason);
              expect(editor.undo(), isTrue, reason: reason);
              expect(textOf(editor), text, reason: reason);
            }
          }
        }
      }
    });

    test('exposed spaces stay outside both ends of a nested aside', () {
      const text = 'Q ++**ab cd**++ Z';
      for (final (anchor, head, expected, caret) in [
        (0, 8, ' ++**cd**++ Z', 0),
        (6, 8, 'Q  ++**cd**++ Z', 2),
        (17, 9, 'Q ++**ab**++ ', 13),
        (11, 9, 'Q ++**ab**++  Z', 13),
      ]) {
        final editor = controllerFor(text, 0, visible: true);
        final base = editor.document.positionAt(0, 0);
        final range =
            HomericSelection(anchor: base + anchor, head: base + head);
        editor.setSelection(range, navigation: true);
        expect(editor.deleteBackward(), isTrue);
        expect(textOf(editor), expected);
        expect(caretOf(editor), caret);
        expect(editor.undo(), isTrue);
        expect(textOf(editor), text);
        expect(editor.selection, range);
      }
    });

    test('pasted edge spaces do not expose comments or strikethrough', () {
      for (final mark in ['++', '~~']) {
        final text = 'Q ${mark}ab cd$mark Z';
        for (final (from, to, insert, expected) in [
          (4, 6, ' one', 'Q  ${mark}one cd$mark Z'),
          (7, 9, 'two ', 'Q ${mark}ab two$mark  Z'),
          (4, 9, ' one ', 'Q  ${mark}one$mark  Z'),
          (4, 9, ' ', 'Q   Z'),
          (4, 6, ' ', 'Q   ${mark}cd$mark Z'),
          (7, 9, ' ', 'Q ${mark}ab$mark   Z'),
        ]) {
          final editor = controllerFor(text, 0, visible: true);
          final base = editor.document.positionAt(0, 0);
          final range = HomericSelection(anchor: base + from, head: base + to);
          editor.setSelection(range, navigation: true);
          expect(editor.replaceSelection(insert), isTrue);
          expect(textOf(editor), expected);
          expect(editor.undo(), isTrue);
          expect(textOf(editor), text);
          expect(editor.selection, range);
        }
      }
    });

    test('only the pairs folded at the start of navigation are skipped', () {
      const text = 'A ==ink== ++sea++';
      final block = Block(id: 'b', type: 'paragraph', runs: [InlineRun(text)]);
      final pairs = homericMarkPairs(syntax, block);
      expect(homericFoldedMarkPairs(syntax, block, caret: 9), pairs);
      expect(homericFoldedMarkPairs(syntax, block, caret: 6), [pairs.last]);
      expect(homericFoldedMarkPairs(syntax, block, caret: text.length),
          [pairs.first]);
    });

    test('a partial replacement keeps both adjacent marks in one undo', () {
      const text = 'A ==blue== ++sky++ here';
      final editor = controllerFor(text, 0, visible: true);
      final base = editor.document.positionAt(0, 0);
      final range = HomericSelection(
          anchor: base + text.indexOf('k'), head: base + text.indexOf('e'));
      editor.setSelection(range, navigation: true);
      expect(editor.replaceSelection(' and '), isTrue);
      expect(textOf(editor), 'A ==blu== and ++ky++ here');
      expect(caretOf(editor), 'A ==blu== and '.length);
      expect(editor.undo(), isTrue);
      expect(textOf(editor), text);
      expect(editor.selection, range);
      expect(editor.redo(), isTrue);
      expect(textOf(editor), 'A ==blu== and ++ky++ here');
    });

    for (final inline in [true, false]) {
      test('only a selected inline marker clears the draft (inline=$inline)',
          () {
        const text = 'A {{blue|why}} sea';
        final editor =
            controllerFor(text, 0, visible: true, noteMarkers: () => inline);
        final base = editor.document.positionAt(0, 0);
        editor.setSelection(
            HomericSelection(
              anchor: base + text.indexOf('e'),
              head: base + text.indexOf('s'),
            ),
            navigation: true);
        expect(editor.deleteBackward(), isTrue);
        expect(textOf(editor), inline ? 'A {{blu}}sea' : 'A {{blu|why}}sea');
        expect(editor.undo(), isTrue);
        expect(textOf(editor), text);
      });
    }

    test(
        'raw selection edits are left alone without the opt-in or in source mode',
        () {
      const text = 'A ==blue== sea';
      for (final visible in [true, false]) {
        final editor =
            controllerFor(text, 0, visible: visible, active: () => !visible);
        final base = editor.document.positionAt(0, 0);
        editor.setSelection(HomericSelection(anchor: base + 1, head: base + 5),
            navigation: true);
        expect(editor.replaceSelection('X'), isTrue);
        expect(textOf(editor), 'AXlue== sea');
      }
    });
  });

  group('a footnote is a single visible marker', () {
    for (final marker in ['^[A note with a 🐚]', '[^map]']) {
      for (final forward in [false, true]) {
        test('${forward ? "Delete" : "Backspace"} selects $marker first', () {
          final text = 'a${marker}b';
          const before = 1;
          final after = before + marker.length;
          final controller = controllerFor(text, forward ? before : after);
          final remove =
              forward ? controller.deleteForward : controller.deleteBackward;
          expect(remove(), isTrue);
          expect(textOf(controller), text);
          final selected = controller.selection!;
          final start = controller.document.positionAt(0, before);
          final end = controller.document.positionAt(0, after);
          expect(selected.anchor, forward ? start : end);
          expect(selected.head, forward ? end : start);
          expect(remove(), isTrue);
          expect(textOf(controller), 'ab');
          expect(caretOf(controller), before);
          expect(controller.undo(), isTrue);
          expect(textOf(controller), text);
        });
      }
    }

    test('leaves literal brackets and editing inside the source alone', () {
      for (final (text, at, expected) in [
        ('a^[map]b', 5, 'a^[mp]b'),
        ('a[map]b', 6, 'a[mapb'),
        ('a^[map]b', 8, 'a^[map]'),
      ]) {
        final controller = controllerFor(text, at);
        controller.deleteBackward();
        expect(textOf(controller), expected);
      }
    });
  });

  group('Backspace after a folded mark', () {
    test('takes the last highlighted letter, not a hidden =', () {
      final controller = controllerFor('a ==hi== b', 8);
      controller.deleteBackward();
      expect(textOf(controller), 'a ==h== b');
      expect(caretOf(controller), 7);
      controller.deleteBackward();
      // The last letter takes its emptied mark with it.
      expect(textOf(controller), 'a  b');
      expect(caretOf(controller), 2);
    });

    test('steps over bold, italic and code alike', () {
      for (final (text, after) in const [
        ('**hi**', '**h**'),
        ('*hi*', '*h*'),
        ('`hi`', '`h`'),
      ]) {
        final controller = controllerFor(text, text.length);
        controller.deleteBackward();
        expect(textOf(controller), after, reason: text);
      }
    });

    test('a drawn aside\'s only letter takes the aside with it', () {
      // A host that keeps a mark drawn (reveal caret null) at its end.
      final controller = controllerFor(
        '++x++',
        5,
        revealCaret: (_) => null,
      );
      controller.deleteBackward();
      expect(textOf(controller), '');
    });

    test('a drawn annotation loses its last word letter, note kept', () {
      final controller = controllerFor(
        'See {{tool|note}}',
        17,
        revealCaret: (_) => null,
      );
      controller.deleteBackward();
      expect(textOf(controller), 'See {{too|note}}');
      expect(caretOf(controller), 16);
    });
  });

  group('Backspace on a shown mark', () {
    test('takes both delimiters and keeps the words', () {
      // The caret inside the closing `==` shows it.
      final controller = controllerFor('a ==hi== b', 7);
      controller.deleteBackward();
      expect(textOf(controller), 'a hi b');
      expect(caretOf(controller), 4);
    });

    test('an annotation shown as source becomes its words', () {
      // Hosts that show an annotation's source with the caret after it.
      final controller = controllerFor('See {{tool|note}} now', 17);
      controller.deleteBackward();
      expect(textOf(controller), 'See tool now');
      expect(caretOf(controller), 8);
    });

    test('one undo brings the mark back', () {
      final controller = controllerFor('a ==hi== b', 7);
      controller.deleteBackward();
      expect(textOf(controller), 'a hi b');
      controller.undo();
      expect(textOf(controller), 'a ==hi== b');
    });
  });

  group('inside a shown annotation', () {
    test('Backspace in its note edits the note', () {
      final controller = controllerFor('See {{tool|note}}', 15);
      controller.deleteBackward();
      expect(textOf(controller), 'See {{tool|not}}');
      expect(caretOf(controller), 14);
    });

    test('Backspace on its | takes the annotation off', () {
      final controller = controllerFor('See {{tool|note}}', 11);
      controller.deleteBackward();
      expect(textOf(controller), 'See tool');
    });
  });

  test('a word delete beside a folded mark goes as asked', () {
    final document = Document([
      Block(id: 'b', type: 'paragraph', runs: [InlineRun('a ==hello==')]),
    ]);
    final block = document.blocks.single;
    expect(
      homericMarkDelete(
        syntax,
        block,
        caret: 11,
        deleted: (2, 11),
        revealCaret: 11,
      ),
      isNull,
    );
  });

  group('Delete before a mark', () {
    test('a shown opening goes with its closing', () {
      // The caret at the opening `==` shows it.
      final controller = controllerFor('a ==hi== b', 2);
      controller.deleteForward();
      expect(textOf(controller), 'a hi b');
      expect(caretOf(controller), 2);
    });
  });

  test('plain text deletes as before', () {
    final controller = controllerFor('plain words', 5);
    controller.deleteBackward();
    expect(textOf(controller), 'plai words');
  });

  test('homericMarkPairs finds each paired mark', () {
    final block = Block(
      id: 'b',
      type: 'paragraph',
      runs: [InlineRun('==h== ++a++ ~~s~~ {{w|n}}')],
    );
    expect(
        homericMarkPairs(syntax, block),
        containsAll(const [
          HomericMarkPair(0, 2, 3, 5),
          HomericMarkPair(6, 8, 9, 11),
          HomericMarkPair(12, 14, 15, 17),
          HomericMarkPair(18, 20, 21, 25, noteStart: 22, noteEnd: 23),
        ]));
  });
}
