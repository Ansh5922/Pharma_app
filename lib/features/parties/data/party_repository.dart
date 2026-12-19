import 'package:drift/drift.dart';

import '../../../core/audit/audit_logger.dart';
import '../../../core/db/app_database.dart';
import '../../../core/text_normalizer.dart';
import '../../inventory/domain/product_search.dart';
import '../../inventory/domain/stock_models.dart';

class CustomerWithDue {
  const CustomerWithDue(this.customer, this.duePaise);
  final Customer customer;

  /// What the customer owes (sum of khata entries).
  final int duePaise;
}

/// Customers and suppliers.
class PartyRepository {
  PartyRepository(this.db, this.actor, {DateTime Function()? clock})
      : audit = AuditLogger(db, clock: clock);

  final AppDatabase db;
  final ActorContext actor;
  final AuditLogger audit;

  // ------------------------------------------------------------ customers

  Future<List<CustomerWithDue>> customersPage({int offset = 0, int limit = 40, String query = ''}) async {
    final q = normalizeText(query);
    final digits = query.replaceAll(RegExp(r'\D'), '');
    final rows = await db.customSelect(
      'SELECT c.*, COALESCE((SELECT SUM(k.amount_paise) FROM khata_entries k WHERE k.customer_id = c.id), 0) AS due '
      'FROM customers c '
      "WHERE (?1 = '' OR c.name_norm LIKE ?1 || '%' OR c.name_norm LIKE '% ' || ?1 || '%' "
      "OR (?2 <> '' AND c.phone LIKE '%' || ?2 || '%')) "
      'ORDER BY c.name_norm LIMIT ?3 OFFSET ?4',
      variables: [
        Variable.withString(q),
        Variable.withString(digits),
        Variable.withInt(limit),
        Variable.withInt(offset),
      ],
      readsFrom: {db.customers, db.khataEntries},
    ).get();
    return [for (final r in rows) CustomerWithDue(db.customers.map(r.data), r.read<int>('due'))];
  }

  /// Prefix/phone match first, then fuzzy names ("Ramesh" finds "Rames").
  Future<List<Customer>> searchCustomers(String query, {int limit = 8}) async {
    final direct = (await customersPage(limit: limit, query: query)).map((c) => c.customer).toList();
    if (direct.length >= limit || normalizeText(query).length < 3) return direct;
    final all = await (db.select(db.customers)..limit(5000)).get();
    final fuzzy = NameIndex(all, (Customer c) => c.name).search(query, limit: limit);
    final ids = direct.map((c) => c.id).toSet();
    return [...direct, ...fuzzy.where((c) => !ids.contains(c.id))].take(limit).toList();
  }

  Future<Customer?> customer(int id) =>
      (db.select(db.customers)..where((c) => c.id.equals(id))).getSingleOrNull();

  Future<Customer> saveCustomer({int? id, required String name, String phone = '', String address = ''}) async {
    final n = name.trim();
    if (n.isEmpty) throw const StockException('Customer name is required');
    final ph = phone.replaceAll(RegExp(r'[^\d+]'), '');
    return db.transaction(() async {
      final values = CustomersCompanion(
        name: Value(n),
        nameNorm: Value(normalizeText(n)),
        phone: Value(ph),
        address: Value(address.trim()),
      );
      final before = id == null ? null : await customer(id);
      final int cid;
      if (id == null) {
        cid = await db.into(db.customers).insert(values);
      } else {
        await (db.update(db.customers)..where((c) => c.id.equals(id))).write(values);
        cid = id;
      }
      final after = (await customer(cid))!;
      await audit.append(actor, AuditEntryData(
        action: id == null ? 'customer.create' : 'customer.update',
        entity: 'customer',
        entityId: '$cid',
        source: StockSource.manual.name,
        before: before?.toJson(),
        after: after.toJson(),
      ));
      return after;
    });
  }

  // ------------------------------------------------------------ suppliers

  Future<List<Supplier>> suppliers({String query = ''}) {
    final q = normalizeText(query);
    final s = db.select(db.suppliers)..orderBy([(x) => OrderingTerm.asc(x.nameNorm)]);
    if (q.isNotEmpty) s.where((x) => x.nameNorm.like('$q%') | x.nameNorm.like('% $q%'));
    return s.get();
  }

  Future<Supplier?> supplier(int id) =>
      (db.select(db.suppliers)..where((s) => s.id.equals(id))).getSingleOrNull();

  Future<Supplier> saveSupplier({
    int? id,
    required String name,
    String phone = '',
    String gstin = '',
    String address = '',
  }) async {
    final n = name.trim();
    if (n.isEmpty) throw const StockException('Supplier name is required');
    return db.transaction(() async {
      final values = SuppliersCompanion(
        name: Value(n),
        nameNorm: Value(normalizeText(n)),
        phone: Value(phone.replaceAll(RegExp(r'[^\d+]'), '')),
        gstin: Value(gstin.trim().toUpperCase()),
        address: Value(address.trim()),
      );
      final before = id == null ? null : await supplier(id);
      final int sid;
      if (id == null) {
        sid = await db.into(db.suppliers).insert(values);
      } else {
        await (db.update(db.suppliers)..where((s) => s.id.equals(id))).write(values);
        sid = id;
      }
      final after = (await supplier(sid))!;
      await audit.append(actor, AuditEntryData(
        action: id == null ? 'supplier.create' : 'supplier.update',
        entity: 'supplier',
        entityId: '$sid',
        source: StockSource.manual.name,
        before: before?.toJson(),
        after: after.toJson(),
      ));
      return after;
    });
  }
}
