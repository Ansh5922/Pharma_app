/// Turns the words read from a supplier invoice photo into item rows.
///
/// 1. Straighten: words are rotated by the median text angle (tilted photo).
/// 2. Rows: words are grouped by vertical position.
/// 3. Columns: if a header row ("Product, Batch, Exp, Qty, Rate, MRP,
///    Amount") is found, each value goes to the column under its header.
/// 4. Every row is checked by content as well (batch looks like A12B34,
///    expiry like 03/27, qty x rate = amount). When the header mapping does not
///    add up, the numbers are re-arranged so that it does, if possible.
/// Pure Dart: runs in a background isolate and is unit-tested with layouts.
library;

import 'dart:math' as math;

import '../../../core/dates.dart';
import 'ocr_models.dart';

enum InvoiceColumn { item, pack, batch, expiry, qty, free, rate, mrp, amount, other }

/// One item row as read. Money in paise. [qty] and [free] are in the pack the
/// invoice counts in (usually strips); rate and MRP are per that pack.
class InvoiceLine {
  const InvoiceLine({
    required this.itemText,
    this.packHint = '',
    this.batch = '',
    this.expiryText = '',
    this.expiry,
    this.qty,
    this.free = 0,
    this.ratePaise,
    this.mrpPaise,
    this.amountPaise,
    this.top = 0,
    this.bottom = 0,
    this.raw = '',
  });

  final String itemText;

  /// Pack as printed ("10x15", "15's"), if any.
  final String packHint;
  final String batch;
  final String expiryText;
  final DateTime? expiry;
  final int? qty;
  final int free;
  final int? ratePaise;
  final int? mrpPaise;
  final int? amountPaise;

  /// Position on the photo (to highlight the row).
  final double top;
  final double bottom;
  final String raw;

  /// Base units per pack from [packHint]: "10x15" -> 15, "15's" -> 15, "1x10" -> 10.
  int? get unitsPerPackHint {
    final x = RegExp(r'(\d+)\s*[x×*]\s*(\d+)', caseSensitive: false).firstMatch(packHint);
    if (x != null) return int.parse(x[2]!);
    final s = RegExp(r"(\d+)\s*'?\s*s\b", caseSensitive: false).firstMatch(packHint);
    if (s != null) return int.parse(s[1]!);
    final t = RegExp(r'(\d+)\s*(tab|cap|tablets|capsules)', caseSensitive: false).firstMatch(packHint);
    if (t != null) return int.parse(t[1]!);
    return null;
  }

  @override
  String toString() => 'InvoiceLine("$itemText", batch $batch, exp $expiryText, qty $qty+$free, '
      'rate $ratePaise, mrp $mrpPaise, amt $amountPaise)';
}

class ParsedInvoice {
  const ParsedInvoice({
    required this.lines,
    this.totalPaise,
    this.invoiceNo = '',
    this.invoiceDate,
    this.supplierText = '',
    this.headerFound = false,
  });

  final List<InvoiceLine> lines;

  /// Grand total printed on the invoice, if found.
  final int? totalPaise;
  final String invoiceNo;
  final DateTime? invoiceDate;

  /// Most prominent text at the top (usually the supplier's name).
  final String supplierText;
  final bool headerFound;

  int get sumOfLinesPaise => lines.fold(0, (s, l) => s + (l.amountPaise ?? 0));
}

// ------------------------------------------------------------ tokens

final _alnumBatch = RegExp(r'^(?=.*[A-Z])(?=.*\d)[A-Z0-9\-/]{3,16}$');
final _unitToken = RegExp(r'^\d+(\.\d+)?(mg|ml|mcg|g|gm|kg|iu|%|s|cm|m)$', caseSensitive: false);
final _packToken = RegExp(r"^(\d+\s*[x×*]\s*\d+([a-z]+)?|\d+'s|\d+s|\d+'S)$", caseSensitive: false);
final _hsnToken = RegExp(r'^3\d{3}(\d{2}){0,2}$');
const _monthWords = ['jan', 'feb', 'mar', 'apr', 'may', 'jun', 'jul', 'aug', 'sep', 'oct', 'nov', 'dec'];

