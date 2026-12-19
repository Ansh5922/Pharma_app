import '../../../core/db/app_database.dart';

/// User-facing stock errors. `message` is safe to show to a chemist.
class StockException implements Exception {
  const StockException(this.message);
  final String message;
  @override
  String toString() => message;
}

class InsufficientStockException extends StockException {
  const InsufficientStockException({
    required this.requested,
    required this.available,
    required this.expired,
    required String message,
  }) : super(message);

  final int requested;

  /// Sellable (non-expired) base units.
  final int available;

  /// Base units sitting in expired batches (not sellable).
  final int expired;
}

/// Thrown by updateBatch when the new batch number already exists; the UI
/// asks the user whether to merge.
class BatchExistsException extends StockException {
  const BatchExistsException(this.existingBatchId, String batchNo)
      : super('Batch $batchNo already exists for this medicine');
  final int existingBatchId;
}

class BatchUpdateResult {
  const BatchUpdateResult(this.batchId, {required this.merged});

  /// The batch that now holds the stock.
  final int batchId;
  final bool merged;
}

class NothingToUndoException extends StockException {
  const NothingToUndoException() : super('Nothing to undo');
}

class AlreadyUndoneException extends StockException {
  const AlreadyUndoneException() : super('This entry was already undone');
}

/// A batch with its current stock (SUM of movements).
class BatchStock {
  const BatchStock(this.batch, this.qty);
  final StockBatch batch;
  final int qty;

  bool isExpiredOn(DateTime today) {
    final e = batch.expiry;
    if (e == null) return false;
    final day = DateTime(today.year, today.month, today.day);
    return DateTime(e.year, e.month, e.day).isBefore(day);
  }
}

class Allocation {
  const Allocation(this.batchId, this.qty);
  final int batchId;
  final int qty;

  @override
  bool operator ==(Object other) =>
      other is Allocation && other.batchId == batchId && other.qty == qty;
  @override
  int get hashCode => Object.hash(batchId, qty);
  @override
  String toString() => 'Allocation(batch $batchId: $qty)';
}

class StockChange {
  const StockChange(this.batchId, this.productId, this.qtyDelta);
  final int batchId;
  final int productId;
  final int qtyDelta;
}

class StockOpResult {
  const StockOpResult({
    required this.opId,
    required this.changes,
    required this.newStockByProduct,
    this.replayed = false,
    this.auditId,
  });

  final String opId;
  final List<StockChange> changes;

  /// Product stock (all batches) after the operation.
  final Map<int, int> newStockByProduct;

  /// True when the opId had already been applied and nothing new was written.
  final bool replayed;
  final int? auditId;

  int get totalDelta => changes.fold(0, (s, c) => s + c.qtyDelta);
}

