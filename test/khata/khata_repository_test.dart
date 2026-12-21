import 'package:chemist_voice/core/db/app_database.dart';
import 'package:chemist_voice/core/money.dart';
import 'package:chemist_voice/features/billing/data/billing_service.dart';
import 'package:chemist_voice/features/billing/domain/bill_models.dart';
import 'package:chemist_voice/features/inventory/data/inventory_service.dart';
import 'package:chemist_voice/features/khata/data/khata_repository.dart';
import 'package:chemist_voice/features/parties/data/party_repository.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';

import '../helpers/test_db.dart';

void main() {
  late TestEnv env;
  late BillingService billing;
  late KhataRepository khata;
  late PartyRepository parties;
  late int dolo;
  var now = testToday;

  setUp(() async {
    now = testToday;
    env = await TestEnv.create(clock: () => now);
    billing = BillingService(env.db, env.inv, clock: () => now);
    khata = KhataRepository(env.db, env.inv.actor, clock: () => now);
    parties = PartyRepository(env.db, env.inv.actor);
    dolo = await env.product('Dolo', strength: '650', perStrip: 15);
    await env.stockIn(dolo, 'A', DateTime(2027, 3, 31), 300, mrpPaise: 3000, packUnits: 15);
  });
  tearDown(() => env.close());

  Future<SaleResult> creditBill(int customerId, int strips) => billing.recordSale(BillInput(
        uuid: uuid.v4(),
        lines: [BillLineInput(productId: dolo, unitName: 'strip', unitsPer: 15, qty: strips)],
        paymentMode: PaymentMode.credit,
        customerId: customerId,
      ));

  test('credit bill raises the due, payment lowers it, ledger keeps a running balance', () async {
    final c = await parties.saveCustomer(name: 'Ramesh');
    final bill = await creditBill(c.id, 2); // ₹60
    expect(await khata.due(c.id), bill.totalPaise);

    now = now.add(const Duration(hours: 1));
    await khata.recordPayment(uuid: 'p1', customerId: c.id, amountPaise: 2500, mode: 'upi', note: 'GPay');
    expect(await khata.due(c.id), bill.totalPaise - 2500);

    final ledger = await khata.ledger(c.id);
    expect(ledger.length, 2);
    expect(ledger.first.entry.kind, KhataKind.payment, reason: 'newest first');
    expect(ledger.first.entry.amountPaise, -2500);
    expect(ledger.first.entry.note, 'UPI · GPay');
    expect(ledger.first.balancePaise, bill.totalPaise - 2500);
    expect(ledger.last.invoiceNo, bill.invoiceNo);
    expect(ledger.last.balancePaise, bill.totalPaise);
    expect(ledger.last.userName, isNotEmpty);
    expect((await env.inv.audit.verify()).ok, isTrue);
  });

  test('payment is idempotent on its uuid', () async {
    final c = await parties.saveCustomer(name: 'Sita');
    await creditBill(c.id, 3);
    final a = await khata.recordPayment(uuid: 'same', customerId: c.id, amountPaise: 1000);
    final b = await khata.recordPayment(uuid: 'same', customerId: c.id, amountPaise: 1000);
    expect(a, b);
    expect((await khata.ledger(c.id)).length, 2);
    final audits = await (env.db.select(env.db.auditLog)..where((x) => x.action.equals('khata.payment'))).get();
    expect(audits.length, 1);
  });

  test('paying more than the due is refused unless taken as an advance', () async {
    final c = await parties.saveCustomer(name: 'Gopal');
    final bill = await creditBill(c.id, 1);
    await expectLater(
      khata.recordPayment(uuid: 'over', customerId: c.id, amountPaise: bill.totalPaise + 100),
      throwsA(isA<StockException>().having((e) => e.message, 'msg', contains('advance'))),
    );
    expect(await khata.due(c.id), bill.totalPaise, reason: 'nothing written');
    await khata.recordPayment(uuid: 'adv', customerId: c.id, amountPaise: bill.totalPaise + 100, allowAdvance: true);
    expect(await khata.due(c.id), -100);
    await expectLater(
      khata.recordPayment(uuid: 'zero', customerId: c.id, amountPaise: 0),
      throwsA(isA<StockException>()),
    );
  });

  test('adjustment needs a reason and is audited', () async {
    final c = await parties.saveCustomer(name: 'Old customer');
    await expectLater(
      khata.adjust(uuid: 'x', customerId: c.id, deltaPaise: 50000, reason: '  '),
      throwsA(isA<StockException>()),
    );
    await expectLater(
      khata.adjust(uuid: 'x', customerId: c.id, deltaPaise: 0, reason: 'nothing'),
      throwsA(isA<StockException>()),
    );
    await khata.adjust(uuid: 'x', customerId: c.id, deltaPaise: 50000, reason: 'Old diary balance');
    expect(await khata.due(c.id), 50000);
    final line = (await khata.ledger(c.id)).single;
    expect(line.entry.kind, KhataKind.adjustment);
    expect(line.entry.note, 'Old diary balance');
    final audit = await (env.db.select(env.db.auditLog)..where((x) => x.action.equals('khata.adjustment'))).getSingle();
    expect(audit.afterJson, contains('Old diary balance'));
  });

  test('khata entries can never be edited or deleted', () async {
    final c = await parties.saveCustomer(name: 'Lata');
    final id = await khata.adjust(uuid: 'k', customerId: c.id, deltaPaise: 100, reason: 'test');
    await expectLater(
      (env.db.update(env.db.khataEntries)..where((k) => k.id.equals(id)))
          .write(const KhataEntriesCompanion(amountPaise: Value(1))),
      throwsA(anything),
    );
    await expectLater(
      (env.db.delete(env.db.khataEntries)..where((k) => k.id.equals(id))).go(),
      throwsA(anything),
    );
    expect(await khata.due(c.id), 100);
  });

  test('summary counts only customers who owe money', () async {
    final a = await parties.saveCustomer(name: 'A');
    final b = await parties.saveCustomer(name: 'B');
    final cc = await parties.saveCustomer(name: 'C');
    final billA = await creditBill(a.id, 1);
    final billB = await creditBill(b.id, 2);
    await khata.recordPayment(uuid: 'pb', customerId: b.id, amountPaise: billB.totalPaise); // settled
    await khata.recordPayment(uuid: 'pc', customerId: cc.id, amountPaise: 500, allowAdvance: true); // advance
    final s = await khata.summary();
    expect(s.customers, 1);
    expect(s.totalDuePaise, billA.totalPaise);
  });

  test('statement lists bills and payments and ends with the due', () async {
    final c = await parties.saveCustomer(name: 'Ramesh');
    final bill = await creditBill(c.id, 2);
    now = now.add(const Duration(days: 1));
    await khata.recordPayment(uuid: 'p', customerId: c.id, amountPaise: 1000);
    final text = await khata.statementText(c, 'Shree Medical');
    expect(text, contains('Shree Medical'));
    expect(text, contains('Bill ${bill.invoiceNo}'));
    expect(text, contains('Paid'));
    expect(text.indexOf('Bill'), lessThan(text.indexOf('Paid')), reason: 'oldest first in the statement');
    expect(text, contains('Amount due: ${formatRupees(bill.totalPaise - 1000)}'));
  });
}