/// Money/quantity in paise, tolerating common OCR slips (O->0, l->1) and
/// Indian digit grouping. Null if not a number.
int? parseAmountPaise(String raw) {
  var t = raw.trim().replaceAll(RegExp(r'^(rs\.?|₹)', caseSensitive: false), '').replaceAll(',', '');
  if (t.isEmpty || t.endsWith('%')) return null;
  final digits = t.replaceAll(RegExp(r'[^0-9]'), '').length;
  if (digits * 2 >= t.length) {
    t = t.replaceAll(RegExp('[Oo]'), '0').replaceAll(RegExp('[lI|]'), '1');
  }
  final m = RegExp(r'^(\d+)(?:\.(\d{1,3}))?$').firstMatch(t);
  if (m == null) return null;
  final frac = (m[2] ?? '').padRight(2, '0').substring(0, 2);
  final third = (m[2] ?? '').length == 3 ? int.parse(m[2]![2]) : 0;
  return int.parse(m[1]!) * 100 + int.parse(frac) + (third >= 5 ? 1 : 0);
}

bool _hasLetters(String s) => RegExp('[A-Za-z]').hasMatch(s);

/// Expiry as printed in a table cell or free text. Stricter than
/// [parseExpiry] outside an expiry column: "3.50" is a price, not March 2050.
DateTime? expiryFromText(String raw, {bool column = false}) {
  final t = raw.trim().replaceAll(RegExp(r'^(exp(iry)?|ex)[.:\s]*', caseSensitive: false), '');
  if (t.isEmpty) return null;
  final lower = t.toLowerCase();
  final hasMonthWord = _monthWords.any(lower.startsWith);
  final hasSep = RegExp(r'^\d{1,2}\s*[/\-]\s*(\d{2}|\d{4})$').hasMatch(t) ||
      RegExp(r'^\d{1,2}[/\-.]\d{1,2}[/\-.](\d{2}|\d{4})$').hasMatch(t) ||
      RegExp(r'^\d{4}[/\-]\d{1,2}$').hasMatch(t);
  if (!column && !hasMonthWord && !hasSep) return null;
  return parseExpiry(t);
}

/// Full date (invoice date): 12/03/2026, 12-03-26, 12.03.2026, 12 Mar 2026.
DateTime? parseFullDate(String raw) {
  final s = raw.trim().toLowerCase();
  var m = RegExp(r'(\d{1,2})[/\-.](\d{1,2})[/\-.](\d{4}|\d{2})').firstMatch(s);
  if (m != null) {
    final d = int.parse(m[1]!), mo = int.parse(m[2]!);
    var y = int.parse(m[3]!);
    if (y < 100) y += 2000;
    if (mo >= 1 && mo <= 12 && d >= 1 && d <= 31) return DateTime(y, mo, d);
  }
  m = RegExp(r'(\d{1,2})[\s\-/]*([a-z]{3})[a-z]*[\s\-/,]*(\d{4}|\d{2})').firstMatch(s);
  if (m != null) {
    final mo = _monthWords.indexOf(m[2]!) + 1;
    var y = int.parse(m[3]!);
    if (y < 100) y += 2000;
    if (mo > 0) return DateTime(y, mo, int.parse(m[1]!));
  }
  return null;
}

// ------------------------------------------------------------ layout

class _Word {
  _Word(this.w, this.x0, this.x1, this.cy, this.h);
  final OcrWord w;
  final double x0, x1, cy, h;
  String get text => w.text;
}

class _Cell {
  _Cell(this.words);
  final List<_Word> words;
  double get left => words.first.x0;
  double get right => words.last.x1;
  double get cx => (left + right) / 2;
  String get text => words.map((w) => w.text).join(' ');
}

class _Row {
  _Row(this.words);
  final List<_Word> words;
  late List<_Cell> cells;
  double get cy => words.fold(0.0, (s, w) => s + w.cy) / words.length;
  double get top => words.map((w) => w.w.top).reduce(math.min);
  double get bottom => words.map((w) => w.w.bottom).reduce(math.max);
  String get text => words.map((w) => w.text).join(' ');
  double get medianHeight => _median(words.map((w) => w.h).toList());
}

double _median(List<double> v) {
  if (v.isEmpty) return 0;
  final s = [...v]..sort();
  return s[s.length ~/ 2];
}

