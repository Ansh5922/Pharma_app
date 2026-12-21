import 'package:drift/drift.dart';

import '../../../core/dates.dart';
import '../../../core/db/app_database.dart';
import '../../inventory/data/product_repository.dart';

enum ReportPeriod { today, week, month }

extension ReportPeriodLabel on ReportPeriod {
  String get label => switch (this) {
        ReportPeriod.today => 'Today',
        ReportPeriod.week => 'This week',
        ReportPeriod.month => 'This month',
      };
}

/// [start, end) of a period containing [now]. Weeks start on Monday.
(DateTime, DateTime) periodRange(ReportPeriod p, DateTime now) {
  final today = dateOnly(now);
  return switch (p) {
    ReportPeriod.today => (today, today.add(const Duration(days: 1))),
    ReportPeriod.week => (today.subtract(Duration(days: today.weekday - 1)), today.add(const Duration(days: 1))),
    ReportPeriod.month => (DateTime(now.year, now.month), today.add(const Duration(days: 1))),
  };
}

class SalesSummary {
  const SalesSummary({
    required this.bills,
    required this.totalPaise,
    required this.taxPaise,
    required this.discountPaise,
    required this.profitPaise,
    required this.profitBasePaise,
    required this.itemsWithoutCost,
    required this.byMode,
    required this.cancelled,
    required this.quickSales,
  });

  final int bills;

  /// What customers paid (incl. GST).
  final int totalPaise;
  final int taxPaise;
  final int discountPaise;

  /// Taxable value minus purchase cost, over items whose cost is known.
  final int profitPaise;

  /// Taxable value the profit was computed on (for the margin %).
  final int profitBasePaise;

  /// Sold batch-lines whose purchase rate is unknown (left out of profit).
  final int itemsWithoutCost;
  final Map<PaymentMode, int> byMode;
  final int cancelled;

  /// Stock removed with "Quick sale" (no bill, no money recorded).
  final int quickSales;

  int get marginBp => profitBasePaise == 0 ? 0 : (profitPaise * 10000 / profitBasePaise).round();
}

class TopItem {
  const TopItem(this.productId, this.name, this.qtyBase, this.qtyLabel, this.amountPaise, this.profitPaise);
  final int productId;
  final String name;
  final int qtyBase;
  final String qtyLabel;
  final int amountPaise;
  final int? profitPaise;
}

class StockValue {
  const StockValue({
    required this.products,
    required this.batches,
    required this.costPaise,
    required this.mrpPaise,
    required this.expiredMrpPaise,
    required this.batchesWithoutCost,
  });
  final int products;
  final int batches;

  /// At purchase rate (what the shop paid).
  final int costPaise;

  /// At MRP (what it could sell for).
  final int mrpPaise;
  final int expiredMrpPaise;
  final int batchesWithoutCost;
}

/// Read-only business reports. Cancelled bills are excluded everywhere.
class ReportsRepository {
  ReportsRepository(this.db, this.products, {DateTime Function()? clock}) : _clock = clock ?? DateTime.now;
  final AppDatabase db;
  final ProductRepository products;
  final DateTime Function() _clock;

  (DateTime, DateTime) range(ReportPeriod p) => periodRange(p, _clock());

