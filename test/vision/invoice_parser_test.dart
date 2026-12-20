import 'package:chemist_voice/features/inventory/domain/product_search.dart';
import 'package:chemist_voice/features/vision/domain/invoice_parser.dart';
import 'package:chemist_voice/features/vision/domain/strip_parser.dart';
import 'package:chemist_voice/features/vision/domain/ocr_models.dart';
import 'package:chemist_voice/features/voice/domain/voice_matcher.dart';
import 'package:flutter_test/flutter_test.dart';

import 'ocr_layout.dart';

/// Columns of a typical distributor invoice.
const _x = (sr: 20.0, item: 50.0, pack: 230.0, batch: 290.0, exp: 380.0, qty: 440.0, free: 490.0, mrp: 540.0, rate: 620.0, amt: 700.0);

OcrPage headerInvoice() => withTitle(
      'SHREE BALAJI PHARMA',
      layout([
        (50, [(20, 'GSTIN: 07AAACB1234C1Z5'), (400, 'Invoice No: SBP/2526/0457')]),
        (75, [(20, 'Ph 9876543210'), (400, 'Date: 14/12/2026')]),
        (120, [
          (_x.sr, 'Sr'), (_x.item, 'Product Name'), (_x.pack, 'Pack'), (_x.batch, 'Batch'), (_x.exp, 'Exp'),
          (_x.qty, 'Qty'), (_x.free, 'Free'), (_x.mrp, 'MRP'), (_x.rate, 'Rate'), (_x.amt, 'Amount'),
        ]),
        (145, [
          (_x.sr, '1'), (_x.item, 'DOLO 650 TAB'), (_x.pack, "15'S"), (_x.batch, 'DL4521'), (_x.exp, '08/28'),
          (_x.qty, '10'), (_x.free, '1'), (_x.mrp, '33.60'), (_x.rate, '24.50'), (_x.amt, '245.00'),
        ]),
        (170, [
          (_x.sr, '2'), (_x.item, 'AZITHRAL 500 TAB'), (_x.pack, "5'S"), (_x.batch, 'AZ9087'), (_x.exp, '11/27'),
          (_x.qty, '5'), (_x.mrp, '119.50'), (_x.rate, '85.20'), (_x.amt, '426.00'),
        ]),
        (195, [
          (_x.sr, '3'), (_x.item, 'PAN 40'), (_x.pack, "15'S"), (_x.batch, 'PN23011'), (_x.exp, '03/28'),
          (_x.qty, '20'), (_x.mrp, '155.00'), (_x.rate, '110.00'), (_x.amt, '2,200.00'),
        ]),
        (240, [(400, 'Sub Total'), (_x.amt, '2,871.00')]),
        (260, [(400, 'CGST 6%'), (_x.amt, '172.26')]),
        (280, [(400, 'Grand Total'), (_x.amt, '3,215.52')]),
      ]),
    );

