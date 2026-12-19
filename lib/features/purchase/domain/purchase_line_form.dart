import '../../../core/dates.dart';
import '../../inventory/domain/pack_units.dart';
import '../../inventory/domain/stock_models.dart';

/// One editable purchase line (manual entry now; prefilled from an invoice
/// photo in M4). Prices are per [level] (e.g. per strip).
class PurchaseLineForm {
  PurchaseLineForm({
    required this.productId,
    required this.name,
    required this.pack,
    required this.level,
    this.qty = 1,
    this.free = 0,
    this.batchNo = '',
    this.expiry,
    this.ratePaise = 0,
    this.mrpPaise = 0,
    this.gstBp = 500,
  });

  final int productId;
  final String name;
  final PackUnits pack;
  PackLevel level;
  int qty;
  int free;
  String batchNo;
  DateTime? expiry;
  int ratePaise;
  int mrpPaise;
  int gstBp;

  int get amountPaise => qty * ratePaise;

  PurchaseLineForm copy() => PurchaseLineForm(
        productId: productId,
        name: name,
        pack: pack,
        level: level,
        qty: qty,
        free: free,
        batchNo: batchNo,
        expiry: expiry,
        ratePaise: ratePaise,
        mrpPaise: mrpPaise,
        gstBp: gstBp,
      );

  PurchaseLineDraft toDraft() => PurchaseLineDraft(
        productId: productId,
        batchNo: batchNo.trim().toUpperCase(),
        expiry: expiry,
        qtyBase: qty * level.unitsPer,
        freeBase: free * level.unitsPer,
        ratePaise: ratePaise,
        mrpPaise: mrpPaise,
        pricePackUnits: level.unitsPer,
        gstBp: gstBp,
        amountPaise: amountPaise,
        unitName: level.name,
      );

  String get summary {
    final q = '$qty ${pluralUnit(level.name, qty)}${free > 0 ? ' + $free free' : ''}';
    return '$q · Batch ${batchNo.isEmpty ? '?' : batchNo.toUpperCase()} · Exp ${formatExpiry(expiry)}';
  }
}

/// Problems with a line; empty when it can be saved.
List<String> purchaseLineProblems(PurchaseLineForm l, DateTime today) => [
      if (l.batchNo.trim().isEmpty) 'Batch number is missing',
      if (l.expiry == null) 'Expiry is missing',
      if (l.expiry != null && !l.expiry!.isAfter(dateOnly(today))) 'This batch is already expired',
      if (l.qty <= 0 && l.free <= 0) 'Quantity is missing',
      if (l.qty < 0 || l.free < 0) 'Quantity cannot be negative',
      if (l.mrpPaise <= 0) 'MRP is missing',
      if (l.ratePaise > 0 && l.mrpPaise > 0 && l.ratePaise > l.mrpPaise) 'Purchase rate is more than MRP',
    ];
