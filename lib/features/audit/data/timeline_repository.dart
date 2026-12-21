import 'dart:convert';

import 'package:drift/drift.dart';

import '../../../core/db/app_database.dart';

/// One stock movement with what it was for and the evidence behind it.
class TimelineEntry {
  const TimelineEntry({
    required this.movement,
    required this.balanceAfter,
    required this.batchNo,
    required this.userName,
    this.invoiceNo,
    this.customerName,
    this.saleCancelled = false,
    this.supplierName,
    this.purchaseInvoiceNo,
    this.photoPath,
    this.transcript,
    this.confidence,
    this.clipPath,
  });
  final StockMovement movement;

  /// Stock of the timeline's scope (product or batch) right after this movement.
  final int balanceAfter;
  final String batchNo;
  final String userName;

  // Sale side.
  final String? invoiceNo;
  final String? customerName;
  final bool saleCancelled;

  // Purchase side.
  final String? supplierName;
  final String? purchaseInvoiceNo;

  // Evidence (audit log).
  final String? photoPath;
  final String? transcript;
  final double? confidence;
  final String? clipPath;
}

class BatchHeader {
  const BatchHeader({required this.batch, required this.product, required this.stock, required this.purchases});
  final StockBatch batch;
  final Product product;
  final int stock;

  /// (purchase, supplier name) that brought this batch in.
  final List<(Purchase, String?)> purchases;
}

/// A bill (or quick sale) that took stock from a recalled batch.
class RecallRow {
  const RecallRow({
    required this.date,
    required this.qtyBase,
    this.saleId,
    this.invoiceNo,
    this.customerName,
    this.customerPhone,
    this.cancelled = false,
    this.quickSale = false,
  });
  final DateTime date;
  final int qtyBase;
  final int? saleId;
  final String? invoiceNo;
  final String? customerName;
  final String? customerPhone;
  final bool cancelled;
  final bool quickSale;
}

class AuditFilter {
  const AuditFilter({this.category, this.source, this.userId, this.from, this.to, this.text = ''});

  /// Prefix of the action, e.g. 'stock', 'sale', 'khata'.
  final String? category;
  final String? source;
  final int? userId;
  final DateTime? from;

  /// Exclusive.
  final DateTime? to;
  final String text;

  AuditFilter copyWith({
    String? Function()? category,
    String? Function()? source,
    int? Function()? userId,
    DateTime? Function()? from,
    DateTime? Function()? to,
    String? text,
  }) =>
      AuditFilter(
        category: category == null ? this.category : category(),
        source: source == null ? this.source : source(),
        userId: userId == null ? this.userId : userId(),
        from: from == null ? this.from : from(),
        to: to == null ? this.to : to(),
        text: text ?? this.text,
      );

  bool get isEmpty => category == null && source == null && userId == null && from == null && to == null && text.trim().isEmpty;
}

class AuditRow {
  const AuditRow(this.entry, this.userName);
  final AuditEntry entry;
  final String userName;
  DateTime get time => DateTime.fromMillisecondsSinceEpoch(entry.createdAtMs, isUtc: true).toLocal();
}

const kAuditCategories = <String, String>{
  'stock': 'Stock',
  'sale': 'Bills',
  'purchase': 'Purchases',
  'khata': 'Udhar',
  'product': 'Medicines',
  'batch': 'Batches',
  'customer': 'Customers',
  'supplier': 'Suppliers',
  'voice': 'Voice',
  'backup': 'Backup',
  'user': 'Users',
};

/// Read-only history views over the append-only ledgers.
class TimelineRepository {
  TimelineRepository(this.db);
  final AppDatabase db;

  // ------------------------------------------------------------ timelines

