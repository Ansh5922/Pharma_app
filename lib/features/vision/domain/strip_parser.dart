/// Reads batch, expiry and MRP from a photo of a strip or carton, and the
/// GS1 data some packs carry in their barcode / DataMatrix.
library;

import '../../../core/dates.dart';
import 'invoice_parser.dart';
import 'ocr_models.dart';

class StripReading {
  const StripReading({
    this.batch = '',
    this.expiry,
    this.mfg,
    this.mrpPaise,
    this.unitsPerPack,
    this.lines = const [],
  });

  final String batch;
  final DateTime? expiry;
  final DateTime? mfg;
  final int? mrpPaise;

  /// "per strip of 15 tablets" -> 15.
  final int? unitsPerPack;

  /// Printed lines, top to bottom (to find the medicine name).
  final List<String> lines;

  bool get isEmpty => batch.isEmpty && expiry == null && mrpPaise == null;
}

final _batchRe = RegExp(
  r'(?:\bB\.?\s*NO\b\.?|\bBATCH\s*(?:NO\b\.?|NUMBER)?|\bLOT\s*(?:NO\b\.?)?)\s*[:.\-]?\s*([A-Z0-9][A-Z0-9\-/]{2,15})',
);
const _datePart = r'([A-Z]{3}[A-Z]*[\s.\-/,]*\d{2,4}|\d{1,2}\s*[/\-.]\s*\d{2,4}|\d{1,2}[/\-.]\d{1,2}[/\-.]\d{2,4})';
final _expRe = RegExp(r'(?:\bEXP(?:IRY)?\b\.?\s*(?:DATE|DT)?\.?|\bUSE\s+BEFORE|\bBEST\s+BEFORE|\bE\s*[:.]\s*(?=\d))\s*[:.\-]?\s*' + _datePart);
final _mfgRe = RegExp(r'(?:\bMF[GD]\b\.?\s*(?:DATE|DT)?\.?|\bMANUFACTURED\s+ON|\bM\s*[:.]\s*(?=\d))\s*[:.\-]?\s*' + _datePart);
final _mrpRe = RegExp(r'M\s*\.?\s*R\s*\.?\s*P\s*\.?[^0-9]{0,25}?(\d{1,5}(?:[.,]\d{1,2})?)');
final _perPackRe = RegExp(r'(?:STRIP|PACK|BLISTER)\s*(?:OF)?\s*(\d{1,3})\s*(?:TAB|CAP|TABLETS|CAPSULES|\b)|(\d{1,3})\s*(?:TABLETS|CAPSULES|TABS|CAPS)\b');

/// [page] words are grouped into printed lines by the caller's order (top to bottom).
StripReading parseStrip(OcrPage page) {
  final lines = _lines(page);
  final text = lines.join('\n').toUpperCase();

  var batch = '';
  final b = _batchRe.firstMatch(text);
  if (b != null) batch = b[1]!.replaceAll(RegExp(r'[^A-Z0-9\-/]'), '');
  // "B.No.EXP" when the batch was not read: not a batch.
  if (const ['EXP', 'MFG', 'MFD', 'MRP', 'DATE'].any(batch.startsWith)) batch = '';

  DateTime? expiry, mfg;
  final e = _expRe.firstMatch(text);
  if (e != null) expiry = expiryFromText(e[1]!.replaceAll(' ', ''), column: true);
  final m = _mfgRe.firstMatch(text);
  if (m != null) mfg = expiryFromText(m[1]!.replaceAll(' ', ''), column: true);
  if (expiry == null) {
    // Unlabelled dates: the later one is the expiry.
    final dates = <DateTime>[
      for (final t in text.split(RegExp(r'\s+'))) ?expiryFromText(t),
    ]..sort();
    if (dates.length >= 2) {
      expiry = dates.last;
      mfg ??= dates.first;
    } else if (dates.length == 1 && mfg == null) {
      expiry = dates.single;
    }
  }
  if (expiry != null && mfg != null && expiry == mfg) mfg = null;

  int? mrp;
  final p = _mrpRe.firstMatch(text);
  if (p != null) mrp = parseAmountPaise(p[1]!.replaceAll(',', '.'));

  int? per;
  final pp = _perPackRe.firstMatch(text);
  if (pp != null) per = int.tryParse(pp[1] ?? pp[2] ?? '');

  return StripReading(batch: batch, expiry: expiry, mfg: mfg, mrpPaise: mrp, unitsPerPack: per, lines: lines);
}

