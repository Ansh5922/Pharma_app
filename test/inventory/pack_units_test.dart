import 'package:chemist_voice/features/inventory/domain/pack_units.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final dolo = PackUnits.standard(base: 'tablet', perStrip: 15, stripsPerBox: 10);

  group('PackUnits conversion', () {
    test('levels sorted ascending with base first', () {
      expect(dolo.levels.map((l) => l.unitsPer), [1, 15, 150]);
      expect(dolo.base.name, 'tablet');
      expect(dolo.defaultSale.name, 'strip');
    });

    test('toBase for every level', () {
      expect(dolo.toBase(4, 'tablet'), 4);
      expect(dolo.toBase(3, 'strip'), 45);
      expect(dolo.toBase(1, 'box'), 150);
      expect(dolo.toBase(0, 'strip'), 0);
    });

    test('Hindi / slang unit synonyms resolve', () {
      expect(dolo.toBase(10, 'patta'), 150);
      expect(dolo.toBase(2, 'goli'), 2);
      expect(dolo.toBase(1, 'dabba'), 150);
      expect(dolo.toBase(2, 'Tabs'), 2);
      expect(canonicalUnit('shishi'), 'bottle');
      expect(canonicalUnit('patte'), 'strip');
    });

    test('unknown unit throws', () {
      expect(() => dolo.toBase(1, 'bottle'), throwsArgumentError);
    });

    test('format splits into strips + loose tablets (no boxes by default)', () {
      expect(dolo.format(49), '3 strips + 4 tablets');
      expect(dolo.format(15), '1 strip');
      expect(dolo.format(1), '1 tablet');
      expect(dolo.format(0), '0 tablets');
      expect(dolo.format(300), '20 strips');
    });

    test('format with boxes when asked', () {
      expect(dolo.format(167, useBoxes: true), '1 box + 1 strip + 2 tablets');
      expect(dolo.format(300, useBoxes: true), '2 boxes');
    });

    test('negative quantities format with sign', () {
      expect(dolo.format(-17), '−(1 strip + 2 tablets)');
      expect(dolo.format(-2), '−2 tablets');
    });

    test('round trip: every split sums back to the original', () {
      for (var q = 0; q < 1000; q++) {
        final parts = dolo.split(q, maxLevel: 'box');
        expect(parts.fold<int>(0, (s, p) => s + p.$1.unitsPer * p.$2), q);
      }
    });

    test('base-only product (syrup)', () {
      final syrup = PackUnits([const PackLevel('bottle', 1)]);
      expect(syrup.format(3), '3 bottles');
      expect(syrup.defaultSale.name, 'bottle');
      expect(syrup.toBase(2, 'shishi'), 2);
    });

    test('bottle of 120 tablets', () {
      final thyro = PackUnits.standard(base: 'tablet', perStrip: 120, stripName: 'bottle');
      expect(thyro.format(250), '2 bottles + 10 tablets');
    });

    test('rejects hierarchy without a base unit', () {
      expect(() => PackUnits([const PackLevel('strip', 10)]), throwsArgumentError);
      expect(() => PackUnits([const PackLevel('a', 1), const PackLevel('b', 1)]), throwsArgumentError);
    });
  });

  test('pluralUnit', () {
    expect(pluralUnit('box', 2), 'boxes');
    expect(pluralUnit('strip', 1), 'strip');
    expect(pluralUnit('sachet', 3), 'sachets');
    expect(pluralUnit('ml', 5), 'ml');
  });
}
