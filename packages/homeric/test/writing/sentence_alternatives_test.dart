import 'package:flutter_test/flutter_test.dart';
import 'package:homeric/homeric.dart';
import 'package:homeric/writing.dart';

Block _block(String text, {String id = 'b'}) =>
    Block(id: id, type: 'paragraph', runs: [InlineRun(text)]);

void main() {
  const two = 'Salt was never counted.~[Nobody counted salt.] It ran on.';

  group('reading alternatives', () {
    test('groups the marks with the sentence before them', () {
      final sets = homericSentenceAlternatives(two);
      expect(sets, hasLength(1));
      expect(sets.single.chosen(two), 'Salt was never counted.');
      expect(sets.single.versions(two), [
        'Salt was never counted.',
        'Nobody counted salt.',
      ]);
    });

    test('a run of marks is one set; a later sentence starts its own', () {
      const text = 'One.~[Un.]~[Uno.] Two here.~[Deux.]';
      final sets = homericSentenceAlternatives(text);
      expect(sets, hasLength(2));
      expect(sets[0].versions(text), ['One.', 'Un.', 'Uno.']);
      expect(sets[1].versions(text), ['Two here.', 'Deux.']);
    });

    test('a list marker or heading is not part of the sentence', () {
      const text = '- First item.~[Item one.]';
      expect(
          homericSentenceAlternatives(text).single.chosen(text), 'First item.');
    });

    test('a link may sit inside a version', () {
      const text = 'See it.~[See [[the ledger]].]';
      expect(
        homericSentenceAlternatives(text).single.marks.single.words,
        'See [[the ledger]].',
      );
    });

    test('code, a struck ~~[ and an escaped \\~[ stay literal', () {
      expect(homericSentenceAlternatives('Run `a~[b]` now.'), isEmpty);
      expect(homericSentenceAlternatives(r'Plain \~[tilde] here.'), isEmpty);
      expect(homericSentenceAlternatives('~~[gone]~~ old.'), isEmpty);
      expect(homericSentenceAlternatives('%% note.~[x]'), isEmpty);
    });

    test('a sentence right after another\'s versions starts after them', () {
      const text = '一。~[甲。]二。~[乙。]';
      final sets = homericSentenceAlternatives(text);
      expect(sets.map((s) => s.chosen(text)), ['一。', '二。']);
      expect(
        homericChooseAlternative(text, sets[1], 1),
        '一。~[甲。]乙。~[二。]',
      );
      // Adding to the second sentence leaves the first's version alone.
      expect(
        homericAddAlternative('一。~[甲。]二。', 8)!.text,
        '一。~[甲。]二。~[二。]',
      );
      // A closer after a version stays with the sentence it closes.
      const quoted = '"Salt was weight.~[Salt weighed.]" She read it.';
      expect(
        homericSentences(quoted).map((r) => quoted.substring(r.start, r.end)),
        ['"Salt was weight.~[Salt weighed.]"', ' She read it.'],
      );
      expect(
        homericAddAlternative(quoted, quoted.length - 2)!.text,
        '"Salt was weight.~[Salt weighed.]" She read it.~[She read it.]',
      );
      // From between two closers, another version joins the set.
      expect(
        homericAddAlternative('Salt was weight.~[Salt weighed.]") On.', 33)!
            .text,
        'Salt was weight.~[Salt weighed.]~[Salt was weight.]") On.',
      );
      // Full-width closers too.
      const cjk = '（一。~[甲。]）二。';
      expect(
        homericSentences(cjk).map((r) => cjk.substring(r.start, r.end)),
        ['（一。~[甲。]）', '二。'],
      );
      // A closing quote before punctuation still closes.
      const punct = 'He said "One.~[Un.]". Then two.';
      expect(
        homericSentences(punct).map((r) => punct.substring(r.start, r.end)),
        homericSentences('He said "One.". Then two.').map(
          (r) => r.start == 0 ? 'He said "One.~[Un.]".' : ' Then two.',
        ),
      );
      // Before a dash or a letter outside the BMP, it opens.
      for (final next in ['"—Two."', '"𐐀wo."']) {
        final text = 'One.~[Un.]$next';
        expect(
          homericSentences(text).map((r) => text.substring(r.start, r.end)),
          ['One.~[Un.]', next],
        );
      }
      // A straight quote glued before words opens the next sentence.
      const opens = 'One.~[Un.]"Two."';
      expect(
        homericSentences(opens).map((r) => opens.substring(r.start, r.end)),
        ['One.~[Un.]', '"Two."'],
      );
      expect(
        homericAddAlternative(opens, 12)!.text,
        'One.~[Un.]"Two."~["Two."]',
      );
      // A Latin sentence glued after a version stays its own.
      expect(
        homericAddAlternative('One.~[Un.]Two.', 12)!.text,
        'One.~[Un.]Two.~[Two.]',
      );
      // At the shared boundary the caret belongs to the sentence after.
      expect(homericAlternativeAt(text, 7)!.chosen(text), '二。');
      expect(
        homericAddAlternative(text, 7)!.text,
        '一。~[甲。]二。~[乙。]~[二。]',
      );
    });

    test('a ~[ inside a note, an aside or a strike is that mark\'s words', () {
      const note = '{{Passage|private note ~[example]}} rest.';
      expect(homericSentenceAlternatives(note), isEmpty);
      expect(homericStripMarks(note), 'Passage rest.');
      expect(homericSentenceAlternatives('A ++aside ~[x]++ b.'), isEmpty);
      expect(homericSentenceAlternatives('A ~~gone ~[x]~~ b.'), isEmpty);
    });

    test('hidden versions neither split nor join sentences', () {
      const text = 'One here.~[Uno. Dos.] Two there.';
      final sentences = homericSentences(text);
      expect(sentences, hasLength(2));
      expect(text.substring(sentences[1].start).trim(), 'Two there.');
    });

    test('two runs in one sentence never hold each other\'s marks', () {
      const text = 'Salt~[Sea salt] was counted~[tallied] daily.';
      final sets = homericSentenceAlternatives(text);
      expect(sets.map((s) => s.chosen(text)), ['Salt', 'was counted']);
    });

    test('versions with no words before them have nothing chosen', () {
      const text = '~[One.]';
      final set = homericSentenceAlternatives(text).single;
      expect(set.chosen(text), '');
      expect(homericChooseAlternative(text, set, 1), 'One.');
    });

    test('a version after a space stays with its sentence', () {
      const text = 'One here. ~[Uno.] Two there.';
      final sentences = homericSentences(text);
      expect(sentences, hasLength(2));
      expect(text.substring(sentences[1].start).trim(), 'Two there.');
    });

    test('a literal ~[ in code changes no sentence', () {
      const text = 'Run `a.~[b. c]` now. Then go.';
      expect(homericSentences(text), hasLength(2));
    });

    test('previews and exports read only the chosen sentence', () {
      expect(homericStripMarks(two), 'Salt was never counted. It ran on.');
      expect(
          homericStripAlternatives(two), 'Salt was never counted. It ran on.');
    });
  });

  group('editing alternatives', () {
    test('adds a copy of the sentence at the caret, selected', () {
      const text = 'First one. Second one here.';
      final added = homericAddAlternative(text, 14)!;
      expect(added.text, 'First one. Second one here.~[Second one here.]');
      expect(added.text.substring(added.start, added.end), 'Second one here.');
    });

    test('a caret in the space after a sentence varies that sentence', () {
      final added = homericAddAlternative('One. Two.', 9)!;
      expect(added.text, 'One. Two.~[Two.]');
    });

    test('a second version goes after the first', () {
      final added = homericAddAlternative(two, 3)!;
      expect(
        added.text,
        'Salt was never counted.~[Nobody counted salt.]'
        '~[Salt was never counted.] It ran on.',
      );
    });

    test('a sentence that can\'t be kept as a version gets none', () {
      expect(homericAddAlternative('Read [this].', 3), isNull);
      expect(homericAddAlternative('Run `ls` now.', 1), isNull);
      expect(homericCanBeAlternative('See [[the ledger]].'), isTrue);
      // Choosing would turn the bracketed sentence into a version: no.
      const text = 'Read [this].~[Read it.]';
      final set = homericSentenceAlternatives(text).single;
      expect(homericChooseAlternative(text, set, 1), text);
    });

    test('a copy that would not read back is not added', () {
      // The opener would follow a strike's tildes.
      expect(homericAddAlternative('This is ~~wrong.~~', 3), isNull);
      // A lone backtick would pair with the copy's.
      expect(homericAddAlternative('A `tick. Then `more.', 1), isNull);
    });

    test('a version of two sentences is not swapped in', () {
      const text = 'One.~[Uno. Dos.]';
      final set = homericSentenceAlternatives(text).single;
      expect(homericCanChooseAlternative(text, set, 1), isFalse);
      expect(homericChooseAlternative(text, set, 1), text);
    });

    test('no sentence: nothing to add', () {
      expect(homericAddAlternative('', 0), isNull);
      expect(homericAddAlternative('   ', 1), isNull);
      // Inside a version's own words.
      expect(homericAddAlternative(two, 28), isNull);
    });

    test('choosing a version swaps it in and keeps the old one', () {
      const text = 'One.~[Un.]~[Uno.] Two.';
      final set = homericSentenceAlternatives(text).first;
      expect(homericChooseAlternative(text, set, 2), 'Uno.~[One.]~[Un.] Two.');
      expect(homericChooseAlternative(text, set, 0), text);
    });

    test('keep the chosen one, or drop one version', () {
      const text = 'One.~[Un.]~[Uno.] Two.';
      final set = homericSentenceAlternatives(text).first;
      expect(homericKeepChosenAlternative(text, set), 'One. Two.');
      expect(homericDropAlternative(text, set, 1), 'One.~[Uno.] Two.');
    });
  });

  group('live preview', () {
    test('folds the run into one slot after the sentence', () {
      final decorations =
          HomericSyntax.all.decorationsFor(_block(two)).toList();
      final slots =
          decorations.where((d) => d.spec is HomericAlternativeSpec).toList();
      expect(slots, hasLength(1));
      expect(slots.single.start, 23);
      expect((slots.single.spec! as HomericAlternativeSpec).count, 1);
      expect(
        decorations.any((d) =>
            d.kind == DecorationKind.replace && d.start == 23 && d.end == 46),
        isTrue,
      );
    });

    test('a reading view shows no slot, only the chosen words', () {
      final decorations = HomericSyntax.all
          .decorationsFor(_block(two), alternativeMarks: false)
          .toList();
      expect(decorations.any((d) => d.spec is HomericAlternativeSpec), isFalse);
      expect(
        decorations
            .any((d) => d.kind == DecorationKind.replace && d.start == 23),
        isTrue,
      );
    });

    test('with the caret inside, the version shows as typed, set apart', () {
      final decorations =
          HomericSyntax.all.decorationsFor(_block(two), caret: 30).toList();
      expect(decorations.any((d) => d.spec is HomericAlternativeSpec), isFalse);
      expect(
        decorations.any((d) =>
            d.kind == DecorationKind.inline &&
            d.start == 23 &&
            d.end == 46 &&
            d.spec == const HomericAlternativeWordsSpec()),
        isTrue,
      );
    });

    test('a link inside a folded version opens no slot', () {
      final decorations = HomericSyntax.all
          .decorationsFor(_block('See it.~[See [[the ledger]].]'))
          .toList();
      expect(decorations.any((d) => d.spec is HomericWikiLinkSpec), isFalse);
    });

    test('off, the marks stay as typed', () {
      final decorations = const HomericSyntax(alternatives: false)
          .decorationsFor(_block(two))
          .toList();
      expect(decorations.any((d) => d.spec is HomericAlternativeSpec), isFalse);
    });
  });
}
