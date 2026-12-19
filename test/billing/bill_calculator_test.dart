import 'package:chemist_voice/core/db/app_database.dart';
import 'package:chemist_voice/features/billing/domain/bill_calculator.dart';
import 'package:chemist_voice/features/billing/domain/bill_models.dart';
import 'package:chemist_voice/features/inventory/domain/pack_units.dart';
import 'package:chemist_voice/features/inventory/domain/stock_models.dart';
import 'package:flutter_test/flutter_test.dart';

final today = DateTime(2026, 12, 19);

Product product(int id, {int gstBp = 1200}) => Product(
      id: id, name: 'P$id', nameNorm: 'p $id', strength: '', form: 'tablet', composition: '',
      compositionNorm: '', manufacturer: '', hsn: '3004', gstBp: gstBp, rack: '',
      lowStockThreshold: 0, saleCount: 0, isActive: true, createdAt: today, updatedAt: today,
    );

BatchStock batch(int id, int productId, int qty,
        {int mrp = 3250, int rate = 2000, int ppu = 15, DateTime? expiry}) =>
    BatchStock(
      StockBatch(
        id: id, productId: productId, batchNo: 'B$id', expiry: expiry ?? DateTime(2027, 6, 30),
        mrpPaise: mrp, purchaseRatePaise: rate, pricePackUnits: ppu, needsVerification: false,
        createdAt: today,
      ),
      qty,
    );

ProductPricingInfo info(int id, List<BatchStock> batches, {int gstBp = 1200, int perStrip = 15}) =>
    ProductPricingInfo(
      product: product(id, gstBp: gstBp),
      pack: PackUnits.standard(base: 'tablet', perStrip: perStrip, stripsPerBox: 10),
      batches: batches,
    );

BillLineInput strip(int productId, int qty, {int disc = 0, int perStrip = 15, int? price}) =>
    BillLineInput(productId: productId, unitName: 'strip', unitsPer: perStrip, qty: qty,
        discountBp: disc, pricePerUnitPaise: price);

BillLineInput tabs(int productId, int qty, {int disc = 0}) =>
    BillLineInput(productId: productId, unitName: 'tablet', unitsPer: 1, qty: qty, discountBp: disc);

BillInput bill(List<BillLineInput> lines,
        {bool gst = true, BillDiscount discount = const BillDiscount.none()}) =>
    BillInput(uuid: 'u', lines: lines, isGst: gst, billDiscount: discount);