List<_Row> _rows(List<OcrWord> words) {
  if (words.isEmpty) return const [];
  // Straighten a tilted photo using the recogniser's line angles.
  final angles = [for (final w in words) if (w.angle.abs() < 20) w.angle];
  final deg = _median(angles);
  final a = deg * math.pi / 180, cosA = math.cos(a), sinA = math.sin(a);
  final ws = [
    for (final w in words)
      _Word(
        w,
        w.left * cosA + w.cy * sinA,
        w.right * cosA + w.cy * sinA,
        w.cy * cosA - w.cx * sinA,
        w.height,
      ),
  ]..sort((p, q) => p.cy.compareTo(q.cy));
  final h = _median(ws.map((w) => w.h).toList());
  final rows = <_Row>[];
  for (final w in ws) {
    final last = rows.isEmpty ? null : rows.last;
    if (last != null && (w.cy - last.cy).abs() <= 0.55 * h) {
      last.words.add(w);
    } else {
      rows.add(_Row([w]));
    }
  }
  for (final r in rows) {
    r.words.sort((p, q) => p.x0.compareTo(q.x0));
    final gap = 0.9 * math.max(r.medianHeight, h * 0.8);
    final cells = <_Cell>[];
    for (final w in r.words) {
      if (cells.isNotEmpty && w.x0 - cells.last.right <= gap) {
        cells.last.words.add(w);
      } else {
        cells.add(_Cell([w]));
      }
    }
    r.cells = cells;
  }
  return rows;
}

// ------------------------------------------------------------ header

const _headerWords = <InvoiceColumn, List<String>>{
  InvoiceColumn.item: ['product', 'item', 'description', 'particulars', 'particular', 'name', 'medicine', 'goods'],
  InvoiceColumn.pack: ['pack', 'packing', 'pkg', 'size'],
  InvoiceColumn.batch: ['batch', 'bno', 'b.no', 'batchno', 'lot', 'b.no.'],
  InvoiceColumn.expiry: ['exp', 'expiry', 'exp.', 'expdt', 'exp.dt', 'expdate', 'exp.date'],
  InvoiceColumn.qty: ['qty', 'quantity', 'qty.', 'qnty', 'quan'],
  InvoiceColumn.free: ['free', 'fr', 'f.qty', 'fqty', 'bonus', 'sch', 'scheme'],
  InvoiceColumn.rate: ['rate', 'ptr', 'p.rate', 'prate', 'pur.rate', 'price', 'pts'],
  InvoiceColumn.mrp: ['mrp', 'm.r.p', 'm.r.p.', 'mrp.'],
  InvoiceColumn.amount: ['amount', 'amt', 'amt.', 'value', 'total', 'net', 'taxable'],
  InvoiceColumn.other: ['hsn', 'gst', 'gst%', 'disc', 'disc%', 'dis', 'sr', 'sno', 's.no', 'sl', 'mfg', 'mfr', 'cgst', 'sgst', 'igst', 'tax', 'cd'],
};

InvoiceColumn? _headerRole(String word) {
  final w = word.toLowerCase().replaceAll(RegExp(r'[^a-z.%]'), '');
  if (w.isEmpty) return null;
  final bare = w.replaceAll('.', '');
  for (final e in _headerWords.entries) {
    for (final k in e.value) {
      if (w == k || bare == k.replaceAll('.', '')) return e.key;
    }
  }
  return null;
}

class _Column {
  _Column(this.role, this.left, this.right);
  final InvoiceColumn role;
  double left, right;
  double get cx => (left + right) / 2;
}

/// The header row and its columns (left to right), or null.
(int, List<_Column>)? _findHeader(List<_Row> rows) {
  (int, List<_Column>)? best;
  var bestScore = 0;
  for (var i = 0; i < rows.length; i++) {
    final cols = <_Column>[];
    for (final c in rows[i].cells) {
      InvoiceColumn? role;
      for (final w in c.words) {
        final r = _headerRole(w.text);
        if (r != null && r != InvoiceColumn.other) {
          role = r;
          break;
        }
        role ??= r;
      }
      if (role == null) continue;
      // "Exp Qty" read as one cell: keep the first role, the rest is rare.
      if (cols.isNotEmpty && cols.last.role == role) {
        cols.last.right = c.right;
      } else {
        cols.add(_Column(role, c.left, c.right));
      }
    }
    final roles = cols.map((c) => c.role).where((r) => r != InvoiceColumn.other).toSet();
    final hasMoney = roles.intersection({InvoiceColumn.qty, InvoiceColumn.rate, InvoiceColumn.amount, InvoiceColumn.mrp}).isNotEmpty;
    if (roles.length >= 3 && hasMoney && roles.length > bestScore) {
      bestScore = roles.length;
      best = (i, cols);
    }
  }
  return best;
}

