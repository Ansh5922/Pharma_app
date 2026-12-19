import 'package:drift/drift.dart';

import '../../../core/audit/audit_logger.dart';
import '../../../core/db/app_database.dart';
import '../domain/stock_models.dart';

export '../domain/stock_models.dart';

/// THE ONLY code allowed to write `stock_movements` (enforced by a test that
/// scans lib/). Every public write:
///  * runs in one DB transaction (all-or-nothing, survives process death),
///  * is idempotent on a client-generated opId (UUID),
///  * appends an audit_log row in the same transaction,
///  * never lets a batch go negative.
class InventoryService {
  InventoryService(this.db, this.actor, {DateTime Function()? clock})
      : _clock = clock ?? DateTime.now,
        audit = AuditLogger(db, clock: clock);

  final AppDatabase db;
  final ActorContext actor;
  final AuditLogger audit;
  final DateTime Function() _clock;

  // ================================================================ reads

  /// All batches of a product with current stock, oldest first.
  Future<List<BatchStock>> batchStocks(int productId) async {
    final rows = await db.customSelect(
      'SELECT b.*, COALESCE((SELECT SUM(m.qty_delta) FROM stock_movements m '
      'WHERE m.batch_id = b.id), 0) AS qty '
      'FROM batches b WHERE b.product_id = ? ORDER BY b.id',
      variables: [Variable.withInt(productId)],
      readsFrom: {db.batches, db.stockMovements},
    ).get();
    return [
      for (final r in rows) BatchStock(db.batches.map(r.data), r.read<int>('qty')),
    ];
  }

  Future<int> batchStock(int batchId) async {
    final r = await db.customSelect(
      'SELECT COALESCE(SUM(qty_delta), 0) AS q FROM stock_movements WHERE batch_id = ?',
      variables: [Variable.withInt(batchId)],
      readsFrom: {db.stockMovements},
    ).getSingle();
    return r.read<int>('q');
  }

  Future<int> productStock(int productId) async {
    final r = await db.customSelect(
      'SELECT COALESCE(SUM(qty_delta), 0) AS q FROM stock_movements WHERE product_id = ?',
      variables: [Variable.withInt(productId)],
      readsFrom: {db.stockMovements},
    ).getSingle();
    return r.read<int>('q');
  }

  /// Recent operations of one movement type, newest first, with undo state.
  Future<List<OpSummary>> recentOps(MovementType type, {int limit = 30}) async {
    final rows = await db.customSelect(
      'SELECT m.op_id, m.product_id, p.name, p.strength, m.source, '
      'SUM(m.qty_delta) AS qty, MIN(m.created_at) AS at, MAX(m.id) AS last_id, '
      'EXISTS (SELECT 1 FROM stock_movements u WHERE u.reverses_op_id = m.op_id) AS undone '
      'FROM stock_movements m JOIN products p ON p.id = m.product_id '
      'WHERE m.type = ? GROUP BY m.op_id, m.product_id ORDER BY last_id DESC LIMIT ?',
      variables: [Variable.withString(type.name), Variable.withInt(limit)],
      readsFrom: {db.stockMovements, db.products},
    ).get();
    return [
      for (final r in rows)
        OpSummary(
          opId: r.read<String>('op_id'),
          productId: r.read<int>('product_id'),
          productName: [r.read<String>('name'), r.read<String>('strength')].where((s) => s.isNotEmpty).join(' '),
          qtyDelta: r.read<int>('qty'),
          createdAt: r.read<DateTime>('at'),
          source: StockSource.values.byName(r.read<String>('source')),
          undone: r.read<int>('undone') == 1,
        ),
    ];
  }

  /// Latest operation of the current user that can still be undone.
  Future<UndoableOp?> lastUndoableOp() async {
    final r = await db.customSelect(
      'SELECT op_id FROM stock_movements m '
      "WHERE m.user_id = ? AND m.type <> 'undo' "
      'AND NOT EXISTS (SELECT 1 FROM stock_movements u WHERE u.reverses_op_id = m.op_id) '
      'ORDER BY m.id DESC LIMIT 1',
      variables: [Variable.withInt(actor.userId)],
      readsFrom: {db.stockMovements},
    ).getSingleOrNull();
    if (r == null) return null;
    return _describeOp(r.read<String>('op_id'));
  }

