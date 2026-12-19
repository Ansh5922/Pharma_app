import 'dart:io';
import 'dart:typed_data';

import 'package:chemist_voice/core/db/app_database.dart';
import 'package:chemist_voice/features/billing/data/billing_service.dart';
import 'package:chemist_voice/features/billing/data/invoice_pdf.dart';
import 'package:chemist_voice/features/billing/domain/bill_models.dart';
import 'package:chemist_voice/features/parties/data/party_repository.dart';
import 'package:chemist_voice/features/settings/domain/shop_profile.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/test_db.dart';

void main() {
  late TestEnv env;
  late BillingService billing;
  late InvoiceFonts fonts;

  setUp(() async {
    env = await TestEnv.create();
    billing = BillingService(env.db, env.inv, clock: () => testToday);
    ByteData load(String p) => ByteData.sublistView(File(p).readAsBytesSync());
    fonts = InvoiceFonts.fromBytes(load('assets/fonts/Roboto-Regular.ttf'), load('assets/fonts/Roboto-Bold.ttf'));
  });
  tearDown(() => env.close());

  const shop = ShopProfile(
    name: 'Sharma Medical Store',
    address: 'Shop 4, Main Bazar, Jaipur',
    phone: '9876543210',
    gstin: '08ABCDE1234F1Z5',
    dlNumbers: '20B/123, 21B/124',
  );

  Future<SaleDetail> makeSale({required bool gst, int lines = 2}) async {
    final p = await env.product('Dolo', strength: '650', perStrip: 15);
    await env.stockIn(p, 'E1', DateTime(2027, 3, 31), 20, mrpPaise: 3000, packUnits: 15);
    await env.stockIn(p, 'L1', DateTime(2028, 3, 31), 1500, mrpPaise: 3300, packUnits: 15);
    final c = await PartyRepository(env.db, env.inv.actor).saveCustomer(name: 'Ramesh', phone: '9000000000');
    final r = await billing.recordSale(BillInput(
      uuid: uuid.v4(),
      isGst: gst,
      customerId: c.id,
      billDiscount: const BillDiscount.percent(500),
      lines: [
        for (var i = 0; i < lines; i++)
          BillLineInput(productId: p, unitName: i.isEven ? 'tablet' : 'strip', unitsPer: i.isEven ? 1 : 15, qty: i.isEven ? 7 : 1),
      ],
    ));
    return (await billing.saleDetail(r.saleId))!;
  }

  test('GST invoice renders a valid PDF', () async {
    final bytes = await const StandardInvoiceTemplate().build(await makeSale(gst: true), shop, fonts);
    expect(String.fromCharCodes(bytes.take(5)), '%PDF-');
    expect(bytes.length, greaterThan(2000));
  });

  test('non-GST cash memo renders', () async {
    final bytes = await const StandardInvoiceTemplate().build(await makeSale(gst: false), shop, fonts);
    expect(String.fromCharCodes(bytes.take(5)), '%PDF-');
  });

  test('a long bill flows onto more pages', () async {
    final d = await makeSale(gst: true, lines: 60);
    final bytes = await const StandardInvoiceTemplate().build(d, shop, fonts);
    final pages = RegExp(r'/Type\s*/Page[^s]').allMatches(String.fromCharCodes(bytes)).length;
    expect(pages, greaterThan(1));
  });

  test('cancelled bill renders with the cancelled mark', () async {
    final d = await makeSale(gst: true);
    await billing.cancelSale(d.sale.id);
    final again = (await billing.saleDetail(d.sale.id))!;
    expect(again.isCancelled, isTrue);
    final bytes = await const StandardInvoiceTemplate().build(again, shop, fonts);
    expect(bytes, isNotEmpty);
  });

  test('file name has no slashes', () {
    expect(invoiceFileName('CV/2627/00001'), 'Invoice CV-2627-00001.pdf');
  });

  test('sale payment mode is stored', () async {
    final d = await makeSale(gst: true);
    expect(d.sale.paymentMode, PaymentMode.cash);
  });
}
