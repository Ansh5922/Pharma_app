import 'package:chemist_voice/core/db/app_database.dart';
import 'package:chemist_voice/features/inventory/domain/stock_models.dart';
import 'package:flutter_test/flutter_test.dart';

BatchStock b(int id, DateTime? expiry, int qty) => BatchStock(
      StockBatch(
        id: id, productId: 1, batchNo: 'B$id', expiry: expiry, mrpPaise: 0,
        purchaseRatePaise: 0, pricePackUnits: 1, needsVerification: false,
        createdAt: DateTime(2026),
      ),
      qty,
    );

void main() {
  final today = DateTime(2026, 12, 19);

  test('takes earliest expiry first', () {
    final r = allocateFefo([b(1, DateTime(2027, 6, 30), 10), b(2, DateTime(2027, 3, 31), 10)], 4, today);
    expect(r, [const Allocation(2, 4)]);
  });

  test('spills into the next batch', () {
    final r = allocateFefo([b(1, DateTime(2027, 6, 30), 10), b(2, DateTime(2027, 3, 31), 3)], 7, today);
    expect(r, [const Allocation(2, 3), const Allocation(1, 4)]);
  });

  test('skips empty batches and undated go last', () {
    final r = allocateFefo([b(1, null, 10), b(2, DateTime(2027, 1, 31), 0), b(3, DateTime(2028, 1, 31), 2)], 5, today);
    expect(r, [const Allocation(3, 2), const Allocation(1, 3)]);
  });

  test('expired batches are never sold, error explains why', () {
    final batches = [b(1, DateTime(2026, 11, 30), 20), b(2, DateTime(2027, 5, 31), 3)];
    expect(allocateFefo(batches, 3, today), [const Allocation(2, 3)]);
    expect(
      () => allocateFefo(batches, 5, today, unitLabel: 'tablets'),
      throwsA(isA<InsufficientStockException>()
          .having((e) => e.available, 'available', 3)
          .having((e) => e.expired, 'expired', 20)
          .having((e) => e.message, 'message', contains('expired'))),
    );
  });

  test('batch expiring today is still sellable', () {
    expect(allocateFefo([b(1, DateTime(2026, 12, 19), 5)], 5, today), [const Allocation(1, 5)]);
  });

  test('oversell blocked, zero/negative rejected', () {
    expect(() => allocateFefo([b(1, DateTime(2027), 5)], 6, today),
        throwsA(isA<InsufficientStockException>().having((e) => e.available, 'available', 5)));
    expect(() => allocateFefo([b(1, DateTime(2027), 5)], 0, today), throwsA(isA<StockException>()));
    expect(() => allocateFefo([], 1, today), throwsA(isA<InsufficientStockException>()));
  });

  group('whole packs (strips) never span batches', () {
    test('1 strip skips loose tablets left in the earlier batch', () {
      // Batch 1 (earlier) has 4 loose tablets, batch 2 has full strips of 15.
      final r = allocateFefo([b(1, DateTime(2027, 1, 31), 4), b(2, DateTime(2027, 6, 30), 45)], 15, today, packSize: 15);
      expect(r, [const Allocation(2, 15)]);
    });

    test('takes whole strips FEFO across batches', () {
      final r = allocateFefo([b(1, DateTime(2027, 1, 31), 34), b(2, DateTime(2027, 6, 30), 45)], 45, today, packSize: 15);
      // batch 1 holds 2 full strips (30) + 4 loose; the 3rd strip comes from batch 2
      expect(r, [const Allocation(1, 30), const Allocation(2, 15)]);
    });

    test('falls back to plain FEFO when there are not enough whole strips', () {
      // 4 + 11 tablets: no full strip anywhere, but 15 tablets exist
      final r = allocateFefo([b(1, DateTime(2027, 1, 31), 4), b(2, DateTime(2027, 6, 30), 11)], 15, today, packSize: 15);
      expect(r, [const Allocation(1, 4), const Allocation(2, 11)]);
    });

    test('loose tablets still use plain FEFO', () {
      final r = allocateFefo([b(1, DateTime(2027, 1, 31), 4), b(2, DateTime(2027, 6, 30), 45)], 7, today);
      expect(r, [const Allocation(1, 4), const Allocation(2, 3)]);
    });

    test('quantity that is not a whole number of packs uses plain FEFO', () {
      final r = allocateFefo([b(1, DateTime(2027, 1, 31), 4), b(2, DateTime(2027, 6, 30), 45)], 16, today, packSize: 15);
      expect(r, [const Allocation(1, 4), const Allocation(2, 12)]);
    });
  });

  test('same expiry: older batch id first', () {
    final e = DateTime(2027, 2, 28);
    expect(allocateFefo([b(9, e, 5), b(4, e, 5)], 6, today), [const Allocation(4, 5), const Allocation(9, 1)]);
  });
}