  // ================================================================ writes

  /// Adds stock (purchase, customer return, voice "aaya").
  /// If [batchId] is null the latest batch is used and flagged
  /// "verify batch"; if the product has no batch, a placeholder is created.
  Future<StockOpResult> addStock({
    required String opId,
    required int productId,
    required int qtyBase,
    required StockSource source,
    int? batchId,
    MovementType type = MovementType.purchase,
    String? reason,
    Evidence? evidence,
  }) async {
    if (qtyBase <= 0) throw const StockException('Quantity must be more than zero');
    return db.transaction(() async {
      final replay = await _replay(opId);
      if (replay != null) return replay;

      final StockBatch batch;
      if (batchId != null) {
        batch = await _batchOfProduct(batchId, productId);
      } else {
        batch = await _latestOrPlaceholderBatch(productId);
      }
      final before = await _snapshot(productId, [batch.id]);
      final now = _clock();
      await _insertMovement(
        opId: opId, batchId: batch.id, productId: productId, qtyDelta: qtyBase,
        type: type, source: source, reason: reason, now: now,
      );
      final after = await _snapshot(productId, [batch.id]);
      final auditId = await audit.append(actor, AuditEntryData(
        action: 'stock.${type.name}',
        entity: 'product',
        entityId: '$productId',
        source: source.name,
        before: before,
        after: {...after, 'opId': opId, if (batchId == null) 'verifyBatch': true},
        evidence: evidence,
      ));
      return StockOpResult(
        opId: opId,
        changes: [StockChange(batch.id, productId, qtyBase)],
        newStockByProduct: {productId: after['stock'] as int},
        auditId: auditId,
      );
    });
  }

  /// Quick sale / voice sale: deducts using FEFO (or from [batchId]).
  Future<StockOpResult> sell({
    required String opId,
    required int productId,
    required int qtyBase,
    required StockSource source,
    int? batchId,
    MovementType type = MovementType.quickSale,
    String unitLabel = 'units',
    int packSize = 1,
    Evidence? evidence,
  }) async {
    if (qtyBase <= 0) throw const StockException('Quantity must be more than zero');
    return db.transaction(() async {
      final replay = await _replay(opId);
      if (replay != null) return replay;
      final allocs = await allocate(productId, qtyBase,
          batchId: batchId, unitLabel: unitLabel, packSize: packSize);
      return _writeSaleMovements(
        opId: opId, productId: productId, allocs: allocs, type: type,
        source: source, evidence: evidence,
      );
    });
  }

  /// FEFO allocation for [productId]. Public so billing can preview batches.
  Future<List<Allocation>> allocate(int productId, int qtyBase,
      {int? batchId, String unitLabel = 'units', int packSize = 1}) async {
    var stocks = await batchStocks(productId);
    if (batchId != null) {
      stocks = stocks.where((b) => b.batch.id == batchId).toList();
      if (stocks.isEmpty) throw const StockException('Batch not found for this product');
    }
    return allocateFefo(stocks, qtyBase, _clock(), unitLabel: unitLabel, packSize: packSize);
  }

