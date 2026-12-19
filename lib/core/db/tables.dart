import 'package:drift/drift.dart';

import 'enums.dart';

// Conventions (DATA RULES):
// * Stock quantities are INTEGER counts of base units (tablet, capsule, ml, piece).
// * Money is INTEGER paise. GST rates are INTEGER basis points (500 = 5%).
// * Prices on a batch refer to `pricePackUnits` base units (usually one strip),
//   so a per-tablet price is never stored as a fraction.

class Users extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get name => text()();
  TextColumn get role => textEnum<UserRole>()();
  TextColumn get pinHash => text()();
  BoolColumn get active => boolean().withDefault(const Constant(true))();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
}

@TableIndex(name: 'idx_products_name_norm', columns: {#nameNorm})
@TableIndex(name: 'idx_products_composition_norm', columns: {#compositionNorm})
@TableIndex(name: 'idx_products_barcode', columns: {#barcode})
class Products extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get name => text()();

  /// Lower-cased, punctuation-free copy of `name` + strength for prefix search.
  TextColumn get nameNorm => text()();
  TextColumn get strength => text().withDefault(const Constant(''))();

  /// tablet, capsule, syrup, injection, cream, drops, ...
  TextColumn get form => text()();
  TextColumn get composition => text().withDefault(const Constant(''))();
  TextColumn get compositionNorm => text().withDefault(const Constant(''))();
  TextColumn get manufacturer => text().withDefault(const Constant(''))();
  TextColumn get hsn => text().withDefault(const Constant('3004'))();
  IntColumn get gstBp => integer().withDefault(const Constant(500))();
  TextColumn get barcode => text().nullable()();
  TextColumn get rack => text().withDefault(const Constant(''))();

  /// Low-stock alert threshold in base units. 0 = no alert.
  IntColumn get lowStockThreshold => integer().withDefault(const Constant(0))();

  /// Popularity counter used to boost the voice/product matcher.
  IntColumn get saleCount => integer().withDefault(const Constant(0))();
  BoolColumn get isActive => boolean().withDefault(const Constant(true))();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();
}

/// Pack hierarchy. `unitsPer` is the number of BASE units in one of this
/// level, e.g. tablet = 1, strip = 15, box = 150. Exactly one row per
/// product has unitsPer == 1 (the base unit).
@TableIndex(name: 'idx_pack_levels_product', columns: {#productId})
@DataClassName('PackLevelRow')
class PackLevels extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get productId => integer().references(Products, #id)();
  TextColumn get name => text()();
  IntColumn get unitsPer => integer()();

  /// Default level used by billing when the user does not say a unit.
  BoolColumn get isDefaultSale => boolean().withDefault(const Constant(false))();

  @override
  List<Set<Column>> get uniqueKeys => [
        {productId, name},
      ];
}

@TableIndex(name: 'idx_batches_product_expiry', columns: {#productId, #expiry})
@DataClassName('StockBatch')
class Batches extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get productId => integer().references(Products, #id)();
  TextColumn get batchNo => text()();

  /// Last day of the expiry month. Null only for voice-created placeholder
  /// batches (needsVerification = true).
  DateTimeColumn get expiry => dateTime().nullable()();
  IntColumn get mrpPaise => integer().withDefault(const Constant(0))();
  IntColumn get purchaseRatePaise => integer().withDefault(const Constant(0))();

  /// Number of base units that `mrpPaise` / `purchaseRatePaise` refer to.
  IntColumn get pricePackUnits => integer().withDefault(const Constant(1))();
  BoolColumn get needsVerification =>
      boolean().withDefault(const Constant(false))();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();

  @override
  List<Set<Column>> get uniqueKeys => [
        {productId, batchNo},
      ];
}

/// Append-only ledger. Current stock of a batch = SUM(qtyDelta).
/// UPDATE and DELETE are blocked by triggers (see AppDatabase migration).
@TableIndex(name: 'idx_movements_batch', columns: {#batchId, #qtyDelta})
@TableIndex(name: 'idx_movements_product', columns: {#productId, #qtyDelta})
@TableIndex(name: 'idx_movements_type_created', columns: {#type, #createdAt})
@TableIndex(name: 'idx_movements_op', columns: {#opId})
@TableIndex(name: 'idx_movements_reverses', columns: {#reversesOpId})
@TableIndex(name: 'idx_movements_created', columns: {#createdAt})
class StockMovements extends Table {
  IntColumn get id => integer().autoIncrement()();

  /// Client-generated UUID of the logical operation (idempotency key).
  /// One operation may write several movements (e.g. FEFO across batches).
  TextColumn get opId => text()();
  IntColumn get batchId => integer().references(Batches, #id)();
  IntColumn get productId => integer().references(Products, #id)();
  IntColumn get qtyDelta => integer()();
  TextColumn get type => textEnum<MovementType>()();
  TextColumn get source => textEnum<StockSource>()();
  TextColumn get reason => text().nullable()();

  /// 'sale' | 'purchase' | null — what `refId` points to.
  TextColumn get refType => text().nullable()();
  IntColumn get refId => integer().nullable()();

  /// For type == undo: the opId that this movement reverses.
  TextColumn get reversesOpId => text().nullable()();
  IntColumn get userId => integer().references(Users, #id)();
  DateTimeColumn get createdAt => dateTime()();
}

@TableIndex(name: 'idx_suppliers_name_norm', columns: {#nameNorm})
class Suppliers extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get name => text()();
  TextColumn get nameNorm => text()();
  TextColumn get phone => text().withDefault(const Constant(''))();
  TextColumn get gstin => text().withDefault(const Constant(''))();
  TextColumn get address => text().withDefault(const Constant(''))();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
}

@TableIndex(name: 'idx_customers_name_norm', columns: {#nameNorm})
@TableIndex(name: 'idx_customers_phone', columns: {#phone})
class Customers extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get name => text()();
  TextColumn get nameNorm => text()();
  TextColumn get phone => text().withDefault(const Constant(''))();
  TextColumn get address => text().withDefault(const Constant(''))();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
}

class Purchases extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get uuid => text().unique()();
  IntColumn get supplierId => integer().nullable().references(Suppliers, #id)();
  TextColumn get invoiceNo => text().withDefault(const Constant(''))();
  DateTimeColumn get invoiceDate => dateTime().nullable()();
  IntColumn get totalPaise => integer().withDefault(const Constant(0))();
  TextColumn get photoPath => text().nullable()();
  TextColumn get status => textEnum<PurchaseStatus>()
      .withDefault(Constant(PurchaseStatus.completed.name))();
  TextColumn get source => textEnum<StockSource>()();
  IntColumn get userId => integer().references(Users, #id)();
  DateTimeColumn get createdAt => dateTime()();
}

@TableIndex(name: 'idx_purchase_items_purchase', columns: {#purchaseId})
@TableIndex(name: 'idx_purchase_items_batch', columns: {#batchId})
class PurchaseItems extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get purchaseId => integer().references(Purchases, #id)();
  IntColumn get productId => integer().references(Products, #id)();
  IntColumn get batchId => integer().references(Batches, #id)();
  IntColumn get qtyBase => integer()();
  IntColumn get freeBase => integer().withDefault(const Constant(0))();

  /// Pack the line was bought in ("strip"); rate/MRP are per [pricePackUnits].
  TextColumn get unitName => text().withDefault(const Constant(''))();
  IntColumn get ratePaise => integer()();
  IntColumn get mrpPaise => integer()();
  IntColumn get pricePackUnits => integer()();
  IntColumn get gstBp => integer().withDefault(const Constant(0))();
  IntColumn get amountPaise => integer()();
}

@TableIndex(name: 'idx_sales_created', columns: {#createdAt})
@TableIndex(name: 'idx_sales_customer', columns: {#customerId})
@TableIndex(name: 'idx_sales_invoice', columns: {#invoiceNo}, unique: true)
class Sales extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get uuid => text().unique()();
  TextColumn get invoiceNo => text()();
  IntColumn get customerId => integer().nullable().references(Customers, #id)();
  BoolColumn get isGst => boolean()();
  TextColumn get paymentMode => textEnum<PaymentMode>()();
  IntColumn get grossPaise => integer()();
  IntColumn get lineDiscountPaise => integer().withDefault(const Constant(0))();
  IntColumn get billDiscountPaise => integer().withDefault(const Constant(0))();
  IntColumn get taxPaise => integer().withDefault(const Constant(0))();
  IntColumn get roundOffPaise => integer().withDefault(const Constant(0))();
  IntColumn get totalPaise => integer()();
  TextColumn get status => textEnum<SaleStatus>()
      .withDefault(Constant(SaleStatus.completed.name))();
  TextColumn get source => textEnum<StockSource>()();
  IntColumn get userId => integer().references(Users, #id)();
  DateTimeColumn get createdAt => dateTime()();
}

/// One row per (sale line x batch) so batch recall can find every bill.
@TableIndex(name: 'idx_sale_items_sale', columns: {#saleId})
@TableIndex(name: 'idx_sale_items_batch', columns: {#batchId})
@TableIndex(name: 'idx_sale_items_product', columns: {#productId})
class SaleItems extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get saleId => integer().references(Sales, #id)();

  /// Bill line this item belongs to (one line may span several batches).
  IntColumn get lineNo => integer()();
  IntColumn get productId => integer().references(Products, #id)();
  IntColumn get batchId => integer().references(Batches, #id)();
  IntColumn get qtyBase => integer()();

  /// Unit the line was sold in, kept for faithful reprints ("strip" x 15).
  TextColumn get unitName => text()();
  IntColumn get unitsPer => integer()();
  IntColumn get mrpPaise => integer()();
  IntColumn get pricePackUnits => integer()();
  IntColumn get costPaise => integer().withDefault(const Constant(0))();
  IntColumn get discountPaise => integer().withDefault(const Constant(0))();
  IntColumn get gstBp => integer().withDefault(const Constant(0))();
  IntColumn get taxablePaise => integer()();
  IntColumn get taxPaise => integer()();
  IntColumn get amountPaise => integer()();
}

/// Append-only customer ledger. Positive amount increases what the customer owes.
@TableIndex(name: 'idx_khata_customer', columns: {#customerId})
@DataClassName('KhataEntry')
class KhataEntries extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get uuid => text().unique()();
  IntColumn get customerId => integer().references(Customers, #id)();
  TextColumn get kind => textEnum<KhataKind>()();
  IntColumn get amountPaise => integer()();
  IntColumn get saleId => integer().nullable().references(Sales, #id)();
  TextColumn get note => text().withDefault(const Constant(''))();
  IntColumn get userId => integer().references(Users, #id)();
  DateTimeColumn get createdAt => dateTime()();
}

@TableIndex(name: 'idx_voice_aliases_product', columns: {#productId})
@DataClassName('VoiceAlias')
class VoiceAliases extends Table {
  IntColumn get id => integer().autoIncrement()();

  /// Normalised heard phrase (see TextNormalizer).
  TextColumn get phrase => text().unique()();
  IntColumn get productId => integer().references(Products, #id)();
  IntColumn get hits => integer().withDefault(const Constant(0))();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
}

class Settings extends Table {
  TextColumn get key => text()();
  TextColumn get value => text()();

  @override
  Set<Column> get primaryKey => {key};
}

/// Tamper-evident, append-only audit chain.
/// hash = SHA-256(prevHash + canonical(row data)). See AuditLogger.
@TableIndex(name: 'idx_audit_entity', columns: {#entity, #entityId})
@TableIndex(name: 'idx_audit_created', columns: {#createdAtMs})
@DataClassName('AuditEntry')
class AuditLog extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get prevHash => text()();
  TextColumn get hash => text()();
  IntColumn get userId => integer()();
  TextColumn get deviceId => text()();
  TextColumn get action => text()();
  TextColumn get entity => text()();
  TextColumn get entityId => text()();
  TextColumn get beforeJson => text().nullable()();
  TextColumn get afterJson => text().nullable()();
  TextColumn get source => text()();
  TextColumn get evidencePath => text().nullable()();
  TextColumn get transcript => text().nullable()();
  RealColumn get confidence => real().nullable()();

  /// Milliseconds since epoch (UTC); integer so the hash is reproducible.
  IntColumn get createdAtMs => integer()();
}
