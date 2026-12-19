import 'dart:convert';

import 'package:chemist_voice/app/providers.dart';
import 'package:chemist_voice/core/db/app_database.dart';
import 'package:chemist_voice/features/billing/domain/bill_models.dart';
import 'package:chemist_voice/features/billing/presentation/bill_controller.dart';
import 'package:chemist_voice/features/settings/data/settings_repository.dart';
import 'package:drift/drift.dart' show TableOrViewStatements;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/test_db.dart';

void main() {
  late TestEnv env;
  late int dolo;

  setUp(() async {
    env = await TestEnv.create();
    dolo = await env.product('Dolo', strength: '650', perStrip: 15);
    await env.stockIn(dolo, 'A', DateTime(2030, 1, 31), 300);
  });
  tearDown(() => env.close());

  ProviderContainer container() => ProviderContainer(overrides: [
        databaseProvider.overrideWithValue(env.db),
        actorProvider.overrideWith(() => ActorNotifier(env.inv.actor)),
      ]);

  Future<String?> waitForDraft() async {
    for (var i = 0; i < 100; i++) {
      final d = await env.db.getSetting(kSettingBillDraft);
      if (d != null) return d;
      await Future<void>.delayed(const Duration(milliseconds: 2));
    }
    return null;
  }

  test('same medicine again bumps qty; another unit converts the line to base units', () async {
    final c = container();
    addTearDown(c.dispose);
    final ctl = c.read(billControllerProvider.notifier);
    await ctl.init(defaultGst: true);
    await ctl.addProduct(dolo);
    await ctl.addProduct(dolo);
    expect(c.read(billControllerProvider).draft.lines.single.qty, 2);
    await ctl.addProduct(dolo, unitName: 'goli', qty: 3);
    final l = c.read(billControllerProvider).draft.lines.single;
    expect((l.unitName, l.qty, l.qtyBase), ('tablet', 33, 33));
    expect(c.read(billControllerProvider).priced!.isValid, isTrue);
  });

  test('an unsaved bill survives the app being killed and is restored', () async {
    final c1 = container();
    final ctl1 = c1.read(billControllerProvider.notifier);
    await ctl1.init(defaultGst: true);
    await ctl1.addProduct(dolo);
    ctl1.setPayment(PaymentMode.upi);
    expect(await waitForDraft(), isNotNull);
    c1.dispose(); // process death

    final c2 = container();
    addTearDown(c2.dispose);
    await c2.read(billControllerProvider.notifier).init(defaultGst: true);
    final s = c2.read(billControllerProvider);
    expect(s.restored, isTrue);
    expect(s.draft.lines.single.productId, dolo);
    expect(s.draft.payment, PaymentMode.upi);
    expect(await env.inv.productStock(dolo), 300, reason: 'a draft never touches stock');
  });

  test('saving clears the draft and the next bill starts empty', () async {
    final c = container();
    addTearDown(c.dispose);
    final ctl = c.read(billControllerProvider.notifier);
    await ctl.init(defaultGst: true);
    await ctl.addProduct(dolo);
    final r = await ctl.save();
    expect(r.invoiceNo, endsWith('00001'));
    expect(c.read(billControllerProvider).draft.lines, isEmpty);
    expect(await env.db.getSetting(kSettingBillDraft), isNull);
    expect(await env.inv.productStock(dolo), 285);
  });

  test('killed right after saving: the stale draft is dropped, no second bill', () async {
    final c1 = container();
    final ctl1 = c1.read(billControllerProvider.notifier);
    await ctl1.init(defaultGst: true);
    await ctl1.addProduct(dolo);
    final stale = await waitForDraft();
    await ctl1.save();
    await env.db.putSetting(kSettingBillDraft, stale!); // the clear "never happened"
    c1.dispose();

    final c2 = container();
    addTearDown(c2.dispose);
    await c2.read(billControllerProvider.notifier).init(defaultGst: true);
    expect(c2.read(billControllerProvider).draft.lines, isEmpty);
    expect(c2.read(billControllerProvider).restored, isFalse);
    expect(await env.db.sales.count().getSingle(), 1);
  });

  test('a corrupt draft is discarded instead of crashing', () async {
    await env.db.putSetting(kSettingBillDraft, '{not json');
    final c = container();
    addTearDown(c.dispose);
    await c.read(billControllerProvider.notifier).init(defaultGst: false);
    expect(c.read(billControllerProvider).ready, isTrue);
    expect(c.read(billControllerProvider).draft.lines, isEmpty);
    expect(await env.db.getSetting(kSettingBillDraft), isNull);
  });

  test('BillDraft JSON round trip', () {
    const d = BillDraft(
      uuid: 'u1',
      lines: [BillLineInput(productId: 3, unitName: 'strip', unitsPer: 10, qty: 2, discountBp: 500, pricePerUnitPaise: 1234)],
      customer: CustomerRef(id: 7, name: 'Ramesh', phone: '9000000000'),
      isGst: false,
      payment: PaymentMode.credit,
      discount: BillDiscount.flat(500),
    );
    final back = BillDraft.fromJson((jsonDecode(jsonEncode(d.toJson())) as Map).cast<String, Object?>());
    expect(back.uuid, 'u1');
    expect(back.lines.single.qtyBase, 20);
    expect(back.lines.single.pricePerUnitPaise, 1234);
    expect(back.customer!.name, 'Ramesh');
    expect(back.isGst, isFalse);
    expect(back.payment, PaymentMode.credit);
    expect(back.discount.flatPaise, 500);
  });
}
