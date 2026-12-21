import 'package:drift/drift.dart';

import '../../../core/dates.dart';
import '../../../core/db/app_database.dart';
import '../../inventory/data/product_repository.dart';

/// Days ahead that count as "expiring soon".
const kExpiryWindowDays = 90;

class LowStockAlert {
  const LowStockAlert({
    required this.productId,
    required this.name,
    required this.stock,
    required this.threshold,
    required this.stockLabel,
    required this.thresholdLabel,
  });
  final int productId;
  final String name;
  final int stock;
  final int threshold;
  final String stockLabel;
  final String thresholdLabel;
  bool get isOut => stock <= 0;
}

class ExpiryAlert {
  const ExpiryAlert({
    required this.productId,
    required this.batchId,
    required this.name,
    required this.batchNo,
    required this.expiry,
    required this.qty,
    required this.qtyLabel,
    required this.mrpValuePaise,
    required this.expired,
  });
  final int productId;
  final int batchId;
  final String name;
  final String batchNo;
  final DateTime expiry;
  final int qty;
  final String qtyLabel;

  /// MRP value of the remaining quantity (what is at risk).
  final int mrpValuePaise;
  final bool expired;
}

class AlertCounts {
  const AlertCounts({required this.lowStock, required this.expiring, required this.expired});
  final int lowStock;
  final int expiring;
  final int expired;
  int get total => lowStock + expiring + expired;
  bool get isEmpty => total == 0;
}

/// Low stock (per-product threshold; also sold-before items that ran out)
/// and batches expiring within [kExpiryWindowDays]. Read-only.
class AlertsRepository {
  AlertsRepository(this.db, this.products, {DateTime Function()? clock}) : _clock = clock ?? DateTime.now;
  final AppDatabase db;
  final ProductRepository products;
  final DateTime Function() _clock;

  static const _stockSql = 'SELECT p.id, p.name, p.strength, p.low_stock_threshold AS th, p.sale_count, '
      'COALESCE((SELECT SUM(m.qty_delta) FROM stock_movements m WHERE m.product_id = p.id), 0) AS stock '
      'FROM products p WHERE p.is_active = 1';
  static const _lowWhere = '(th > 0 AND stock <= th) OR (stock <= 0 AND sale_count > 0)';

  static const _batchSql = 'SELECT b.id, b.product_id, b.batch_no, b.expiry, b.mrp_paise, b.price_pack_units, '
      'p.name, p.strength, '
      'COALESCE((SELECT SUM(m.qty_delta) FROM stock_movements m WHERE m.batch_id = b.id), 0) AS qty '
      'FROM batches b JOIN products p ON p.id = b.product_id WHERE b.expiry IS NOT NULL AND b.expiry <= ?';

  DateTime get _today => dateOnly(_clock());

  Future<List<LowStockAlert>> lowStock({int offset = 0, int limit = 50}) async {
    final rows = await db.customSelect(
      'SELECT * FROM ($_stockSql) WHERE $_lowWhere ORDER BY stock > 0, sale_count DESC, name LIMIT ? OFFSET ?',
      variables: [Variable.withInt(limit), Variable.withInt(offset)],
      readsFrom: {db.products, db.stockMovements},
    ).get();
    final packs = await products.packUnitsFor(rows.map((r) => r.read<int>('id')));
    return [
      for (final r in rows)
        LowStockAlert(
          productId: r.read<int>('id'),
          name: _name(r),
          stock: r.read<int>('stock'),
          threshold: r.read<int>('th'),
          stockLabel: r.read<int>('stock') <= 0 ? 'Out of stock' : '${packs[r.read<int>('id')]!.format(r.read<int>('stock'))} left',
          thresholdLabel: r.read<int>('th') > 0 ? 'Alert at ${packs[r.read<int>('id')]!.format(r.read<int>('th'))}' : '',
        ),
    ];
  }

  /// Batches with stock expiring within [days] (expired ones first).
  Future<List<ExpiryAlert>> expiring({int days = kExpiryWindowDays, int offset = 0, int limit = 50}) async {
    final rows = await db.customSelect(
      'SELECT * FROM ($_batchSql) WHERE qty > 0 ORDER BY expiry, name LIMIT ? OFFSET ?',
      variables: [Variable.withDateTime(_today.add(Duration(days: days))), Variable.withInt(limit), Variable.withInt(offset)],
      readsFrom: {db.batches, db.products, db.stockMovements},
    ).get();
    final packs = await products.packUnitsFor(rows.map((r) => r.read<int>('product_id')));
    return [
      for (final r in rows)
        ExpiryAlert(
          productId: r.read<int>('product_id'),
          batchId: r.read<int>('id'),
          name: _name(r),
          batchNo: r.read<String>('batch_no'),
          expiry: r.read<DateTime>('expiry'),
          qty: r.read<int>('qty'),
          qtyLabel: packs[r.read<int>('product_id')]!.format(r.read<int>('qty')),
          mrpValuePaise: _value(r.read<int>('qty'), r.read<int>('mrp_paise'), r.read<int>('price_pack_units')),
          expired: r.read<DateTime>('expiry').isBefore(_today),
        ),
    ];
  }

  Future<AlertCounts> counts({int days = kExpiryWindowDays}) async {
    final low = await db.customSelect(
      'SELECT COUNT(*) AS n FROM ($_stockSql) WHERE $_lowWhere',
      readsFrom: {db.products, db.stockMovements},
    ).getSingle();
    final exp = await db.customSelect(
      'SELECT COALESCE(SUM(expiry < ?), 0) AS expired, COALESCE(SUM(expiry >= ?), 0) AS soon '
      'FROM ($_batchSql) WHERE qty > 0',
      variables: [
        Variable.withDateTime(_today),
        Variable.withDateTime(_today),
        Variable.withDateTime(_today.add(Duration(days: days))),
      ],
      readsFrom: {db.batches, db.products, db.stockMovements},
    ).getSingle();
    return AlertCounts(
      lowStock: low.read<int>('n'),
      expiring: exp.read<int>('soon'),
      expired: exp.read<int>('expired'),
    );
  }

  static String _name(QueryRow r) =>
      [r.read<String>('name'), r.read<String>('strength')].where((s) => s.isNotEmpty).join(' ');

  static int _value(int qty, int pricePaise, int perUnits) => perUnits <= 0 ? 0 : (qty * pricePaise / perUnits).round();
}
