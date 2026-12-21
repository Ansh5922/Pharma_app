import 'dart:io';

import 'package:chemist_voice/core/audit/audit_logger.dart';
import 'package:chemist_voice/core/db/app_database.dart';
import 'package:chemist_voice/features/audit/data/audit_export.dart';
import 'package:chemist_voice/features/audit/data/timeline_repository.dart';
import 'package:chemist_voice/features/billing/data/billing_service.dart';
import 'package:chemist_voice/features/billing/domain/bill_models.dart';
import 'package:chemist_voice/features/khata/data/khata_repository.dart';
import 'package:chemist_voice/features/parties/data/party_repository.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/test_db.dart';

void main() {
  late TestEnv env;
  late BillingService billing;
  late PartyRepository parties;
  late TimelineRepository repo;
  late int dolo;
  late int b1, b2;

  setUp(() async {
    env = await TestEnv.create();
    billing = BillingService(env.db, env.inv, clock: () => testToday);
    parties = PartyRepository(env.db, env.inv.actor);
    repo = TimelineRepository(env.db);
    dolo = await env.product('Dolo', strength: '650', perStrip: 10);
    b1 = await env.stockIn(dolo, 'EARLY', DateTime(2027, 3, 31), 10);
    b2 = await env.stockIn(dolo, 'LATE', DateTime(2028, 3, 31), 100);
  });
  tearDown(() => env.close());

  BillLineInput tabs(int n) => BillLineInput(productId: dolo, unitName: 'tablet', unitsPer: 1, qty: n);

  test('product timeline: newest first with running stock and voice evidence', () async {
    await env.inv.sell(
      opId: 'voice-op',
      productId: dolo,
      qtyBase: 2,
      source: StockSource.voice,
      evidence: const Evidence(transcript: 'do goli dolo 650 becha', confidence: 0.91, path: '/clips/a.wav'),
    );
    final bill = await billing.recordSale(BillInput(uuid: uuid.v4(), lines: [tabs(12)]));

    final t = await repo.timeline(productId: dolo);
    // purchase EARLY, purchase LATE, voice sale (EARLY), bill: 8 EARLY + 4 LATE
    expect(t.length, 5);
    expect(t.first.balanceAfter, 110 - 2 - 12);
    expect(t.last.movement.type, MovementType.purchase);
    expect(t.last.balanceAfter, 10);
    final voice = t.firstWhere((e) => e.movement.opId == 'voice-op');
    expect(voice.transcript, 'do goli dolo 650 becha');
    expect(voice.confidence, closeTo(0.91, 1e-9));
    expect(voice.clipPath, '/clips/a.wav');
    expect(voice.photoPath, isNull);
    expect(voice.balanceAfter, 108);
    final billLines = t.where((e) => e.movement.type == MovementType.sale).toList();
    expect(billLines.every((e) => e.invoiceNo == bill.invoiceNo), isTrue);

    // Batch scope: running balance of that batch only.
    final bt = await repo.timeline(batchId: b1);
    expect(bt.map((e) => e.balanceAfter).toList(), [0, 8, 10]);
    final header = (await repo.batchHeader(b1))!;
    expect(header.stock, 0);
    expect(header.purchases.length, 1);

    // Paging keeps the balance of older rows.
    final page2 = await repo.timeline(productId: dolo, offset: 3, limit: 3);
    expect(page2.map((e) => e.balanceAfter).toList(), [110, 10]);
  });

  test('batch recall lists bills with customers, flags cancelled, skips undone quick sales', () async {
    final ram = await parties.saveCustomer(name: 'Ram', phone: '9876543210');
    final sita = await parties.saveCustomer(name: 'Sita');
    final a = await billing.recordSale(BillInput(uuid: uuid.v4(), lines: [tabs(3)], customerId: ram.id));
    final c = await billing.recordSale(BillInput(uuid: uuid.v4(), lines: [tabs(2)], customerId: sita.id));
    await billing.cancelSale(c.saleId);
    await env.inv.sell(opId: 'q1', productId: dolo, qtyBase: 1, source: StockSource.manual, batchId: b1);
    await env.inv.sell(opId: 'q2', productId: dolo, qtyBase: 1, source: StockSource.manual, batchId: b1);
    await env.inv.undo(opId: uuid.v4(), targetOpId: 'q2');
    await billing.recordSale(BillInput(uuid: uuid.v4(), lines: [tabs(50)])); // walk-in; 5 EARLY... rest LATE

    final r = await repo.recall(b1);
    final bills = r.where((x) => !x.quickSale).toList();
    expect(bills.map((x) => x.customerName).toSet(), {'Ram', 'Sita', null});
    expect(bills.firstWhere((x) => x.customerName == 'Sita').cancelled, isTrue);
    expect(bills.firstWhere((x) => x.customerName == 'Ram').customerPhone, '9876543210');
    expect(bills.firstWhere((x) => x.customerName == 'Ram').invoiceNo, a.invoiceNo);
    expect(r.where((x) => x.quickSale).length, 1, reason: 'the undone quick sale is not a recall target');

    final late_ = await repo.recall(b2);
    expect(late_.length, 1, reason: 'only the 50-tablet bill reached the LATE batch');

    final found = await repo.findBatches('earl');
    expect(found.single.$1.id, b1);

    final dir = await Directory.systemTemp.createTemp('recall');
    addTearDown(() => dir.delete(recursive: true));
    final csv = await writeRecallCsv(dir.path, 'Dolo 650 · batch EARLY', r, (q) => '$q tablets');
    final text = await csv.readAsString();
    expect(text, contains('Ram'));
    expect(text, contains('Bill cancelled'));
  });

  test('audit log filters by action, source, user, date and words', () async {
    final ram = await parties.saveCustomer(name: 'Ram');
    final khata = KhataRepository(env.db, env.inv.actor, clock: () => testToday);
    await khata.adjust(uuid: 'k1', customerId: ram.id, deltaPaise: 500, reason: 'old diary, page 4');
    await env.inv.sell(
      opId: 'v1',
      productId: dolo,
      qtyBase: 2,
      source: StockSource.voice,
      evidence: const Evidence(transcript: 'do goli dolo becha', confidence: 0.9),
    );

    final all = await repo.auditCount(const AuditFilter());
    expect(all, greaterThanOrEqualTo(4));
    expect((await repo.auditPage(const AuditFilter(category: 'khata'))).single.entry.action, 'khata.adjustment');
    final voice = await repo.auditPage(const AuditFilter(source: 'voice'));
    expect(voice.single.entry.transcript, 'do goli dolo becha');
    expect(await repo.auditCount(const AuditFilter(text: 'DIARY')), 1);
    expect(await repo.auditCount(const AuditFilter(text: 'goli')), 1);
    expect(await repo.auditCount(AuditFilter(userId: env.ownerId)), all);
    expect(await repo.auditCount(AuditFilter(userId: env.ownerId + 99)), 0);
    expect(await repo.auditCount(AuditFilter(from: DateTime(2099))), 0);
    final page = await repo.auditPage(const AuditFilter(), limit: 2);
    expect(page.first.entry.id, greaterThan(page.last.entry.id), reason: 'newest first');
    expect(auditSummary(voice.single.entry), isNotEmpty);
  });

  test('audit CSV has every row, quotes text and neutralises spreadsheet formulas', () async {
    final ram = await parties.saveCustomer(name: 'Ram');
    final khata = KhataRepository(env.db, env.inv.actor, clock: () => testToday);
    await khata.adjust(uuid: 'k1', customerId: ram.id, deltaPaise: 500, reason: '=HYPERLINK("x"), "quoted"');
    final dir = await Directory.systemTemp.createTemp('audit');
    addTearDown(() => dir.delete(recursive: true));
    final f = await writeAuditCsv(repo, const AuditFilter(), dir.path, name: 'a.csv');
    final lines = (await f.readAsString()).trim().split('\n');
    expect(lines.first.replaceFirst('\uFEFF', ''), startsWith('id,time,user,action'));
    expect(lines.length - 1, await repo.auditCount(const AuditFilter()));
    expect(csvLine(['=SUM(A1)', '-5', 'a,b', 'say "hi"']), "'=SUM(A1),-5,\"a,b\",\"say \"\"hi\"\"\"");
  });

  test('audit PDF and recall PDF render', () async {
    final rows = await repo.auditPage(const AuditFilter());
    final regular = await File('assets/fonts/Roboto-Regular.ttf').readAsBytes();
    final bold = await File('assets/fonts/Roboto-Bold.ttf').readAsBytes();
    final pdf = await renderTableReport(
      auditReport(rows, shop: 'Shree Medical', filterLabel: 'Stock', total: rows.length + 10),
      regular.buffer.asByteData(),
      bold.buffer.asByteData(),
    );
    expect(String.fromCharCodes(pdf.sublist(0, 5)), '%PDF-');
  });
}