Map<InvoiceColumn, String> _mapToColumns(_Row row, List<_Column> cols) {
  final out = <InvoiceColumn, List<String>>{};
  for (final c in row.cells) {
    // Column whose span (widened to the midpoints between headers) holds the cell centre.
    var bestIdx = 0;
    var bestDist = double.infinity;
    for (var k = 0; k < cols.length; k++) {
      final lo = k == 0 ? double.negativeInfinity : (cols[k - 1].right + cols[k].left) / 2;
      final hi = k == cols.length - 1 ? double.infinity : (cols[k].right + cols[k + 1].left) / 2;
      final x = cols[k].role == InvoiceColumn.item ? c.left : c.cx;
      if (x >= lo && x < hi) {
        bestIdx = k;
        bestDist = 0;
        break;
      }
      final d = (x - cols[k].cx).abs();
      if (d < bestDist) {
        bestDist = d;
        bestIdx = k;
      }
    }
    out.putIfAbsent(cols[bestIdx].role, () => []).add(c.text);
  }
  return {for (final e in out.entries) e.key: e.value.join(' ')};
}

// ------------------------------------------------------------ rows

const _notItemWords = [
  'total', 'subtotal', 'sub total', 'grand', 'cgst', 'sgst', 'igst', 'gst', 'round', 'discount', 'less',
  'taxable', 'rupees', 'amount in words', 'net payable', 'net amount', 'bill amount', 'balance', 'outstanding',
  'e & o', 'e.&o', 'terms', 'signature', 'authorised', 'authorized', 'for ',
];

class _Num {
  _Num(this.index, this.paise);
  final int index;
  final int paise;
  bool get isWhole => paise % 100 == 0;
}

/// Picks qty, rate and amount so that qty x rate = amount (within ₹1).
({int qty, int rate, int amount, int? free, int? mrp})? _solve(List<_Num> nums) {
  if (nums.length < 3) return null;
  for (var a = nums.length - 1; a >= 2; a--) {
    final amount = nums[a].paise;
    if (amount <= 0) continue;
    for (var i = 0; i < a; i++) {
      final q = nums[i];
      if (!q.isWhole || q.paise <= 0 || q.paise > 10000000) continue;
      final qty = q.paise ~/ 100;
      for (var j = i + 1; j < a; j++) {
        final rate = nums[j].paise;
        if (rate <= 0) continue;
        if ((qty * rate - amount).abs() <= 100) {
          int? free;
          for (var k = i + 1; k < j; k++) {
            if (nums[k].isWhole && nums[k].paise < q.paise * 2) {
              free = nums[k].paise ~/ 100;
              break;
            }
          }
          int? mrp;
          var bestGap = 1 << 30;
          for (var k = i + 1; k < a; k++) {
            if (k == j || nums[k].paise <= rate || nums[k].paise > rate * 5) continue;
            final g = (k - j).abs();
            if (g < bestGap) {
              bestGap = g;
              mrp = nums[k].paise;
            }
          }
          return (qty: qty, rate: rate, amount: amount, free: free, mrp: mrp);
        }
      }
    }
  }
  return null;
}

