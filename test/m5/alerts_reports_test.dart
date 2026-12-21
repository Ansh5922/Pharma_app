import 'package:chemist_voice/core/db/app_database.dart';
import 'package:chemist_voice/features/alerts/data/alert_notifier.dart';
import 'package:chemist_voice/features/alerts/data/alerts_repository.dart';
import 'package:chemist_voice/features/billing/data/billing_service.dart';
import 'package:chemist_voice/features/billing/domain/bill_models.dart';
import 'package:chemist_voice/features/inventory/data/product_repository.dart';
import 'package:chemist_voice/features/parties/data/party_repository.dart';
import 'package:chemist_voice/features/reports/data/reports_repository.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';

import '../helpers/test_db.dart';

class FakePoster implements AlertPoster {
  bool allowed = true;
  bool asked = false;
  final posts = <(String, String)>[];
  @override
  Future<void> init(void Function(String? payload) onTap) async {}
  @override
  Future<String?> launchPayload() async => null;
  @override
  Future<bool> enabled() async => allowed;
  @override
  Future<bool> requestPermission() async {
    asked = true;
    return allowed;
  }

  @override
  Future<void> post({required int id, required String title, required String body, String? payload}) async =>
      posts.add((title, body));
}

void main() {
  late TestEnv env;
  late ProductRepository products;
  var now = testToday;

  setUp(() async {
    now = testToday;
    env = await TestEnv.create(clock: () => now);
    products = ProductRepository(env.db, env.inv.actor);
  });
  tearDown(() => env.close());

  Future<void> threshold(int productId, int units) => (env.db.update(env.db.products)..where((p) => p.id.equals(productId)))
      .write(ProductsCompanion(lowStockThreshold: Value(units)));

  group('alerts', () {
    test('low stock uses the per-product threshold and flags sold-out items', () async {
      final dolo = await env.product('Dolo', strength: '650', perStrip: 15);
      final crocin = await env.product('Crocin', perStrip: 10);
      final pan = await env.product('Pan', strength: '40');
      await env.product('Never stocked'); // no threshold, never sold: not an alert
      await env.stockIn(dolo, 'D1', DateTime(2028, 1, 31), 20, packUnits: 15);
      await threshold(dolo, 30);
      final c = await env.stockIn(crocin, 'C1', DateTime(2028, 1, 31), 10);
      await env.inv.sell(opId: uuid.v4(), productId: crocin, qtyBase: 10, source: StockSource.manual, batchId: c);
      await env.stockIn(pan, 'P1', DateTime(2028, 1, 31), 100);
      await threshold(pan, 30); // above threshold: fine

      final alerts = AlertsRepository(env.db, products, clock: () => now);
      final low = await alerts.lowStock();
      expect(low.map((a) => a.name), ['Crocin', 'Dolo 650'], reason: 'out of stock first');
      expect(low.first.isOut, isTrue);
      expect(low.first.stockLabel, 'Out of stock');
      expect(low.last.stockLabel, contains('left'));
      expect(low.last.thresholdLabel, startsWith('Alert at'));
    });

    test('expiry within 90 days, expired first, only batches with stock', () async {
      final p = await env.product('Amox');
      await env.stockIn(p, 'OLD', DateTime(2026, 11, 30), 10, mrpPaise: 1000, packUnits: 10);
      await env.stockIn(p, 'SOON', DateTime(2027, 2, 28), 25, mrpPaise: 1000, packUnits: 10);
      await env.stockIn(p, 'LATE', DateTime(2027, 6, 30), 10);
      final gone = await env.stockIn(p, 'GONE', DateTime(2027, 1, 31), 5);
      await env.inv.adjust(opId: uuid.v4(), batchId: gone, qtyDelta: -5, reason: AdjustReason.damage);

      final alerts = AlertsRepository(env.db, products, clock: () => now);
      final exp = await alerts.expiring();
      expect(exp.map((e) => e.batchNo), ['OLD', 'SOON']);
      expect(exp.first.expired, isTrue);
      expect(exp.last.expired, isFalse);
      expect(exp.last.mrpValuePaise, 2500, reason: '25 tablets at ₹10 per strip of 10');
      final counts = await alerts.counts();
      expect((counts.expired, counts.expiring), (1, 1));
    });

    test('daily notification is posted once a day, only when on and allowed', () async {
      final p = await env.product('Dolo');
      await env.stockIn(p, 'A', DateTime(2027, 1, 31), 10);
      final poster = FakePoster();
      final n = AlertNotifier(env.db, AlertsRepository(env.db, products, clock: () => now), poster, clock: () => now);

      expect(await n.maybeNotify(), isNotNull);
      expect(poster.posts.single.$1, contains('expire'));
      expect(await n.maybeNotify(), isNull, reason: 'already posted today');
      now = now.add(const Duration(days: 1));
      expect(await n.maybeNotify(), isNotNull);
      expect(poster.posts.length, 2);

      await n.setOn(false);
      now = now.add(const Duration(days: 1));
      expect(await n.maybeNotify(), isNull);

      poster.allowed = false;
      expect(await n.setOn(true), isFalse);
      expect(poster.asked, isTrue);
      expect(await n.maybeNotify(), isNull, reason: 'never posts without permission');
      expect(poster.posts.length, 2);
    });

    test('nothing to say means no notification', () async {
      final poster = FakePoster();
      final n = AlertNotifier(env.db, AlertsRepository(env.db, products, clock: () => now), poster, clock: () => now);
      expect(await n.maybeNotify(), isNull);
      expect(poster.posts, isEmpty);
    });
  });

  group('reports', () {
    late BillingService billing;
    late int dolo, crocin;

    setUp(() async {
      billing = BillingService(env.db, env.inv, clock: () => now);
      dolo = await env.product('Dolo', strength: '650', perStrip: 15);
      crocin = await env.product('Crocin', perStrip: 10);
      // Dolo: MRP ₹30 / strip of 15, bought at ₹20 / strip.
      await env.stockIn(dolo, 'D1', DateTime(2028, 1, 31), 150, mrpPaise: 3000, ratePaise: 2000, packUnits: 15);
      // Crocin: purchase rate unknown.
      await env.stockIn(crocin, 'C1', DateTime(2028, 1, 31), 100, mrpPaise: 2000, ratePaise: 0, packUnits: 10);
    });

    BillLineInput strips(int p, int n, int per) => BillLineInput(productId: p, unitName: 'strip', unitsPer: per, qty: n);

    test('sales, payment split, profit and top items; cancelled bills excluded', () async {
      final a = await billing.recordSale(BillInput(uuid: uuid.v4(), lines: [strips(dolo, 2, 15)]));
      final b = await billing.recordSale(
          BillInput(uuid: uuid.v4(), lines: [strips(crocin, 1, 10)], paymentMode: PaymentMode.upi));
      final c = await billing.recordSale(BillInput(uuid: uuid.v4(), lines: [strips(dolo, 1, 15)]));
      await billing.cancelSale(c.saleId);
      now = now.subtract(const Duration(days: 40)); // last month: outside "this month"
      await billing.recordSale(BillInput(uuid: uuid.v4(), lines: [strips(dolo, 5, 15)]));
      now = testToday;

      final r = ReportsRepository(env.db, products, clock: () => now);
      final (from, to) = r.range(ReportPeriod.month);
      final s = await r.summary(from, to);
      expect(s.bills, 2);
      expect(s.totalPaise, a.totalPaise + b.totalPaise);
      expect(s.byMode[PaymentMode.cash], a.totalPaise);
      expect(s.byMode[PaymentMode.upi], b.totalPaise);
      expect(s.cancelled, 1);
      expect(s.itemsWithoutCost, 1, reason: 'crocin has no purchase rate');
      final detail = (await billing.saleDetail(a.saleId))!;
      final taxable = detail.items.fold<int>(0, (t, i) => t + i.item.taxablePaise);
      expect(s.profitPaise, taxable - 4000, reason: 'two strips bought at ₹20 each');
      expect(s.marginBp, greaterThan(0));

      final top = await r.topItems(from, to);
      expect(top.first.name, 'Dolo 650');
      expect(top.first.qtyLabel, '2 strips');
      expect(top.first.profitPaise, taxable - 4000);
      expect(top.last.profitPaise, isNull);

      final (tf, tt) = r.range(ReportPeriod.today);
      expect((await r.summary(tf, tt)).bills, 2);
    });

    test('stock value at purchase rate and MRP', () async {
      final r = ReportsRepository(env.db, products, clock: () => now);
      final v = await r.stockValue();
      expect(v.products, 2);
      expect(v.costPaise, 20000, reason: '10 strips of Dolo at ₹20');
      expect(v.mrpPaise, 30000 + 20000);
      expect(v.batchesWithoutCost, 1);
    });

    test('week starts on Monday', () {
      final (from, to) = periodRange(ReportPeriod.week, DateTime(2026, 12, 19, 10)); // a Saturday
      expect(from, DateTime(2026, 12, 14));
      expect(to, DateTime(2026, 12, 20));
    });
  });

  test('credit sales feed the khata summary used on the customers screen', () async {
    final billing = BillingService(env.db, env.inv, clock: () => now);
    final p = await env.product('Dolo', perStrip: 10);
    await env.stockIn(p, 'A', DateTime(2028, 1, 31), 100);
    final c = await PartyRepository(env.db, env.inv.actor).saveCustomer(name: 'Ram');
    await billing.recordSale(BillInput(
      uuid: uuid.v4(),
      lines: [BillLineInput(productId: p, unitName: 'strip', unitsPer: 10, qty: 1)],
      paymentMode: PaymentMode.credit,
      customerId: c.id,
    ));
    final r = ReportsRepository(env.db, products, clock: () => now);
    final (f, t) = r.range(ReportPeriod.today);
    expect((await r.summary(f, t)).byMode[PaymentMode.credit], greaterThan(0));
  });
}
