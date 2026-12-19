import 'dart:isolate';
import 'dart:typed_data';

import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../../../core/dates.dart';
import '../../../core/log/app_log.dart';
import '../../../core/money.dart';
import '../../../core/number_words.dart';
import '../../settings/domain/shop_profile.dart';
import '../domain/bill_calculator.dart';
import 'billing_service.dart';

class InvoiceFonts {
  const InvoiceFonts({required this.regular, required this.bold});
  final pw.Font regular;
  final pw.Font bold;

  static InvoiceFonts fromBytes(ByteData regular, ByteData bold) =>
      InvoiceFonts(regular: pw.Font.ttf(regular), bold: pw.Font.ttf(bold));
}

/// Extension point: more invoice layouts (thermal 80 mm, A4...) can implement
/// this later. The demo ships one template.
abstract class InvoiceTemplate {
  Future<Uint8List> build(SaleDetail sale, ShopProfile shop, InvoiceFonts fonts);
}

String _amt(int paise) => formatRupees(paise, symbol: false);

class StandardInvoiceTemplate implements InvoiceTemplate {
  const StandardInvoiceTemplate();

  @override
  Future<Uint8List> build(SaleDetail d, ShopProfile shop, InvoiceFonts fonts) async {
    final s = d.sale;
    final doc = pw.Document(title: 'Invoice ${s.invoiceNo}', author: shop.name);
    const small = 7.5;
    final hasDiscount = d.items.any((i) => i.item.discountPaise > 0);
    final gst = s.isGst;

    pw.Widget cell(String text, {bool bold = false, pw.TextAlign align = pw.TextAlign.left, double size = small}) =>
        pw.Padding(
          padding: const pw.EdgeInsets.symmetric(horizontal: 2, vertical: 2),
          child: pw.Text(text,
              textAlign: align,
              style: pw.TextStyle(fontSize: size, fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal)),
        );

    String mrpLabel(SaleItemView v) => '${_amt(v.item.mrpPaise)}/${v.pack.levelName(v.item.pricePackUnits)}';

    final headers = <String>[
      '#', 'Item', 'Batch', 'Exp', 'Qty', 'MRP',
      if (gst) 'GST',
      if (hasDiscount) 'Disc',
      'Amount',
    ];
    final rows = <pw.TableRow>[
      pw.TableRow(
        decoration: const pw.BoxDecoration(color: PdfColors.grey200),
        children: [
          for (final h in headers)
            cell(h, bold: true, align: h == 'Amount' || h == 'Disc' || h == 'MRP' ? pw.TextAlign.right : pw.TextAlign.left),
        ],
      ),
    ];
    var lastLine = -1;
    for (final v in d.items) {
      final first = v.item.lineNo != lastLine;
      lastLine = v.item.lineNo;
      rows.add(pw.TableRow(
        decoration: const pw.BoxDecoration(
            border: pw.Border(bottom: pw.BorderSide(color: PdfColors.grey300, width: 0.5))),
        children: [
          cell(first ? '${v.item.lineNo}' : ''),
          cell(first ? '${v.productName}\n${v.product.form}' : '  "'),
          cell(v.batch.batchNo),
          cell(formatExpiry(v.batch.expiry)),
          cell(describeQty(v.item.qtyBase, v.item.unitName, v.item.unitsPer, v.pack)),
          cell(mrpLabel(v), align: pw.TextAlign.right),
          if (gst) cell(formatPercentBp(v.item.gstBp)),
          if (hasDiscount) cell(v.item.discountPaise > 0 ? _amt(v.item.discountPaise) : '', align: pw.TextAlign.right),
          cell(_amt(v.item.amountPaise), align: pw.TextAlign.right),
        ],
      ));
    }

    pw.Widget totalRow(String label, String value, {bool bold = false, double size = 8.5}) => pw.Padding(
          padding: const pw.EdgeInsets.symmetric(vertical: 1),
          child: pw.Row(children: [
            pw.Expanded(
                child: pw.Text(label,
                    textAlign: pw.TextAlign.right,
                    style: pw.TextStyle(fontSize: size, fontWeight: bold ? pw.FontWeight.bold : null))),
            pw.SizedBox(
              width: 70,
              child: pw.Text(value,
                  textAlign: pw.TextAlign.right,
                  style: pw.TextStyle(fontSize: size, fontWeight: bold ? pw.FontWeight.bold : null)),
            ),
          ]),
        );

    final taxRows = d.taxByRate.entries.where((e) => e.key > 0).toList()..sort((a, b) => a.key.compareTo(b.key));

    doc.addPage(pw.MultiPage(
      pageFormat: PdfPageFormat.a5,
      margin: const pw.EdgeInsets.all(10 * PdfPageFormat.mm),
      theme: pw.ThemeData.withFont(base: fonts.regular, bold: fonts.bold),
      header: (ctx) => ctx.pageNumber == 1
          ? pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.center, children: [
              pw.Text(shop.name, style: pw.TextStyle(fontSize: 15, fontWeight: pw.FontWeight.bold)),
              if (shop.address.isNotEmpty)
                pw.Text(shop.address, textAlign: pw.TextAlign.center, style: const pw.TextStyle(fontSize: 8)),
              pw.Text(
                [
                  if (shop.phone.isNotEmpty) 'Ph: ${shop.phone}',
                  if (gst && shop.gstin.isNotEmpty) 'GSTIN: ${shop.gstin}',
                  if (shop.dlNumbers.isNotEmpty) 'D.L. No: ${shop.dlNumbers}',
                ].join('   '),
                style: const pw.TextStyle(fontSize: 7.5),
              ),
              pw.SizedBox(height: 4),
              pw.Container(
                width: double.infinity,
                padding: const pw.EdgeInsets.symmetric(vertical: 2),
                decoration: const pw.BoxDecoration(
                    border: pw.Border.symmetric(horizontal: pw.BorderSide(width: 0.8))),
                child: pw.Text(gst ? 'TAX INVOICE' : 'CASH MEMO',
                    textAlign: pw.TextAlign.center,
                    style: pw.TextStyle(fontSize: 10, fontWeight: pw.FontWeight.bold, letterSpacing: 1.5)),
              ),
              if (d.isCancelled)
                pw.Text('CANCELLED',
                    style: pw.TextStyle(fontSize: 16, color: PdfColors.red, fontWeight: pw.FontWeight.bold)),
              pw.SizedBox(height: 4),
              pw.Row(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
                pw.Expanded(
                  child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
                    pw.Text('Bill No: ${s.invoiceNo}',
                        style: pw.TextStyle(fontSize: 8.5, fontWeight: pw.FontWeight.bold)),
                    pw.Text('Date: ${formatDateTime(s.createdAt)}', style: const pw.TextStyle(fontSize: 8)),
                  ]),
                ),
                pw.Expanded(
                  child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.end, children: [
                    pw.Text('Patient: ${d.customer?.name ?? 'Walk-in customer'}',
                        style: const pw.TextStyle(fontSize: 8)),
                    if ((d.customer?.phone ?? '').isNotEmpty)
                      pw.Text('Ph: ${d.customer!.phone}', style: const pw.TextStyle(fontSize: 8)),
                    pw.Text('Payment: ${s.paymentMode.label}', style: const pw.TextStyle(fontSize: 8)),
                  ]),
                ),
              ]),
              pw.SizedBox(height: 4),
            ])
          : pw.Text('${shop.name} - ${s.invoiceNo} (contd.)', style: const pw.TextStyle(fontSize: 7)),
      footer: (ctx) => pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceBetween, children: [
        pw.Text('Computer generated bill', style: const pw.TextStyle(fontSize: 6.5, color: PdfColors.grey700)),
        pw.Text('Page ${ctx.pageNumber} of ${ctx.pagesCount}',
            style: const pw.TextStyle(fontSize: 6.5, color: PdfColors.grey700)),
      ]),
      build: (ctx) => [
        pw.Table(
          columnWidths: {
            0: const pw.FixedColumnWidth(12),
            1: const pw.FlexColumnWidth(3.2),
            2: const pw.FlexColumnWidth(1.4),
            3: const pw.FixedColumnWidth(26),
            4: const pw.FlexColumnWidth(1.5),
            5: const pw.FlexColumnWidth(1.6),
          },
          children: rows,
        ),
        pw.SizedBox(height: 6),
        totalRow('Total MRP', _amt(s.grossPaise)),
        if (d.discountPaise > 0) totalRow('Discount', '- ${_amt(d.discountPaise)}'),
        if (gst) ...[
          totalRow('Taxable value', _amt(d.taxablePaise), size: 7.5),
          for (final e in taxRows) ...[
            totalRow('CGST @ ${formatPercentBp(e.key ~/ 2)}', _amt(e.value.$2 ~/ 2), size: 7.5),
            totalRow('SGST @ ${formatPercentBp(e.key - e.key ~/ 2)}', _amt(e.value.$2 - e.value.$2 ~/ 2), size: 7.5),
          ],
        ],
        if (s.roundOffPaise != 0)
          totalRow('Round off', '${s.roundOffPaise > 0 ? '+' : '-'} ${_amt(s.roundOffPaise.abs())}', size: 7.5),
        pw.Divider(thickness: 0.8),
        totalRow('Net payable', formatRupees(s.totalPaise), bold: true, size: 11),
        pw.SizedBox(height: 2),
        pw.Text(rupeesInWords(s.totalPaise), style: const pw.TextStyle(fontSize: 7.5)),
        pw.SizedBox(height: 14),
        pw.Row(crossAxisAlignment: pw.CrossAxisAlignment.end, children: [
          pw.Expanded(
            child: pw.Text(shop.footer, style: const pw.TextStyle(fontSize: 7.5, color: PdfColors.grey800)),
          ),
          pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.end, children: [
            pw.Text('For ${shop.name}', style: const pw.TextStyle(fontSize: 7.5)),
            pw.SizedBox(height: 16),
            pw.Text('Pharmacist / Authorised signatory', style: const pw.TextStyle(fontSize: 6.5)),
          ]),
        ]),
      ],
    ));
    return doc.save();
  }
}

/// File name for sharing: "Invoice CV-2627-00001.pdf".
String invoiceFileName(String invoiceNo) => 'Invoice ${invoiceNo.replaceAll('/', '-')}.pdf';

/// Renders the invoice off the UI thread; falls back to the UI thread if the
/// background isolate cannot be used.
Future<Uint8List> renderInvoicePdf(SaleDetail d, ShopProfile shop, ByteData regular, ByteData bold,
    {InvoiceTemplate template = const StandardInvoiceTemplate()}) async {
  try {
    return await Isolate.run(() => template.build(d, shop, InvoiceFonts.fromBytes(regular, bold)));
  } catch (e, st) {
    AppLog.error('PDF isolate failed; rendering on the main thread', e, st);
    return template.build(d, shop, InvoiceFonts.fromBytes(regular, bold));
  }
}