/// Reads one row by content alone (no header): item words, pack, batch,
/// expiry, then numbers.
InvoiceLine? _rowByContent(_Row row) {
  final tokens = [for (final w in row.words) w.text.trim()].where((t) => t.isNotEmpty).toList();
  if (tokens.isEmpty) return null;
  var start = 0;
  if (RegExp(r'^\d{1,3}[.)]?$').hasMatch(tokens.first) && tokens.length > 3) start = 1;

  // Expiry (one token "03/27", or month word + year "MAR 27").
  int? expIdx;
  var expLen = 1;
  DateTime? expiry;
  for (var i = start + 1; i < tokens.length; i++) {
    final e = expiryFromText(tokens[i]);
    if (e != null) {
      expIdx = i;
      expiry = e;
      break;
    }
    if (i + 1 < tokens.length && _monthWords.contains(tokens[i].toLowerCase().replaceAll('.', '')) &&
        RegExp(r'^\d{2}(\d{2})?$').hasMatch(tokens[i + 1])) {
      final e2 = expiryFromText('${tokens[i]}-${tokens[i + 1]}');
      if (e2 != null) {
        expIdx = i;
        expLen = 2;
        expiry = e2;
        break;
      }
    }
  }

  // Batch: letters+digits, not a unit/pack/expiry; nearest before the expiry.
  bool batchLike(String t) {
    final u = t.toUpperCase().replaceAll(RegExp(r'^(B\.?NO\.?|BATCH)[:.]?'), '');
    return _alnumBatch.hasMatch(u) && !_unitToken.hasMatch(t) && !_packToken.hasMatch(t) && expiryFromText(t) == null;
  }

  int? batchIdx;
  final searchEnd = expIdx ?? tokens.length;
  for (var i = searchEnd - 1; i > start; i--) {
    if (batchLike(tokens[i])) {
      // Must follow at least one word of the name.
      if (tokens.sublist(start, i).any(_hasLetters)) {
        batchIdx = i;
        break;
      }
    }
  }
  if (batchIdx == null && expIdx != null && expIdx > start + 1 && RegExp(r'^\d{5,}$').hasMatch(tokens[expIdx - 1])) {
    batchIdx = expIdx - 1; // all-digit batch printed right before expiry
  }

  // Numbers after batch/expiry (or the trailing numeric run).
  var numFrom = [?batchIdx, if (expIdx != null) expIdx + expLen - 1].fold<int>(-1, math.max) + 1;
  var itemEnd = [?batchIdx, ?expIdx].fold<int>(tokens.length, math.min);
  if (numFrom == 0) {
    var k = tokens.length;
    while (k > start && (parseAmountPaise(tokens[k - 1]) != null || tokens[k - 1].endsWith('%') ||
        RegExp(r'^\d+\+\d+$').hasMatch(tokens[k - 1]))) {
      k--;
    }
    numFrom = k;
    itemEnd = k;
  }
  final nums = <_Num>[];
  int? plusFree;
  int? plusQty;
  for (var i = numFrom; i < tokens.length; i++) {
    final plus = RegExp(r'^(\d+)\+(\d+)$').firstMatch(tokens[i]);
    if (plus != null) {
      plusQty = int.parse(plus[1]!);
      plusFree = int.parse(plus[2]!);
      nums.add(_Num(i, plusQty * 100));
      continue;
    }
    final v = parseAmountPaise(tokens[i]);
    if (v != null) nums.add(_Num(i, v));
  }

  // Item text and pack hint.
  final itemWords = <String>[];
  var pack = '';
  for (var i = start; i < itemEnd; i++) {
    final t = tokens[i];
    if (_packToken.hasMatch(t)) {
      pack = t;
    } else if (_hsnToken.hasMatch(t) && t.length >= 4) {
      continue;
    } else {
      itemWords.add(t);
    }
  }
  final itemText = itemWords.join(' ').trim();

  final solved = _solve(nums);
  int? qty, rate, mrp, amount;
  var free = 0;
  if (solved != null) {
    qty = solved.qty;
    rate = solved.rate;
    amount = solved.amount;
    mrp = solved.mrp;
    free = solved.free ?? 0;
  } else if (nums.isNotEmpty) {
    final firstWhole = nums.where((n) => n.isWhole).firstOrNull;
    qty = firstWhole == null ? null : firstWhole.paise ~/ 100;
    amount = nums.length >= 2 ? nums.last.paise : null;
    final rest = nums.where((n) => n != firstWhole && n != nums.last).toList();
    rate = rest.isEmpty ? null : rest.first.paise;
    mrp = rest.length >= 2 ? rest[1].paise : null;
  }
  if (plusFree != null && qty == plusQty) free = plusFree;

  return InvoiceLine(
    itemText: itemText,
    packHint: pack,
    batch: batchIdx == null ? '' : _cleanBatch(tokens[batchIdx]),
    expiryText: expIdx == null ? '' : tokens.sublist(expIdx, expIdx + expLen).join(' '),
    expiry: expiry,
    qty: qty,
    free: free,
    ratePaise: rate,
    mrpPaise: mrp,
    amountPaise: amount,
    top: row.top,
    bottom: row.bottom,
    raw: row.text,
  );
}

String _cleanBatch(String s) =>
    s.toUpperCase().replaceAll(RegExp(r'^(B\.?NO\.?|BATCH)[:.]?'), '').replaceAll(RegExp(r'[^A-Z0-9\-/]'), '');

