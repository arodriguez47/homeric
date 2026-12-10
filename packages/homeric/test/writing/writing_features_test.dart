import 'dart:ui' show PictureRecorder;

import 'package:flutter/material.dart' hide Decoration;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:homeric/homeric.dart';
import 'package:homeric/writing.dart';

Block _block(String text, {String id = 'b', String type = 'paragraph'}) =>
    Block(id: id, type: type, runs: [InlineRun(text)]);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  HomericEditorController controllerFor(String text, {int? caret}) {
    final document = Document([_block(text)]);
    final controller = HomericEditorController(
      document: document,
      selection: HomericSelection.collapsed(
        document.positionAt(0, caret ?? text.length),
      ),
    );
    addTearDown(controller.dispose);
    return controller;
  }

  String textOf(HomericEditorController controller) =>
      controller.document.blocks.single.text;

  int offsetOf(HomericEditorController controller, int position) =>
      controller.blockOffsetForGlobalPosition('b', position);

  group('wrap shortcuts', () {
    (String, int, int) wrap(String text, int anchor, int head, String marker) {
      final controller = controllerFor(text);
      final document = controller.document;
      final prepared = HomericWrapShortcuts.prepareWrap(
        document,
        HomericSelection(
          anchor: document.positionAt(0, anchor),
          head: document.positionAt(0, head),
        ),
        marker,
      );
      expect(prepared, isNotNull);
      expect(controller.applyPreparedCommand(prepared!), isTrue);
      final selection = controller.selection!;
      return (
        textOf(controller),
        offsetOf(controller, selection.anchor),
        offsetOf(controller, selection.head),
      );
    }

    test('wraps the selection and keeps it on the words', () {
      expect(wrap('a word here', 2, 6, '**'), ('a **word** here', 4, 8));
      expect(wrap('a word here', 2, 6, '`'), ('a `word` here', 3, 7));
    });

    test('a backward selection stays backward', () {
      expect(wrap('a word here', 6, 2, '*'), ('a *word* here', 7, 3));
    });

    test('pressing it again takes the marker off', () {
      expect(wrap('a **word** here', 4, 8, '**'), ('a word here', 2, 6));
      expect(wrap('a ~~word~~ here', 4, 8, '~~'), ('a word here', 2, 6));
    });

    test('italic inside bold adds italic rather than unwrapping', () {
      expect(wrap('a **word** here', 4, 8, '*'), ('a ***word*** here', 5, 9));
    });

    test('a caret or a selection across blocks is left alone', () {
      final document = Document([_block('one'), _block('two', id: 'c')]);
      expect(
        HomericWrapShortcuts.prepareWrap(
          document,
          HomericSelection.collapsed(document.positionAt(0, 1)),
          '**',
        ),
        isNull,
      );
      expect(
        HomericWrapShortcuts.prepareWrap(
          document,
          HomericSelection(
            anchor: document.positionAt(0, 1),
            head: document.positionAt(1, 1),
          ),
          '**',
        ),
        isNull,
      );
    });

    test('the kit carries ⌘ and Ctrl bindings for each wrap', () {
      final bindings = HomericWritingKit.standard().commandBindings;
      final activators = bindings
          .map((binding) => binding.shortcut)
          .whereType<SingleActivator>()
          .toList();
      for (final key in [
        LogicalKeyboardKey.keyB,
        LogicalKeyboardKey.keyI,
        LogicalKeyboardKey.keyE,
        LogicalKeyboardKey.keyS,
      ]) {
        expect(
            activators.where((a) => a.trigger == key && a.meta), hasLength(1));
        expect(
          activators.where((a) => a.trigger == key && a.control),
          hasLength(1),
        );
      }
      expect(
        HomericWritingKit.standard(
                without: const {'wrapShortcuts', 'blockIndent', 'typedPairs'})
            .commandBindings,
        isEmpty,
      );
    });

    testWidgets('⌘B in the editor makes the selection bold', (tester) async {
      final controller = controllerFor('a word here');
      final session = HomericTextInputSession(controller: controller);
      addTearDown(session.dispose);
      await tester.pumpWidget(MaterialApp(
        home: Material(
          child: SizedBox(
            width: 500,
            height: 300,
            child: HomericEditableDocument.builder(
              controller: controller,
              inputSession: session,
              commandBindings: HomericWritingKit.standard().commandBindings,
              estimatedBlockHeight: 44,
              blockBuilder: (context, block, focusNode) =>
                  HomericEditableParagraph(
                controller: controller,
                inputSession: session,
                blockId: block.id,
                focusNode: focusNode,
                resolveStyle: (_) => const TextStyle(fontSize: 16),
              ),
            ),
          ),
        ),
      ));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('homeric-editable-b')));
      await tester.pump();
      final document = controller.document;
      controller.setSelection(HomericSelection(
        anchor: document.positionAt(0, 2),
        head: document.positionAt(0, 6),
      ));
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await tester.pump();
      expect(textOf(controller), 'a **word** here');
    });

    testWidgets(
        '⌘B at a bare caret starts bold there, and ⌘B again steps out, '
        'on a controller the shortcuts are installed on', (tester) async {
      final controller = controllerFor('a  here');
      final session = HomericTextInputSession(controller: controller);
      addTearDown(session.dispose);
      addTearDown(const HomericWrapShortcuts().installOn(controller));
      await tester.pumpWidget(MaterialApp(
        home: Material(
          child: SizedBox(
            width: 500,
            height: 300,
            child: HomericEditableDocument.builder(
              controller: controller,
              inputSession: session,
              commandBindings: HomericWritingKit.standard().commandBindings,
              estimatedBlockHeight: 44,
              blockBuilder: (context, block, focusNode) =>
                  HomericEditableParagraph(
                controller: controller,
                inputSession: session,
                blockId: block.id,
                focusNode: focusNode,
                resolveStyle: (_) => const TextStyle(fontSize: 16),
              ),
            ),
          ),
        ),
      ));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('homeric-editable-b')));
      await tester.pump();
      controller.setSelection(
          HomericSelection.collapsed(controller.document.positionAt(0, 2)));
      await tester.pump();
      Future<void> commandB() async {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
        await tester.pump();
      }

      await commandB();
      expect(textOf(controller), 'a **** here');
      controller.replaceSelection('bold');
      await commandB();
      expect(textOf(controller), 'a **bold** here');
      expect(controller.selection!.head, controller.document.positionAt(0, 10));
    });
  });

  group('typography', () {
    test('the standard set keeps ligatures and kerning on', () {
      final features = HomericTypography.standard.bodyFeatures;
      expect(features, contains(const FontFeature.enable('liga')));
      expect(features, contains(const FontFeature.enable('kern')));
      expect(features, contains(const FontFeature.enable('calt')));
      expect(features, isNot(contains(const FontFeature('smcp'))));
    });

    test('figures, discretionary ligatures and small caps are opt in', () {
      const typography = HomericTypography(
        figures: HomericFigureStyle.oldStyle,
        discretionaryLigatures: true,
        smallCapsHeadings: true,
      );
      expect(typography.bodyFeatures,
          containsAll(const [FontFeature('onum'), FontFeature('dlig')]));
      expect(typography.headingFeatures, contains(const FontFeature('smcp')));
      expect(
        HomericTypography.standard.headingFeatures,
        isNot(contains(const FontFeature('smcp'))),
      );
    });

    test('a style keeps features the typography does not name', () {
      const base = TextStyle(fontFeatures: [FontFeature('ss01')]);
      final styled = HomericTypography.standard.body(base);
      expect(styled.fontFeatures, contains(const FontFeature('ss01')));
      expect(styled.fontFeatures, contains(const FontFeature.enable('liga')));
    });

    test('turning ligatures off says so explicitly', () {
      final features = const HomericTypography(ligatures: false).bodyFeatures;
      expect(features, contains(const FontFeature.disable('liga')));
    });
  });

  group('footnote punctuation', () {
    test('closing punctuation goes before a marker that ends at the caret', () {
      expect(HomericFootnotePunctuation.hopTarget('word^[n]', 8, '.'), 4);
      expect(HomericFootnotePunctuation.hopTarget('word[^1]', 8, ','), 4);
      expect(HomericFootnotePunctuation.hopTarget('word^[n]', 8, 'a'), isNull);
      expect(
          HomericFootnotePunctuation.hopTarget('word^[n] x', 10, '.'), isNull);
      expect(HomericFootnotePunctuation.hopTarget('`w^[n]`', 6, '.'), isNull);
    });

    test('typing a full stop after a footnote sets it before the marker', () {
      final controller = controllerFor('word^[n]');
      const HomericFootnotePunctuation().installOn(controller);
      controller.replaceSelection('.');
      expect(textOf(controller), 'word.^[n]');
      expect(offsetOf(controller, controller.selection!.head), 9);
      controller.replaceSelection(' more');
      expect(textOf(controller), 'word.^[n] more');
    });

    test('off, typing goes ahead as typed', () {
      final controller = controllerFor('word^[n]');
      HomericFootnotePunctuation(isActive: () => false).installOn(controller);
      controller.replaceSelection('.');
      expect(textOf(controller), 'word^[n].');
    });
  });

  group('list glyphs', () {
    test('bullets and numbers change with each level', () {
      expect([for (var d = 0; d < 4; d++) HomericListGlyphs.bullet(d)],
          ['●', '◯', '□', '●']);
      expect(HomericListGlyphs.number(3, 0), '3');
      expect(HomericListGlyphs.number(3, 1), 'c');
      expect(HomericListGlyphs.number(4, 2), 'IV');
      expect(HomericListGlyphs.latin(27), 'aa');
      expect(HomericListGlyphs.roman(1994), 'MCMXCIV');
    });

    test('live preview draws the glyph for the depth', () {
      String mark(String text, {HomericSyntax syntax = HomericSyntax.all}) {
        final d = syntax
            .decorationsFor(_block(text))
            .singleWhere((d) => d.kind == DecorationKind.replace);
        return (d.spec! as ReplacementContent).text;
      }

      expect(mark('- top'), '●');
      expect(mark('  - nested'), '◯');
      expect(mark('    - deeper'), '□');
      expect(mark('  2. nested'), 'b.');
      expect(mark('  - nested', syntax: const HomericSyntax(listGlyphs: false)),
          '•');
    });
  });

  group('writing width', () {
    test('steps run narrow to full', () {
      expect(HomericWritingWidth.narrow.measure, 520);
      expect(HomericWritingWidth.standard.measure, 640);
      expect(HomericWritingWidth.wide.measure, 800);
      expect(HomericWritingWidth.full.measure, double.infinity);
      expect(HomericWritingWidth.narrow.narrower, isNull);
      expect(HomericWritingWidth.standard.wider, HomericWritingWidth.wide);
      expect(HomericWritingWidth.full.wider, isNull);
    });
  });

  group('links', () {
    test('matches targets and labels', () {
      final m =
          HomericWikiLinks.allMatches('See [[Orchard|the walk]] now').single;
      expect(m.target, 'Orchard');
      expect(m.hasLabel, isTrue);
      expect('See [[Orchard|the walk]] now'.substring(m.labelStart, m.labelEnd),
          'the walk');
      expect(HomericWikiLinks.allMatches('[[  ]] and [[x]]'), hasLength(1));
    });

    test('keys normalise case and space', () {
      expect(HomericWikiLinks.key('  The   Orchard '), 'the orchard');
    });

    test('a link is written with a clean alias', () {
      expect(HomericWikiLinks.linkTo('n1'), '[[n1]]');
      expect(HomericWikiLinks.linkTo('n1', alias: 'a [b] | c'), '[[n1|a b c]]');
    });

    test('renaming a link changes its words, never its target', () {
      HomericWikiLinkMatch link(String text) =>
          HomericWikiLinks.allMatches(text).single;
      expect(link('[[n1]]').withWords('the walk'), '[[n1|the walk]]');
      expect(link('[[n1|old]]').withWords('  new  words '), '[[n1|new words]]');
      // Brackets, bars and line breaks would break the link: they read
      // as spaces.
      expect(link('[[n1|old]]').withWords('a [b] |\nc'), '[[n1|a b c]]');
      // Blank words, or the target again, give the plain link back.
      expect(link('[[n1|old]]').withWords(''), '[[n1]]');
      expect(link('[[n1|old]]').withWords(null), '[[n1]]');
      expect(link('[[The Orchard|walk]]').withWords('the  orchard'),
          '[[The Orchard]]');
      // The target keeps its own spelling.
      expect(link('[[ Orchard ]]').withWords('walk'), '[[ Orchard |walk]]');
    });

    test('readable text shows labels and titles', () {
      String? title(String target) => target == 'n1' ? 'The orchard' : null;
      expect(
        HomericWikiLinks.readable('[[n1]], [[n2|two]] and [[n3]]', title),
        'The orchard, two and n3',
      );
    });

    test('a linked title reads whole unless a cap is asked for', () {
      const long = 'The old orchard by the river where the apple trees grow';
      String? title(String _) => long;
      expect(HomericWikiLinks.readable('see [[n1]]', title), 'see $long');
      expect(
        HomericWikiLinks.readable('see [[n1]]', title, maxTitle: 14),
        'see The old orchar…',
      );
    });

    test('the [[ being typed is a query until it closes', () {
      expect(
        HomericLinkQuery.at('b', 'see [[orch', 10),
        const HomericLinkQuery(blockId: 'b', start: 4, end: 10, target: 'orch'),
      );
      expect(HomericLinkQuery.at('b', 'see [[orch|walk', 15)!.alias, 'walk');
      expect(HomericLinkQuery.at('b', 'see [[orch]]', 10), isNull);
      expect(HomericLinkQuery.at('b', 'see [[[orch', 11), isNull);
    });
  });

  group('to-dos', () {
    test('lines tick and untick', () {
      final m = HomericChecklists.line.firstMatch('[x] done')!;
      expect(HomericChecklists.isDone('[x] done', m), isTrue);
      expect(HomericChecklists.toggled('[ ]'), '[x]');
      expect(HomericChecklists.toggled('- [x]'), '- [ ]');
      expect(HomericChecklists.toggled('☐'), '☑');
      expect(HomericChecklists.toggled('nope'), isNull);
    });

    test('live preview puts a box at the start of the hidden marker', () {
      final ds = HomericSyntax.all.decorationsFor(_block('[ ] task')).toList();
      final box = ds.singleWhere((d) => d.spec is HomericChecklistSpec);
      expect(box.start, 0);
      expect(
        HomericSyntax.toggledChecklistMarker(
          '[ ] task',
          box.spec! as HomericChecklistSpec,
        ),
        '[x]',
      );
    });
  });

  group('quote continuation', () {
    HomericEditorController quoted(String text, int caret) {
      final controller = controllerFor(text, caret: caret);
      addTearDown(const HomericQuoteContinuation().installOn(controller));
      return controller;
    }

    List<String> texts(HomericEditorController c) =>
        c.document.blocks.map((b) => b.text).toList();

    test('Enter on a quote line carries the marker over', () {
      final c = quoted('> a line', 8);
      expect(c.insertParagraphBreak(), isTrue);
      expect(texts(c), ['> a line', '> ']);
      expect(
          c.selection, HomericSelection.collapsed(c.document.positionAt(1, 2)));
    });

    test('Enter on an empty quote line ends the quote', () {
      final c = quoted('> ', 2);
      expect(c.insertParagraphBreak(), isTrue);
      expect(texts(c), ['']);
    });

    test('Enter before the marker is a plain split, even on an empty line', () {
      final c = quoted('> a', 0);
      expect(c.insertParagraphBreak(), isTrue);
      expect(texts(c), ['', '> a']);
      final empty = quoted('> ', 0);
      expect(empty.insertParagraphBreak(), isTrue);
      expect(texts(empty), ['', '> ']);
    });

    test('the line the caret is on decides in a soft-broken quote', () {
      final c = quoted('> one\n> two', 11);
      expect(c.insertParagraphBreak(), isTrue);
      expect(texts(c), ['> one\n> two', '> ']);
      final plain = quoted('> one\ntwo', 9);
      expect(plain.insertParagraphBreak(), isTrue);
      expect(texts(plain), ['> one\ntwo', '']);
    });

    test('an empty line in a soft-broken quote becomes its own paragraph', () {
      final last = quoted('> one\n> ', 8);
      expect(last.insertParagraphBreak(), isTrue);
      expect(texts(last), ['> one', '']);
      expect(last.selection,
          HomericSelection.collapsed(last.document.positionAt(1, 0)));

      final middle = quoted('> one\n> \n> two', 8);
      expect(middle.insertParagraphBreak(), isTrue);
      expect(texts(middle), ['> one', '', '> two']);
      expect(middle.selection,
          HomericSelection.collapsed(middle.document.positionAt(1, 0)));

      final first = quoted('> \n> two', 2);
      expect(first.insertParagraphBreak(), isTrue);
      expect(texts(first), ['', '> two']);
      expect(first.selection,
          HomericSelection.collapsed(first.document.positionAt(0, 0)));
    });

    test('ending a soft-broken quote names the new paragraph as asked', () {
      final c = quoted('> one\n> \n> two', 8);
      expect(c.insertParagraphBreak(trailingBlockId: 'next'), isTrue);
      expect(c.document.blocks[1].id, 'next');
      expect(c.document.blocks[1].text, '');
      final last = quoted('> one\n> ', 8);
      expect(last.insertParagraphBreak(trailingBlockId: 'next'), isTrue);
      expect(last.document.blocks[1].id, 'next');
    });

    test('Enter mid-way through a soft-broken quote stays in the block', () {
      final c = quoted('> one\n> two', 5);
      expect(c.insertParagraphBreak(), isTrue);
      expect(texts(c), ['> one\n> \n> two']);
      expect(
          c.selection, HomericSelection.collapsed(c.document.positionAt(0, 8)));
    });

    test('without the feature Enter is a plain split', () {
      final c = controllerFor('> a line', caret: 8);
      expect(c.insertParagraphBreak(), isTrue);
      expect(texts(c), ['> a line', '']);
    });

    test('the standard kit carries it', () {
      expect(HomericWritingKit.standard().has('quoteContinuation'), isTrue);
    });
  });

  group('syntax switches', () {
    List<Decoration> derive(String text, HomericSyntax syntax) =>
        syntax.decorationsFor(_block(text)).toList();

    test('a divider line is drawn as a rule, its source shown at the caret',
        () {
      expect(
        derive('---', HomericSyntax.all).map((d) => d.spec),
        contains(const HomericDividerSpec()),
      );
      expect(
        HomericSyntax.all
            .decorationsFor(_block('---'), caret: 3)
            .map((d) => d.spec),
        isNot(contains(const HomericDividerSpec())),
      );
      expect(HomericDivider.isTyped('—-'), isTrue);
    });

    test('quote lines hide their marker and mark their words', () {
      bool quoted(String text) => derive(text, HomericSyntax.all)
          .map((d) => d.spec)
          .whereType<HomericMarkSpec>()
          .any((s) => s.kind == HomericMarkKind.quote);
      final ds = derive('> one\n>\n> two', HomericSyntax.all);
      final quotes = ds
          .where((d) =>
              d.spec is HomericMarkSpec &&
              (d.spec as HomericMarkSpec).kind == HomericMarkKind.quote)
          .map((d) => (d.start, d.end))
          .toList();
      expect(quotes, [(2, 5), (10, 13)]);
      expect(
          ds.where(isMarkdownMarkHideDecoration).map((d) => (d.start, d.end)),
          containsAll([(0, 2), (6, 7), (8, 10)]));
      expect(quoted('a > b'), isFalse);
      expect(quoted('>b'), isFalse);
      expect(HomericSyntax.isQuote('> a\n> b'), isTrue);
      expect(HomericSyntax.isQuote('> a\nb'), isFalse);
      expect(HomericSyntax.isCommentLines('%% a\n%% b'), isTrue);
      expect(HomericSyntax.isCommentLines('%% a\n> b'), isFalse);
    });

    test('a backslash keeps a mark character plain and folds away', () {
      Set<HomericMarkKind> kinds(String text) => derive(text, HomericSyntax.all)
          .map((d) => d.spec)
          .whereType<HomericMarkSpec>()
          .map((s) => s.kind)
          .toSet();
      expect(kinds(r'\*plain\*'), isNot(contains(HomericMarkKind.italic)));
      expect(kinds(r'\*\*plain\*\*'), isNot(contains(HomericMarkKind.bold)));
      expect(kinds(r'\==plain\=='), isNot(contains(HomericMarkKind.highlight)));
      expect(kinds(r'\~~plain\~~'), isNot(contains(HomericMarkKind.strike)));
      expect(kinds('*still*'), contains(HomericMarkKind.italic));
      // The italic ends at the unescaped star, past the escaped one.
      final ds = derive(r'*a\* b*', HomericSyntax.all);
      expect(
          ds
              .where((d) =>
                  d.spec is HomericMarkSpec &&
                  (d.spec as HomericMarkSpec).kind == HomericMarkKind.italic)
              .map((d) => (d.start, d.end)),
          [(1, 6)]);
      final hides = derive(r'\*plain\*', HomericSyntax.all)
          .where(isMarkdownMarkHideDecoration)
          .map((d) => (d.start, d.end));
      expect(hides, containsAll([(0, 1), (7, 8)]));
      // An escaped tick opens no code span.
      expect(kinds(r'\`plain`'), isNot(contains(HomericMarkKind.code)));
      // Inside code a backslash is the code's own: nothing folds it.
      final inCode = derive(r'`C:\*`', HomericSyntax.all)
          .where(isMarkdownMarkHideDecoration)
          .map((d) => (d.start, d.end));
      expect(inCode, isNot(contains((3, 4))));
    });

    test('an even run of backslashes escapes itself, not the mark', () {
      List<(int, int)> spans(String text, HomericMarkKind kind) =>
          derive(text, HomericSyntax.all)
              .where((d) =>
                  d.spec is HomericMarkSpec &&
                  (d.spec as HomericMarkSpec).kind == kind)
              .map((d) => (d.start, d.end))
              .toList();
      List<(int, int)> hides(String text) => derive(text, HomericSyntax.all)
          .where(isMarkdownMarkHideDecoration)
          .map((d) => (d.start, d.end))
          .toList();
      // The first backslash escapes the second: `bold` is bold.
      expect(spans(r'\\**bold**', HomericMarkKind.bold), [(4, 8)]);
      // Neither backslash folds: no mark character follows an odd one.
      expect(hides(r'\\**bold**'), isNot(contains((0, 1))));
      expect(hides(r'\\**bold**'), isNot(contains((1, 2))));
      // Three backslashes: the third escapes the star again.
      expect(spans(r'\\\**plain**', HomericMarkKind.bold), isEmpty);
      expect(hides(r'\\\**plain**'), contains((2, 3)));
      expect(spans(r'\\==lit==', HomericMarkKind.highlight), [(4, 7)]);
      expect(spans(r'\\~~gone~~', HomericMarkKind.strike), [(4, 8)]);
      expect(spans(r'\\`code`', HomericMarkKind.code), [(3, 7)]);
      expect(spans(r'*a\\*', HomericMarkKind.italic), [(1, 4)]);
    });

    test('an italic may end with an escaped star', () {
      final ds = derive(r'*word\**', HomericSyntax.all);
      expect(
          ds
              .where((d) =>
                  d.spec is HomericMarkSpec &&
                  (d.spec as HomericMarkSpec).kind == HomericMarkKind.italic)
              .map((d) => (d.start, d.end)),
          [(1, 7)]);
      expect(
        homericMarkPairs(HomericSyntax.all, _block(r'*word\**')),
        contains(HomericMarkPair(0, 1, 7, 8)),
      );
      // An escaped star before an opener leaves the opener whole.
      expect(
        homericMarkPairs(HomericSyntax.all, _block(r'\**word*')),
        contains(HomericMarkPair(2, 3, 7, 8)),
      );
    });

    test('strike alone still folds its escapes', () {
      const strikeOnly = HomericSyntax(markdown: false, strike: true);
      final ds = derive(r'\~~word\~~', strikeOnly);
      expect(
          ds
              .map((d) => d.spec)
              .whereType<HomericMarkSpec>()
              .map((s) => s.kind),
          isNot(contains(HomericMarkKind.strike)));
      expect(
          ds.where(isMarkdownMarkHideDecoration).map((d) => (d.start, d.end)),
          containsAll([(0, 1), (7, 8)]));
      // Without Markdown a star is just a star: its backslash stays.
      expect(
          derive(r'\*star', strikeOnly).where(isMarkdownMarkHideDecoration),
          isEmpty);
    });

    test('plain text drops escapes as the editor does, but not in code', () {
      expect(homericStripMarks(r'\~~word\~~'), '~~word~~');
      expect(homericStripMarks(r'a \*star\* b'), 'a *star* b');
      expect(homericStripMarks(r'\\**bold**'), r'\\**bold**');
      expect(homericStripMarks(r'`C:\*` and \*'), r'`C:\*` and *');
      expect(homericStripMarks(r'~~a \~ b~~'), 'a ~ b');
    });

    test('a comment line is its own kind, apart from asides and quotes', () {
      Set<HomericMarkKind> kinds(String text) => derive(text, HomericSyntax.all)
          .map((d) => d.spec)
          .whereType<HomericMarkSpec>()
          .map((s) => s.kind)
          .toSet();
      expect(kinds('%% to self'), {HomericMarkKind.commentLine});
      expect(kinds('a ++aside++'), contains(HomericMarkKind.comment));
      expect(
          kinds('a ++aside++'), isNot(contains(HomericMarkKind.commentLine)));
    });

    test('each form can be switched off', () {
      bool has(
              String text, HomericSyntax syntax, bool Function(Object?) test) =>
          derive(text, syntax).any((d) => test(d.spec));
      bool kind(Object? spec, HomericMarkKind kind) =>
          spec is HomericMarkSpec && spec.kind == kind;

      expect(
          has('---', const HomericSyntax(dividers: false),
              (s) => s is HomericDividerSpec),
          isFalse);
      expect(
          has('a #tag', const HomericSyntax(tags: false),
              (s) => kind(s, HomericMarkKind.tag)),
          isFalse);
      expect(
          has('a #tag', HomericSyntax.all, (s) => kind(s, HomericMarkKind.tag)),
          isTrue);
      expect(
          has('[[n]]', const HomericSyntax(wikiLinks: false),
              (s) => s is HomericWikiLinkSpec),
          isFalse);
      expect(
          has('a^[n]', const HomericSyntax(footnotes: false),
              (s) => s is HomericFootnoteSpec),
          isFalse);
      expect(
          has('{{a|b}}', const HomericSyntax(annotations: false),
              (s) => s is HomericAnnotationNoteSpec),
          isFalse);
      expect(
          has('**b**', const HomericSyntax(markdown: false),
              (s) => kind(s, HomericMarkKind.bold)),
          isFalse);
      expect(
          has('~~s~~', const HomericSyntax(strike: false),
              (s) => kind(s, HomericMarkKind.strike)),
          isFalse);
      expect(
          has('++a++', const HomericSyntax(comments: false),
              (s) => kind(s, HomericMarkKind.comment)),
          isFalse);
      expect(
          has('^^Once', const HomericSyntax(dropCaps: false),
              (s) => kind(s, HomericMarkKind.dropCap)),
          isFalse);
      expect(
          has('(img a.png)', const HomericSyntax(images: false),
              (s) => s is HomericImageSpec),
          isFalse);
    });

    test('a sunk initial is spelled as its letter, a hung quote with it', () {
      Iterable<String?> spelled(String text) => HomericSyntax.all
          .decorationsFor(_block(text),
              dropCap: const HomericDropCapLayout(indent: 30))
          .map((d) => d.spec)
          .whereType<HomericGapSpec>()
          .map((gap) => gap.spelledAs);
      expect(spelled('^^Remember'), ['R']);
      expect(spelled('^^\u201CRemember'), ['\u201CR']);
    });

    test('paint washes tags and highlights and underlines annotations', () {
      final ds = derive('a #tag ==hi== {{p|n}}', HomericSyntax.all);
      final layers = const HomericSyntaxPaint().layersFor(ds);
      expect(layers, hasLength(3));
      expect(layers.where((l) => l.band == PaintBand.overlay), hasLength(1));
    });

    test('an aside is washed only when the host asks for it', () {
      final ds = derive('a ++aside++ b', HomericSyntax.all);
      expect(const HomericSyntaxPaint().layersFor(ds), isEmpty);
      final layers = const HomericSyntaxPaint(
        commentWash: Color(0x14000000),
        commentWashFill: 0.6,
      ).layersFor(ds);
      expect(layers, hasLength(1));
      expect(layers.single.band, PaintBand.underlay);
      expect(layers.single.fit, PaintLayerFit.inkLine);
      expect(
        layers.single.spec,
        const CommentWashSpec(Color(0x14000000), fill: 0.6),
      );
    });

    test('the aside wash covers the middle of its line box', () {
      final recorder = PictureRecorder();
      final canvas = _RectCanvas(Canvas(recorder));
      HomericSyntaxPaint.commentWashPainter(
        canvas,
        const Rect.fromLTWH(10, 100, 50, 40),
        const CommentWashSpec(Color(0x14000000), fill: 0.5),
      );
      recorder.endRecording().dispose();
      expect(canvas.rects.single, const Rect.fromLTWH(10, 110, 50, 20));
    });
  });
}

/// Records the rects drawn on it.
class _RectCanvas implements Canvas {
  _RectCanvas(this._inner);
  final Canvas _inner;
  final rects = <Rect>[];

  @override
  void drawRect(Rect rect, Paint paint) {
    rects.add(rect);
    _inner.drawRect(rect, paint);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