  /// Writes the stock side of a bill. Called by BillingService INSIDE its own
  /// transaction (drift nests it as a savepoint, so the bill row, items,
  /// movements, khata and audit commit together or not at all). Allocations
  /// were computed in that same transaction; each batch is re-checked here so
  /// a batch can never go negative. The caller writes the audit row.
  Future<StockOpResult> commitSaleStock({
    required String opId,
    required int saleId,
    required Map<int, List<Allocation>> allocationsByProduct,
    required StockSource source,
  }) {
    return db.transaction(() async {
      final need = <int, int>{};
      for (final allocs in allocationsByProduct.values) {
        for (final a in allocs) {
          need[a.batchId] = (need[a.batchId] ?? 0) + a.qty;
        }
      }
      for (final e in need.entries) {
        final have = await batchStock(e.key);
        if (have < e.value) {
          throw InsufficientStockException(
            requested: e.value, available: have, expired: 0,
            message: 'Stock changed: only $have left in a batch, please check the bill again',
          );
        }
      }
      final now = _clock();
      final changes = <StockChange>[];
      for (final entry in allocationsByProduct.entries) {
        for (final a in entry.value) {
          await _insertMovement(
            opId: opId, batchId: a.batchId, productId: entry.key, qtyDelta: -a.qty,
            type: MovementType.sale, source: source, now: now, refType: 'sale', refId: saleId,
          );
          changes.add(StockChange(a.batchId, entry.key, -a.qty));
        }
        await db.customUpdate(
          'UPDATE products SET sale_count = sale_count + 1 WHERE id = ?',
          variables: [Variable.withInt(entry.key)],
          updates: {db.products},
        );
      }
      return StockOpResult(
        opId: opId,
        changes: changes,
        newStockByProduct: {
          for (final p in allocationsByProduct.keys) p: await productStock(p),
        },
      );
    });
  }

  /// Edits batch details (batch no, expiry, prices) and clears the
  /// "verify batch" flag. If the new batch number already exists for the
  /// product and [mergeIfExists] is true, the stock is moved into that batch
  /// with a pair of adjustment movements (nothing is edited or deleted).
  Future<BatchUpdateResult> updateBatch({
    required String opId,
    required int batchId,
    required String batchNo,
    required DateTime? expiry,
    required int mrpPaise,
    required int purchaseRatePaise,
    bool mergeIfExists = false,
  }) async {
    final no = batchNo.trim().toUpperCase();
    if (no.isEmpty) throw const StockException('Batch number cannot be empty');
    return db.transaction(() async {
      final b = await (db.select(db.batches)..where((x) => x.id.equals(batchId))).getSingleOrNull();
      if (b == null) throw const StockException('Batch not found');
      final other = await (db.select(db.batches)
            ..where((x) => x.productId.equals(b.productId) & x.batchNo.equals(no) & x.id.equals(batchId).not()))
          .getSingleOrNull();
      final now = _clock();
      if (other != null) {
        if (!mergeIfExists) throw BatchExistsException(other.id, no);
        final qty = await batchStock(batchId);
        if (qty < 0) throw const StockException('This batch has negative stock and cannot be merged');
        if (qty > 0) {
          await _insertMovement(
            opId: opId, batchId: batchId, productId: b.productId, qtyDelta: -qty,
            type: MovementType.adjustment, source: StockSource.manual, now: now,
            reason: 'merged into batch $no',
          );
          await _insertMovement(
            opId: opId, batchId: other.id, productId: b.productId, qtyDelta: qty,
            type: MovementType.adjustment, source: StockSource.manual, now: now,
            reason: 'merged from batch ${b.batchNo}',
          );
        }
        await (db.update(db.batches)..where((x) => x.id.equals(other.id))).write(BatchesCompanion(
          expiry: Value(expiry),
          mrpPaise: Value(mrpPaise),
          purchaseRatePaise: Value(purchaseRatePaise),
          needsVerification: const Value(false),
        ));
        await (db.update(db.batches)..where((x) => x.id.equals(batchId)))
            .write(const BatchesCompanion(needsVerification: Value(false)));
        await audit.append(actor, AuditEntryData(
          action: 'batch.merge',
          entity: 'batch',
          entityId: '$batchId',
          source: StockSource.manual.name,
          before: _batchJson(b),
          after: {'mergedInto': other.id, 'batchNo': no, 'qtyMoved': qty, 'opId': opId},
        ));
        return BatchUpdateResult(other.id, merged: true);
      }
      await (db.update(db.batches)..where((x) => x.id.equals(batchId))).write(BatchesCompanion(
        batchNo: Value(no),
        expiry: Value(expiry),
        mrpPaise: Value(mrpPaise),
        purchaseRatePaise: Value(purchaseRatePaise),
        needsVerification: const Value(false),
      ));
      final after = await (db.select(db.batches)..where((x) => x.id.equals(batchId))).getSingle();
      await audit.append(actor, AuditEntryData(
        action: b.needsVerification ? 'batch.verify' : 'batch.update',
        entity: 'batch',
        entityId: '$batchId',
        source: StockSource.manual.name,
        before: _batchJson(b),
        after: _batchJson(after),
      ));
      return BatchUpdateResult(batchId, merged: false);
    });
  }