/// Header-mapped reading, verified (and repaired) by content.
InvoiceLine? _rowByHeader(_Row row, List<_Column> cols) {
  final f = _mapToColumns(row, cols);
  final content = _rowByContent(row);
  String? s(InvoiceColumn c) => f[c]?.trim();
  int? whole(String? t) {
    final v = t == null ? null : parseAmountPaise(t.split(' ').first);
    return v == null ? null : v ~/ 100;
  }

  int? money(String? t) => t == null ? null : parseAmountPaise(t.split(' ').last);

  var itemText = s(InvoiceColumn.item) ?? '';
  var pack = s(InvoiceColumn.pack) ?? '';
  // Pack written inside the name ("DOLO 650 15'S").
  final words = itemText.split(RegExp(r'\s+'));
  final keep = <String>[];
  for (final w in words) {
    if (_packToken.hasMatch(w) && pack.isEmpty) {
      pack = w;
    } else if (!(_hsnToken.hasMatch(w) && w.length >= 4)) {
      keep.add(w);
    }
  }
  itemText = keep.join(' ').replaceFirst(RegExp(r'^\d{1,3}[.)]?\s+'), '').trim();

  final batchRaw = s(InvoiceColumn.batch) ?? '';
  final expRaw = s(InvoiceColumn.expiry) ?? '';
  var qty = whole(s(InvoiceColumn.qty));
  var free = whole(s(InvoiceColumn.free)) ?? 0;
  final plus = RegExp(r'(\d+)\s*\+\s*(\d+)').firstMatch(s(InvoiceColumn.qty) ?? '');
  if (plus != null) {
    qty = int.parse(plus[1]!);
    free = int.parse(plus[2]!);
  }
  var rate = money(s(InvoiceColumn.rate));
  var mrp = money(s(InvoiceColumn.mrp));
  var amount = money(s(InvoiceColumn.amount));

  final adds = qty != null && rate != null && amount != null && (qty * rate - amount).abs() <= 100;
  if (!adds && content != null && content.qty != null && content.ratePaise != null && content.amountPaise != null &&
      (content.qty! * content.ratePaise! - content.amountPaise!).abs() <= 100) {
    qty = content.qty;
    rate = content.ratePaise;
    amount = content.amountPaise;
    // The columns were off, so the MRP column is not trusted either.
    mrp = content.mrpPaise ?? (mrp == rate ? null : mrp);
    if (free == 0) free = content.free;
  }
  var batch = _cleanBatch(batchRaw);
  if (batch.isEmpty) batch = content?.batch ?? '';
  var expiry = expiryFromText(expRaw, column: true);
  var expiryText = expRaw;
  if (expiry == null && content?.expiry != null) {
    expiry = content!.expiry;
    expiryText = content.expiryText;
  }
  if (itemText.isEmpty) itemText = content?.itemText ?? '';
  if (pack.isEmpty) pack = content?.packHint ?? '';
  return InvoiceLine(
    itemText: itemText,
    packHint: pack,
    batch: batch,
    expiryText: expiryText,
    expiry: expiry,
    qty: qty,
    free: free,
    ratePaise: rate,
    mrpPaise: mrp,
    amountPaise: amount,
    top: row.top,
    bottom: row.bottom,
    raw: row.text,
  );
}

bool _looksLikeItem(InvoiceLine l) {
  if (RegExp('[A-Za-z]').allMatches(l.itemText).length < 2) return false;
  final lower = l.raw.toLowerCase();
  final summary = _notItemWords.any(lower.contains);
  final hasStockInfo = l.batch.isNotEmpty || l.expiry != null;
  if (summary && !hasStockInfo) return false;
  final numbers = [l.qty, l.ratePaise, l.amountPaise, l.mrpPaise].whereType<int>().length;
  return hasStockInfo ? numbers >= 1 : numbers >= 3 && l.qty != null;
}

const _totalKeys = [
  'grand total', 'net payable', 'net amount', 'net amt', 'invoice total', 'invoice amount', 'bill amount',
  'total amount', 'total payable', 'total',
];