/// Printed lines in reading order: groups words whose centres are level.
List<String> _lines(OcrPage page) {
  if (page.words.isEmpty) {
    return page.text.split('\n').map((l) => l.trim()).where((l) => l.isNotEmpty).toList();
  }
  final ws = [...page.words]..sort((a, b) => a.cy.compareTo(b.cy));
  final rows = <List<OcrWord>>[];
  for (final w in ws) {
    if (rows.isNotEmpty) {
      final r = rows.last;
      final cy = r.fold(0.0, (s, x) => s + x.cy) / r.length;
      if ((w.cy - cy).abs() <= w.height * 0.5) {
        r.add(w);
        continue;
      }
    }
    rows.add([w]);
  }
  return [
    for (final r in rows) (r..sort((a, b) => a.left.compareTo(b.left))).map((w) => w.text).join(' '),
  ];
}

/// Lines worth matching against medicine names (not batch/MRP/legal text).
List<String> nameCandidateLines(List<String> lines) {
  const skip = [
    'batch', 'b.no', 'b. no', 'exp', 'mfg', 'mfd', 'mrp', 'm.r.p', 'lic', 'manufactured', 'marketed', 'mfd.',
    'store', 'keep', 'dosage', 'schedule', 'warning', 'composition', 'each', 'contains', 'incl', 'taxes', 'www',
    'protect', 'directed', 'physician', 'rx', 'only', 'ltd', 'limited', 'pvt', 'pharma', 'india',
  ];
  return [
    for (final l in lines)
      if (RegExp('[A-Za-z]{3}').hasMatch(l) && !skip.any(l.toLowerCase().contains)) l,
  ];
}

// ------------------------------------------------------------ GS1

class Gs1Data {
  const Gs1Data({this.gtin, this.batch, this.expiry});
  final String? gtin;
  final String? batch;
  final DateTime? expiry;
  bool get isEmpty => gtin == null && batch == null && expiry == null;
}

/// Parses GS1 element strings: "(01)08901234567890(17)270731(10)AB123" or
/// the raw form with FNC1 (ASCII 29) separators. Returns null if not GS1.
Gs1Data? parseGs1(String raw) {
  var s = raw.trim();
  if (s.startsWith(']d2') || s.startsWith(']Q3') || s.startsWith(']C1')) s = s.substring(3);
  String? gtin, batch;
  DateTime? expiry;
  if (s.contains('(')) {
    for (final m in RegExp(r'\((\d{2,4})\)([^(]*)').allMatches(s)) {
      final ai = m[1]!, v = m[2]!.trim();
      if (ai == '01') gtin = v;
      if (ai == '10') batch = v;
      if (ai == '17') expiry = _gs1Date(v);
    }
  } else {
    var i = 0;
    const gs = '\u001d';
    while (i + 2 <= s.length) {
      final ai = s.substring(i, i + 2);
      i += 2;
      if (ai == '01' && i + 14 <= s.length) {
        gtin = s.substring(i, i + 14);
        i += 14;
      } else if ((ai == '17' || ai == '11' || ai == '15') && i + 6 <= s.length) {
        if (ai == '17') expiry = _gs1Date(s.substring(i, i + 6));
        i += 6;
      } else if (ai == '10' || ai == '21') {
        final end = s.indexOf(gs, i);
        final v = s.substring(i, end < 0 ? s.length : end);
        if (ai == '10') batch = v;
        i = end < 0 ? s.length : end + 1;
      } else {
        break;
      }
    }
  }
  final d = Gs1Data(gtin: gtin, batch: batch, expiry: expiry);
  return d.isEmpty ? null : d;
}

/// YYMMDD; day 00 means end of month.
DateTime? _gs1Date(String v) {
  if (!RegExp(r'^\d{6}$').hasMatch(v)) return null;
  final y = 2000 + int.parse(v.substring(0, 2)), m = int.parse(v.substring(2, 4));
  if (m < 1 || m > 12) return null;
  return endOfMonth(y, m); // stock expiry is tracked by month (day 00 = end of month)
}
