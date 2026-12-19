// Device version of the acceptance check, against a real on-disk SQLite file.
// Run on a phone: flutter test integration_test/sell_loose_tablets_test.dart
import 'dart:io';

import 'package:chemist_voice/core/audit/audit_logger.dart';
import 'package:chemist_voice/core/db/app_database.dart';
import 'package:chemist_voice/core/db/seed.dart';
import 'package:chemist_voice/features/inventory/data/inventory_service.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('sell 7 tablets from a 10-tablet strip with 2 batches', (tester) async {
    final dir = await getTemporaryDirectory();
    final file = File('${dir.path}/it_${DateTime.now().microsecondsSinceEpoch}.sqlite');
    final db = AppDatabase(NativeDatabase(file));
    addTearDown(() async {
      await db.close();
      if (file.existsSync()) file.deleteSync();
    });
    final seeder = Seeder(db);
    await seeder.ensureUsers();
    final inv = InventoryService(db, ActorContext(userId: 1, deviceId: await seeder.ensureDeviceId()));

    final p = await db.into(db.products).insert(
        ProductsCompanion.insert(name: 'Crocin', nameNorm: 'crocin', form: 'tablet'));
    Future<int> stockIn(String no, DateTime exp, int qty) async => (await inv.recordPurchase(PurchaseDraft(
          uuid: const Uuid().v4(), totalPaise: 0, source: StockSource.manual,
          lines: [
            PurchaseLineDraft(productId: p, batchNo: no, expiry: exp, qtyBase: qty,
                ratePaise: 1000, mrpPaise: 1500, pricePackUnits: 10, amountPaise: 0),
          ],
        ))).stock.changes.single.batchId;

    final future = DateTime.now().add(const Duration(days: 400));
    final early = await stockIn('E1', future, 10);
    final late_ = await stockIn('L1', future.add(const Duration(days: 200)), 20);

    await inv.sell(opId: const Uuid().v4(), productId: p, qtyBase: 7, source: StockSource.manual);

    expect(await inv.batchStock(early), 3);
    expect(await inv.batchStock(late_), 20);
    expect((await inv.audit.verify()).ok, isTrue);
  });
}