int? _findTotal(List<_Row> rows) {
  int? best;
  var bestRank = _totalKeys.length;
  for (final r in rows) {
    final lower = r.text.toLowerCase();
    if (lower.contains('sub total') || lower.contains('subtotal') || lower.contains('total qty')) continue;
    final rank = _totalKeys.indexWhere(lower.contains);
    if (rank < 0 || rank > bestRank) continue;
    final values = [for (final w in r.words) ?parseAmountPaise(w.text)];
    if (values.isEmpty) continue;
    best = values.reduce(math.max);
    bestRank = rank;
  }
  return best;
}

final _invNoRe = RegExp(
  r'(?:invoice|inv|bill)\s*(?:no|number|#)?\s*[.:#\-]*\s*([A-Za-z]{0,6}[\-/]?\d[A-Za-z0-9/\-]*)',
  caseSensitive: false,
);

/// Reads the invoice layout. Checking the rows is done by validateInvoiceRow.
ParsedInvoice parseInvoice(OcrPage page) {
  final rows = _rows(page.words);
  if (rows.isEmpty) return const ParsedInvoice(lines: []);
  final header = _findHeader(rows);
  final itemStart = header == null ? 0 : header.$1 + 1;

  final lines = <InvoiceLine>[];
  for (var i = itemStart; i < rows.length; i++) {
    final r = rows[i];
    final lower = r.text.toLowerCase();
    if (lines.isNotEmpty && _totalKeys.any((k) => lower.startsWith(k) || lower.contains('grand total'))) break;
    final l = header == null ? _rowByContent(r) : _rowByHeader(r, header.$2);
    if (l != null && _looksLikeItem(l)) lines.add(l);
  }

  // Top part: supplier, invoice number and date.
  final top = header == null ? rows.take(math.max(3, rows.length ~/ 4)).toList() : rows.sublist(0, header.$1);
  var invoiceNo = '';
  DateTime? date;
  for (final r in top) {
    final t = r.text;
    if (invoiceNo.isEmpty) {
      final m = _invNoRe.firstMatch(t);
      if (m != null) invoiceNo = m[1]!.toUpperCase();
    }
    if (date == null && RegExp(r'date|dt\b|dated', caseSensitive: false).hasMatch(t)) date = parseFullDate(t);
  }
  date ??= top.map((r) => parseFullDate(r.text)).whereType<DateTime>().firstOrNull;
  var supplier = '';
  var tallest = 0.0;
  for (final r in rows.take(math.max(2, rows.length ~/ 5))) {
    final h = r.medianHeight;
    if (h > tallest * 1.15 && _hasLetters(r.text) && r.text.replaceAll(RegExp('[^A-Za-z]'), '').length >= 4) {
      tallest = h;
      supplier = r.text.trim();
    }
  }

  return ParsedInvoice(
    lines: lines,
    totalPaise: _findTotal(rows.sublist(itemStart)),
    invoiceNo: invoiceNo,
    invoiceDate: date,
    supplierText: supplier,
    headerFound: header != null,
  );
}

/// Words of an invoice item name that help find the product: drops form
/// words ("TAB", "SYP") and pack sizes, keeps name and strength.
List<String> invoiceNameTokens(String itemText) {
  const noise = {
    'tab', 'tabs', 'tablet', 'tablets', 'cap', 'caps', 'capsule', 'capsules', 'syp', 'syrup', 'susp', 'inj',
    'injection', 'oint', 'ointment', 'cream', 'gel', 'drops', 'drop', 'strip', 'strips', 'mg', 'ml', 'gm', 'g', 'mcg',
    'sr', 'er', 'xr', 'cr', 'od', 's', 'x', 'pcs', 'nos', 'no', 'bott', 'btl', 'bottle', 'vial', 'lotion', 'sachet', 'powder',
  };
  final cleaned = itemText.replaceAll(RegExp(r"\b\d+\s*[x×*]\s*\d+\b|\b\d+'?s\b", caseSensitive: false), ' ');
  final norm = cleaned
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9.\s]'), ' ')
      .replaceAllMapped(RegExp(r'([a-z])(\d)'), (m) => '${m[1]} ${m[2]}')
      .replaceAllMapped(RegExp(r'(\d)([a-z])'), (m) => '${m[1]} ${m[2]}');
  return [
    for (final t in norm.split(RegExp(r'\s+')))
      if (t.isNotEmpty && !noise.contains(t) && t != '.') t.replaceAll(RegExp(r'^\.+|\.+$'), ''),
  ].where((t) => t.isNotEmpty).toList();
}