  /// Movements of a product (or of one batch when [batchId] is set), newest
  /// first, each with the running stock after it.
  Future<List<TimelineEntry>> timeline({int? productId, int? batchId, int offset = 0, int limit = 40}) async {
    assert(productId != null || batchId != null);
    final scope = batchId != null ? 'm.batch_id = ?' : 'm.product_id = ?';
    final rows = await db.customSelect(
      'SELECT * FROM (SELECT m.*, SUM(m.qty_delta) OVER (ORDER BY m.id) AS bal, b.batch_no AS b_no, '
      "COALESCE(u.name, '') AS u_name, "
      "s.invoice_no AS s_inv, s.status AS s_status, c.name AS c_name, "
      'pu.invoice_no AS p_inv, pu.photo_path AS p_photo, sp.name AS sp_name '
      'FROM stock_movements m JOIN batches b ON b.id = m.batch_id LEFT JOIN users u ON u.id = m.user_id '
      "LEFT JOIN sales s ON m.ref_type = 'sale' AND s.id = m.ref_id LEFT JOIN customers c ON c.id = s.customer_id "
      "LEFT JOIN purchases pu ON m.ref_type = 'purchase' AND pu.id = m.ref_id LEFT JOIN suppliers sp ON sp.id = pu.supplier_id "
      'WHERE $scope) ORDER BY id DESC LIMIT ? OFFSET ?',
      variables: [Variable.withInt(batchId ?? productId!), Variable.withInt(limit), Variable.withInt(offset)],
      readsFrom: {db.stockMovements, db.batches, db.users, db.sales, db.customers, db.purchases, db.suppliers},
    ).get();
    final evidence = await _evidenceFor(rows.map((r) => r.read<String>('op_id')).toSet());
    return [
      for (final r in rows)
        () {
          final m = db.stockMovements.map(r.data);
          final ev = evidence[m.opId];
          final isVoice = m.source == StockSource.voice;
          return TimelineEntry(
            movement: m,
            balanceAfter: r.read<int>('bal'),
            batchNo: r.read<String>('b_no'),
            userName: r.read<String>('u_name'),
            invoiceNo: r.readNullable<String>('s_inv'),
            customerName: r.readNullable<String>('c_name'),
            saleCancelled: r.readNullable<String>('s_status') == SaleStatus.cancelled.name,
            supplierName: r.readNullable<String>('sp_name'),
            purchaseInvoiceNo: r.readNullable<String>('p_inv'),
            photoPath: r.readNullable<String>('p_photo') ?? (isVoice ? null : ev?.evidencePath),
            transcript: ev?.transcript,
            confidence: ev?.confidence,
            clipPath: isVoice ? ev?.evidencePath : null,
          );
        }(),
    ];
  }

  /// Audit rows that carry evidence for these operation ids.
  Future<Map<String, AuditEntry>> _evidenceFor(Set<String> opIds) async {
    if (opIds.isEmpty) return {};
    final ids = opIds.toList();
    final out = <String, AuditEntry>{};
    for (var i = 0; i < ids.length; i += 200) {
      final chunk = ids.sublist(i, i + 200 > ids.length ? ids.length : i + 200);
      final rows = await db.customSelect(
        "SELECT *, json_extract(after_json, '\$.opId') AS op FROM audit_log "
        "WHERE json_valid(after_json) AND json_extract(after_json, '\$.opId') IN (${List.filled(chunk.length, '?').join(',')}) "
        'AND (transcript IS NOT NULL OR evidence_path IS NOT NULL)',
        variables: [for (final id in chunk) Variable.withString(id)],
        readsFrom: {db.auditLog},
      ).get();
      for (final r in rows) {
        out[r.read<String>('op')] = db.auditLog.map(r.data);
      }
    }
    return out;
  }

  Future<BatchHeader?> batchHeader(int batchId) async {
    final b = await (db.select(db.batches)..where((x) => x.id.equals(batchId))).getSingleOrNull();
    if (b == null) return null;
    final p = await (db.select(db.products)..where((x) => x.id.equals(b.productId))).getSingle();
    final stock = await db.customSelect(
      'SELECT COALESCE(SUM(qty_delta), 0) AS q FROM stock_movements WHERE batch_id = ?',
      variables: [Variable.withInt(batchId)],
      readsFrom: {db.stockMovements},
    ).getSingle();
    final purchases = await db.customSelect(
      'SELECT DISTINCT pu.*, sp.name AS sp_name FROM purchase_items i JOIN purchases pu ON pu.id = i.purchase_id '
      'LEFT JOIN suppliers sp ON sp.id = pu.supplier_id WHERE i.batch_id = ? ORDER BY pu.created_at',
      variables: [Variable.withInt(batchId)],
      readsFrom: {db.purchaseItems, db.purchases, db.suppliers},
    ).get();
    return BatchHeader(
      batch: b,
      product: p,
      stock: stock.read<int>('q'),
      purchases: [for (final r in purchases) (db.purchases.map(r.data), r.readNullable<String>('sp_name'))],
    );
  }

