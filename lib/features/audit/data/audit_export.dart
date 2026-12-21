import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../../../core/dates.dart';
import '../../../core/log/app_log.dart';
import 'timeline_repository.dart';

/// PDFs list at most this many audit rows; the CSV always has everything.
const kAuditPdfMaxRows = 2000;

/// Streams every audit row matching [f] into a CSV file (UTF-8 with BOM so
/// Excel shows Hindi names correctly). Pages through the table, so memory
/// stays flat however long the log is.
Future<File> writeAuditCsv(TimelineRepository repo, AuditFilter f, String dir, {String? name}) async {
  await Directory(dir).create(recursive: true);
  final file = File(p.join(dir, name ?? 'audit-log-${_stamp(DateTime.now())}.csv'));
  final sink = file.openWrite();
  try {
    sink.add(const [0xEF, 0xBB, 0xBF]);
    sink.writeln(csvLine(kAuditCsvHeader));
    var offset = 0;
    while (true) {
      final rows = await repo.auditPage(f, offset: offset, limit: 500);
      for (final r in rows) {
        sink.writeln(csvLine(auditCsvCells(r)));
      }
      if (rows.length < 500) break;
      offset += rows.length;
    }
    await sink.flush();
  } finally {
    await sink.close();
  }
  return file;
}

Future<File> writeRecallCsv(String dir, String title, List<RecallRow> rows, String Function(int) qty) async {
  await Directory(dir).create(recursive: true);
  final file = File(p.join(dir, 'recall-${_safe(title)}-${_stamp(DateTime.now())}.csv'));
  final b = StringBuffer()
    ..write('\uFEFF')
    ..writeln(csvLine([title]))
    ..writeln(csvLine(['date', 'bill', 'customer', 'phone', 'quantity', 'note']));
  for (final r in rows) {
    b.writeln(csvLine([
      isoLocal(r.date),
      r.invoiceNo ?? (r.quickSale ? 'Quick sale' : ''),
      r.customerName ?? '',
      r.customerPhone ?? '',
      qty(r.qtyBase),
      r.cancelled ? 'Bill cancelled' : '',
    ]));
  }
  await file.writeAsString(b.toString(), flush: true);
  return file;
}

String _stamp(DateTime d) =>
    '${d.year}${d.month.toString().padLeft(2, '0')}${d.day.toString().padLeft(2, '0')}-'
    '${d.hour.toString().padLeft(2, '0')}${d.minute.toString().padLeft(2, '0')}';

String _safe(String s) => s.replaceAll(RegExp(r'[^A-Za-z0-9]+'), '-').replaceAll(RegExp(r'^-|-$'), '');

/// A simple landscape table report. Built in a background isolate.
class TableReport {
  const TableReport({
    required this.title,
    required this.subtitle,
    required this.headers,
    required this.rows,
    required this.flex,
    this.note,
  });
  final String title;
  final String subtitle;
  final List<String> headers;
  final List<List<String>> rows;
  final List<double> flex;
  final String? note;
}

Future<Uint8List> _build(TableReport r, ByteData regular, ByteData bold) async {
  final doc = pw.Document(title: r.title);
  final cellStyle = const pw.TextStyle(fontSize: 7);
  final headStyle = pw.TextStyle(fontSize: 7.5, fontWeight: pw.FontWeight.bold);
  doc.addPage(pw.MultiPage(
    pageFormat: PdfPageFormat.a4.landscape,
    margin: const pw.EdgeInsets.all(24),
    theme: pw.ThemeData.withFont(base: pw.Font.ttf(regular), bold: pw.Font.ttf(bold)),
    header: (ctx) => pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
      pw.Text(r.title, style: pw.TextStyle(fontSize: 13, fontWeight: pw.FontWeight.bold)),
      pw.Text(r.subtitle, style: const pw.TextStyle(fontSize: 8)),
      if (r.note != null) pw.Text(r.note!, style: const pw.TextStyle(fontSize: 8, color: PdfColors.red800)),
      pw.SizedBox(height: 6),
    ]),
    footer: (ctx) => pw.Align(
      alignment: pw.Alignment.centerRight,
      child: pw.Text('Page ${ctx.pageNumber} of ${ctx.pagesCount}', style: const pw.TextStyle(fontSize: 7)),
    ),
    build: (ctx) => [
      pw.TableHelper.fromTextArray(
        headers: r.headers,
        data: r.rows,
        headerStyle: headStyle,
        cellStyle: cellStyle,
        headerDecoration: const pw.BoxDecoration(color: PdfColors.grey300),
        columnWidths: {for (var i = 0; i < r.flex.length; i++) i: pw.FlexColumnWidth(r.flex[i])},
        cellAlignment: pw.Alignment.topLeft,
        border: const pw.TableBorder(horizontalInside: pw.BorderSide(width: 0.3, color: PdfColors.grey500)),
      ),
      if (r.rows.isEmpty) pw.Text('Nothing to show.'),
    ],
  ));
  return doc.save();
}

Future<Uint8List> renderTableReport(TableReport r, ByteData regular, ByteData bold) async {
  try {
    return await Isolate.run(() => _build(r, regular, bold));
  } catch (e, st) {
    AppLog.error('Report PDF isolate failed; rendering on the main thread', e, st);
    return _build(r, regular, bold);
  }
}

TableReport auditReport(List<AuditRow> rows, {required String shop, required String filterLabel, int? total}) =>
    TableReport(
      title: '${shop.isEmpty ? 'ChemistVoice' : shop} – Audit log',
      subtitle: '${filterLabel.isEmpty ? 'All entries' : filterLabel} · printed ${formatDateTime(DateTime.now())}',
      note: total != null && total > rows.length
          ? 'Showing the latest ${rows.length} of $total entries. Export CSV for the full list.'
          : null,
      headers: const ['#', 'Time', 'User', 'Action', 'Item', 'Source', 'Change', 'Voice / photo'],
      flex: const [0.6, 1.4, 1, 1.4, 1, 0.8, 4, 2.4],
      rows: [
        for (final r in rows)
          [
            '${r.entry.id}',
            formatDateTime(r.time),
            r.userName,
            r.entry.action,
            '${r.entry.entity} ${r.entry.entityId}',
            r.entry.source,
            auditSummary(r.entry),
            [
              if (r.entry.transcript != null)
                '"${r.entry.transcript}"${r.entry.confidence == null ? '' : ' (${(r.entry.confidence! * 100).round()}%)'}',
              if (r.entry.evidencePath != null) p.basename(r.entry.evidencePath!),
            ].join(' '),
          ],
      ],
    );

TableReport recallReport(String title, List<RecallRow> rows, String Function(int) qty, {required String shop}) =>
    TableReport(
      title: '${shop.isEmpty ? 'ChemistVoice' : shop} – Batch recall',
      subtitle: '$title · printed ${formatDateTime(DateTime.now())}',
      headers: const ['Date', 'Bill', 'Customer', 'Phone', 'Quantity', 'Note'],
      flex: const [1.4, 1.4, 2, 1.3, 1.2, 1.2],
      rows: [
        for (final r in rows)
          [
            formatDateTime(r.date),
            r.invoiceNo ?? (r.quickSale ? 'Quick sale' : ''),
            r.customerName ?? (r.quickSale ? '' : 'Walk-in'),
            r.customerPhone ?? '',
            qty(r.qtyBase),
            r.cancelled ? 'Bill cancelled' : '',
          ],
      ],
    );