  static Map<String, Object?> _batchJson(StockBatch b) => {
        'batchNo': b.batchNo,
        'expiry': b.expiry?.toIso8601String(),
        'mrpPaise': b.mrpPaise,
        'purchaseRatePaise': b.purchaseRatePaise,
        'pricePackUnits': b.pricePackUnits,
        'needsVerification': b.needsVerification,
      };

  /// Writes sale movements for pre-computed allocations. Must be called inside
  /// a transaction (used by [sell] and by billing's recordSale).
  Future<StockOpResult> _writeSaleMovements({
    required String opId,
    required int productId,
    required List<Allocation> allocs,
    required MovementType type,
    required StockSource source,
    Evidence? evidence,
    String? refType,
    int? refId,
  }) async {
    final ids = allocs.map((a) => a.batchId).toList();
    final before = await _snapshot(productId, ids);
    final now = _clock();
    for (final a in allocs) {
      await _insertMovement(
        opId: opId, batchId: a.batchId, productId: productId, qtyDelta: -a.qty,
        type: type, source: source, now: now, refType: refType, refId: refId,
      );
    }
    await db.customUpdate(
      'UPDATE products SET sale_count = sale_count + 1 WHERE id = ?',
      variables: [Variable.withInt(productId)],
      updates: {db.products},
    );
    final after = await _snapshot(productId, ids);
    final auditId = await audit.append(actor, AuditEntryData(
      action: 'stock.${type.name}',
      entity: 'product',
      entityId: '$productId',
      source: source.name,
      before: before,
      after: {...after, 'opId': opId, if (refType != null) 'ref': '$refType:$refId'},
      evidence: evidence,
    ));
    return StockOpResult(
      opId: opId,
      changes: [for (final a in allocs) StockChange(a.batchId, productId, -a.qty)],
      newStockByProduct: {productId: after['stock'] as int},
      auditId: auditId,
    );
  }

  /// Manual correction with a mandatory reason. Negative [qtyDelta] removes stock.
  Future<StockOpResult> adjust({
    required String opId,
    required int batchId,
    required int qtyDelta,
    required AdjustReason reason,
    String note = '',
    StockSource source = StockSource.manual,
    Evidence? evidence,
  }) async {
    if (qtyDelta == 0) throw const StockException('Adjustment cannot be zero');
    if (reason == AdjustReason.other && note.trim().isEmpty) {
      throw const StockException('Please write a reason for this adjustment');
    }
    return db.transaction(() async {
      final replay = await _replay(opId);
      if (replay != null) return replay;
      final batch = await (db.select(db.batches)..where((b) => b.id.equals(batchId)))
          .getSingleOrNull();
      if (batch == null) throw const StockException('Batch not found');
      final current = await batchStock(batchId);
      if (current + qtyDelta < 0) {
        throw StockException('Cannot remove ${-qtyDelta}: only $current left in batch ${batch.batchNo}');
      }
      final before = await _snapshot(batch.productId, [batchId]);
      final reasonText = note.trim().isEmpty ? reason.name : '${reason.name}: ${note.trim()}';
      await _insertMovement(
        opId: opId, batchId: batchId, productId: batch.productId, qtyDelta: qtyDelta,
        type: MovementType.adjustment, source: source, reason: reasonText, now: _clock(),
      );
      final after = await _snapshot(batch.productId, [batchId]);
      final auditId = await audit.append(actor, AuditEntryData(
        action: 'stock.adjustment',
        entity: 'batch',
        entityId: '$batchId',
        source: source.name,
        before: before,
        after: {...after, 'opId': opId, 'reason': reasonText},
        evidence: evidence,
      ));
      return StockOpResult(
        opId: opId,
        changes: [StockChange(batchId, batch.productId, qtyDelta)],
        newStockByProduct: {batch.productId: after['stock'] as int},
        auditId: auditId,
      );
    });
  }

