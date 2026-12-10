import 'package:flutter/painting.dart' hide Decoration;
import 'package:flutter_test/flutter_test.dart';
import 'package:homeric/homeric.dart';
import 'package:homeric/writing.dart';

String hyphenated(String word, HomericHyphenator h) {
  var out = word;
  for (final p in h.points(word).reversed) {
    out = out.replaceRange(p, p, '-');
  }
  return out;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('syllable breaks', () {
    test('English and German patterns find their own breaks', () {
      expect(hyphenated('hyphenation', HomericHyphenator.english),
          'hy-phen-ation');
      expect(hyphenated('Antidisestablishmentarianism',
              HomericHyphenator.english),
          'An-tidis-es-tab-lish-men-tar-i-an-ism');
      expect(hyphenated('Rechtsschutzversicherungsgesellschaften',
              HomericHyphenator.german),
          'Rechts-schutz-ver-si-che-rungs-ge-sell-schaf-ten');
      // The exception list wins over the patterns.
      expect(hyphenated('table', HomericHyphenator.english), 'ta-ble');
      expect(hyphenated('present', HomericHyphenator.english), 'present');
    });

    test('short words and a word\'s edges take no break', () {
      expect(HomericHyphenator.english.points('cat'), isEmpty);
      final points = HomericHyphenator.english.points('Focusing');
      expect(points.every((p) => p >= 2 && p <= 'Focusing'.length - 3),
          isTrue);
    });

    test('letters around a digit or apostrophe hyphenate on their own', () {
      expect(HomericHyphenator.english.points('42hyphenation'),
          [for (final p in HomericHyphenator.english.points('hyphenation'))
            p + 2]);
    });

    test('agreed breaks come first, then the likely language', () {
      final tiers = HomericHyphenator.agreed
          .tiers('Rechtsschutzversicherungsgesellschaften');
      expect(tiers.first, containsAll([15, 25, 27]));
      expect(tiers.first, isNot(contains(7)), reason: 'Rechtss-chutz');
      // Without an agreed break, a German-looking word takes German ones.
      expect(tiers.last, HomericHyphenator.german.points(
          'Rechtsschutzversicherungsgesellschaften'));
      expect(HomericHyphenator.agreed.tiers('Antidisestablishmentarianism')
          .last, HomericHyphenator.english.points(
              'Antidisestablishmentarianism'));
      // An umlaut says German.
      expect(HomericHyphenator.agreed.points('Lebensabschnittsgefährte'),
          HomericHyphenator.german.points('Lebensabschnittsgefährte'));
    });
  });

  group('hyphen breaks in a line', () {
    // The test font draws every glyph as a square as wide as its size.
    const style = TextStyle(fontFamily: 'FlutterTest', fontSize: 10);

    test('a word too wide breaks at syllables with room for the hyphen', () {
      const word = 'Rechtsschutzversicherungsgesellschaften';
      expect(
        homericHyphenBreaks(word, style: style, width: 200),
        [15, 27],
      );
    });

    test('later lines break at the whole word\'s syllables', () {
      // 11 squares a line: no break both languages agree on fits the
      // first line, so the German one does ("sch" says German); a short
      // agreed break that fills under half a line gives way too.
      const word = 'Rechtsschutzversicherungsgesellschaften';
      final breaks = homericHyphenBreaks(word, style: style, width: 110);
      final german = HomericHyphenator.german.points(word);
      expect(breaks, everyElement(isIn(german)));
      expect(breaks.first, 6, reason: 'Rechts-');
      var start = 0;
      for (final b in breaks) {
        expect(b - start, lessThanOrEqualTo(10));
        start = b;
      }
      expect(word.length - start, lessThanOrEqualTo(11));
    });

    test('a line that ends at a space needs no hyphen', () {
      expect(
        homericHyphenBreaks('short words only here', style: style, width: 100),
        isEmpty,
      );
    });

    test('words that fit are left alone, and so is a wide enough line', () {
      expect(
        homericHyphenBreaks('Antidisestablishmentarianism',
            style: style, width: 400),
        isEmpty,
      );
    });

    test('a later word breaks on its own line', () {
      const text = 'The Antidisestablishmentarianism';
      final breaks = homericHyphenBreaks(text, style: style, width: 150);
      expect(breaks, isNotEmpty);
      for (final b in breaks) {
        expect(b, greaterThan(4));
        // Each hyphenated line fits: no more than 14 letters plus the
        // hyphen in 15 squares.
      }
      expect(breaks.first - 4, lessThanOrEqualTo(14));
    });

    test('a host can leave a word alone', () {
      expect(
        homericHyphenBreaks('Rechtsschutzversicherungsgesellschaften',
            style: style, width: 200, hyphenatorFor: (_) => null),
        isEmpty,
      );
    });
  });

  test('the hyphen is drawn in the view and never stored', () {
    const text = 'Rechtsschutzversicherungsgesellschaften';
    final ds = homericHyphenDecorations('b', text, [15, 27]);
    final view = deriveViewText(
      Block(id: 'b', type: 'paragraph', runs: [InlineRun(text)]),
      ds,
    );
    expect(view.viewText,
        'Rechtsschutzver-\nsicherungsge-\nsellschaften');
  });

  test('breaks are found in the words a reader sees, folded marks aside',
      () {
    const style = TextStyle(fontFamily: 'FlutterTest', fontSize: 10);
    // Bold marks fold away, so the word reads 39 letters from offset 2.
    const text = '**Rechtsschutzversicherungsgesellschaften**';
    final block = Block(id: 'b', type: 'paragraph', runs: [InlineRun(text)]);
    final marks = HomericSyntax.all.decorationsFor(block).toList();
    final hyphens = homericHyphenDecorationsFor(
      block,
      marks,
      style: style,
      width: 200,
    );
    expect(hyphens.map((d) => d.end), [17, 29]);
    final view = deriveViewText(block, [...marks, ...hyphens]);
    expect(view.viewText, 'Rechtsschutzver-\nsicherungsge-\nsellschaften');
  });
}
