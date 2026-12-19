import 'package:chemist_voice/core/audit/audit_logger.dart';
import 'package:chemist_voice/core/db/app_database.dart';
import 'package:chemist_voice/core/db/seed.dart';
import 'package:chemist_voice/core/text_normalizer.dart';
import 'package:chemist_voice/features/inventory/data/inventory_service.dart';
import 'package:chemist_voice/features/inventory/domain/pack_units.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:uuid/uuid.dart';

const uuid = Uuid();

/// Fixed "today" for deterministic expiry checks.
final testToday = DateTime(2026, 12, 19, 10);

class TestEnv {
  TestEnv._(this.db, this.inv, this.ownerId);
  final AppDatabase db;
  final InventoryService inv;
  final int ownerId;

  static Future<TestEnv> create({DateTime Function()? clock}) async {
    final db = AppDatabase(NativeDatabase.memory());
    final seeder = Seeder(db);
    await seeder.ensureUsers();
    final device = await seeder.ensureDeviceId();
    final owner = await (db.select(db.users)..where((u) => u.role.equalsValue(UserRole.owner)))
        .getSingle();
    final inv = InventoryService(
      db,
      ActorContext(userId: owner.id, deviceId: device),
      clock: clock ?? () => testToday,
    );
    return TestEnv._(db, inv, owner.id);
  }

  Future<int> product(String name,
      {String strength = '', String form = 'tablet', int perStrip = 10, int stripsPerBox = 10}) async {
    final id = await db.into(db.products).insert(ProductsCompanion.insert(
          name: name,
          nameNorm: productSearchKey(name, strength),
          strength: Value(strength),
          form: form,
        ));
    final pack = PackUnits.standard(base: 'tablet', perStrip: perStrip, stripsPerBox: stripsPerBox);
    for (final l in pack.levels) {
      await db.into(db.packLevels).insert(PackLevelsCompanion.insert(
          productId: id, name: l.name, unitsPer: l.unitsPer, isDefaultSale: Value(l.isDefaultSale)));
    }
    return id;
  }

  /// Purchases [qty] base units into batch [batchNo] expiring [expiry].
  Future<int> stockIn(int productId, String batchNo, DateTime expiry, int qty,
      {int mrpPaise = 3000, int ratePaise = 2000, int packUnits = 10}) async {
    final r = await inv.recordPurchase(PurchaseDraft(
      uuid: uuid.v4(),
      totalPaise: 0,
      source: StockSource.manual,
      lines: [
        PurchaseLineDraft(
          productId: productId, batchNo: batchNo, expiry: expiry, qtyBase: qty,
          ratePaise: ratePaise, mrpPaise: mrpPaise, pricePackUnits: packUnits, amountPaise: 0,
        ),
      ],
    ));
    return r.stock.changes.single.batchId;
  }

  Future<void> close() => db.close();
}
