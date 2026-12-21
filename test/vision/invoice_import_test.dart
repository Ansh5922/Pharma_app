// Invoice photo -> review -> purchase, on a real in-memory database.
// ML Kit is replaced by a fake that returns a known word layout.
import 'dart:io';

import 'package:chemist_voice/core/db/app_database.dart';
import 'package:chemist_voice/features/inventory/data/product_repository.dart';
import 'package:chemist_voice/features/inventory/domain/pack_units.dart';
import 'package:chemist_voice/features/parties/data/party_repository.dart';
import 'package:chemist_voice/features/purchase/data/invoice_importer.dart';
import 'package:chemist_voice/features/purchase/domain/invoice_review.dart';
import 'package:chemist_voice/features/vision/data/strip_reader.dart';
import 'package:chemist_voice/features/vision/data/vision_services.dart';
import 'package:chemist_voice/features/vision/domain/ocr_models.dart';
import 'package:chemist_voice/features/voice/data/voice_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voice_native/voice_native.dart';

import '../helpers/test_db.dart';
import 'invoice_parser_test.dart' show headerInvoice;
import 'ocr_layout.dart';

class FakeReader implements TextReader {
  FakeReader(this.page);
  OcrPage page;
  @override
  Future<OcrPage> read(String imagePath) async => page;
  @override
  Future<void> close() async {}
}

class FakeBarcodes implements ImageBarcodeReader {
  FakeBarcodes([this.codes = const []]);
  final List<String> codes;
  @override
  Future<List<String>> read(String imagePath) async => codes;
}

