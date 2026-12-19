import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:chemist_voice/core/search/fuzzy.dart';
import 'package:chemist_voice/features/inventory/domain/product_search.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // Real catalogue: the 349 bundled medicines.
  final rows = (jsonDecode(File('assets/seed/medicines.json').readAsStringSync())['rows'] as List);
  final entries = [
    for (var i = 0; i < rows.length; i++)
      ProductSearchEntry(
        id: i + 1,
        name: rows[i][0] as String,
        strength: rows[i][1] as String,
        form: rows[i][2] as String,
        composition: rows[i][3] as String,
      ),
  ];
  final index = ProductSearchIndex(entries);
  String top(String q) => index.search(q).first.entry.norm;
  List<String> names(String q, [int n = 5]) => index.search(q, limit: n).map((h) => h.entry.norm).toList();

  test('jaroWinkler basics', () {
    expect(jaroWinkler('dolo', 'dolo'), 1);
    expect(jaroWinkler('combiflam', 'kombiflam'), greaterThan(0.9));
    expect(jaroWinkler('abc', ''), 0);
    expect(jaroWinkler('martha', 'marhta'), closeTo(0.961, 0.001));
  });

  test('exact name + strength wins', () {
    expect(top('dolo 650'), 'dolo 650');
    expect(top('Dolo650'), 'dolo 650');
    expect(top('pan 40'), 'pan 40');
  });

  test('prefix: shorter names first', () {
    expect(names('pan', 3), unorderedEquals(['pan 20', 'pan 40', 'pan d']));
    expect(names('pan', 8), contains('pantocid 40'));
  });

  test('tokens in any order', () {
    expect(top('650 dolo'), 'dolo 650');
    expect(top('40 pantocid'), 'pantocid 40');
  });

  test('typos are tolerated', () {
    expect(top('combiflem'), 'combiflam');
    expect(top('kombiflam'), 'combiflam');
    expect(top('azitral 500'), 'azithral 500');
    expect(top('montaer lc'), 'montair lc');
  });

  test('numbers must match: dolo 500 does not return dolo 650 first', () {
    final hits = index.search('dolo 500');
    expect(hits.where((h) => h.entry.norm == 'dolo 650'), isEmpty);
  });

  test('composition search finds all paracetamol products', () {
    final hits = index.search('paracetamol', limit: 100);
    expect(hits.length, greaterThan(10));
    expect(hits.map((h) => h.entry.norm), contains('calpol 500'));
    expect(hits.every((h) => h.kind == MatchKind.composition || h.kind == MatchKind.fuzzy), isTrue);
  });

  test('barcode exact match ranks first', () {
    final i = ProductSearchIndex([
      ...entries,
      ProductSearchEntry(id: 9999, name: 'Zzz', strength: '', form: 'tablet', composition: '', barcode: '8901234567890'),
    ]);
    expect(i.search('8901234567890').first.id, 9999);
  });

  test('popular products rank higher among equal matches', () {
    final i = ProductSearchIndex([
      ProductSearchEntry(id: 1, name: 'Telma', strength: '40', form: 'tablet', composition: ''),
      ProductSearchEntry(id: 2, name: 'Telma', strength: '80', form: 'tablet', composition: '', saleCount: 50),
    ]);
    expect(i.search('telma').first.id, 2);
  });

  test('empty query returns nothing', () {
    expect(index.search('  '), isEmpty);
  });

  test('NameIndex fuzzy customers', () {
    final n = NameIndex(['Ramesh Kumar', 'Suresh', 'Rakesh Sharma'], (String s) => s);
    expect(n.search('ram').first, 'Ramesh Kumar');
    expect(n.search('kumar').first, 'Ramesh Kumar');
    expect(n.search('suresh').first, 'Suresh');
    expect(n.search('suresj'), contains('Suresh'));
  });

  test('5,000 products: a search stays fast enough for typing', () {
    final rnd = Random(7);
    final big = <ProductSearchEntry>[];
    for (var i = 0; i < 5000; i++) {
      final r = rows[i % rows.length] as List;
      big.add(ProductSearchEntry(
        id: i + 1,
        name: '${r[0]}${i ~/ rows.length == 0 ? '' : ' ${String.fromCharCode(97 + rnd.nextInt(26))}${i ~/ rows.length}'}',
        strength: r[1] as String,
        form: r[2] as String,
        composition: r[3] as String,
        saleCount: rnd.nextInt(100),
      ));
    }
    final i = ProductSearchIndex(big);
    final queries = ['d', 'do', 'dol', 'dolo 6', 'combiflem', 'paracetamol', 'pan d', 'azitral', 'xyzq', 'tel'];
    i.search('warm up');
    final sw = Stopwatch()..start();
    for (var k = 0; k < 10; k++) {
      for (final q in queries) {
        i.search(q);
      }
    }
    final perQueryMs = sw.elapsedMicroseconds / 1000 / (10 * queries.length);
    // Host JIT budget; phones are slower, so search is also debounced in the UI.
    expect(perQueryMs, lessThan(15), reason: 'avg ${perQueryMs.toStringAsFixed(2)} ms per query');
    // ignore: avoid_print
    print('product search, 5000 entries: ${perQueryMs.toStringAsFixed(2)} ms/query (host)');
  });
}
