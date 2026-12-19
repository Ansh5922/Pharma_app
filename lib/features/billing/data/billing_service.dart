import 'package:drift/drift.dart';

import '../../../core/audit/audit_logger.dart';
import '../../../core/dates.dart';
import '../../../core/db/app_database.dart';
import '../../inventory/data/inventory_service.dart';
import '../../inventory/data/product_repository.dart';
import '../../inventory/domain/pack_units.dart';
import '../../settings/data/settings_repository.dart';
import '../domain/bill_calculator.dart';
import '../domain/bill_models.dart';

class SaleResult {
  const SaleResult({
    required this.saleId,
    required this.invoiceNo,
    required this.totalPaise,
    this.replayed = false,
  });
  final int saleId;
  final String invoiceNo;
  final int totalPaise;
  final bool replayed;
}

class SaleItemView {
  const SaleItemView({required this.item, required this.product, required this.batch, required this.pack});
  final SaleItem item;
  final Product product;
  final StockBatch batch;
  final PackUnits pack;

  String get productName => productDisplayName(product);
  String get qtyLabel => describeQty(item.qtyBase, item.unitName, item.unitsPer, pack);
}

class SaleDetail {
  const SaleDetail({required this.sale, required this.customer, required this.items, required this.userName});
  final Sale sale;
  final Customer? customer;
  final List<SaleItemView> items;
  final String userName;

  bool get isCancelled => sale.status == SaleStatus.cancelled;
  int get discountPaise => sale.lineDiscountPaise + sale.billDiscountPaise;
  int get taxablePaise => items.fold(0, (s, i) => s + i.item.taxablePaise);
  Map<int, (int, int)> get taxByRate {
    final m = <int, (int, int)>{};
    for (final i in items) {
      final p = m[i.item.gstBp] ?? (0, 0);
      m[i.item.gstBp] = (p.$1 + i.item.taxablePaise, p.$2 + i.item.taxPaise);
    }
    return m;
  }
}

class SaleListItem {
  const SaleListItem(this.sale, this.customerName, this.lineCount);
  final Sale sale;
  final String? customerName;
  final int lineCount;
}

/// Saves bills. Stock is written only through [InventoryService].
class BillingService {
  BillingService(this.db, this.inv, {DateTime Function()? clock})
      : _clock = clock ?? DateTime.now,
        audit = AuditLogger(db, clock: clock);

  final AppDatabase db;
  final InventoryService inv;
  final AuditLogger audit;
  final DateTime Function() _clock;

  DateTime get today => _clock();

  Future<Map<int, ProductPricingInfo>> loadPricingInfo(Iterable<int> productIds) async {
    final ids = productIds.toSet().toList();
    if (ids.isEmpty) return const {};
    final products = await (db.select(db.products)..where((p) => p.id.isIn(ids))).get();
    final levels = await (db.select(db.packLevels)..where((l) => l.productId.isIn(ids))).get();
    final out = <int, ProductPricingInfo>{};
    for (final p in products) {
      out[p.id] = ProductPricingInfo(
        product: p,
        pack: packFromRows(levels.where((l) => l.productId == p.id).toList()),
        batches: await inv.batchStocks(p.id),
      );
    }
    return out;
  }

  Future<PricedBill> price(BillInput input) async =>
      priceBill(input, await loadPricingInfo(input.lines.map((l) => l.productId)), _clock());

