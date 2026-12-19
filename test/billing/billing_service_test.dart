import 'package:chemist_voice/core/db/app_database.dart';
import 'package:chemist_voice/features/billing/data/billing_service.dart';
import 'package:chemist_voice/features/billing/domain/bill_models.dart';
import 'package:chemist_voice/features/inventory/data/inventory_service.dart';
import 'package:chemist_voice/features/parties/data/party_repository.dart';
import 'package:chemist_voice/features/settings/data/settings_repository.dart';
import 'package:chemist_voice/features/settings/domain/shop_profile.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';

import '../helpers/test_db.dart';

void main() {
  late TestEnv env;
  late BillingService billing;
  late int dolo, crocin;
  var now = testToday;

  setUp(() async {
    now = testToday;
    env = await TestEnv.create(clock: () => now);
    billing = BillingService(env.db, env.inv, clock: () => now);
    dolo = await env.product('Dolo', strength: '650', perStrip: 15);
    crocin = await env.product('Crocin', strength: '650', perStrip: 10);
  });
  tearDown(() => env.close());

  BillLineInput strips(int p, int n, {int per = 15}) =>
      BillLineInput(productId: p, unitName: 'strip', unitsPer: per, qty: n);
  BillLineInput tablets(int p, int n) => BillLineInput(productId: p, unitName: 'tablet', unitsPer: 1, qty: n);

  test('saves bill, batch-wise items and FEFO stock in one go', () async {
    final early = await env.stockIn(dolo, 'E1', DateTime(2027, 3, 31), 20, mrpPaise: 3000, packUnits: 15);
    final late_ = await env.stockIn(dolo, 'L1', DateTime(2028, 3, 31), 150, mrpPaise: 3300, packUnits: 15);
    final input = BillInput(uuid: uuid.v4(), lines: [tablets(dolo, 7), strips(dolo, 1)]);
    final preview = await billing.price(input);

    final r = await billing.recordSale(input, expectedTotalPaise: preview.totalPaise);

    expect(r.invoiceNo, 'CV/2627/00001');
    expect(await env.inv.batchStock(early), 13); // 7 loose from the earliest batch
    expect(await env.inv.batchStock(late_), 135); // whole strip from a batch with full strips
    final detail = (await billing.saleDetail(r.saleId))!;
    expect(detail.items.length, 2);
    expect(detail.items.map((i) => i.qtyLabel), ['7 tablets', '1 strip']);
    expect(detail.sale.totalPaise, preview.totalPaise);
    final itemsTotal = detail.items.fold<int>(0, (s, i) => s + i.item.amountPaise);
    expect(itemsTotal + detail.sale.roundOffPaise, detail.sale.totalPaise);
    final movements = await (env.db.select(env.db.stockMovements)
          ..where((m) => m.type.equalsValue(MovementType.sale)))
        .get();
    expect(movements.every((m) => m.refType == 'sale' && m.refId == r.saleId && m.opId == input.uuid), isTrue);
    expect((await env.inv.audit.verify()).ok, isTrue);
  });

  test('saving twice with the same uuid creates one bill', () async {
    await env.stockIn(dolo, 'A', DateTime(2027, 3, 31), 150);
    final input = BillInput(uuid: 'bill-1', lines: [strips(dolo, 1)]);
    final r1 = await billing.recordSale(input);
    final r2 = await billing.recordSale(input);
    expect(r2.replayed, isTrue);
    expect(r2.saleId, r1.saleId);
    expect(await env.db.sales.count().getSingle(), 1);
    expect(await env.inv.productStock(dolo), 135);
  });

  test('invoice numbers are consecutive and restart each financial year', () async {
    await env.stockIn(dolo, 'A', DateTime(2028, 3, 31), 150);
    final a = await billing.recordSale(BillInput(uuid: uuid.v4(), lines: [tablets(dolo, 1)]));
    final b = await billing.recordSale(BillInput(uuid: uuid.v4(), lines: [tablets(dolo, 1)]));
    now = DateTime(2027, 4, 1, 9);
    final c = await billing.recordSale(BillInput(uuid: uuid.v4(), lines: [tablets(dolo, 1)]));
    expect([a.invoiceNo, b.invoiceNo, c.invoiceNo], ['CV/2627/00001', 'CV/2627/00002', 'CV/2728/00001']);
  });

  test('invoice prefix comes from the shop profile', () async {
    await SettingsRepository(env.db).saveShopProfile(const ShopProfile(invoicePrefix: 'sm-x'));
    await env.stockIn(dolo, 'A', DateTime(2028), 150);
    final r = await billing.recordSale(BillInput(uuid: uuid.v4(), lines: [tablets(dolo, 1)]));
    expect(r.invoiceNo, 'SMX/2627/00001');
  });

  test('oversell blocks the whole bill; nothing is written', () async {
    await env.stockIn(dolo, 'A', DateTime(2027, 3, 31), 150);
    await env.stockIn(crocin, 'C', DateTime(2027, 3, 31), 5);
    final input = BillInput(uuid: uuid.v4(), lines: [strips(dolo, 1), tablets(crocin, 6)]);
    await expectLater(billing.recordSale(input), throwsA(isA<StockException>()));
    expect(await env.db.sales.count().getSingle(), 0);
    expect(await env.db.saleItems.count().getSingle(), 0);
    expect(await env.inv.productStock(dolo), 150);
    expect(await env.db.getSetting('invoice_seq_2627'), isNull, reason: 'no invoice number consumed');
  });

  test('stock changed between preview and save is detected', () async {
    await env.stockIn(dolo, 'A', DateTime(2027, 3, 31), 150, mrpPaise: 3000);
    final input = BillInput(uuid: uuid.v4(), lines: [strips(dolo, 1)]);
    final preview = await billing.price(input);
    // Meanwhile the cheaper stock is gone and a pricier batch is used instead.
    await env.inv.sell(opId: uuid.v4(), productId: dolo, qtyBase: 150, source: StockSource.manual);
    await env.stockIn(dolo, 'B', DateTime(2028, 3, 31), 150, mrpPaise: 3500);
    await expectLater(
      billing.recordSale(input, expectedTotalPaise: preview.totalPaise),
      throwsA(isA<BillChangedException>()),
    );
  });

  test('credit bill needs a customer and adds to their udhar', () async {
    await env.stockIn(dolo, 'A', DateTime(2027, 3, 31), 150);
    final parties = PartyRepository(env.db, env.inv.actor);
    await expectLater(
      billing.recordSale(BillInput(uuid: uuid.v4(), lines: [strips(dolo, 1)], paymentMode: PaymentMode.credit)),
      throwsA(isA<StockException>().having((e) => e.message, 'msg', contains('customer'))),
    );
    final c = await parties.saveCustomer(name: 'Ramesh Kumar', phone: '98765 43210');
    final r = await billing.recordSale(BillInput(
        uuid: uuid.v4(), lines: [strips(dolo, 2)], paymentMode: PaymentMode.credit, customerId: c.id));
    final due = (await parties.customersPage()).single;
    expect(due.duePaise, r.totalPaise);
    expect(due.customer.phone, '9876543210');
  });

  test('cancelling a bill restores stock, marks it cancelled and reverses udhar', () async {
    final b = await env.stockIn(dolo, 'A', DateTime(2027, 3, 31), 150);
    final parties = PartyRepository(env.db, env.inv.actor);
    final c = await parties.saveCustomer(name: 'Sita');
    final r = await billing.recordSale(BillInput(
        uuid: uuid.v4(), lines: [tablets(dolo, 9)], paymentMode: PaymentMode.credit, customerId: c.id));
    expect(await env.inv.batchStock(b), 141);

    await billing.cancelSale(r.saleId);

    expect(await env.inv.batchStock(b), 150);
    final detail = (await billing.saleDetail(r.saleId))!;
    expect(detail.isCancelled, isTrue);
    expect((await parties.customersPage()).single.duePaise, 0);
    await expectLater(billing.cancelSale(r.saleId), throwsA(isA<StockException>()));
    expect(await env.db.sales.count().getSingle(), 1, reason: 'nothing deleted');
  });

  test('"undo" right after a bill cancels that bill', () async {
    await env.stockIn(dolo, 'A', DateTime(2027, 3, 31), 150);
    final r = await billing.recordSale(BillInput(uuid: uuid.v4(), lines: [strips(dolo, 1)]));
    await env.inv.undo(opId: uuid.v4());
    expect(await env.inv.productStock(dolo), 150);
    expect((await billing.saleDetail(r.saleId))!.isCancelled, isTrue);
  });

  test('a crash mid-save leaves no partial bill or stock change', () async {
    await env.stockIn(dolo, 'A', DateTime(2027, 3, 31), 150);
    await expectLater(
      env.db.transaction(() async {
        await billing.recordSale(BillInput(uuid: uuid.v4(), lines: [strips(dolo, 2)]));
        throw StateError('process killed');
      }),
      throwsStateError,
    );
    expect(await env.inv.productStock(dolo), 150);
    expect(await env.db.sales.count().getSingle(), 0);
    expect(await env.db.saleItems.count().getSingle(), 0);
    expect(await env.db.auditLog.count().getSingle(), 1, reason: 'only the purchase audit row');
  });

  test('bills list search by invoice number and customer', () async {
    await env.stockIn(dolo, 'A', DateTime(2028), 150);
    final c = await PartyRepository(env.db, env.inv.actor).saveCustomer(name: 'Anita Verma', phone: '9000000001');
    await billing.recordSale(BillInput(uuid: uuid.v4(), lines: [tablets(dolo, 1)]));
    await billing.recordSale(BillInput(uuid: uuid.v4(), lines: [tablets(dolo, 1)], customerId: c.id));
    expect((await billing.salesPage()).length, 2);
    expect((await billing.salesPage(query: '00002')).single.customerName, 'Anita Verma');
    expect((await billing.salesPage(query: 'verma')).length, 1);
    expect((await billing.salesPage(query: '9000')).length, 1);
    expect((await billing.salesPage(query: 'zzz')), isEmpty);
  });
}
