// Run this file in Chrome as well as on the VM. Flutter delegates some
// editing shortcuts to the browser, whose input holds the unprojected text.
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' hide Decoration;
import 'package:flutter_test/flutter_test.dart';
import 'package:homeric/homeric.dart';
import 'package:homeric/writing.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const left = LogicalKeyboardKey.arrowLeft;
  const right = LogicalKeyboardKey.arrowRight;
  const shift = LogicalKeyboardKey.shiftLeft;
  const style = TextStyle(fontSize: 14);
  const syntax = HomericSyntax();
  final desktops = TargetPlatformVariant({
    TargetPlatform.linux,
    TargetPlatform.macOS,
    TargetPlatform.windows,
  });

  Future<HomericEditorController> open(
    WidgetTester tester,
    String text, {
    double width = 87,
    bool navigateVisibleText = false,
    Iterable<Decoration> Function(Block block)? decorate,
    HomericWritingFeature? feature,
  }) async {
    final document = Document([
      Block(id: 'b', type: 'paragraph', runs: [InlineRun(text)]),
    ]);
    final controller = HomericEditorController(
        document: document, navigateVisibleText: navigateVisibleText);
    if (feature != null) addTearDown(feature.installOn(controller));
    final input = HomericTextInputSession(controller: controller);
    addTearDown(input.dispose);
    addTearDown(controller.dispose);
    await tester.pumpWidget(Directionality(
      textDirection: TextDirection.ltr,
      child: Align(
        alignment: Alignment.topLeft,
        child: SizedBox(
          width: width,
          child: HomericEditableParagraph(
            controller: controller,
            inputSession: input,
            blockId: 'b',
            resolveStyle: (_) => style,
            deriveDecorations: (block) =>
                (decorate ?? syntax.decorationsFor)(block).toList(),
            slotBuilder: (_) => const SizedBox(width: 6, height: 6),
          ),
        ),
      ),
    ));
    await tester.pump();
    await tester.tapAt(const Offset(2, 7));
    await tester.pump();
    return controller;
  }

  RenderHomericParagraph paragraph(WidgetTester tester) => tester
      .renderObject<RenderHomericParagraph>(find.byType(HomericParagraph));

  for (final (text, visible, stops) in [
    ('a^[n] bc def', 'a\uFFFC bc def', [0, 1, 5, 6, 7, 8, 9, 10, 11, 12]),
    ('^[n]word', '\uFFFCword', [0, 4, 5, 6, 7, 8]),
    ('word^[n]', 'word\uFFFC', [0, 1, 2, 3, 4, 8]),
    ('a^[n][^x]b', 'a\uFFFC\uFFFCb', [0, 1, 5, 9, 10]),
  ]) {
    testWidgets('each arrow crosses one visible character in $text',
        (tester) async {
      final editor = await open(tester, text);
      final start = editor.document.positionAt(0, 0);
      final end = start + text.length;
      editor.setSelection(HomericSelection.collapsed(end));
      await tester.pump();
      for (final extend in [false, true]) {
        if (extend) await tester.sendKeyDownEvent(shift);
        for (final arrow in [left, right]) {
          final sequence = arrow == left ? stops.reversed : stops;
          for (final offset in sequence.skip(1)) {
            await tester.sendKeyEvent(arrow);
            await tester.pump();
            final selection = editor.selection!;
            final reason = '$arrow from $text to $offset (extend=$extend)';
            expect(selection.head, start + offset, reason: reason);
            expect(selection.anchor, extend ? end : start + offset,
                reason: reason);
            expect(paragraph(tester).source.viewText, visible, reason: reason);
          }
        }
        if (extend) await tester.sendKeyUpEvent(shift);
      }
      expect(editor.document.blocks.single.text, text);
    }, variant: desktops);
  }

  testWidgets('visible arrows and Shift retrace wrapped marked text',
      (tester) async {
    const text = 'A ==blue== ++sky++ {{at sea|from a long voyage}}.';
    const visible = 'A blue sky at sea\uFFFC.';
    final editor = await open(tester, text, navigateVisibleText: true);
    final start = editor.document.positionAt(0, 0);
    final end = HomericSelection.collapsed(start + text.length);
    editor.setSelection(end);
    await tester.pump();
    for (final extend in [false, true]) {
      if (extend) await tester.sendKeyDownEvent(shift);
      for (final arrow in [left, right]) {
        for (var i = 1; i <= visible.length; i++) {
          await tester.sendKeyEvent(arrow);
          await tester.pump();
          final p = paragraph(tester);
          final selection = editor.selection!;
          final expected = arrow == left ? visible.length - i : i;
          expect(p.source.viewText, visible, reason: '$arrow step $i');
          expect(p.viewMap.docToView(selection.head - start), expected);
          expect(selection.anchor, extend ? end.head : selection.head);
          expect(editor.navigationOrigin, end);
        }
      }
      if (extend) await tester.sendKeyUpEvent(shift);
    }
    expect(editor.relocateSelection(editor.selection!), isTrue);
    expect(editor.navigationOrigin, isNull);
    expect(editor.document.blocks.single.text, text);
  }, variant: desktops);

  group('a link that shows only its words', () {
    const text = 'a [[70160a1e-6b1f|old lamp]] b';
    const visible = 'a old lamp b';
    const links = HomericSyntax(linkWordsOnly: true);
    // As a host that draws the words in the line, caret in them or not.
    Iterable<Decoration> words(Block block) =>
        links.decorationsFor(block, caret: block.text.indexOf('old'));

    testWidgets('takes one press per letter, its source never shown',
        (tester) async {
      final editor = await open(tester, text,
          navigateVisibleText: true, decorate: words, width: 400);
      final start = editor.document.positionAt(0, 0);
      editor.setSelection(HomericSelection.collapsed(start + text.length));
      await tester.pump();
      for (final extend in [false, true]) {
        if (extend) await tester.sendKeyDownEvent(shift);
        for (final arrow in [left, right]) {
          for (var i = 1; i <= visible.length; i++) {
            await tester.sendKeyEvent(arrow);
            await tester.pump();
            final p = paragraph(tester);
            expect(p.source.viewText, visible, reason: '$arrow step $i');
            expect(p.viewMap.docToView(editor.selection!.head - start),
                arrow == left ? visible.length - i : i);
          }
        }
        if (extend) await tester.sendKeyUpEvent(shift);
      }
    }, variant: desktops);

    testWidgets('keeps its source hidden wherever the caret is put',
        (tester) async {
      final editor = await open(tester, text, decorate: words, width: 400);
      final start = editor.document.positionAt(0, 0);
      for (var at = 0; at <= text.length; at++) {
        editor.setSelection(HomericSelection.collapsed(start + at));
        await tester.pump();
        expect(paragraph(tester).source.viewText, visible, reason: '$at');
      }
      editor.setSelection(
          HomericSelection(anchor: start + 1, head: start + text.length));
      await tester.pump();
      expect(paragraph(tester).source.viewText, visible);
    });

    testWidgets('loses a word at a time', (tester) async {
      final editor = await open(tester, text,
          navigateVisibleText: true,
          decorate: words,
          width: 400,
          feature: const HomericMarkDeletes(syntax: links));
      final start = editor.document.positionAt(0, 0);
      editor.setSelection(
          HomericSelection.collapsed(start + text.length - ' b'.length));
      await tester.pump();
      void wordBack() => Actions.invoke(
            tester.element(find.byType(HomericParagraph)),
            const DeleteToNextWordBoundaryIntent(forward: false),
          );
      wordBack();
      await tester.pump();
      expect(paragraph(tester).source.viewText, 'a old  b');
      wordBack();
      await tester.pump();
      expect(editor.document.blocks.single.text, 'a  b');
    });
  });

  testWidgets('Shift from either folded edge skips only the hidden delimiters',
      (tester) async {
    const text = 'A ==blue==.';
    final editor = await open(tester, text, navigateVisibleText: true);
    final base = editor.document.positionAt(0, 0);
    editor.setSelection(HomericSelection.collapsed(base + text.length));
    await tester.pump();
    await tester.sendKeyEvent(left);
    await tester.pump();
    await tester.sendKeyDownEvent(shift);
    await tester.sendKeyEvent(left);
    await tester.pump();
    expect(editor.selection!.start, base + 7);
    expect(editor.selection!.end, base + 8);
    await tester.sendKeyEvent(right);
    await tester.pump();
    expect(editor.selection!.isCollapsed, isTrue);
    await tester.sendKeyUpEvent(shift);
    expect(editor.replaceSelection('X'), isTrue);
    expect(editor.navigationOrigin, isNull);
  }, variant: desktops);

  testWidgets('Select All includes leading folded source for replacement',
      (tester) async {
    for (final text in [
      '==blue== sky',
      '++**blue sky**++',
      '^[map]First word',
      '- First item',
      '{{blue|why}} sky',
    ]) {
      final editor = await open(tester, text, navigateVisibleText: true);
      final start = editor.document.positionAt(0, 0);
      // Move off the opening mark so its source is folded before Select All.
      editor.setSelection(HomericSelection.collapsed(start + text.length));
      await tester.pump();
      expect(paragraph(tester).source.viewText, isNot(text), reason: text);
      Actions.invoke(
        tester.element(find.byType(HomericParagraph)),
        const SelectAllTextIntent(SelectionChangedCause.keyboard),
      );
      await tester.pump();
      expect(editor.selection!.start, start, reason: text);
      expect(editor.selection!.end, start + text.length, reason: text);
      final all = editor.selection;
      expect(editor.replaceSelection('New'), isTrue);
      expect(editor.document.blocks.single.text, 'New', reason: text);
      expect(editor.undo(), isTrue);
      expect(editor.document.blocks.single.text, text);
      expect(editor.selection, all);
      expect(editor.deleteBackward(), isTrue);
      expect(editor.document.blocks.single.text, isEmpty, reason: text);
      expect(editor.undo(), isTrue);
      expect(editor.document.blocks.single.text, text);
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  testWidgets('a caret deliberately inside the source still reveals the note',
      (tester) async {
    final editor = await open(tester, 'a^[map]b');
    editor.setSelection(
        HomericSelection.collapsed(editor.document.positionAt(0, 4)));
    await tester.pump();
    expect(paragraph(tester).source.viewText, contains('^[map]'));
  });

  testWidgets('word shortcuts and reversal keep the anchor', (tester) async {
    final editor = await open(tester, 'one two three');
    final start = editor.document.positionAt(0, 0);
    editor.setSelection(HomericSelection.collapsed(start + 8));
    await tester.pump();
    final modifier = defaultTargetPlatform == TargetPlatform.macOS
        ? LogicalKeyboardKey.altLeft
        : LogicalKeyboardKey.controlLeft;
    await tester.sendKeyDownEvent(modifier);
    await tester.sendKeyEvent(left);
    await tester.pump();
    expect(editor.selection!.head, start + 4);
    await tester.sendKeyDownEvent(shift);
    await tester.sendKeyEvent(right);
    await tester.pump();
    expect(editor.selection!.anchor, start + 4);
    expect(editor.selection!.head, start + 7);
    await tester.sendKeyEvent(left);
    await tester.pump();
    expect(editor.selection!.head, start + 4);
    expect(editor.selection!.isCollapsed, isTrue);
    await tester.sendKeyUpEvent(shift);
    await tester.sendKeyUpEvent(modifier);
  }, variant: desktops);

  testWidgets('line shortcuts stay on the same line past a folded footnote',
      (tester) async {
    // The marker is a single narrow no-break space to the shaper.
    // Line two begins at document offset 9, view offset 6.
    final editor = await open(tester, 'a^[n] bc def');
    final start = editor.document.positionAt(0, 0);
    final mac = defaultTargetPlatform == TargetPlatform.macOS;
    Future<void> toEdge(bool forward) async {
      if (mac) await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyEvent(mac
          ? (forward ? right : left)
          : (forward ? LogicalKeyboardKey.end : LogicalKeyboardKey.home));
      if (mac) await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await tester.pump();
    }

    for (final forward in [true, false]) {
      editor
          .setSelection(HomericSelection.collapsed(start + (forward ? 1 : 10)));
      await tester.pump();
      for (var repeat = 0; repeat < 2; repeat++) {
        await toEdge(forward);
        expect(editor.selection!.head, start + 9);
        expect(
            editor.selection!.affinity,
            forward
                ? HomericCaretAffinity.upstream
                : HomericCaretAffinity.downstream);
      }
      await tester.sendKeyEvent(forward ? right : left);
      await tester.pump();
      expect(editor.selection!.head, start + (forward ? 10 : 8));
    }
  }, variant: desktops);
}