void main() {
  group('invoice with a header row', () {
    final inv = parseInvoice(headerInvoice());

    test('finds every item row and nothing else', () {
      expect(inv.headerFound, isTrue);
      expect(inv.lines.map((l) => l.itemText), ['DOLO 650 TAB', 'AZITHRAL 500 TAB', 'PAN 40']);
    });

    test('reads each column', () {
      final d = inv.lines[0];
      expect(d.batch, 'DL4521');
      expect(d.expiry, DateTime(2028, 8, 31));
      expect(d.qty, 10);
      expect(d.free, 1);
      expect(d.mrpPaise, 3360);
      expect(d.ratePaise, 2450);
      expect(d.amountPaise, 24500);
      expect(d.packHint, "15'S");
      expect(d.unitsPerPackHint, 15);
      final p = inv.lines[2];
      expect(p.amountPaise, 220000, reason: 'Indian digit grouping');
      expect(p.free, 0);
    });

    test('reads invoice number, date, supplier and grand total', () {
      expect(inv.invoiceNo, 'SBP/2526/0457');
      expect(inv.invoiceDate, DateTime(2026, 12, 14));
      expect(inv.supplierText, 'SHREE BALAJI PHARMA');
      expect(inv.totalPaise, 321552);
      expect(inv.sumOfLinesPaise, 287100);
    });
  });

  test('tilted photo (4°) without a header: rows and fields by content', () {
    final page = layout([
      (40, [(20, 'Invoice No. 8812'), (380, 'Dt: 02-12-2026')]),
      (100, [(20, 'CROCIN 500MG TAB 1X15'), (250, 'C55102'), (330, 'MAR-28'), (420, '12+2'), (480, '18.40'), (560, '25.00'), (640, '220.80')]),
      (125, [(20, 'AZITHRAL 500 3S'), (250, 'AZ11X'), (330, '11/2027'), (420, '6'), (480, '85.20'), (560, '119.50'), (640, '511.20')]),
      (150, [(20, 'THANK YOU, VISIT AGAIN')]),
      (175, [(20, 'Net Payable'), (640, '732.00')]),
    ], tiltDeg: 4);
    final inv = parseInvoice(page);
    expect(inv.headerFound, isFalse);
    expect(inv.lines.length, 2);
    final c = inv.lines[0];
    expect(c.itemText, 'CROCIN 500MG TAB');
    expect(c.packHint, '1X15');
    expect(c.batch, 'C55102');
    expect(c.expiry, DateTime(2028, 3, 31));
    expect(c.qty, 12);
    expect(c.free, 2);
    expect(c.ratePaise, 1840);
    expect(c.mrpPaise, 2500);
    expect(c.amountPaise, 22080);
    final a = inv.lines[1];
    expect(a.batch, 'AZ11X');
    expect(a.expiry, DateTime(2027, 11, 30));
    expect((a.qty, a.ratePaise, a.mrpPaise, a.amountPaise), (6, 8520, 11950, 51120));
    expect(inv.totalPaise, 73200);
    expect(inv.invoiceNo, '8812');
    expect(inv.invoiceDate, DateTime(2026, 12, 2));
  });

  test('header mapping that does not add up is repaired from the numbers', () {
    // MRP and Rate columns swapped relative to their headers (misaligned print).
    final page = layout([
      (100, [(50, 'Item'), (250, 'Batch'), (330, 'Expiry'), (420, 'Qty'), (480, 'Rate'), (560, 'MRP'), (640, 'Amount')]),
      (125, [(50, 'PAN 40'), (250, 'PN1'), (330, '01/29'), (420, '10'), (480, '155.00'), (560, '110.00'), (640, '1100.00')]),
    ]);
    final l = parseInvoice(page).lines.single;
    expect(l.batch, 'PN1');
    expect((l.qty, l.ratePaise, l.amountPaise), (10, 11000, 110000));
    expect(l.mrpPaise, 15500);
  });

  test('OCR slips in numbers are tolerated', () {
    expect(parseAmountPaise('1,2O5.50'), 120550);
    expect(parseAmountPaise('l0'), 1000);
    expect(parseAmountPaise('Rs.45'), 4500);
    expect(parseAmountPaise('12%'), isNull);
    expect(parseAmountPaise('DOLO'), isNull);
    expect(parseAmountPaise('3.505'), 351);
  });

  test('a price is never mistaken for an expiry outside the expiry column', () {
    expect(expiryFromText('3.50'), isNull);
    expect(expiryFromText('03.27', column: true), DateTime(2027, 3, 31));
    expect(expiryFromText('03/27'), DateTime(2027, 3, 31));
    expect(expiryFromText('Exp.JUL-2027'), DateTime(2027, 7, 31));
  });

  test('rows without enough data are skipped, not guessed', () {
    final page = layout([
      (100, [(20, 'Product'), (200, 'Batch'), (300, 'Exp'), (380, 'Qty'), (440, 'Amount')]),
      (125, [(20, 'DOLO 650'), (200, 'D1'), (300, '05/28'), (380, '2'), (440, '60.00')]),
      (150, [(20, 'Goods once sold will not be taken back')]),
      (175, [(20, 'CGST'), (440, '3.60')]),
    ]);
    final inv = parseInvoice(page);
    expect(inv.lines.length, 1);
    expect(inv.lines.single.itemText, 'DOLO 650');
  });

  test('empty page', () {
    expect(parseInvoice(const OcrPage([])).lines, isEmpty);
  });

  group('names to products', () {
    final entries = [
      ProductSearchEntry(id: 1, name: 'Dolo', strength: '650', form: 'tablet', composition: ''),
      ProductSearchEntry(id: 2, name: 'Azithral', strength: '500', form: 'tablet', composition: ''),
      ProductSearchEntry(id: 3, name: 'Pan', strength: '40', form: 'tablet', composition: ''),
      ProductSearchEntry(id: 4, name: 'Crocin', strength: '500', form: 'tablet', composition: ''),
      ProductSearchEntry(id: 5, name: 'Crocin Advance', strength: '500', form: 'tablet', composition: ''),
    ];
    final m = VoiceProductMatcher(entries);

    test('form words and pack sizes are dropped', () {
      expect(invoiceNameTokens("DOLO 650 TAB 15'S"), ['dolo', '650']);
      expect(invoiceNameTokens('CROCIN 500MG TAB 1X15'), ['crocin', '500']);
      expect(invoiceNameTokens('AZITHRAL-500 TABS'), ['azithral', '500']);
    });

    test('every invoice row of the sample finds its product confidently', () {
      final inv = parseInvoice(headerInvoice());
      final ids = [
        for (final l in inv.lines)
          if (m.match(invoiceNameTokens(l.itemText)) case final r when r.isConfident) r.best!.productId,
      ];
      expect(ids, [1, 2, 3]);
    });

    test('OCR misspelling still suggests the right product', () {
      final r = m.match(invoiceNameTokens('AZITHRAI 500 TAB'));
      expect(r.best!.productId, 2);
    });
  });

  group('strip / pack photo', () {
    test('labelled batch, dates and MRP', () {
      final page = layout([
        (10, [(10, 'Dolo-650')]),
        (30, [(10, 'Paracetamol Tablets IP 650 mg')]),
        (60, [(10, 'B.No. DOBS3975'), (180, 'MFG.DT. 08/2025')]),
        (80, [(10, 'EXP.DT. 07/2028')]),
        (100, [(10, 'M.R.P. Rs. 33.60 per strip of 15 tablets')]),
      ]);
      final r = parseStrip(page);
      expect(r.batch, 'DOBS3975');
      expect(r.expiry, DateTime(2028, 7, 31));
      expect(r.mfg, DateTime(2025, 8, 31));
      expect(r.mrpPaise, 3360);
      expect(r.unitsPerPack, 15);
      expect(nameCandidateLines(r.lines), contains('Dolo-650'));
      expect(nameCandidateLines(r.lines).any((l) => l.contains('M.R.P')), isFalse);
    });

    test('month-name expiry and LOT', () {
      final r = parseStrip(layout([
        (10, [(10, 'LOT: AB12C')]),
        (30, [(10, 'Exp. JUN.2027')]),
        (50, [(10, 'MRP ₹ 120.00')]),
      ]));
      expect(r.batch, 'AB12C');
      expect(r.expiry, DateTime(2027, 6, 30));
      expect(r.mrpPaise, 12000);
    });

    test('unlabelled dates: the later one is the expiry', () {
      final r = parseStrip(layout([
        (10, [(10, 'B.No.X77 01/2026 12/2027')]),
      ]));
      expect(r.batch, 'X77');
      expect(r.expiry, DateTime(2027, 12, 31));
      expect(r.mfg, DateTime(2026, 1, 31));
    });

    test('nothing readable', () {
      expect(parseStrip(layout([(10, [(10, 'Keep out of reach of children')])])).isEmpty, isTrue);
    });

    test('GS1 barcode data: bracketed and raw', () {
      final a = parseGs1('(01)08901234567892(17)280731(10)DL4521')!;
      expect(a.gtin, '08901234567892');
      expect(a.batch, 'DL4521');
      expect(a.expiry, DateTime(2028, 7, 31));
      final b = parseGs1(']d201089012345678921728073110AB12\u001d21SERIAL9')!;
      expect(b.gtin, '08901234567892');
      expect(b.expiry, DateTime(2028, 7, 31));
      expect(b.batch, 'AB12');
      expect(parseGs1('8901234567892'), isNull, reason: 'a plain EAN-13 is a barcode, not GS1 data');
    });
  });
}
