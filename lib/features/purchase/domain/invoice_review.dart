/// The editable review of an invoice read from a photo, its validation, and
/// conversion to a purchase. Survives process death as JSON.
library;

import '../../../core/dates.dart';
import '../../../core/money.dart';
import '../../inventory/domain/pack_units.dart';
import '../../inventory/domain/stock_models.dart';

class RowSuggestion {
  const RowSuggestion(this.productId, this.name, this.score);
  final int productId;
  final String name;
  final double score;

  Map<String, Object?> toJson() => {'id': productId, 'n': name, 's': score};
  factory RowSuggestion.fromJson(Map<String, Object?> j) =>
      RowSuggestion((j['id'] as num).toInt(), j['n'] as String, (j['s'] as num).toDouble());
}

/// One invoice row being reviewed. qty/free/rate/MRP are per [levelName]
/// (the pack the invoice counts in, usually a strip).
class ReviewRow {
  ReviewRow({
    required this.itemText,
    this.packHint = '',
    this.productId,
    this.productName = '',
    this.levelName = '',
    this.unitsPer = 1,
    this.productUnitsPerStrip,
    this.suggestions = const [],
    this.matchConfident = false,
    this.userPicked = false,
    this.batch = '',
    this.expiry,
    this.expiryText = '',
    this.qty = 0,
    this.free = 0,
    this.ratePaise = 0,
    this.mrpPaise = 0,
    this.amountPaise = 0,
    this.gstBp = 500,
    this.top = 0,
    this.bottom = 0,
  });

  /// Name as printed on the invoice.
  String itemText;
  String packHint;
  int? productId;
  String productName;
  String levelName;
  int unitsPer;

  /// Tablets per strip of the chosen product (to check the invoice pack).
  int? productUnitsPerStrip;
  List<RowSuggestion> suggestions;
  bool matchConfident;

  /// The user chose the medicine themselves (tap or new product).
  bool userPicked;
  String batch;
  DateTime? expiry;
  String expiryText;
  int qty;
  int free;
  int ratePaise;
  int mrpPaise;

  /// Amount printed on the invoice (0 if not read).
  int amountPaise;
  int gstBp;
  double top;
  double bottom;

  int get computedAmountPaise => qty * ratePaise;

  void choose(int id, String name, PackLevel level, {int? perStrip, int? gstBp, bool byUser = true}) {
    productId = id;
    productName = name;
    levelName = level.name;
    unitsPer = level.unitsPer;
    productUnitsPerStrip = perStrip;
    if (gstBp != null) this.gstBp = gstBp;
    userPicked = byUser;
  }

  /// Changes the pack the row counts in, keeping prices consistent.
  void setLevel(PackLevel level) {
    if (level.unitsPer == unitsPer) {
      levelName = level.name;
      return;
    }
    int conv(int p) => priceForQty(pricePaise: p, pricePackUnits: unitsPer, qtyBase: level.unitsPer);
    ratePaise = conv(ratePaise);
    mrpPaise = conv(mrpPaise);
    levelName = level.name;
    unitsPer = level.unitsPer;
  }

  PurchaseLineDraft toDraft() => PurchaseLineDraft(
        productId: productId!,
        batchNo: batch.trim().toUpperCase(),
        expiry: expiry,
        qtyBase: qty * unitsPer,
        freeBase: free * unitsPer,
        ratePaise: ratePaise,
        mrpPaise: mrpPaise,
        pricePackUnits: unitsPer,
        gstBp: gstBp,
        amountPaise: amountPaise > 0 ? amountPaise : computedAmountPaise,
        unitName: levelName,
      );

  Map<String, Object?> toJson() => {
        'item': itemText,
        'pack': packHint,
        'pid': productId,
        'pname': productName,
        'level': levelName,
        'per': unitsPer,
        'perStrip': productUnitsPerStrip,
        'sug': [for (final s in suggestions) s.toJson()],
        'conf': matchConfident,
        'picked': userPicked,
        'batch': batch,
        'exp': expiry?.toIso8601String(),
        'expText': expiryText,
        'qty': qty,
        'free': free,
        'rate': ratePaise,
        'mrp': mrpPaise,
        'amt': amountPaise,
        'gst': gstBp,
        'top': top,
        'bottom': bottom,
      };

  factory ReviewRow.fromJson(Map<String, Object?> j) => ReviewRow(
        itemText: j['item'] as String? ?? '',
        packHint: j['pack'] as String? ?? '',
        productId: (j['pid'] as num?)?.toInt(),
        productName: j['pname'] as String? ?? '',
        levelName: j['level'] as String? ?? '',
        unitsPer: (j['per'] as num?)?.toInt() ?? 1,
        productUnitsPerStrip: (j['perStrip'] as num?)?.toInt(),
        suggestions: [
          for (final s in (j['sug'] as List? ?? const [])) RowSuggestion.fromJson((s as Map).cast<String, Object?>()),
        ],
        matchConfident: j['conf'] as bool? ?? false,
        userPicked: j['picked'] as bool? ?? false,
        batch: j['batch'] as String? ?? '',
        expiry: j['exp'] == null ? null : DateTime.tryParse(j['exp'] as String),
        expiryText: j['expText'] as String? ?? '',
        qty: (j['qty'] as num?)?.toInt() ?? 0,
        free: (j['free'] as num?)?.toInt() ?? 0,
        ratePaise: (j['rate'] as num?)?.toInt() ?? 0,
        mrpPaise: (j['mrp'] as num?)?.toInt() ?? 0,
        amountPaise: (j['amt'] as num?)?.toInt() ?? 0,
        gstBp: (j['gst'] as num?)?.toInt() ?? 500,
        top: (j['top'] as num?)?.toDouble() ?? 0,
        bottom: (j['bottom'] as num?)?.toDouble() ?? 0,
      );
}

