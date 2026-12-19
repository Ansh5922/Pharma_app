import 'package:chemist_voice/core/db/app_database.dart';
import 'package:chemist_voice/features/inventory/data/inventory_service.dart';
import 'package:chemist_voice/features/inventory/data/product_repository.dart';
import 'package:chemist_voice/features/inventory/domain/pack_units.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';

import '../helpers/test_db.dart';

void main() {
  late TestEnv env;
  late ProductRepository repo;

  setUp(() async {
    env = await TestEnv.create();
    repo = ProductRepository(env.db, env.inv.actor);
  });
  tearDown(() => env.close());

  ProductForm form({int? id, String name = 'Zerodol-SP', String base = 'tablet', int per = 10, int threshold = 0, String? barcode}) =>
      ProductForm(
        id: id, name: name, strength: '', form: 'tablet', composition: 'Aceclofenac + Paracetamol',
        rack: 'A3', lowStockThreshold: threshold, barcode: barcode,
        pack: PackUnits.standard(base: base, perStrip: per, stripsPerBox: 10),
      );

  test('creates a product with pack levels and an audit row', () async {
    final id = await repo.save(form());
    final d = (await repo.detail(id))!;
    expect(d.product.nameNorm, 'zerodol sp');
    expect(d.product.compositionNorm, 'aceclofenac paracetamol');
    expect(d.pack.levels.map((l) => (l.name, l.unitsPer)), [('tablet', 1), ('strip', 10), ('box', 100)]);
    final audit = await env.db.select(env.db.auditLog).get();
    expect(audit.single.action, 'product.create');
  });

  test('editing pack size keeps stock in base units', () async {
    final id = await repo.save(form());
    await env.stockIn(id, 'Z1', DateTime(2028), 25);
    await repo.save(form(id: id, per: 15));
    final d = (await repo.detail(id))!;
    expect(d.stock, 25);
    expect(d.pack.format(d.stock), '1 strip + 10 tablets');
  });

  test('base unit cannot change after stock exists', () async {
    final id = await repo.save(form());
    await env.stockIn(id, 'Z1', DateTime(2028), 25);
    await expectLater(repo.save(form(id: id, base: 'capsule')), throwsA(isA<StockException>()));
  });

  test('a barcode can only belong to one product', () async {
    final a = await repo.save(form(name: 'A', barcode: '890111'));
    final b = await repo.save(form(name: 'B'));
    await expectLater(repo.linkBarcode(b, '890111'), throwsA(isA<StockException>()));
    expect((await repo.byBarcode('890111'))!.id, a);
    await repo.linkBarcode(b, '890222');
    expect((await repo.byBarcode('890222'))!.id, b);
  });

  test('paged list shows stock, nearest expiry, flags and filters', () async {
    final a = await repo.save(form(name: 'Alpha', threshold: 20));
    final b = await repo.save(form(name: 'Beta'));
    await repo.save(form(name: 'Gamma'));
    await env.stockIn(a, 'A1', DateTime(2027, 5, 31), 15);
    await env.stockIn(a, 'A2', DateTime(2027, 2, 28), 3);
    await env.stockIn(b, 'B1', DateTime(2028, 1, 31), 50);
    await env.inv.addStock(opId: uuid.v4(), productId: b, qtyBase: 10, source: StockSource.voice);

    final all = await repo.page();
    expect(all.map((p) => p.product.name), ['Alpha', 'Beta', 'Gamma']);
    expect(all[0].stock, 18);
    expect(all[0].nearestExpiry, DateTime(2027, 2, 28));
    expect(all[0].isLow, isTrue);
    expect(all[1].needsVerification, isTrue);

    expect((await repo.page(filter: ProductFilter.lowStock)).map((p) => p.product.name), ['Alpha']);
    expect((await repo.page(filter: ProductFilter.outOfStock)).map((p) => p.product.name), ['Gamma']);
    expect((await repo.page(filter: ProductFilter.needsVerification)).map((p) => p.product.name), ['Beta']);
    expect((await repo.page(offset: 1, limit: 1)).single.product.name, 'Beta');
    expect((await repo.byIds([b, a])).map((p) => p.product.name), ['Beta', 'Alpha']);
  });

  test('watchDetail emits again after a sale', () async {
    final id = await repo.save(form());
    await env.stockIn(id, 'Z1', DateTime(2028), 30);
    final stream = repo.watchDetail(id).map((d) => d!.stock);
    final expectation = expectLater(stream, emitsInOrder([30, 28]));
    await Future<void>.delayed(const Duration(milliseconds: 50));
    await env.inv.sell(opId: uuid.v4(), productId: id, qtyBase: 2, source: StockSource.manual);
    await expectation;
  });

  test('search index loads all active products', () async {
    await repo.save(form(name: 'Alpha'));
    await repo.save(form(name: 'Beta'));
    final idx = await repo.loadSearchIndex();
    expect(idx.length, 2);
    expect(idx.search('alp').single.entry.name, 'Alpha');
  });

  group('batch verification (voice-added stock)', () {
    test('verifying fills in batch details and clears the flag', () async {
      final id = await repo.save(form());
      final r = await env.inv.addStock(opId: uuid.v4(), productId: id, qtyBase: 20, source: StockSource.voice);
      final batchId = r.changes.single.batchId;
      await env.inv.updateBatch(
          opId: uuid.v4(), batchId: batchId, batchNo: 'zx901', expiry: DateTime(2028, 1, 31),
          mrpPaise: 5000, purchaseRatePaise: 3500);
      final b = (await repo.detail(id))!.batches.single;
      expect(b.batch.batchNo, 'ZX901');
      expect(b.batch.needsVerification, isFalse);
      expect(b.qty, 20);
      final last = await (env.db.select(env.db.auditLog)..orderBy([(a) => OrderingTerm.desc(a.id)])..limit(1)).getSingle();
      expect(last.action, 'batch.verify');
    });

    test('verifying into an existing batch number merges stock via movements', () async {
      final id = await repo.save(form());
      final real = await env.stockIn(id, 'R1', DateTime(2028), 30);
      final r = await env.inv.addStock(opId: uuid.v4(), productId: id, qtyBase: 20, source: StockSource.voice);
      // addStock went to the latest batch (R1) since one existed; create a placeholder explicitly:
      expect(r.changes.single.batchId, real);
      final id2 = await repo.save(form(name: 'Other'));
      final ph = (await env.inv.addStock(opId: uuid.v4(), productId: id2, qtyBase: 12, source: StockSource.voice))
          .changes.single.batchId;
      final real2 = await env.stockIn(id2, 'K9', DateTime(2028), 5);

      await expectLater(
        env.inv.updateBatch(opId: uuid.v4(), batchId: ph, batchNo: 'k9', expiry: DateTime(2028), mrpPaise: 1, purchaseRatePaise: 1),
        throwsA(isA<BatchExistsException>()),
      );
      final res = await env.inv.updateBatch(
          opId: uuid.v4(), batchId: ph, batchNo: 'k9', expiry: DateTime(2028), mrpPaise: 100, purchaseRatePaise: 50,
          mergeIfExists: true);
      expect(res.merged, isTrue);
      expect(await env.inv.batchStock(ph), 0);
      expect(await env.inv.batchStock(real2), 17);
      expect(await env.inv.productStock(id2), 17);
      expect((await env.inv.audit.verify()).ok, isTrue);
    });
  });
}