/// FEFO: earliest expiry first, spilling into later batches. Expired batches
/// are never sold. Undated batches go last. Ties: oldest batch first.
/// Throws [InsufficientStockException] instead of ever going negative.
///
/// [packSize] > 1 means the customer gets whole packs (e.g. strips of 15).
/// A physical strip never spans two batches, so whole packs are taken from
/// batches that still hold a full pack, in FEFO order; loose remainders in an
/// earlier batch are skipped. Only when there are not enough whole packs does
/// it fall back to plain FEFO for the rest. Loose sales (packSize 1) are plain FEFO.
List<Allocation> allocateFefo(List<BatchStock> batches, int qty, DateTime today,
    {String unitLabel = 'units', int packSize = 1}) {
  if (qty <= 0) throw const StockException('Quantity must be more than zero');
  final sellable = batches.where((b) => b.qty > 0 && !b.isExpiredOn(today)).toList()
    ..sort((a, b) {
      final ea = a.batch.expiry, eb = b.batch.expiry;
      if (ea == null && eb != null) return 1;
      if (eb == null && ea != null) return -1;
      if (ea != null && eb != null) {
        final c = ea.compareTo(eb);
        if (c != 0) return c;
      }
      return a.batch.id.compareTo(b.batch.id);
    });
  final available = sellable.fold(0, (s, b) => s + b.qty);
  if (available < qty) {
    final expired = batches
        .where((b) => b.qty > 0 && b.isExpiredOn(today))
        .fold(0, (s, b) => s + b.qty);
    final extra = expired > 0 ? ' ($expired $unitLabel are expired and cannot be sold)' : '';
    throw InsufficientStockException(
      requested: qty,
      available: available,
      expired: expired,
      message: 'Only $available $unitLabel in stock, cannot sell $qty$extra',
    );
  }
  final taken = <int, int>{};
  var rest = qty;
  if (packSize > 1 && qty % packSize == 0) {
    for (final b in sellable) {
      if (rest == 0) break;
      final packs = b.qty ~/ packSize;
      if (packs == 0) continue;
      final want = rest ~/ packSize;
      final take = (want < packs ? want : packs) * packSize;
      taken[b.batch.id] = take;
      rest -= take;
    }
  }
  for (final b in sellable) {
    if (rest == 0) break;
    final left = b.qty - (taken[b.batch.id] ?? 0);
    if (left <= 0) continue;
    final take = rest < left ? rest : left;
    taken[b.batch.id] = (taken[b.batch.id] ?? 0) + take;
    rest -= take;
  }
  // Report in FEFO order.
  return [
    for (final b in sellable)
      if ((taken[b.batch.id] ?? 0) > 0) Allocation(b.batch.id, taken[b.batch.id]!),
  ];
}

class PurchaseLineDraft {
  const PurchaseLineDraft({
    required this.productId,
    required this.batchNo,
    required this.expiry,
    required this.qtyBase,
    this.freeBase = 0,
    required this.ratePaise,
    required this.mrpPaise,
    required this.pricePackUnits,
    this.gstBp = 0,
    required this.amountPaise,
    this.unitName = '',
  });

  final int productId;
  final String batchNo;
  final DateTime? expiry;
  final int qtyBase;
  final int freeBase;

  /// Purchase rate and MRP per [pricePackUnits] base units.
  final int ratePaise;
  final int mrpPaise;
  final int pricePackUnits;
  final int gstBp;
  final int amountPaise;

  /// Pack the line was bought in, e.g. "strip" (display only).
  final String unitName;
}

class PurchaseDraft {
  const PurchaseDraft({
    required this.uuid,
    this.supplierId,
    this.invoiceNo = '',
    this.invoiceDate,
    required this.totalPaise,
    this.photoPath,
    required this.source,
    required this.lines,
  });

  final String uuid;
  final int? supplierId;
  final String invoiceNo;
  final DateTime? invoiceDate;
  final int totalPaise;
  final String? photoPath;
  final StockSource source;
  final List<PurchaseLineDraft> lines;
}

class PurchaseResult {
  const PurchaseResult(this.purchaseId, this.stock, {this.replayed = false});
  final int purchaseId;
  final StockOpResult stock;
  final bool replayed;
}

/// One logical stock operation for "recent activity" lists (e.g. quick sales).
class OpSummary {
  const OpSummary({
    required this.opId,
    required this.productId,
    required this.productName,
    required this.qtyDelta,
    required this.createdAt,
    required this.source,
    required this.undone,
  });
  final String opId;
  final int productId;
  final String productName;
  final int qtyDelta;
  final DateTime createdAt;
  final StockSource source;
  final bool undone;
}

/// Summary of the most recent undoable operation, for "Undo: ..." UI.
class UndoableOp {
  const UndoableOp({
    required this.opId,
    required this.type,
    required this.source,
    required this.changes,
    required this.createdAt,
    this.refType,
    this.refId,
  });
  final String opId;
  final MovementType type;
  final StockSource source;
  final List<StockChange> changes;
  final DateTime createdAt;
  final String? refType;
  final int? refId;
}