  /// Writes reversing movements for [targetOpId] (or the user's last op).
  /// A linked bill/purchase is marked cancelled; nothing is deleted.
  Future<StockOpResult> undo({
    required String opId,
    String? targetOpId,
    StockSource source = StockSource.manual,
    Evidence? evidence,
  }) {
    return db.transaction(() async {
      final replay = await _replay(opId);
      if (replay != null) return replay;
      final target = targetOpId ?? (await lastUndoableOp())?.opId;
      if (target == null) throw const NothingToUndoException();
      final moves = await (db.select(db.stockMovements)
            ..where((m) => m.opId.equals(target))
            ..orderBy([(m) => OrderingTerm.asc(m.id)]))
          .get();
      if (moves.isEmpty || moves.first.type == MovementType.undo) {
        throw const NothingToUndoException();
      }
      final already = await (db.select(db.stockMovements)
            ..where((m) => m.reversesOpId.equals(target))
            ..limit(1))
          .getSingleOrNull();
      if (already != null) throw const AlreadyUndoneException();

      // Guard: reversing an addition must not push a batch negative.
      final perBatch = <int, int>{};
      for (final m in moves) {
        perBatch[m.batchId] = (perBatch[m.batchId] ?? 0) - m.qtyDelta;
      }
      for (final e in perBatch.entries) {
        final cur = await batchStock(e.key);
        if (cur + e.value < 0) {
          throw StockException(
              'Cannot undo: ${-(cur + e.value)} of these units were already sold or used');
        }
      }

      final products = moves.map((m) => m.productId).toSet();
      final before = <String, Object?>{};
      for (final p in products) {
        before['$p'] = await _snapshot(p, perBatch.keys.toList());
      }
      final now = _clock();
      for (final m in moves) {
        await _insertMovement(
          opId: opId, batchId: m.batchId, productId: m.productId, qtyDelta: -m.qtyDelta,
          type: MovementType.undo, source: source, now: now,
          reason: 'undo ${m.type.name}', reversesOpId: target,
          refType: m.refType, refId: m.refId,
        );
      }
      final ref = moves.first;
      if (ref.refType == 'sale' && ref.refId != null) {
        await (db.update(db.sales)..where((s) => s.id.equals(ref.refId!)))
            .write(const SalesCompanion(status: Value(SaleStatus.cancelled)));
        await _reverseKhataForSale(ref.refId!, now);
      } else if (ref.refType == 'purchase' && ref.refId != null) {
        await (db.update(db.purchases)..where((p) => p.id.equals(ref.refId!)))
            .write(const PurchasesCompanion(status: Value(PurchaseStatus.cancelled)));
      }
      final after = <String, Object?>{};
      final newStock = <int, int>{};
      for (final p in products) {
        final s = await _snapshot(p, perBatch.keys.toList());
        after['$p'] = s;
        newStock[p] = s['stock'] as int;
      }
      final auditId = await audit.append(actor, AuditEntryData(
        action: 'stock.undo',
        entity: ref.refType ?? 'op',
        entityId: ref.refId?.toString() ?? target,
        source: source.name,
        before: before,
        after: {...after, 'opId': opId, 'reverses': target},
        evidence: evidence,
      ));
      return StockOpResult(
        opId: opId,
        changes: [for (final m in moves) StockChange(m.batchId, m.productId, -m.qtyDelta)],
        newStockByProduct: newStock,
        auditId: auditId,
      );
    });
  }