class InvoiceReviewDraft {
  InvoiceReviewDraft({
    required this.uuid,
    required this.photoPath,
    this.supplierId,
    this.supplierText = '',
    this.invoiceNo = '',
    this.invoiceDate,
    this.totalPaise,
    required this.rows,
  });

  /// Purchase id: saving twice never doubles stock.
  final String uuid;
  final String photoPath;
  int? supplierId;

  /// Supplier name as read (to suggest or create one).
  String supplierText;
  String invoiceNo;
  DateTime? invoiceDate;

  /// Grand total printed on the invoice, if read.
  int? totalPaise;
  final List<ReviewRow> rows;

  int get sumPaise => rows.fold(0, (s, r) => s + (r.amountPaise > 0 ? r.amountPaise : r.computedAmountPaise));

  Map<String, Object?> toJson() => {
        'uuid': uuid,
        'photo': photoPath,
        'supplierId': supplierId,
        'supplierText': supplierText,
        'invoiceNo': invoiceNo,
        'date': invoiceDate?.toIso8601String(),
        'total': totalPaise,
        'rows': [for (final r in rows) r.toJson()],
      };

  factory InvoiceReviewDraft.fromJson(Map<String, Object?> j) => InvoiceReviewDraft(
        uuid: j['uuid'] as String,
        photoPath: j['photo'] as String,
        supplierId: (j['supplierId'] as num?)?.toInt(),
        supplierText: j['supplierText'] as String? ?? '',
        invoiceNo: j['invoiceNo'] as String? ?? '',
        invoiceDate: j['date'] == null ? null : DateTime.tryParse(j['date'] as String),
        totalPaise: (j['total'] as num?)?.toInt(),
        rows: [for (final r in (j['rows'] as List? ?? const [])) ReviewRow.fromJson((r as Map).cast<String, Object?>())],
      );
}

enum IssueLevel {
  /// Must be fixed before saving.
  error,

  /// Marked red; can be saved after the user confirms.
  check,
}

class RowIssue {
  const RowIssue(this.message, this.level);
  final String message;
  final IssueLevel level;
  bool get isError => level == IssueLevel.error;

  @override
  String toString() => '${level.name}: $message';
}

/// Tolerance for qty x rate vs amount, and for the invoice total.
const kAmountTolerancePaise = 100;

/// Checks one row (spec: qty x rate ~= amount within ₹1, expiry in the
/// future, batch not empty; plus a medicine, a quantity and an MRP).
List<RowIssue> validateInvoiceRow(ReviewRow r, DateTime today) {
  final out = <RowIssue>[];
  if (r.productId == null) {
    out.add(const RowIssue('Choose the medicine, or create it', IssueLevel.error));
  } else if (!r.matchConfident && !r.userPicked) {
    out.add(RowIssue('Check the medicine: "${r.itemText}" was matched to ${r.productName}', IssueLevel.check));
  }
  if (r.batch.trim().isEmpty) out.add(const RowIssue('Batch number is missing', IssueLevel.error));
  if (r.expiry == null) {
    out.add(RowIssue(r.expiryText.isEmpty ? 'Expiry is missing' : 'Expiry "${r.expiryText}" not understood',
        IssueLevel.error));
  } else if (!r.expiry!.isAfter(dateOnly(today))) {
    out.add(RowIssue('Expiry ${formatExpiry(r.expiry)} is not a future date', IssueLevel.error));
  }
  if (r.qty <= 0 && r.free <= 0) out.add(const RowIssue('Quantity is missing', IssueLevel.error));
  if (r.mrpPaise <= 0) out.add(const RowIssue('MRP is missing', IssueLevel.error));
  if (r.ratePaise <= 0 && r.qty > 0) out.add(const RowIssue('Rate is missing', IssueLevel.check));
  if (r.amountPaise > 0 && r.ratePaise > 0 && (r.computedAmountPaise - r.amountPaise).abs() > kAmountTolerancePaise) {
    out.add(RowIssue(
      '${r.qty} × ${formatRupees(r.ratePaise)} = ${formatRupees(r.computedAmountPaise)}, '
      'but the invoice says ${formatRupees(r.amountPaise)}',
      IssueLevel.check,
    ));
  }
  if (r.ratePaise > 0 && r.mrpPaise > 0 && r.ratePaise > r.mrpPaise) {
    out.add(const RowIssue('Rate is more than MRP', IssueLevel.check));
  }
  final hint = _perStripFromHint(r.packHint);
  if (hint != null && r.productUnitsPerStrip != null && r.productUnitsPerStrip! > 1 && hint != r.productUnitsPerStrip) {
    out.add(RowIssue(
      'Invoice pack is ${r.packHint}, but this medicine has ${r.productUnitsPerStrip} per strip',
      IssueLevel.check,
    ));
  }
  return out;
}

int? _perStripFromHint(String hint) {
  final x = RegExp(r'(\d+)\s*[x×*]\s*(\d+)', caseSensitive: false).firstMatch(hint);
  if (x != null) return int.parse(x[2]!);
  final s = RegExp(r"(\d+)\s*'?\s*s\b", caseSensitive: false).firstMatch(hint);
  return s == null ? null : int.parse(s[1]!);
}

/// Does the sum of rows match the printed total (within ₹1)? Null if no total was read.
({int sum, int total, bool ok})? checkInvoiceTotal(InvoiceReviewDraft d) {
  final t = d.totalPaise;
  if (t == null || t <= 0) return null;
  final sum = d.sumPaise;
  return (sum: sum, total: t, ok: (sum - t).abs() <= kAmountTolerancePaise);
}