void main() {
  late TestEnv env;
  late ProductRepository products;
  late VoiceRepository voice;
  late InvoiceImporter importer;
  late FakeReader reader;
  late int dolo, azithral, pan;
  final today = DateTime(2026, 12, 19);

  setUp(() async {
    env = await TestEnv.create();
    products = ProductRepository(env.db, env.inv.actor);
    voice = VoiceRepository(env.db, products, env.inv.actor);
    reader = FakeReader(headerInvoice());
    importer = InvoiceImporter(
      db: env.db,
      products: products,
      inventory: env.inv,
      voice: voice,
      parties: PartyRepository(env.db, env.inv.actor),
      reader: reader,
    );
    dolo = await env.product('Dolo', strength: '650', perStrip: 15);
    azithral = await env.product('Azithral', strength: '500', perStrip: 5);
    pan = await env.product('Pan', strength: '40', perStrip: 15);
    await env.product('Crocin', strength: '500', perStrip: 15);
  });
  tearDown(() => env.close());

  Future<InvoiceReviewDraft> analyze() async => importer.analyze('/photos/inv.jpg', await products.loadSearchIndex());

  test('photo is read into matched, valid rows with pack levels and prices per strip', () async {
    await PartyRepository(env.db, env.inv.actor).saveSupplier(name: 'Shree Balaji Pharma');
    final d = await analyze();
    expect(d.rows.map((r) => r.productId), [dolo, azithral, pan]);
    expect(d.rows.every((r) => r.matchConfident), isTrue);
    expect(d.rows.first.levelName, 'strip');
    expect(d.rows.first.unitsPer, 15);
    expect(d.invoiceNo, 'SBP/2526/0457');
    expect(d.supplierId, isNotNull, reason: 'supplier recognised from the bill heading');
    expect(InvoiceImporter.issues(d, today), isEmpty);
    expect(checkInvoiceTotal(d)!.ok, isFalse, reason: 'bill total includes GST');
  });

  test('save: one purchase, stock rises by (qty + free) x strip size, photo kept for audit', () async {
    final d = await analyze();
    final r = await importer.save(d, today: today);
    expect(await env.inv.productStock(dolo), (10 + 1) * 15);
    expect(await env.inv.productStock(azithral), 5 * 5);
    expect(await env.inv.productStock(pan), 20 * 15);

    final p = await (env.db.select(env.db.purchases)..where((x) => x.id.equals(r.purchaseId))).getSingle();
    expect(p.photoPath, '/photos/inv.jpg');
    expect(p.source, StockSource.image);
    expect(p.invoiceNo, 'SBP/2526/0457');
    final items = await (env.db.select(env.db.purchaseItems)..where((x) => x.purchaseId.equals(r.purchaseId))).get();
    expect(items.length, 3);
    final doloItem = items.firstWhere((i) => i.productId == dolo);
    expect((doloItem.mrpPaise, doloItem.ratePaise, doloItem.pricePackUnits), (3360, 2450, 15));
    final batch = await (env.db.select(env.db.batches)..where((b) => b.id.equals(doloItem.batchId))).getSingle();
    expect(batch.batchNo, 'DL4521');
    expect(batch.expiry, DateTime(2028, 8, 31));
    expect(batch.needsVerification, isFalse);

    final audit = await (env.db.select(env.db.auditLog)..where((a) => a.action.equals('purchase.create'))).getSingle();
    expect(audit.evidencePath, '/photos/inv.jpg');
    expect(audit.source, 'image');
    final moves = await env.db.select(env.db.stockMovements).get();
    expect(moves.every((m) => m.source == StockSource.image && m.opId == d.uuid), isTrue);

    // Saving again (double tap, retry after a crash) does not add stock twice.
    await importer.save(d, today: today);
    expect(await env.inv.productStock(dolo), 165);
  });

  test('rows with errors block the save and nothing is written', () async {
    final d = await analyze();
    d.rows[1].batch = '';
    d.rows[2].expiry = DateTime(2026, 11, 30);
    expect(
      () => importer.save(d, today: today),
      throwsA(isA<Exception>().having((e) => '$e', 'message', contains('Row 2: Batch number is missing'))),
    );
    expect(await env.db.select(env.db.stockMovements).get(), isEmpty);
    expect(await env.db.select(env.db.purchases).get(), isEmpty);
  });

  test('a failure half-way leaves no partial stock (one transaction)', () async {
    final d = await analyze();
    d.rows[2].productId = 9999; // product deleted meanwhile: insert fails on the 3rd row
    Object? error;
    try {
      await importer.save(d, today: today);
    } catch (e) {
      error = e;
    }
    expect('$error', contains('FOREIGN KEY'), reason: 'rows 1-2 were written before row 3 failed');
    expect(await env.db.select(env.db.stockMovements).get(), isEmpty);
    expect(await env.db.select(env.db.purchases).get(), isEmpty);
    expect(await env.db.select(env.db.batches).get(), isEmpty);
  });

  test('unknown item: no guess; choosing it teaches the printed name for next time', () async {
    reader.page = layout([
      (100, [(20, 'Product'), (200, 'Batch'), (300, 'Exp'), (380, 'Qty'), (440, 'Rate'), (520, 'MRP'), (600, 'Amount')]),
      (125, [(20, 'XYZOMAX 250 TAB'), (200, 'X1'), (300, '05/28'), (380, '4'), (440, '50.00'), (520, '70.00'), (600, '200.00')]),
    ]);
    var d = await analyze();
    final row = d.rows.single;
    expect(row.productId, isNull);
    expect(validateInvoiceRow(row, today).first.message, contains('Choose the medicine'));

    final az = (await products.packUnitsFor([azithral]))[azithral]!;
    row.choose(azithral, 'Azithral 500', az.defaultSale, perStrip: 5);
    await importer.save(d, today: today);
    expect(await voice.aliases(), {'xyzomax 250': azithral});

    // Next bill from the same supplier: matched automatically.
    d = await analyze();
    expect(d.rows.single.productId, azithral);
    expect(d.rows.single.matchConfident, isTrue);
  });

  test('review survives the app being killed, and is dropped once saved', () async {
    final d = await analyze();
    d.rows.first.batch = 'EDITED1';
    await importer.saveDraft(d);
    final back = (await importer.loadDraft())!;
    expect(back.uuid, d.uuid);
    expect(back.rows.first.batch, 'EDITED1');
    expect(back.rows.first.expiry, DateTime(2028, 8, 31));
    expect(back.rows.length, 3);

    await importer.save(back, today: today);
    expect(await importer.loadDraft(), isNull);
    // Saved, then killed before the draft was cleared: not offered again.
    await importer.saveDraft(back);
    expect(await importer.loadDraft(), isNull);
  });

  test('a blank photo explains what to do', () async {
    reader.page = const OcrPage([]);
    expect(analyze, throwsA(isA<VisionException>()));
  });

  group('row validation (spec: qty x rate ~ amount within ₹1, future expiry, batch)', () {
    ReviewRow ok() => ReviewRow(
          itemText: 'DOLO 650',
          productId: 1,
          productName: 'Dolo 650',
          levelName: 'strip',
          unitsPer: 15,
          matchConfident: true,
          batch: 'B1',
          expiry: DateTime(2028, 1, 31),
          qty: 10,
          ratePaise: 2450,
          mrpPaise: 3360,
          amountPaise: 24500,
        );

    test('a good row has no issues', () => expect(validateInvoiceRow(ok(), today), isEmpty));

    test('amount within ₹1 is fine, beyond is marked', () {
      expect(validateInvoiceRow(ok()..amountPaise = 24599, today), isEmpty);
      final i = validateInvoiceRow(ok()..amountPaise = 24601, today).single;
      expect(i.level, IssueLevel.check);
      expect(i.message, contains('invoice says ₹246.01'));
    });

    test('expiry must be in the future', () {
      expect(validateInvoiceRow(ok()..expiry = DateTime(2026, 12, 31), today), isEmpty);
      expect(validateInvoiceRow(ok()..expiry = DateTime(2026, 11, 30), today).single.isError, isTrue);
      expect(validateInvoiceRow(ok()..expiry = null..expiryText = '13/99', today).single.message,
          contains('"13/99" not understood'));
    });

    test('batch, medicine, quantity and MRP are required', () {
      expect(validateInvoiceRow(ok()..batch = ' ', today).single.isError, isTrue);
      expect(validateInvoiceRow(ok()..productId = null, today).single.isError, isTrue);
      expect(validateInvoiceRow(ok()..qty = 0..amountPaise = 0, today).single.message, 'Quantity is missing');
      expect(validateInvoiceRow(ok()..mrpPaise = 0, today).any((i) => i.message == 'MRP is missing'), isTrue);
    });

    test('free-only rows (scheme) are allowed', () {
      expect(validateInvoiceRow(ok()..qty = 0..free = 2..amountPaise = 0, today), isEmpty);
    });

    test('a guessed medicine must be checked; picking it clears that', () {
      final r = ok()..matchConfident = false;
      expect(validateInvoiceRow(r, today).single.message, contains('Check the medicine'));
      r.userPicked = true;
      expect(validateInvoiceRow(r, today), isEmpty);
    });

    test('pack on the bill different from the medicine is flagged', () {
      final r = ok()
        ..packHint = '10x10'
        ..productUnitsPerStrip = 15;
      expect(validateInvoiceRow(r, today).single.message, contains('10x10'));
    });

    test('switching strip -> box converts the prices', () {
      final r = ok();
      r.setLevel(const PackLevel('box', 150));
      expect((r.ratePaise, r.mrpPaise, r.unitsPer), (24500, 33600, 150));
      expect(r.toDraft().qtyBase, 1500);
    });

    test('bill total check', () {
      final d = InvoiceReviewDraft(uuid: 'u', photoPath: 'p', rows: [ok(), ok()], totalPaise: 49000);
      expect(checkInvoiceTotal(d)!.ok, isTrue);
      d.totalPaise = 52000;
      expect(checkInvoiceTotal(d)!.ok, isFalse);
      d.totalPaise = null;
      expect(checkInvoiceTotal(d), isNull);
    });
  });

  group('strip photo', () {
    StripReader stripReader(List<String> codes, OcrPage page) => StripReader(
          products: products,
          voice: voice,
          text: FakeReader(page),
          barcodes: FakeBarcodes(codes),
        );

    final printed = layout([
      (10, [(10, 'DOLO 650')]),
      (40, [(10, 'B.No. DOBS3975')]),
      (60, [(10, 'EXP. 07/2028')]),
      (80, [(10, 'M.R.P. Rs. 33.60 per strip of 15 tablets')]),
    ]);

    test('no barcode: name, batch, expiry and MRP from the print', () async {
      final r = await stripReader(const [], printed).read('p.jpg', await products.loadSearchIndex());
      expect(r.productId, dolo);
      expect(r.confident, isTrue);
      expect(r.reading.batch, 'DOBS3975');
      expect(r.reading.expiry, DateTime(2028, 7, 31));
      expect(r.reading.mrpPaise, 3360);
      expect(r.barcode, isNull);
    });

    test('a known barcode wins over the printed name', () async {
      await products.linkBarcode(pan, '8901234567892');
      final r = await stripReader(['8901234567892'], printed).read('p.jpg', await products.loadSearchIndex());
      expect(r.productId, pan);
      expect(r.barcodeProductId, pan);
      expect(r.reading.batch, 'DOBS3975', reason: 'batch still read from the print');
    });

    test('GS1 data gives GTIN, batch and expiry', () async {
      await products.linkBarcode(azithral, '8901234567892');
      final r = await stripReader(['(01)08901234567892(17)290331(10)GS1B'], const OcrPage([]))
          .read('p.jpg', await products.loadSearchIndex());
      expect(r.productId, azithral);
      expect(r.reading.batch, 'GS1B');
      expect(r.reading.expiry, DateTime(2029, 3, 31));
    });

    test('unknown barcode is offered for linking; product from the print', () async {
      final r = await stripReader(['8900000000001'], printed).read('p.jpg', await products.loadSearchIndex());
      expect(r.barcode, '8900000000001');
      expect(r.barcodeProductId, isNull);
      expect(r.productId, dolo);
    });
  });

  test('photo store keeps a copy and refuses when storage is full', () async {
    final dir = await Directory.systemTemp.createTemp('photos');
    addTearDown(() => dir.delete(recursive: true));
    final src = File('${dir.path}/cache.jpg')..writeAsBytesSync([1, 2, 3]);
    final kept = await PhotoStore(dir.path, device: _Free(1 << 40)).keep(src.path, 'invoice');
    expect(File(kept).readAsBytesSync(), [1, 2, 3]);
    expect(kept, contains('photos'));
    expect(() => PhotoStore(dir.path, device: _Free(1024)).keep(src.path, 'invoice'), throwsA(isA<VisionException>()));
  });
}

class _Free implements DeviceNative {
  _Free(this.bytes);
  final int bytes;
  @override
  Future<int> freeBytes(String path) async => bytes;
  @override
  Future<bool> beep() async => true;
}
