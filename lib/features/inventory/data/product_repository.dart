import 'package:drift/drift.dart';

import '../../../core/audit/audit_logger.dart';
import '../../../core/db/app_database.dart';
import '../../../core/text_normalizer.dart';
import '../domain/pack_units.dart';
import '../domain/product_search.dart';
import '../domain/stock_models.dart';

enum ProductFilter { all, lowStock, outOfStock, needsVerification }

class ProductListItem {
  const ProductListItem({
    required this.product,
    required this.pack,
    required this.stock,
    this.nearestExpiry,
    this.needsVerification = false,
  });

  final Product product;
  final PackUnits pack;
  final int stock;
  final DateTime? nearestExpiry;
  final bool needsVerification;

  String get displayName => productDisplayName(product);
  String get stockLabel => pack.format(stock);
  bool get isLow => product.lowStockThreshold > 0 && stock <= product.lowStockThreshold;
}

class ProductDetail {
  const ProductDetail({required this.product, required this.pack, required this.batches});
  final Product product;
  final PackUnits pack;

  /// All batches with their current stock, earliest expiry first.
  final List<BatchStock> batches;

  int get stock => batches.fold(0, (s, b) => s + b.qty);
  String get displayName => productDisplayName(product);
}

class MovementView {
  const MovementView(this.movement, this.batchNo, this.userName);
  final StockMovement movement;
  final String batchNo;
  final String userName;
}

/// Input of the add/edit product form.
class ProductForm {
  const ProductForm({
    this.id,
    required this.name,
    this.strength = '',
    required this.form,
    this.composition = '',
    this.manufacturer = '',
    this.hsn = '3004',
    this.gstBp = 500,
    this.barcode,
    this.rack = '',
    this.lowStockThreshold = 0,
    required this.pack,
  });

  final int? id;
  final String name;
  final String strength;
  final String form;
  final String composition;
  final String manufacturer;
  final String hsn;
  final int gstBp;
  final String? barcode;
  final String rack;

  /// In base units.
  final int lowStockThreshold;
  final PackUnits pack;
}

String productDisplayName(Product p) => [p.name, p.strength].where((s) => s.isNotEmpty).join(' ');

PackUnits packFromRows(List<PackLevelRow> rows) {
  if (rows.isEmpty) return PackUnits([const PackLevel('unit', 1)]);
  return PackUnits([for (final r in rows) PackLevel(r.name, r.unitsPer, isDefaultSale: r.isDefaultSale)]);
}

class ProductRepository {
  ProductRepository(this.db, this.actor, {DateTime Function()? clock})
      : audit = AuditLogger(db, clock: clock);

  final AppDatabase db;
  final ActorContext actor;
  final AuditLogger audit;

  static const _listSql = '''
SELECT * FROM (
  SELECT p.*,
    COALESCE((SELECT SUM(m.qty_delta) FROM stock_movements m WHERE m.product_id = p.id), 0) AS stock,
    (SELECT MIN(b.expiry) FROM batches b WHERE b.product_id = p.id AND b.expiry IS NOT NULL
       AND (SELECT COALESCE(SUM(m2.qty_delta), 0) FROM stock_movements m2 WHERE m2.batch_id = b.id) > 0
    ) AS nearest_expiry,
    EXISTS (SELECT 1 FROM batches b WHERE b.product_id = p.id AND b.needs_verification = 1) AS needs_verify
  FROM products p WHERE p.is_active = 1
) ''';

  static String _filterSql(ProductFilter f) => switch (f) {
        ProductFilter.all => '',
        ProductFilter.lowStock => 'WHERE low_stock_threshold > 0 AND stock <= low_stock_threshold ',
        ProductFilter.outOfStock => 'WHERE stock <= 0 ',
        ProductFilter.needsVerification => 'WHERE needs_verify = 1 ',
      };

  Future<List<ProductListItem>> page({
    int offset = 0,
    int limit = 40,
    ProductFilter filter = ProductFilter.all,
  }) async {
    final rows = await db.customSelect(
      '$_listSql${_filterSql(filter)}ORDER BY name_norm LIMIT ? OFFSET ?',
      variables: [Variable.withInt(limit), Variable.withInt(offset)],
      readsFrom: {db.products, db.batches, db.stockMovements},
    ).get();
    return _toItems(rows);
  }

