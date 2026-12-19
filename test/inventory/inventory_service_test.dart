import 'package:chemist_voice/core/audit/audit_logger.dart';
import 'package:chemist_voice/core/db/app_database.dart';
import 'package:chemist_voice/features/inventory/data/inventory_service.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';

import '../helpers/test_db.dart';

void main() {
  late TestEnv env;
  late int dolo;

  setUp(() async {
    env = await TestEnv.create();
    dolo = await env.product('Dolo', strength: '650', perStrip: 15);
  });
  tearDown(() => env.close());

  group('purchase', () {
    test('records purchase, items, batch and movement atomically', () async {
      final b = await env.stockIn(dolo, 'dl001', DateTime(2027, 8, 31), 150);
      expect(await env.inv.productStock(dolo), 150);
      final batch = await (env.db.select(env.db.batches)..where((x) => x.id.equals(b))).getSingle();
      expect(batch.batchNo, 'DL001', reason: 'batch numbers are upper-cased');
      expect(await env.db.purchaseItems.count().getSingle(), 1);
    });

    test('free quantity is added to stock', () async {
      await env.inv.recordPurchase(PurchaseDraft(
        uuid: uuid.v4(), totalPaise: 0, source: StockSource.manual,
        lines: [
          PurchaseLineDraft(productId: dolo, batchNo: 'X', expiry: DateTime(2028), qtyBase: 150,
              freeBase: 15, ratePaise: 2000, mrpPaise: 3000, pricePackUnits: 15, amountPaise: 20000),
        ],
      ));
      expect(await env.inv.productStock(dolo), 165);
    });

    test('a bad line rolls back the whole purchase', () async {
      final crocin = await env.product('Crocin');
      final draft = PurchaseDraft(
        uuid: uuid.v4(), totalPaise: 0, source: StockSource.image,
        lines: [
          PurchaseLineDraft(productId: dolo, batchNo: 'A1', expiry: DateTime(2028), qtyBase: 30,
              ratePaise: 1, mrpPaise: 1, pricePackUnits: 15, amountPaise: 1),
          // product 9999 does not exist -> FK violation mid-transaction
          PurchaseLineDraft(productId: 9999, batchNo: 'A2', expiry: DateTime(2028), qtyBase: 10,
              ratePaise: 1, mrpPaise: 1, pricePackUnits: 10, amountPaise: 1),
        ],
      );
      await expectLater(env.inv.recordPurchase(draft), throwsA(anything));
      expect(await env.inv.productStock(dolo), 0);
      expect(await env.inv.productStock(crocin), 0);
      expect(await env.db.purchases.count().getSingle(), 0);
      expect(await env.db.batches.count().getSingle(), 0);
      expect(await env.db.auditLog.count().getSingle(), 0);
    });

    test('is idempotent on uuid', () async {
      final draft = PurchaseDraft(
        uuid: 'fixed-uuid', totalPaise: 0, source: StockSource.manual,
        lines: [
          PurchaseLineDraft(productId: dolo, batchNo: 'A', expiry: DateTime(2028), qtyBase: 30,
              ratePaise: 1, mrpPaise: 1, pricePackUnits: 15, amountPaise: 1),
        ],
      );
      final r1 = await env.inv.recordPurchase(draft);
      final r2 = await env.inv.recordPurchase(draft);
      expect(r2.replayed, isTrue);
      expect(r2.purchaseId, r1.purchaseId);
      expect(await env.inv.productStock(dolo), 30);
    });

    test('validation: missing batch number', () async {
      await expectLater(
        env.inv.recordPurchase(PurchaseDraft(uuid: uuid.v4(), totalPaise: 0, source: StockSource.manual, lines: [
          PurchaseLineDraft(productId: dolo, batchNo: ' ', expiry: DateTime(2028), qtyBase: 1,
              ratePaise: 1, mrpPaise: 1, pricePackUnits: 1, amountPaise: 1),
        ])),
        throwsA(isA<StockException>()),
      );
    });
  });

  group('sell (FEFO)', () {
    test('deducts from earliest expiry and spills over', () async {
      final late_ = await env.stockIn(dolo, 'LATE', DateTime(2028, 1, 31), 30);
      final early = await env.stockIn(dolo, 'EARLY', DateTime(2027, 2, 28), 5);
      final r = await env.inv.sell(opId: uuid.v4(), productId: dolo, qtyBase: 8, source: StockSource.voice);
      expect(r.changes.map((c) => (c.batchId, c.qtyDelta)), [(early, -5), (late_, -3)]);
      expect(await env.inv.batchStock(early), 0);
      expect(await env.inv.batchStock(late_), 27);
      expect(r.newStockByProduct[dolo], 27);
    });

    test('selling more than available is blocked and writes nothing', () async {
      await env.stockIn(dolo, 'A', DateTime(2027, 2, 28), 5);
      final movesBefore = await env.db.stockMovements.count().getSingle();
      await expectLater(
        env.inv.sell(opId: uuid.v4(), productId: dolo, qtyBase: 6, source: StockSource.manual, unitLabel: 'tablets'),
        throwsA(isA<InsufficientStockException>().having((e) => e.message, 'msg', 'Only 5 tablets in stock, cannot sell 6')),
      );
      expect(await env.db.stockMovements.count().getSingle(), movesBefore);
      expect(await env.inv.productStock(dolo), 5);
    });

    test('expired stock is not sold', () async {
      await env.stockIn(dolo, 'OLD', DateTime(2026, 10, 31), 15);
      await expectLater(
        env.inv.sell(opId: uuid.v4(), productId: dolo, qtyBase: 1, source: StockSource.manual),
        throwsA(isA<InsufficientStockException>().having((e) => e.expired, 'expired', 15)),
      );
    });

    test('explicit batch selection', () async {
      final a = await env.stockIn(dolo, 'A', DateTime(2027, 2, 28), 10);
      final b = await env.stockIn(dolo, 'B', DateTime(2028, 2, 28), 10);
      await env.inv.sell(opId: uuid.v4(), productId: dolo, qtyBase: 4, source: StockSource.manual, batchId: b);
      expect(await env.inv.batchStock(a), 10);
      expect(await env.inv.batchStock(b), 6);
    });

    test('same opId twice applies once (idempotent)', () async {
      await env.stockIn(dolo, 'A', DateTime(2027, 2, 28), 10);
      const op = 'sale-op-1';
      await env.inv.sell(opId: op, productId: dolo, qtyBase: 2, source: StockSource.voice);
      final again = await env.inv.sell(opId: op, productId: dolo, qtyBase: 2, source: StockSource.voice);
      expect(again.replayed, isTrue);
      expect(await env.inv.productStock(dolo), 8);
    });

    test('increments sale count for matcher boosting', () async {
      await env.stockIn(dolo, 'A', DateTime(2027, 2, 28), 10);
      await env.inv.sell(opId: uuid.v4(), productId: dolo, qtyBase: 1, source: StockSource.manual);
      await env.inv.sell(opId: uuid.v4(), productId: dolo, qtyBase: 1, source: StockSource.manual);
      final p = await (env.db.select(env.db.products)..where((x) => x.id.equals(dolo))).getSingle();
      expect(p.saleCount, 2);
    });
  });

  group('addStock (voice style)', () {
    test('goes to latest batch and flags it for verification', () async {
      await env.stockIn(dolo, 'OLD', DateTime(2027, 2, 28), 15);
      final newest = await env.stockIn(dolo, 'NEW', DateTime(2028, 2, 28), 15);
      final r = await env.inv.addStock(
        opId: uuid.v4(), productId: dolo, qtyBase: 150, source: StockSource.voice,
        evidence: const Evidence(transcript: 'dolo 650 das patta add karo', confidence: 0.93),
      );
      expect(r.changes.single.batchId, newest);
      final b = await (env.db.select(env.db.batches)..where((x) => x.id.equals(newest))).getSingle();
      expect(b.needsVerification, isTrue);
      expect(await env.inv.productStock(dolo), 180);
      final audit = await (env.db.select(env.db.auditLog)..orderBy([(a) => OrderingTerm.desc(a.id)])..limit(1)).getSingle();
      expect(audit.transcript, 'dolo 650 das patta add karo');
      expect(audit.confidence, 0.93);
      expect(audit.source, 'voice');
    });

    test('creates an UNVERIFIED placeholder batch when none exist', () async {
      await env.inv.addStock(opId: uuid.v4(), productId: dolo, qtyBase: 15, source: StockSource.voice);
      final b = await env.db.select(env.db.batches).getSingle();
      expect(b.batchNo, 'UNVERIFIED');
      expect(b.expiry, isNull);
      expect(b.needsVerification, isTrue);
    });

    test('a later invoice purchase of the same batch clears the flag', () async {
      await env.inv.addStock(opId: uuid.v4(), productId: dolo, qtyBase: 15, source: StockSource.voice);
      await env.stockIn(dolo, 'UNVERIFIED', DateTime(2028), 15);
      final b = await env.db.select(env.db.batches).getSingle();
      expect(b.needsVerification, isFalse);
    });

    test('rejects zero quantity', () async {
      await expectLater(
        env.inv.addStock(opId: uuid.v4(), productId: dolo, qtyBase: 0, source: StockSource.voice),
        throwsA(isA<StockException>()),
      );
    });
  });

  group('undo', () {
    test('undo last sale restores exact per-batch stock', () async {
      final a = await env.stockIn(dolo, 'A', DateTime(2027, 2, 28), 5);
      final b = await env.stockIn(dolo, 'B', DateTime(2028, 2, 28), 30);
      await env.inv.sell(opId: uuid.v4(), productId: dolo, qtyBase: 7, source: StockSource.voice);
      expect(await env.inv.batchStock(a), 0);
      expect(await env.inv.batchStock(b), 28);

      final u = await env.inv.undo(opId: uuid.v4(), source: StockSource.voice);
      expect(u.totalDelta, 7);
      expect(await env.inv.batchStock(a), 5);
      expect(await env.inv.batchStock(b), 30);
    });

    test('undo writes reversing movements; nothing is deleted', () async {
      await env.stockIn(dolo, 'A', DateTime(2027, 2, 28), 10);
      await env.inv.sell(opId: uuid.v4(), productId: dolo, qtyBase: 2, source: StockSource.voice);
      final before = await env.db.stockMovements.count().getSingle();
      await env.inv.undo(opId: uuid.v4());
      expect(await env.db.stockMovements.count().getSingle(), before + 1);
      final last = await (env.db.select(env.db.stockMovements)..orderBy([(m) => OrderingTerm.desc(m.id)])..limit(1)).getSingle();
      expect(last.type, MovementType.undo);
      expect(last.qtyDelta, 2);
    });

    test('second undo reaches the previous operation, not the undo itself', () async {
      await env.stockIn(dolo, 'A', DateTime(2027, 2, 28), 10);
      await env.inv.sell(opId: uuid.v4(), productId: dolo, qtyBase: 2, source: StockSource.voice);
      await env.inv.undo(opId: uuid.v4());
      expect(await env.inv.productStock(dolo), 10);
      await env.inv.undo(opId: uuid.v4()); // undoes the purchase
      expect(await env.inv.productStock(dolo), 0);
      expect(() => env.inv.undo(opId: uuid.v4()), throwsA(isA<NothingToUndoException>()));
    });

    test('cannot undo the same operation twice', () async {
      await env.stockIn(dolo, 'A', DateTime(2027, 2, 28), 10);
      const sale = 'sale-x';
      await env.inv.sell(opId: sale, productId: dolo, qtyBase: 2, source: StockSource.voice);
      await env.inv.undo(opId: uuid.v4(), targetOpId: sale);
      await expectLater(env.inv.undo(opId: uuid.v4(), targetOpId: sale), throwsA(isA<AlreadyUndoneException>()));
      expect(await env.inv.productStock(dolo), 10);
    });

    test('cannot undo a purchase whose stock was already sold', () async {
      await env.stockIn(dolo, 'A', DateTime(2027, 2, 28), 10);
      final p = (await env.inv.lastUndoableOp())!.opId;
      await env.inv.sell(opId: uuid.v4(), productId: dolo, qtyBase: 4, source: StockSource.manual);
      await expectLater(env.inv.undo(opId: uuid.v4(), targetOpId: p),
          throwsA(isA<StockException>().having((e) => e.message, 'msg', contains('already sold'))));
      expect(await env.inv.productStock(dolo), 6);
    });

    test('undo of a purchase marks it cancelled', () async {
      await env.stockIn(dolo, 'A', DateTime(2027, 2, 28), 10);
      await env.inv.undo(opId: uuid.v4());
      final p = await env.db.select(env.db.purchases).getSingle();
      expect(p.status, PurchaseStatus.cancelled);
    });

    test('undo is per user', () async {
      await env.stockIn(dolo, 'A', DateTime(2027, 2, 28), 10);
      final staff = await (env.db.select(env.db.users)..where((u) => u.role.equalsValue(UserRole.staff))).getSingle();
      final staffInv = InventoryService(env.db, ActorContext(userId: staff.id, deviceId: 'd'), clock: () => testToday);
      expect(await staffInv.lastUndoableOp(), isNull);
    });
  });

  group('adjust', () {
    test('requires reason text for "other"', () async {
      final b = await env.stockIn(dolo, 'A', DateTime(2027, 2, 28), 10);
      await expectLater(
        env.inv.adjust(opId: uuid.v4(), batchId: b, qtyDelta: -1, reason: AdjustReason.other),
        throwsA(isA<StockException>()),
      );
    });

    test('damage removes stock and stores reason', () async {
      final b = await env.stockIn(dolo, 'A', DateTime(2027, 2, 28), 10);
      await env.inv.adjust(opId: uuid.v4(), batchId: b, qtyDelta: -3, reason: AdjustReason.damage, note: 'wet');
      expect(await env.inv.batchStock(b), 7);
      final m = await (env.db.select(env.db.stockMovements)..where((x) => x.type.equalsValue(MovementType.adjustment))).getSingle();
      expect(m.reason, 'damage: wet');
    });

    test('cannot adjust below zero', () async {
      final b = await env.stockIn(dolo, 'A', DateTime(2027, 2, 28), 10);
      await expectLater(
        env.inv.adjust(opId: uuid.v4(), batchId: b, qtyDelta: -11, reason: AdjustReason.countCorrection),
        throwsA(isA<StockException>()),
      );
      expect(await env.inv.batchStock(b), 10);
    });
  });

  group('append-only ledger', () {
    test('UPDATE and DELETE on stock_movements are rejected by the database', () async {
      await env.stockIn(dolo, 'A', DateTime(2027, 2, 28), 10);
      await expectLater(env.db.customStatement('UPDATE stock_movements SET qty_delta = 999'), throwsA(anything));
      await expectLater(env.db.customStatement('DELETE FROM stock_movements'), throwsA(anything));
      await expectLater(env.db.customStatement('DELETE FROM audit_log'), throwsA(anything));
      expect(await env.inv.productStock(dolo), 10);
    });
  });

  group('audit chain', () {
    test('every write appends a linked, verifiable row', () async {
      final b = await env.stockIn(dolo, 'A', DateTime(2027, 2, 28), 10);
      await env.inv.sell(opId: uuid.v4(), productId: dolo, qtyBase: 2, source: StockSource.voice);
      await env.inv.adjust(opId: uuid.v4(), batchId: b, qtyDelta: -1, reason: AdjustReason.damage);
      await env.inv.undo(opId: uuid.v4());
      final rows = await (env.db.select(env.db.auditLog)..orderBy([(a) => OrderingTerm.asc(a.id)])).get();
      expect(rows.length, 4);
      expect(rows.first.prevHash, kGenesisHash);
      for (var i = 1; i < rows.length; i++) {
        expect(rows[i].prevHash, rows[i - 1].hash);
      }
      final v = await env.inv.audit.verify(pageSize: 2);
      expect(v.ok, isTrue);
      expect(v.checked, 4);
    });

    test('tampering is detected', () async {
      await env.stockIn(dolo, 'A', DateTime(2027, 2, 28), 10);
      await env.inv.sell(opId: uuid.v4(), productId: dolo, qtyBase: 2, source: StockSource.voice);
      // Simulate an attacker with raw file access who drops the guard trigger.
      await env.db.customStatement('DROP TRIGGER trg_audit_log_no_update');
      final second = await (env.db.select(env.db.auditLog)..orderBy([(a) => OrderingTerm.desc(a.id)])..limit(1)).getSingle();
      await env.db.customStatement("UPDATE audit_log SET after_json = '{}' WHERE id = ${second.id}");
      final v = await env.inv.audit.verify();
      expect(v.ok, isFalse);
      expect(v.firstBadId, second.id);
    });
  });

  test('a failure mid-transaction leaves no partial stock change (process-death safety)', () async {
    await env.stockIn(dolo, 'A', DateTime(2027, 2, 28), 5);
    await env.stockIn(dolo, 'B', DateTime(2028, 2, 28), 5);
    final moves = await env.db.stockMovements.count().getSingle();
    await expectLater(
      env.db.transaction(() async {
        await env.inv.sell(opId: uuid.v4(), productId: dolo, qtyBase: 7, source: StockSource.manual);
        throw StateError('app killed here');
      }),
      throwsStateError,
    );
    expect(await env.db.stockMovements.count().getSingle(), moves);
    expect(await env.inv.productStock(dolo), 10);
  });
}
