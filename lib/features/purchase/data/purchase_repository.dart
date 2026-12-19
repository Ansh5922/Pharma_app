import 'package:drift/drift.dart';

import '../../../core/db/app_database.dart';
import '../../inventory/data/product_repository.dart';

class PurchaseListItem {
  const PurchaseListItem(this.purchase, this.supplierName, this.itemCount);
  final Purchase purchase;
  final String? supplierName;
  final int itemCount;
}

class PurchaseItemView {
  const PurchaseItemView(this.item, this.product, this.batch);
  final PurchaseItem item;
  final Product product;
  final StockBatch batch;
  String get productName => productDisplayName(product);
}

class PurchaseDetail {
  const PurchaseDetail(this.purchase, this.supplier, this.items);
  final Purchase purchase;
  final Supplier? supplier;
  final List<PurchaseItemView> items;
}

/// Read side of purchases. Purchases are written by InventoryService.recordPurchase.
class PurchaseRepository {
  PurchaseRepository(this.db);
  final AppDatabase db;

  Future<List<PurchaseListItem>> page({int offset = 0, int limit = 40}) async {
    final rows = await db.customSelect(
      'SELECT p.*, s.name AS s_name, '
      '(SELECT COUNT(*) FROM purchase_items i WHERE i.purchase_id = p.id) AS n '
      'FROM purchases p LEFT JOIN suppliers s ON s.id = p.supplier_id '
      'ORDER BY p.id DESC LIMIT ? OFFSET ?',
      variables: [Variable.withInt(limit), Variable.withInt(offset)],
      readsFrom: {db.purchases, db.suppliers, db.purchaseItems},
    ).get();
    return [
      for (final r in rows)
        PurchaseListItem(db.purchases.map(r.data), r.readNullable<String>('s_name'), r.read<int>('n')),
    ];
  }

  Future<PurchaseDetail?> detail(int id) async {
    final p = await (db.select(db.purchases)..where((x) => x.id.equals(id))).getSingleOrNull();
    if (p == null) return null;
    final supplier = p.supplierId == null
        ? null
        : await (db.select(db.suppliers)..where((s) => s.id.equals(p.supplierId!))).getSingleOrNull();
    final query = db.select(db.purchaseItems).join([
      innerJoin(db.products, db.products.id.equalsExp(db.purchaseItems.productId)),
      innerJoin(db.batches, db.batches.id.equalsExp(db.purchaseItems.batchId)),
    ])
      ..where(db.purchaseItems.purchaseId.equals(id))
      ..orderBy([OrderingTerm.asc(db.purchaseItems.id)]);
    final rows = await query.get();
    return PurchaseDetail(p, supplier, [
      for (final r in rows)
        PurchaseItemView(r.readTable(db.purchaseItems), r.readTable(db.products), r.readTable(db.batches)),
    ]);
  }
}
