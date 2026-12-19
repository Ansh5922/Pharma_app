// DATA RULE 4: InventoryService is the only code allowed to write movements.
// This test fails the build if any other file in lib/ writes stock_movements.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('only InventoryService writes stock_movements', () {
    final allowed = 'lib/features/inventory/data/inventory_service.dart'.replaceAll('/', Platform.pathSeparator);
    final writers = RegExp(
      r'into\(\s*(db\.)?stockMovements\s*\)|update\(\s*(db\.)?stockMovements\s*\)|'
      r'INSERT\s+INTO\s+stock_movements|StockMovementsCompanion\.insert',
      caseSensitive: false,
    );
    final offenders = <String>[];
    for (final f in Directory('lib').listSync(recursive: true).whereType<File>()) {
      if (!f.path.endsWith('.dart') || f.path.endsWith('.g.dart')) continue;
      if (f.path.endsWith(allowed)) continue;
      if (writers.hasMatch(f.readAsStringSync())) offenders.add(f.path);
    }
    expect(offenders, isEmpty, reason: 'Stock must only be written via InventoryService');
  });

  test('no floating point for stock or money columns', () {
    final tables = File('lib/core/db/tables.dart').readAsStringSync();
    final reals = RegExp(r'RealColumn get (\w+)').allMatches(tables).map((m) => m[1]).toList();
    expect(reals, ['confidence']);
  });
}