  /// Saves a bill atomically and idempotently (on [BillInput.uuid]).
  /// [expectedTotalPaise] is the total the customer was shown; if stock or
  /// prices changed in between, [BillChangedException] is thrown instead.
  Future<SaleResult> recordSale(
    BillInput input, {
    int? expectedTotalPaise,
    StockSource source = StockSource.manual,
    Evidence? evidence,
  }) async {
    if (input.lines.isEmpty) throw const StockException('Add at least one medicine to the bill');
    if (input.paymentMode == PaymentMode.credit && input.customerId == null) {
      throw const StockException('Choose a customer for a credit (udhar) bill');
    }
    return db.transaction(() async {
      final existing =
          await (db.select(db.sales)..where((s) => s.uuid.equals(input.uuid))).getSingleOrNull();
      if (existing != null) {
        return SaleResult(
            saleId: existing.id, invoiceNo: existing.invoiceNo, totalPaise: existing.totalPaise, replayed: true);
      }
      final now = _clock();
      final priced = priceBill(input, await loadPricingInfo(input.lines.map((l) => l.productId)), now);
      if (!priced.isValid) {
        throw StockException(priced.errors.isEmpty ? 'The bill is empty' : priced.errors.first);
      }
      if (expectedTotalPaise != null && expectedTotalPaise != priced.totalPaise) {
        throw const BillChangedException();
      }
      final invoiceNo = await _nextInvoiceNo(now);
      final saleId = await db.into(db.sales).insert(SalesCompanion.insert(
            uuid: input.uuid,
            invoiceNo: invoiceNo,
            customerId: Value(input.customerId),
            isGst: input.isGst,
            paymentMode: input.paymentMode,
            grossPaise: priced.grossPaise,
            lineDiscountPaise: Value(priced.lineDiscountPaise),
            billDiscountPaise: Value(priced.billDiscountPaise),
            taxPaise: Value(priced.taxPaise),
            roundOffPaise: Value(priced.roundOffPaise),
            totalPaise: priced.totalPaise,
            source: source,
            userId: inv.actor.userId,
            createdAt: now,
          ));
      final allocations = <int, Map<int, int>>{};
      for (final it in priced.items) {
        await db.into(db.saleItems).insert(SaleItemsCompanion.insert(
              saleId: saleId,
              lineNo: it.lineNo,
              productId: it.productId,
              batchId: it.batch.id,
              qtyBase: it.qtyBase,
              unitName: it.unitName,
              unitsPer: it.unitsPer,
              mrpPaise: it.batch.mrpPaise,
              pricePackUnits: it.batch.pricePackUnits,
              costPaise: Value(it.costPaise),
              discountPaise: Value(it.discountPaise),
              gstBp: Value(it.gstBp),
              taxablePaise: it.taxablePaise,
              taxPaise: it.taxPaise,
              amountPaise: it.amountPaise,
            ));
        final byBatch = allocations.putIfAbsent(it.productId, () => {});
        byBatch[it.batch.id] = (byBatch[it.batch.id] ?? 0) + it.qtyBase;
      }
      await inv.commitSaleStock(
        opId: input.uuid,
        saleId: saleId,
        allocationsByProduct: {
          for (final e in allocations.entries)
            e.key: [for (final b in e.value.entries) Allocation(b.key, b.value)],
        },
        source: source,
      );
      if (input.paymentMode == PaymentMode.credit) {
        await db.into(db.khataEntries).insert(KhataEntriesCompanion.insert(
              uuid: 'sale-${input.uuid}',
              customerId: input.customerId!,
              kind: KhataKind.creditSale,
              amountPaise: priced.totalPaise,
              saleId: Value(saleId),
              note: Value('Bill $invoiceNo'),
              userId: inv.actor.userId,
              createdAt: now,
            ));
      }
      await audit.append(inv.actor, AuditEntryData(
        action: 'sale.create',
        entity: 'sale',
        entityId: '$saleId',
        source: source.name,
        after: {
          'opId': input.uuid,
          'invoiceNo': invoiceNo,
          'totalPaise': priced.totalPaise,
          'payment': input.paymentMode.name,
          'customerId': input.customerId,
          'isGst': input.isGst,
          'items': [
            for (final it in priced.items)
              {'product': it.productId, 'batch': it.batch.id, 'qty': it.qtyBase, 'amount': it.amountPaise},
          ],
        },
        evidence: evidence,
      ));
      return SaleResult(saleId: saleId, invoiceNo: invoiceNo, totalPaise: priced.totalPaise);
    });
  }

  /// PREFIX/FY/00001, consecutive within an Indian financial year, never reused.
  Future<String> _nextInvoiceNo(DateTime now) async {
    final fy = financialYearCode(now);
    final key = 'invoice_seq_$fy';
    final seq = int.parse(await db.getSetting(key) ?? '0') + 1;
    await db.putSetting(key, '$seq');
    final prefix = (await SettingsRepository(db).shopProfile()).invoicePrefix;
    return '$prefix/$fy/${seq.toString().padLeft(5, '0')}';
  }