  Future<SalesSummary> summary(DateTime from, DateTime to) async {
    final vars = [Variable.withDateTime(from), Variable.withDateTime(to)];
    final s = await db.customSelect(
      "SELECT COUNT(*) AS n, COALESCE(SUM(total_paise), 0) AS total, COALESCE(SUM(tax_paise), 0) AS tax, "
      "COALESCE(SUM(line_discount_paise + bill_discount_paise), 0) AS disc "
      "FROM sales WHERE status = 'completed' AND created_at >= ? AND created_at < ?",
      variables: vars,
      readsFrom: {db.sales},
    ).getSingle();
    final modes = await db.customSelect(
      "SELECT payment_mode AS m, COALESCE(SUM(total_paise), 0) AS t FROM sales "
      "WHERE status = 'completed' AND created_at >= ? AND created_at < ? GROUP BY payment_mode",
      variables: vars,
      readsFrom: {db.sales},
    ).get();
    final p = await db.customSelect(
      'SELECT COALESCE(SUM(CASE WHEN i.cost_paise > 0 THEN i.taxable_paise - i.cost_paise END), 0) AS profit, '
      'COALESCE(SUM(CASE WHEN i.cost_paise > 0 THEN i.taxable_paise END), 0) AS base, '
      'COALESCE(SUM(i.cost_paise <= 0), 0) AS nocost '
      "FROM sale_items i JOIN sales s ON s.id = i.sale_id "
      "WHERE s.status = 'completed' AND s.created_at >= ? AND s.created_at < ?",
      variables: vars,
      readsFrom: {db.sales, db.saleItems},
    ).getSingle();
    final c = await db.customSelect(
      "SELECT COUNT(*) AS n FROM sales WHERE status = 'cancelled' AND created_at >= ? AND created_at < ?",
      variables: vars,
      readsFrom: {db.sales},
    ).getSingle();
    final q = await db.customSelect(
      "SELECT COUNT(DISTINCT op_id) AS n FROM stock_movements WHERE type = 'quickSale' AND created_at >= ? AND created_at < ?",
      variables: vars,
      readsFrom: {db.stockMovements},
    ).getSingle();
    return SalesSummary(
      bills: s.read<int>('n'),
      totalPaise: s.read<int>('total'),
      taxPaise: s.read<int>('tax'),
      discountPaise: s.read<int>('disc'),
      profitPaise: p.read<int>('profit'),
      profitBasePaise: p.read<int>('base'),
      itemsWithoutCost: p.read<int>('nocost'),
      byMode: {
        for (final r in modes)
          if (PaymentMode.values.asNameMap().containsKey(r.read<String>('m')))
            PaymentMode.values.byName(r.read<String>('m')): r.read<int>('t'),
      },
      cancelled: c.read<int>('n'),
      quickSales: q.read<int>('n'),
    );
  }

  Future<List<TopItem>> topItems(DateTime from, DateTime to, {int limit = 10}) async {
    final rows = await db.customSelect(
      'SELECT i.product_id AS pid, p.name, p.strength, SUM(i.qty_base) AS qty, SUM(i.amount_paise) AS amount, '
      'SUM(CASE WHEN i.cost_paise > 0 THEN i.taxable_paise - i.cost_paise END) AS profit, '
      'SUM(i.cost_paise <= 0) AS nocost '
      'FROM sale_items i JOIN sales s ON s.id = i.sale_id JOIN products p ON p.id = i.product_id '
      "WHERE s.status = 'completed' AND s.created_at >= ? AND s.created_at < ? "
      'GROUP BY i.product_id ORDER BY amount DESC LIMIT ?',
      variables: [Variable.withDateTime(from), Variable.withDateTime(to), Variable.withInt(limit)],
      readsFrom: {db.sales, db.saleItems, db.products},
    ).get();
    final packs = await products.packUnitsFor(rows.map((r) => r.read<int>('pid')));
    return [
      for (final r in rows)
        TopItem(
          r.read<int>('pid'),
          [r.read<String>('name'), r.read<String>('strength')].where((s) => s.isNotEmpty).join(' '),
          r.read<int>('qty'),
          packs[r.read<int>('pid')]!.format(r.read<int>('qty')),
          r.read<int>('amount'),
          r.read<int>('nocost') > 0 ? null : r.read<int?>('profit'),
        ),
    ];
  }

  Future<StockValue> stockValue() async {
    final r = await db.customSelect(
      'SELECT COUNT(DISTINCT product_id) AS products, COUNT(*) AS batches, '
      'COALESCE(SUM(CAST(qty AS REAL) * purchase_rate_paise / ppu), 0.0) AS cost, '
      'COALESCE(SUM(CAST(qty AS REAL) * mrp_paise / ppu), 0.0) AS mrp, '
      'COALESCE(SUM(CASE WHEN expiry IS NOT NULL AND expiry < ? THEN CAST(qty AS REAL) * mrp_paise / ppu END), 0.0) AS expired, '
      'COALESCE(SUM(purchase_rate_paise <= 0), 0) AS nocost '
      'FROM (SELECT b.product_id, b.expiry, b.mrp_paise, b.purchase_rate_paise, MAX(b.price_pack_units, 1) AS ppu, '
      'COALESCE((SELECT SUM(m.qty_delta) FROM stock_movements m WHERE m.batch_id = b.id), 0) AS qty '
      'FROM batches b) WHERE qty > 0',
      variables: [Variable.withDateTime(dateOnly(_clock()))],
      readsFrom: {db.batches, db.stockMovements},
    ).getSingle();
    return StockValue(
      products: r.read<int>('products'),
      batches: r.read<int>('batches'),
      costPaise: r.read<double>('cost').round(),
      mrpPaise: r.read<double>('mrp').round(),
      expiredMrpPaise: r.read<double>('expired').round(),
      batchesWithoutCost: r.read<int>('nocost'),
    );
  }
}
