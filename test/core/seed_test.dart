import 'dart:io';

import 'package:chemist_voice/core/db/app_database.dart';
import 'package:chemist_voice/core/db/seed.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('bundled catalogue seeds once with correct pack levels', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final json = File('assets/seed/medicines.json').readAsStringSync();
    final seeder = Seeder(db);

    final n = await seeder.seedProducts(json);
    expect(n, greaterThanOrEqualTo(300));
    expect(await seeder.seedProducts(json), 0, reason: 'second run is a no-op');
    expect(await db.products.count().getSingle(), n);

    Future<Map<String, int>> levels(String name, String strength) async {
      final p = await (db.select(db.products)
            ..where((x) => x.name.equals(name) & x.strength.equals(strength)))
          .getSingle();
      final ls = await (db.select(db.packLevels)..where((l) => l.productId.equals(p.id))).get();
      return {for (final l in ls) l.name: l.unitsPer};
    }

    expect(await levels('Dolo', '650'), {'tablet': 1, 'strip': 15, 'box': 150});
    expect(await levels('Thyronorm', '50'), {'tablet': 1, 'bottle': 120});
    expect(await levels('Benadryl Cough', '150ml'), {'bottle': 1});
    expect(await levels('Dispovan Syringe', '5ml'), {'piece': 1, 'box': 100});

    final pan = await (db.select(db.products)..where((x) => x.name.equals('Pan') & x.strength.equals('40'))).getSingle();
    expect(pan.nameNorm, 'pan 40');
    expect(pan.gstBp, 500);
    expect(pan.compositionNorm, contains('pantoprazole'));
  });

  test('device id and users are created once', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final s = Seeder(db);
    final id = await s.ensureDeviceId();
    expect(await s.ensureDeviceId(), id);
    await s.ensureUsers();
    await s.ensureUsers();
    expect(await db.users.count().getSingle(), 2);
  });
}