  /// Cancels a bill: stock comes back via reversing movements, the bill is
  /// marked cancelled and any udhar is reversed. Nothing is deleted.
  Future<void> cancelSale(int saleId, {String undoOpId = ''}) async {
    final sale = await (db.select(db.sales)..where((s) => s.id.equals(saleId))).getSingleOrNull();
    if (sale == null) throw const StockException('Bill not found');
    if (sale.status == SaleStatus.cancelled) throw const StockException('This bill is already cancelled');
    await inv.undo(opId: undoOpId.isEmpty ? 'cancel-${sale.uuid}' : undoOpId, targetOpId: sale.uuid);
  }

  Future<SaleDetail?> saleDetail(int saleId) async {
    final sale = await (db.select(db.sales)..where((s) => s.id.equals(saleId))).getSingleOrNull();
    if (sale == null) return null;
    final customer = sale.customerId == null
        ? null
        : await (db.select(db.customers)..where((c) => c.id.equals(sale.customerId!))).getSingleOrNull();
    final items = await (db.select(db.saleItems)
          ..where((i) => i.saleId.equals(saleId))
          ..orderBy([(i) => OrderingTerm.asc(i.lineNo), (i) => OrderingTerm.asc(i.id)]))
        .get();
    final pids = items.map((i) => i.productId).toSet().toList();
    final bids = items.map((i) => i.batchId).toSet().toList();
    final products = {
      for (final p in await (db.select(db.products)..where((p) => p.id.isIn(pids))).get()) p.id: p,
    };
    final batches = {
      for (final b in await (db.select(db.batches)..where((b) => b.id.isIn(bids))).get()) b.id: b,
    };
    final levels = await (db.select(db.packLevels)..where((l) => l.productId.isIn(pids))).get();
    final user = await (db.select(db.users)..where((u) => u.id.equals(sale.userId))).getSingleOrNull();
    return SaleDetail(
      sale: sale,
      customer: customer,
      userName: user?.name ?? '',
      items: [
        for (final i in items)
          SaleItemView(
            item: i,
            product: products[i.productId]!,
            batch: batches[i.batchId]!,
            pack: packFromRows(levels.where((l) => l.productId == i.productId).toList()),
          ),
      ],
    );
  }

  Future<Sale?> saleByUuid(String uuid) =>
      (db.select(db.sales)..where((s) => s.uuid.equals(uuid))).getSingleOrNull();

  /// (number of bills, total paise) for today's completed bills.
  Future<(int, int)> todaySummary() async {
    final now = _clock();
    final start = DateTime(now.year, now.month, now.day);
    final r = await db.customSelect(
      'SELECT COUNT(*) AS n, COALESCE(SUM(total_paise), 0) AS t FROM sales '
      "WHERE status = 'completed' AND created_at >= ? AND created_at < ?",
      variables: [Variable.withDateTime(start), Variable.withDateTime(start.add(const Duration(days: 1)))],
      readsFrom: {db.sales},
    ).getSingle();
    return (r.read<int>('n'), r.read<int>('t'));
  }

  Future<List<SaleListItem>> salesPage({int offset = 0, int limit = 40, String query = ''}) async {
    final q = query.trim().toLowerCase();
    final rows = await db.customSelect(
      'SELECT s.*, c.name AS c_name, '
      '(SELECT COUNT(DISTINCT i.line_no) FROM sale_items i WHERE i.sale_id = s.id) AS line_count '
      'FROM sales s LEFT JOIN customers c ON c.id = s.customer_id '
      "WHERE (?1 = '' OR LOWER(s.invoice_no) LIKE '%' || ?1 || '%' "
      "OR c.name_norm LIKE ?1 || '%' OR c.name_norm LIKE '% ' || ?1 || '%' OR c.phone LIKE '%' || ?1 || '%') "
      'ORDER BY s.id DESC LIMIT ?2 OFFSET ?3',
      variables: [Variable.withString(q), Variable.withInt(limit), Variable.withInt(offset)],
      readsFrom: {db.sales, db.customers, db.saleItems},
    ).get();
    return [
      for (final r in rows)
        SaleListItem(db.sales.map(r.data), r.readNullable<String>('c_name'), r.read<int>('line_count')),
    ];
  }
}
