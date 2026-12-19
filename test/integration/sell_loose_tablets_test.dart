// Acceptance: "sell 7 tablets from a 10-tablet strip when 2 batches exist;
// assert exact remaining stock per batch". Runs against real SQLite (in-memory)
// through the full InventoryService. A device copy lives in integration_test/.
import 'package:chemist_voice/core/db/app_database.dart';
import 'package:chemist_voice/features/inventory/domain/pack_units.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/test_db.dart';

void main() {
  late TestEnv env;
  setUp(() async => env = await TestEnv.create());
  tearDown(() => env.close());

  test('7 loose tablets come out of the earliest-expiry strip only', () async {
    final p = await env.product('Crocin', strength: '650', perStrip: 10);
    final pack = PackUnits.standard(base: 'tablet', perStrip: 10, stripsPerBox: 10);
    final early = await env.stockIn(p, 'E1', DateTime(2027, 3, 31), pack.toBase(1, 'strip'));
    final late_ = await env.stockIn(p, 'L1', DateTime(2028, 3, 31), pack.toBase(2, 'strip'));

    await env.inv.sell(opId: uuid.v4(), productId: p, qtyBase: pack.toBase(7, 'goli'), source: StockSource.manual);

    expect(await env.inv.batchStock(early), 3);
    expect(await env.inv.batchStock(late_), 20);
    expect(pack.format(await env.inv.productStock(p)), '2 strips + 3 tablets');
  });

  test('7 tablets spill from a part-used strip into the next batch', () async {
    final p = await env.product('Crocin', strength: '650', perStrip: 10);
    final early = await env.stockIn(p, 'E1', DateTime(2027, 3, 31), 10);
    final late_ = await env.stockIn(p, 'L1', DateTime(2028, 3, 31), 10);
    await env.inv.sell(opId: uuid.v4(), productId: p, qtyBase: 6, source: StockSource.manual); // E1: 4 left

    await env.inv.sell(opId: uuid.v4(), productId: p, qtyBase: 7, source: StockSource.manual);

    expect(await env.inv.batchStock(early), 0);
    expect(await env.inv.batchStock(late_), 7);
    expect(await env.inv.productStock(p), 7);
  });
}