  /// Products by id, in the given order (used for search results).
  Future<List<ProductListItem>> byIds(List<int> ids) async {
    if (ids.isEmpty) return const [];
    final rows = await db.customSelect(
      '${_listSql}WHERE id IN (${List.filled(ids.length, '?').join(',')})',
      variables: [for (final id in ids) Variable.withInt(id)],
      readsFrom: {db.products, db.batches, db.stockMovements},
    ).get();
    final items = {for (final i in await _toItems(rows)) i.product.id: i};
    return [for (final id in ids) if (items[id] != null) items[id]!];
  }

  Future<List<ProductListItem>> _toItems(List<QueryRow> rows) async {
    final packs = await packUnitsFor(rows.map((r) => r.read<int>('id')));
    return [
      for (final r in rows)
        ProductListItem(
          product: db.products.map(r.data),
          pack: packs[r.read<int>('id')] ?? packFromRows(const []),
          stock: r.read<int>('stock'),
          nearestExpiry: r.readNullable<DateTime>('nearest_expiry'),
          needsVerification: r.read<int>('needs_verify') == 1,
        ),
    ];
  }

  Future<Map<int, PackUnits>> packUnitsFor(Iterable<int> productIds) async {
    final ids = productIds.toSet().toList();
    if (ids.isEmpty) return const {};
    final rows = await (db.select(db.packLevels)..where((l) => l.productId.isIn(ids))).get();
    final grouped = <int, List<PackLevelRow>>{};
    for (final r in rows) {
      grouped.putIfAbsent(r.productId, () => []).add(r);
    }
    return {for (final id in ids) id: packFromRows(grouped[id] ?? const [])};
  }

  Future<PackUnits> packUnits(int productId) async => (await packUnitsFor([productId]))[productId]!;

  Future<Product?> product(int id) =>
      (db.select(db.products)..where((p) => p.id.equals(id))).getSingleOrNull();

  Future<ProductDetail?> detail(int id) async {
    final p = await product(id);
    if (p == null) return null;
    final rows = await db.customSelect(
      'SELECT b.*, COALESCE((SELECT SUM(m.qty_delta) FROM stock_movements m '
      'WHERE m.batch_id = b.id), 0) AS qty FROM batches b WHERE b.product_id = ? '
      'ORDER BY b.expiry IS NULL, b.expiry, b.id',
      variables: [Variable.withInt(id)],
      readsFrom: {db.batches, db.stockMovements},
    ).get();
    return ProductDetail(
      product: p,
      pack: await packUnits(id),
      batches: [for (final r in rows) BatchStock(db.batches.map(r.data), r.read<int>('qty'))],
    );
  }

  /// Re-emits whenever the product, its batches or its stock change.
  Stream<ProductDetail?> watchDetail(int id) => db
      .customSelect(
        'SELECT (SELECT COUNT(*) FROM stock_movements WHERE product_id = ?1) AS m, '
        '(SELECT updated_at FROM products WHERE id = ?1) AS u',
        variables: [Variable.withInt(id)],
        readsFrom: {db.products, db.batches, db.stockMovements, db.packLevels},
      )
      .watch()
      .asyncMap((_) => detail(id));

  Future<List<MovementView>> recentMovements(int productId, {int limit = 30}) async {
    final rows = await db.customSelect(
      'SELECT m.*, b.batch_no AS b_no, COALESCE(u.name, \'\') AS u_name FROM stock_movements m '
      'JOIN batches b ON b.id = m.batch_id LEFT JOIN users u ON u.id = m.user_id '
      'WHERE m.product_id = ? ORDER BY m.id DESC LIMIT ?',
      variables: [Variable.withInt(productId), Variable.withInt(limit)],
      readsFrom: {db.stockMovements, db.batches, db.users},
    ).get();
    return [
      for (final r in rows)
        MovementView(db.stockMovements.map(r.data), r.read<String>('b_no'), r.read<String>('u_name')),
    ];
  }

  Future<bool> hasMovements(int productId) async {
    final r = await (db.select(db.stockMovements)
          ..where((m) => m.productId.equals(productId))
          ..limit(1))
        .getSingleOrNull();
    return r != null;
  }

  Future<Product?> byBarcode(String code) {
    final c = code.trim();
    return (db.select(db.products)
          ..where((p) => p.barcode.equals(c) & p.isActive.equals(true))
          ..limit(1))
        .getSingleOrNull();
  }

