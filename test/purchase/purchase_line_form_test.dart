import 'package:chemist_voice/features/inventory/domain/pack_units.dart';
import 'package:chemist_voice/features/purchase/domain/purchase_line_form.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final today = DateTime(2026, 12, 19);
  final pack = PackUnits.standard(base: 'tablet', perStrip: 10, stripsPerBox: 10);

  PurchaseLineForm line() => PurchaseLineForm(
        productId: 1, name: 'Crocin 650', pack: pack, level: pack.defaultSale, qty: 2, free: 1,
        batchNo: 'b1', expiry: DateTime(2028, 3, 31), ratePaise: 2000, mrpPaise: 3000,
      );

  test('a complete line has no problems and converts to base units', () {
    expect(purchaseLineProblems(line(), today), isEmpty);
    final d = line().toDraft();
    expect(d.batchNo, 'B1');
    expect(d.qtyBase, 20);
    expect(d.freeBase, 10);
    expect(d.pricePackUnits, 10);
    expect(d.amountPaise, 4000);
    expect(d.unitName, 'strip');
  });

  test('problems are reported in plain words', () {
    expect(purchaseLineProblems(line()..batchNo = ' ', today), contains('Batch number is missing'));
    expect(purchaseLineProblems(line()..expiry = null, today), contains('Expiry is missing'));
    expect(purchaseLineProblems(line()..expiry = DateTime(2026, 11, 30), today), contains('This batch is already expired'));
    expect(purchaseLineProblems(line()..mrpPaise = 0, today), contains('MRP is missing'));
    expect(purchaseLineProblems(line()..ratePaise = 3500, today), contains('Purchase rate is more than MRP'));
    expect(purchaseLineProblems(line()..qty = 0..free = 0, today), contains('Quantity is missing'));
  });

  test('free-only line (scheme stock) is allowed', () {
    expect(purchaseLineProblems(line()..qty = 0..free = 2, today), isEmpty);
  });

  test('summary reads naturally', () {
    expect(line().summary, '2 strips + 1 free · Batch B1 · Exp 03/28');
  });
}