  /// Batches of a product, newest first (for choosing a batch to recall).
  Future<List<StockBatch>> batchesOf(int productId) =>
      (db.select(db.batches)
            ..where((b) => b.productId.equals(productId))
            ..orderBy([(b) => OrderingTerm.desc(b.createdAt)]))
          .get();

  /// Finds batches by batch number across all products.
  Future<List<(StockBatch, Product)>> findBatches(String batchNo, {int limit = 30}) async {
    final q = batchNo.trim().toUpperCase();
    if (q.isEmpty) return [];
    final rows = await (db.select(db.batches).join([innerJoin(db.products, db.products.id.equalsExp(db.batches.productId))])
          ..where(db.batches.batchNo.upper().like('%$q%'))
          ..orderBy([OrderingTerm.desc(db.batches.createdAt)])
          ..limit(limit))
        .get();
    return [for (final r in rows) (r.readTable(db.batches), r.readTable(db.products))];
  }

  // --------------------------------------------------------------- recall

  /// Every bill and quick sale that took stock from [batchId], newest first,
  /// with the customer when known. Undone quick sales are left out.
  Future<List<RecallRow>> recall(int batchId) async {
    final bills = await db.customSelect(
      'SELECT s.id, s.invoice_no, s.created_at, s.status, c.name AS c_name, c.phone AS c_phone, SUM(i.qty_base) AS qty '
      'FROM sale_items i JOIN sales s ON s.id = i.sale_id LEFT JOIN customers c ON c.id = s.customer_id '
      'WHERE i.batch_id = ? GROUP BY s.id',
      variables: [Variable.withInt(batchId)],
      readsFrom: {db.saleItems, db.sales, db.customers},
    ).get();
    final quick = await db.customSelect(
      "SELECT m.op_id, MIN(m.created_at) AS created_at, -SUM(m.qty_delta) AS qty FROM stock_movements m "
      "WHERE m.batch_id = ? AND m.type = 'quickSale' "
      "AND NOT EXISTS (SELECT 1 FROM stock_movements u WHERE u.reverses_op_id = m.op_id) GROUP BY m.op_id",
      variables: [Variable.withInt(batchId)],
      readsFrom: {db.stockMovements},
    ).get();
    final out = [
      for (final r in bills)
        RecallRow(
          date: r.read<DateTime>('created_at'),
          qtyBase: r.read<int>('qty'),
          saleId: r.read<int>('id'),
          invoiceNo: r.read<String>('invoice_no'),
          customerName: r.readNullable<String>('c_name'),
          customerPhone: r.readNullable<String>('c_phone'),
          cancelled: r.read<String>('status') == SaleStatus.cancelled.name,
        ),
      for (final r in quick)
        if (r.read<int>('qty') > 0) RecallRow(date: r.read<DateTime>('created_at'), qtyBase: r.read<int>('qty'), quickSale: true),
    ];
    out.sort((a, b) => b.date.compareTo(a.date));
    return out;
  }

  // ------------------------------------------------------------ audit log

  (String, List<Variable>) _where(AuditFilter f) {
    final parts = <String>[];
    final vars = <Variable>[];
    if (f.category != null) {
      parts.add('(a.action = ? OR a.action LIKE ?)');
      vars
        ..add(Variable.withString(f.category!))
        ..add(Variable.withString('${f.category}.%'));
    }
    if (f.source != null) {
      parts.add('a.source = ?');
      vars.add(Variable.withString(f.source!));
    }
    if (f.userId != null) {
      parts.add('a.user_id = ?');
      vars.add(Variable.withInt(f.userId!));
    }
    if (f.from != null) {
      parts.add('a.created_at_ms >= ?');
      vars.add(Variable.withInt(f.from!.toUtc().millisecondsSinceEpoch));
    }
    if (f.to != null) {
      parts.add('a.created_at_ms < ?');
      vars.add(Variable.withInt(f.to!.toUtc().millisecondsSinceEpoch));
    }
    final t = f.text.trim().toLowerCase();
    if (t.isNotEmpty) {
      parts.add("(LOWER(a.action) LIKE ? OR a.entity_id = ? OR LOWER(COALESCE(a.transcript, '')) LIKE ? "
          "OR LOWER(COALESCE(a.after_json, '')) LIKE ?)");
      vars
        ..add(Variable.withString('%$t%'))
        ..add(Variable.withString(t))
        ..add(Variable.withString('%$t%'))
        ..add(Variable.withString('%$t%'));
    }
    return (parts.isEmpty ? '' : 'WHERE ${parts.join(' AND ')}', vars);
  }