  /// Saves a purchase with all its items, batches and movements atomically.
  /// Idempotent on [PurchaseDraft.uuid].
  Future<PurchaseResult> recordPurchase(PurchaseDraft d, {Evidence? evidence}) async {
    if (d.lines.isEmpty) throw const StockException('Add at least one item');
    for (final l in d.lines) {
      if (l.qtyBase + l.freeBase <= 0) throw const StockException('Every item needs a quantity');
      if (l.qtyBase < 0 || l.freeBase < 0) throw const StockException('Quantity cannot be negative');
      if (l.batchNo.trim().isEmpty) throw const StockException('Every item needs a batch number');
      if (l.pricePackUnits <= 0) throw const StockException('Pack size must be at least 1');
    }
    return db.transaction(() async {
      final existing = await (db.select(db.purchases)..where((p) => p.uuid.equals(d.uuid)))
          .getSingleOrNull();
      if (existing != null) {
        return PurchaseResult(existing.id, (await _replay(d.uuid))!, replayed: true);
      }
      final now = _clock();
      final purchaseId = await db.into(db.purchases).insert(PurchasesCompanion.insert(
            uuid: d.uuid,
            supplierId: Value(d.supplierId),
            invoiceNo: Value(d.invoiceNo),
            invoiceDate: Value(d.invoiceDate),
            totalPaise: Value(d.totalPaise),
            photoPath: Value(d.photoPath),
            source: d.source,
            userId: actor.userId,
            createdAt: now,
          ));
      final changes = <StockChange>[];
      final products = <int>{};
      for (final l in d.lines) {
        final batchId = await _upsertBatch(l);
        await db.into(db.purchaseItems).insert(PurchaseItemsCompanion.insert(
              purchaseId: purchaseId,
              productId: l.productId,
              batchId: batchId,
              qtyBase: l.qtyBase,
              freeBase: Value(l.freeBase),
              ratePaise: l.ratePaise,
              mrpPaise: l.mrpPaise,
              pricePackUnits: l.pricePackUnits,
              gstBp: Value(l.gstBp),
              amountPaise: l.amountPaise,
              unitName: Value(l.unitName),
            ));
        final qty = l.qtyBase + l.freeBase;
        await _insertMovement(
          opId: d.uuid, batchId: batchId, productId: l.productId, qtyDelta: qty,
          type: MovementType.purchase, source: d.source, now: now,
          refType: 'purchase', refId: purchaseId,
        );
        changes.add(StockChange(batchId, l.productId, qty));
        products.add(l.productId);
      }
      final newStock = <int, int>{for (final p in products) p: await productStock(p)};
      final auditId = await audit.append(actor, AuditEntryData(
        action: 'purchase.create',
        entity: 'purchase',
        entityId: '$purchaseId',
        source: d.source.name,
        after: {
          'opId': d.uuid,
          'invoiceNo': d.invoiceNo,
          'totalPaise': d.totalPaise,
          'lines': [
            for (final c in changes) {'batch': c.batchId, 'product': c.productId, 'qty': c.qtyDelta},
          ],
        },
        evidence: evidence ?? (d.photoPath == null ? null : Evidence(path: d.photoPath)),
      ));
      return PurchaseResult(
        purchaseId,
        StockOpResult(opId: d.uuid, changes: changes, newStockByProduct: newStock, auditId: auditId),
      );
    });
  }

  // ================================================================ helpers

  Future<void> _insertMovement({
    required String opId,
    required int batchId,
    required int productId,
    required int qtyDelta,
    required MovementType type,
    required StockSource source,
    required DateTime now,
    String? reason,
    String? refType,
    int? refId,
    String? reversesOpId,
  }) =>
      db.into(db.stockMovements).insert(StockMovementsCompanion.insert(
            opId: opId,
            batchId: batchId,
            productId: productId,
            qtyDelta: qtyDelta,
            type: type,
            source: source,
            reason: Value(reason),
            refType: Value(refType),
            refId: Value(refId),
            reversesOpId: Value(reversesOpId),
            userId: actor.userId,
            createdAt: now,
          ));

