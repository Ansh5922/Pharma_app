import 'package:drift/drift.dart';

import '../../../core/audit/audit_logger.dart';
import '../../../core/db/app_database.dart';
import '../../../core/money.dart';
import '../../inventory/domain/stock_models.dart';

/// One ledger line with the balance after it.
class KhataLine {
  const KhataLine(this.entry, this.balancePaise, {this.invoiceNo, this.userName = ''});
  final KhataEntry entry;

  /// Customer due after this entry (positive = customer owes the shop).
  final int balancePaise;
  final String? invoiceNo;
  final String userName;
}

class KhataSummary {
  const KhataSummary({required this.customers, required this.totalDuePaise});
  final int customers;
  final int totalDuePaise;
}

/// Udhar khata. Entries are append-only (a database trigger refuses edits):
/// credit sales add (written by billing), payments subtract, corrections
/// are new entries with a reason. Every write is audited.
class KhataRepository {
  KhataRepository(this.db, this.actor, {DateTime Function()? clock})
      : _clock = clock ?? DateTime.now,
        _audit = AuditLogger(db, clock: clock);

  final AppDatabase db;
  final ActorContext actor;
  final DateTime Function() _clock;
  final AuditLogger _audit;

  Future<int> due(int customerId) async {
    final r = await db.customSelect(
      'SELECT COALESCE(SUM(amount_paise), 0) AS due FROM khata_entries WHERE customer_id = ?',
      variables: [Variable.withInt(customerId)],
      readsFrom: {db.khataEntries},
    ).getSingle();
    return r.read<int>('due');
  }

  /// Ledger newest first, with running balance.
  Future<List<KhataLine>> ledger(int customerId) async {
    final rows = await db.customSelect(
      'SELECT k.*, s.invoice_no AS inv, COALESCE(u.name, \'\') AS uname FROM khata_entries k '
      'LEFT JOIN sales s ON s.id = k.sale_id LEFT JOIN users u ON u.id = k.user_id '
      'WHERE k.customer_id = ? ORDER BY k.created_at, k.id',
      variables: [Variable.withInt(customerId)],
      readsFrom: {db.khataEntries, db.sales, db.users},
    ).get();
    var bal = 0;
    final out = <KhataLine>[];
    for (final r in rows) {
      final e = db.khataEntries.map(r.data);
      bal += e.amountPaise;
      out.add(KhataLine(e, bal, invoiceNo: r.readNullable<String>('inv'), userName: r.read<String>('uname')));
    }
    return out.reversed.toList();
  }

  Future<KhataSummary> summary() async {
    final r = await db.customSelect(
      'SELECT COUNT(*) AS n, COALESCE(SUM(due), 0) AS total FROM '
      '(SELECT customer_id, SUM(amount_paise) AS due FROM khata_entries GROUP BY customer_id HAVING due > 0)',
      readsFrom: {db.khataEntries},
    ).getSingle();
    return KhataSummary(customers: r.read<int>('n'), totalDuePaise: r.read<int>('total'));
  }

  /// Customer paid [amountPaise]. Idempotent on [uuid]. Paying more than the
  /// due is allowed only with [allowAdvance] (it becomes an advance).
  Future<int> recordPayment({
    required String uuid,
    required int customerId,
    required int amountPaise,
    String mode = 'cash',
    String note = '',
    bool allowAdvance = false,
  }) async {
    if (amountPaise <= 0) throw const StockException('Enter the amount received');
    return db.transaction(() async {
      final existing = await (db.select(db.khataEntries)..where((k) => k.uuid.equals(uuid))).getSingleOrNull();
      if (existing != null) return existing.id;
      final before = await due(customerId);
      if (!allowAdvance && amountPaise > before) {
        throw StockException('Due is only ${formatRupees(before < 0 ? 0 : before)}. '
            'Receive ${formatRupees(amountPaise)} as an advance?');
      }
      final text = [mode.toUpperCase(), if (note.trim().isNotEmpty) note.trim()].join(' · ');
      final id = await db.into(db.khataEntries).insert(KhataEntriesCompanion.insert(
            uuid: uuid,
            customerId: customerId,
            kind: KhataKind.payment,
            amountPaise: -amountPaise,
            note: Value(text),
            userId: actor.userId,
            createdAt: _clock(),
          ));
      await _audit.append(actor, AuditEntryData(
        action: 'khata.payment',
        entity: 'customer',
        entityId: '$customerId',
        source: StockSource.manual.name,
        before: {'due': before},
        after: {'due': before - amountPaise, 'paid': amountPaise, 'mode': mode, 'entry': id},
      ));
      return id;
    });
  }

  /// Correction (old balance carried in, rounding, wrong entry). Positive
  /// [deltaPaise] increases what the customer owes. Reason is mandatory.
  Future<int> adjust({required String uuid, required int customerId, required int deltaPaise, required String reason}) async {
    if (deltaPaise == 0) throw const StockException('Adjustment cannot be zero');
    if (reason.trim().isEmpty) throw const StockException('Please write a reason');
    return db.transaction(() async {
      final existing = await (db.select(db.khataEntries)..where((k) => k.uuid.equals(uuid))).getSingleOrNull();
      if (existing != null) return existing.id;
      final before = await due(customerId);
      final id = await db.into(db.khataEntries).insert(KhataEntriesCompanion.insert(
            uuid: uuid,
            customerId: customerId,
            kind: KhataKind.adjustment,
            amountPaise: deltaPaise,
            note: Value(reason.trim()),
            userId: actor.userId,
            createdAt: _clock(),
          ));
      await _audit.append(actor, AuditEntryData(
        action: 'khata.adjustment',
        entity: 'customer',
        entityId: '$customerId',
        source: StockSource.manual.name,
        before: {'due': before},
        after: {'due': before + deltaPaise, 'reason': reason.trim(), 'entry': id},
      ));
      return id;
    });
  }

  /// Plain-text statement to share on WhatsApp.
  Future<String> statementText(Customer c, String shopName, {int lines = 10}) async {
    final l = await ledger(c.id);
    final dueNow = l.isEmpty ? 0 : l.first.balancePaise;
    final b = StringBuffer()
      ..writeln(shopName.isEmpty ? 'Udhar statement' : '$shopName – udhar statement')
      ..writeln(c.name)
      ..writeln();
    for (final x in l.take(lines).toList().reversed) {
      final d = x.entry.createdAt;
      final date = '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}';
      final what = switch (x.entry.kind) {
        KhataKind.creditSale => 'Bill ${x.invoiceNo ?? ''}'.trim(),
        KhataKind.payment => 'Paid',
        KhataKind.adjustment => x.entry.note.isEmpty ? 'Adjustment' : x.entry.note,
      };
      b.writeln('$date  $what  ${x.entry.amountPaise > 0 ? '+' : '-'}${formatRupees(x.entry.amountPaise.abs())}');
    }
    b
      ..writeln()
      ..writeln(dueNow > 0 ? 'Amount due: ${formatRupees(dueNow)}' : dueNow < 0 ? 'Advance: ${formatRupees(-dueNow)}' : 'No dues. Thank you!');
    return b.toString();
  }
}