  Future<List<AuditRow>> auditPage(AuditFilter f, {int offset = 0, int limit = 50}) async {
    final (where, vars) = _where(f);
    final rows = await db.customSelect(
      "SELECT a.*, COALESCE(u.name, '') AS u_name FROM audit_log a LEFT JOIN users u ON u.id = a.user_id "
      '$where ORDER BY a.id DESC LIMIT ? OFFSET ?',
      variables: [...vars, Variable.withInt(limit), Variable.withInt(offset)],
      readsFrom: {db.auditLog, db.users},
    ).get();
    return [for (final r in rows) AuditRow(db.auditLog.map(r.data), r.read<String>('u_name'))];
  }

  Future<int> auditCount(AuditFilter f) async {
    final (where, vars) = _where(f);
    final r = await db.customSelect('SELECT COUNT(*) AS n FROM audit_log a $where',
        variables: vars, readsFrom: {db.auditLog}).getSingle();
    return r.read<int>('n');
  }
}

// ------------------------------------------------------------------ export

String _csvCell(Object? v) {
  final s = v?.toString() ?? '';
  // Leading = + - @ would run as a formula in Excel/Sheets: neutralise.
  final safe = s.isNotEmpty && '=+-@'.contains(s[0]) && double.tryParse(s) == null ? "'$s" : s;
  return safe.contains(RegExp(r'[",\r\n]')) ? '"${safe.replaceAll('"', '""')}"' : safe;
}

String csvLine(List<Object?> cells) => cells.map(_csvCell).join(',');

String _two(int v) => v.toString().padLeft(2, '0');
String isoLocal(DateTime d) =>
    '${d.year}-${_two(d.month)}-${_two(d.day)} ${_two(d.hour)}:${_two(d.minute)}:${_two(d.second)}';

const kAuditCsvHeader = [
  'id', 'time', 'user', 'action', 'entity', 'entity_id', 'source', 'transcript', 'confidence', 'evidence',
  'before', 'after', 'hash',
];

List<Object?> auditCsvCells(AuditRow r) => [
      r.entry.id,
      isoLocal(r.time),
      r.userName,
      r.entry.action,
      r.entry.entity,
      r.entry.entityId,
      r.entry.source,
      r.entry.transcript,
      r.entry.confidence?.toStringAsFixed(2),
      r.entry.evidencePath,
      r.entry.beforeJson,
      r.entry.afterJson,
      r.entry.hash,
    ];

/// Short human summary of an audit row's change ("due 500 → 0").
String auditSummary(AuditEntry e) {
  Map<String, dynamic>? parse(String? s) {
    if (s == null) return null;
    try {
      final v = jsonDecode(s);
      return v is Map<String, dynamic> ? v : null;
    } catch (_) {
      return null;
    }
  }

  final before = parse(e.beforeJson) ?? const {};
  final after = parse(e.afterJson) ?? const {};
  final keys = {...before.keys, ...after.keys}.where((k) => k != 'opId').take(4);
  return keys
      .map((k) => before.containsKey(k) && after.containsKey(k)
          ? '$k: ${_short(before[k])} → ${_short(after[k])}'
          : '$k: ${_short(after[k] ?? before[k])}')
      .join(' · ');
}

String _short(Object? v) {
  final s = v is Map || v is List ? jsonEncode(v) : '$v';
  return s.length > 40 ? '${s.substring(0, 37)}…' : s;
}