void main() {
  group('distributeProportionally', () {
    test('parts always sum to the total', () {
      expect(distributeProportionally(100, [1, 1, 1]), [34, 33, 33]);
      expect(distributeProportionally(10, [3, 0, 7]), [3, 0, 7]);
      expect(distributeProportionally(0, [5, 5]), [0, 0]);
      expect(distributeProportionally(5, [0, 0]), [3, 2]);
      for (var t = 0; t < 500; t += 7) {
        final parts = distributeProportionally(t, [13, 7, 29, 1]);
        expect(parts.reduce((a, b) => a + b), t);
      }
    });
  });

  test('roundToRupee', () {
    expect(roundToRupee(1549), 1500);
    expect(roundToRupee(1550), 1600);
    expect(roundToRupee(1500), 1500);
  });

  test('taxable value is extracted from GST-inclusive MRP', () {
    expect(taxableFromInclusive(11200, 1200), 10000);
    expect(taxableFromInclusive(1000, 1200), 893);
    expect(taxableFromInclusive(1000, 0), 1000);
  });

  group('priceBill', () {
    test('2 strips at MRP 32.50, 12% GST', () {
      final r = priceBill(bill([strip(1, 2)]), {1: info(1, [batch(10, 1, 150)])}, today);
      expect(r.isValid, isTrue);
      expect(r.grossPaise, 6500);
      expect(r.taxablePaise, 5804); // 6500 / 1.12 = 5803.57
      expect(r.taxPaise, 696);
      expect(r.subtotalPaise, 6500);
      expect(r.totalPaise, 6500);
      expect(r.roundOffPaise, 0);
      expect(r.taxByRate, {1200: (5804, 696)});
    });

    test('7 loose tablets of a Rs 32.50 strip of 15 round to the paisa then to the rupee', () {
      final r = priceBill(bill([tabs(1, 7)]), {1: info(1, [batch(10, 1, 150)])}, today);
      expect(r.grossPaise, 1517); // 3250 * 7 / 15 = 1516.67
      expect(r.totalPaise, 1500);
      expect(r.roundOffPaise, -17);
    });

    test('a line spanning two batches is priced at each batch MRP', () {
      final r = priceBill(bill([tabs(1, 10)]), {
        1: info(1, [batch(10, 1, 4, mrp: 3000), batch(11, 1, 50, mrp: 3600, expiry: DateTime(2028))]),
      }, today);
      final items = r.lines.single.items;
      expect(items.map((i) => (i.batch.id, i.qtyBase)), [(10, 4), (11, 6)]);
      expect(items.map((i) => i.grossPaise), [800, 1440]); // 3000*4/15, 3600*6/15
      expect(r.grossPaise, 2240);
    });

    test('line discount 10% and flat bill discount are spread exactly', () {
      final r = priceBill(
        bill([strip(1, 1, disc: 1000), strip(2, 3)], discount: const BillDiscount.flat(1000)),
        {1: info(1, [batch(10, 1, 150)]), 2: info(2, [batch(20, 2, 150, mrp: 5000)], gstBp: 500)},
        today,
      );
      expect(r.grossPaise, 3250 + 15000);
      expect(r.lineDiscountPaise, 325);
      expect(r.billDiscountPaise, 1000);
      expect(r.subtotalPaise, 18250 - 325 - 1000);
      final sumItems = r.items.fold<int>(0, (s, i) => s + i.amountPaise);
      expect(sumItems, r.subtotalPaise);
      final sumDisc = r.items.fold<int>(0, (s, i) => s + i.discountPaise);
      expect(sumDisc, 1325);
      for (final i in r.items) {
        expect(i.taxablePaise + i.taxPaise, i.amountPaise);
      }
      expect(r.taxByRate.keys.toSet(), {1200, 500});
    });

    test('percentage bill discount', () {
      final r = priceBill(bill([strip(1, 2)], discount: const BillDiscount.percent(500)),
          {1: info(1, [batch(10, 1, 150)])}, today);
      expect(r.billDiscountPaise, 325);
      expect(r.subtotalPaise, 6175);
      expect(r.totalPaise, 6200);
    });

    test('flat bill discount never exceeds the bill', () {
      final r = priceBill(bill([strip(1, 1)], discount: const BillDiscount.flat(999999)),
          {1: info(1, [batch(10, 1, 150)])}, today);
      expect(r.billDiscountPaise, 3250);
      expect(r.totalPaise, 0);
    });

    test('non-GST bill has no tax', () {
      final r = priceBill(bill([strip(1, 2)], gst: false), {1: info(1, [batch(10, 1, 150)])}, today);
      expect(r.taxPaise, 0);
      expect(r.taxablePaise, 6500);
      expect(r.taxByRate, isEmpty);
      expect(r.items.single.gstBp, 0);
    });

    test('cost is tracked per item for profit', () {
      final r = priceBill(bill([tabs(1, 15)]), {1: info(1, [batch(10, 1, 150, rate: 2000)])}, today);
      expect(r.costPaise, 2000);
    });

    test('insufficient stock marks the line, bill invalid', () {
      final r = priceBill(bill([strip(1, 3)]), {1: info(1, [batch(10, 1, 20)])}, today);
      expect(r.isValid, isFalse);
      expect(r.lines.single.error, contains('Only 20 tablets'));
      expect(r.totalPaise, 0);
    });

    test('two lines of the same product share the stock', () {
      final r = priceBill(bill([strip(1, 1), tabs(1, 10)]), {1: info(1, [batch(10, 1, 20)])}, today);
      expect(r.lines[0].error, isNull);
      expect(r.lines[1].error, contains('Only 5 tablets'));
    });

    test('MRP missing asks for a price; manual price fixes it', () {
      final infos = {1: info(1, [batch(10, 1, 150, mrp: 0)])};
      final r1 = priceBill(bill([strip(1, 1)]), infos, today);
      expect(r1.lines.single.error, contains('MRP missing'));
      final r2 = priceBill(bill([strip(1, 2, price: 3000)]), infos, today);
      expect(r2.isValid, isTrue);
      expect(r2.grossPaise, 6000);
    });

    test('manual price above MRP is rejected', () {
      final r = priceBill(bill([strip(1, 1, price: 4000)]), {1: info(1, [batch(10, 1, 150)])}, today);
      expect(r.lines.single.error, contains('above MRP'));
    });

    test('manual price below MRP is allowed', () {
      final r = priceBill(bill([strip(1, 1, price: 3000)]), {1: info(1, [batch(10, 1, 150)])}, today);
      expect(r.grossPaise, 3000);
    });

    test('whole strips come from a batch that has a full strip', () {
      final r = priceBill(bill([strip(1, 1)]), {
        1: info(1, [batch(10, 1, 4), batch(11, 1, 30, expiry: DateTime(2028))]),
      }, today);
      expect(r.lines.single.items.single.batch.id, 11);
    });

    test('unknown product and bad discount are line errors', () {
      final r = priceBill(bill([strip(99, 1), strip(1, 1, disc: 20000)]), {1: info(1, [batch(10, 1, 150)])}, today);
      expect(r.lines[0].error, 'Medicine not found');
      expect(r.lines[1].error, contains('Discount'));
    });
  });

  test('describeQty', () {
    final pack = PackUnits.standard(base: 'tablet', perStrip: 15);
    expect(describeQty(30, 'strip', 15, pack), '2 strips');
    expect(describeQty(7, 'tablet', 1, pack), '7 tablets');
    expect(describeQty(18, 'strip', 15, pack), '1 strip + 3 tablets');
  });
}