  Future<void> linkBarcode(int productId, String code) => db.transaction(() async {
        final c = code.trim();
        final other = await byBarcode(c);
        if (other != null && other.id != productId) {
          throw StockException('This barcode is already linked to ${productDisplayName(other)}');
        }
        final before = await product(productId);
        await (db.update(db.products)..where((p) => p.id.equals(productId)))
            .write(ProductsCompanion(barcode: Value(c), updatedAt: Value(DateTime.now())));
        await audit.append(actor, AuditEntryData(
          action: 'product.barcode',
          entity: 'product',
          entityId: '$productId',
          source: StockSource.barcode.name,
          before: {'barcode': before?.barcode},
          after: {'barcode': c},
        ));
      });

  /// Creates or updates a product and its pack levels. Returns the id.
  Future<int> save(ProductForm f) async {
    final name = f.name.trim();
    if (name.isEmpty) throw const StockException('Medicine name is required');
    if (f.gstBp < 0 || f.gstBp > 2800) throw const StockException('GST must be between 0% and 28%');
    if (f.lowStockThreshold < 0) throw const StockException('Low stock alert cannot be negative');
    final barcode = (f.barcode?.trim().isEmpty ?? true) ? null : f.barcode!.trim();
    return db.transaction(() async {
      if (barcode != null) {
        final other = await byBarcode(barcode);
        if (other != null && other.id != f.id) {
          throw StockException('This barcode is already linked to ${productDisplayName(other)}');
        }
      }
      final values = ProductsCompanion(
        name: Value(name),
        nameNorm: Value(productSearchKey(name, f.strength.trim())),
        strength: Value(f.strength.trim()),
        form: Value(f.form.trim().toLowerCase()),
        composition: Value(f.composition.trim()),
        compositionNorm: Value(normalizeText(f.composition)),
        manufacturer: Value(f.manufacturer.trim()),
        hsn: Value(f.hsn.trim()),
        gstBp: Value(f.gstBp),
        barcode: Value(barcode),
        rack: Value(f.rack.trim()),
        lowStockThreshold: Value(f.lowStockThreshold),
        updatedAt: Value(DateTime.now()),
      );
      int id;
      Map<String, Object?>? before;
      if (f.id == null) {
        id = await db.into(db.products).insert(values);
      } else {
        id = f.id!;
        final old = await product(id);
        if (old == null) throw const StockException('Medicine not found');
        final oldPack = await packUnits(id);
        if (oldPack.base.name != f.pack.base.name && await hasMovements(id)) {
          throw StockException(
              'The base unit cannot change from "${oldPack.base.name}" once stock exists, '
              'because stock is counted in ${pluralUnit(oldPack.base.name, 2)}.');
        }
        before = {...old.toJson(), 'pack': _packJson(oldPack)};
        await (db.update(db.products)..where((p) => p.id.equals(id))).write(values);
        await (db.delete(db.packLevels)..where((l) => l.productId.equals(id))).go();
      }
      for (final l in f.pack.levels) {
        await db.into(db.packLevels).insert(PackLevelsCompanion.insert(
              productId: id,
              name: l.name,
              unitsPer: l.unitsPer,
              isDefaultSale: Value(l.isDefaultSale),
            ));
      }
      final after = await product(id);
      await audit.append(actor, AuditEntryData(
        action: f.id == null ? 'product.create' : 'product.update',
        entity: 'product',
        entityId: '$id',
        source: StockSource.manual.name,
        before: before,
        after: {...after!.toJson(), 'pack': _packJson(f.pack)},
      ));
      return id;
    });
  }

  static List<Object> _packJson(PackUnits p) => [
        for (final l in p.levels) {'name': l.name, 'unitsPer': l.unitsPer, 'default': l.isDefaultSale},
      ];

  Future<ProductSearchIndex> loadSearchIndex() async {
    final rows = await db.customSelect(
      'SELECT id, name, strength, form, composition, barcode, sale_count FROM products WHERE is_active = 1',
      readsFrom: {db.products},
    ).get();
    return ProductSearchIndex([
      for (final r in rows)
        ProductSearchEntry(
          id: r.read<int>('id'),
          name: r.read<String>('name'),
          strength: r.read<String>('strength'),
          form: r.read<String>('form'),
          composition: r.read<String>('composition'),
          barcode: r.readNullable<String>('barcode'),
          saleCount: r.read<int>('sale_count'),
        ),
    ]);
  }
}