  /// If [opId] was already applied, rebuilds its result without writing.
  Future<StockOpResult?> _replay(String opId) async {
    final moves = await (db.select(db.stockMovements)..where((m) => m.opId.equals(opId))).get();
    if (moves.isEmpty) return null;
    final products = moves.map((m) => m.productId).toSet();
    return StockOpResult(
      opId: opId,
      changes: [for (final m in moves) StockChange(m.batchId, m.productId, m.qtyDelta)],
      newStockByProduct: {for (final p in products) p: await productStock(p)},
      replayed: true,
    );
  }

  Future<UndoableOp> _describeOp(String opId) async {
    final moves = await (db.select(db.stockMovements)
          ..where((m) => m.opId.equals(opId))
          ..orderBy([(m) => OrderingTerm.asc(m.id)]))
        .get();
    final f = moves.first;
    return UndoableOp(
      opId: opId,
      type: f.type,
      source: f.source,
      createdAt: f.createdAt,
      refType: f.refType,
      refId: f.refId,
      changes: [for (final m in moves) StockChange(m.batchId, m.productId, m.qtyDelta)],
    );
  }

  Future<Map<String, Object?>> _snapshot(int productId, List<int> batchIds) async {
    final batches = <String, int>{};
    for (final id in batchIds.toSet()) {
      batches['$id'] = await batchStock(id);
    }
    return {'stock': await productStock(productId), 'batches': batches};
  }

  Future<StockBatch> _batchOfProduct(int batchId, int productId) async {
    final b = await (db.select(db.batches)..where((b) => b.id.equals(batchId))).getSingleOrNull();
    if (b == null || b.productId != productId) {
      throw const StockException('Batch not found for this product');
    }
    return b;
  }

  Future<StockBatch> _latestOrPlaceholderBatch(int productId) async {
    final latest = await (db.select(db.batches)
          ..where((b) => b.productId.equals(productId))
          ..orderBy([(b) => OrderingTerm.desc(b.createdAt), (b) => OrderingTerm.desc(b.id)])
          ..limit(1))
        .getSingleOrNull();
    if (latest != null) {
      if (!latest.needsVerification) {
        await (db.update(db.batches)..where((b) => b.id.equals(latest.id)))
            .write(const BatchesCompanion(needsVerification: Value(true)));
      }
      return latest.copyWith(needsVerification: true);
    }
    final id = await db.into(db.batches).insert(BatchesCompanion.insert(
          productId: productId,
          batchNo: 'UNVERIFIED',
          needsVerification: const Value(true),
          createdAt: Value(_clock()),
        ));
    return (db.select(db.batches)..where((b) => b.id.equals(id))).getSingle();
  }

  Future<int> _upsertBatch(PurchaseLineDraft l) async {
    final no = l.batchNo.trim().toUpperCase();
    final existing = await (db.select(db.batches)
          ..where((b) => b.productId.equals(l.productId) & b.batchNo.equals(no)))
        .getSingleOrNull();
    final values = BatchesCompanion(
      expiry: Value(l.expiry),
      mrpPaise: Value(l.mrpPaise),
      purchaseRatePaise: Value(l.ratePaise),
      pricePackUnits: Value(l.pricePackUnits),
      needsVerification: const Value(false),
    );
    if (existing != null) {
      await (db.update(db.batches)..where((b) => b.id.equals(existing.id))).write(values);
      return existing.id;
    }
    return db.into(db.batches).insert(values.copyWith(
          productId: Value(l.productId),
          batchNo: Value(no),
          createdAt: Value(_clock()),
        ));
  }

  Future<void> _reverseKhataForSale(int saleId, DateTime now) async {
    final entries = await (db.select(db.khataEntries)..where((k) => k.saleId.equals(saleId))).get();
    final due = entries.fold(0, (s, e) => s + e.amountPaise);
    if (due == 0) return;
    await db.into(db.khataEntries).insert(KhataEntriesCompanion.insert(
          uuid: 'undo-sale-$saleId',
          customerId: entries.first.customerId,
          kind: KhataKind.adjustment,
          amountPaise: -due,
          saleId: Value(saleId),
          note: const Value('Bill cancelled'),
          userId: actor.userId,
          createdAt: now,
        ));
  }
}
