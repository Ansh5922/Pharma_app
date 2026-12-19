import '../../../core/db/app_database.dart';
import '../../../core/money.dart';
import '../../inventory/domain/pack_units.dart';
import '../../inventory/domain/stock_models.dart';
import 'bill_models.dart';

/// Splits [total] (>= 0) in proportion to [weights] (>= 0) so the parts add
/// up to exactly [total] (largest-remainder method; ties go to the earlier item).
List<int> distributeProportionally(int total, List<int> weights) {
  final n = weights.length;
  if (n == 0) return const [];
  if (total < 0) throw ArgumentError('total must be >= 0');
  final w = weights.fold<int>(0, (s, x) => s + x);
  final out = List<int>.filled(n, 0);
  if (total == 0) return out;
  if (w <= 0) {
    for (var i = 0; i < n; i++) {
      out[i] = total ~/ n + (i < total % n ? 1 : 0);
    }
    return out;
  }
  final rems = <(int, int)>[];
  var given = 0;
  for (var i = 0; i < n; i++) {
    final p = total * weights[i];
    out[i] = p ~/ w;
    given += out[i];
    rems.add((p % w, i));
  }
  rems.sort((a, b) => a.$1 != b.$1 ? b.$1.compareTo(a.$1) : a.$2.compareTo(b.$2));
  for (var k = 0; k < total - given; k++) {
    out[rems[k].$2]++;
  }
  return out;
}

/// Rounds paise to the nearest whole rupee (half up), as printed on bills.
int roundToRupee(int paise) => paise >= 0 ? ((paise + 50) ~/ 100) * 100 : -roundToRupee(-paise);

/// Taxable value inside a GST-inclusive amount (MRP includes GST in India).
int taxableFromInclusive(int amountPaise, int gstBp) =>
    gstBp <= 0 ? amountPaise : divRound(amountPaise * 10000, 10000 + gstBp);

/// Prices a bill. Pure: the same function previews the cart and, inside the
/// save transaction, produces the rows that get stored, so they cannot differ.
PricedBill priceBill(BillInput input, Map<int, ProductPricingInfo> products, DateTime today) {
  final reserved = <int, int>{}; // batchId -> base units taken by earlier lines
  final lines = <_WorkLine>[];

  for (var i = 0; i < input.lines.length; i++) {
    final li = input.lines[i];
    final lineNo = i + 1;
    final info = products[li.productId];
    _WorkLine fail(String msg, {List<Allocation> allocs = const []}) =>
        _WorkLine(lineNo, li, info, allocs, const [], const [], const [], msg);

    if (info == null) {
      lines.add(fail('Medicine not found'));
      continue;
    }
    if (li.qty <= 0 || li.unitsPer <= 0) {
      lines.add(fail('Quantity must be more than zero'));
      continue;
    }
    if (li.discountBp < 0 || li.discountBp > 10000) {
      lines.add(fail('Discount must be between 0% and 100%'));
      continue;
    }
    var stocks = [
      for (final b in info.batches) BatchStock(b.batch, b.qty - (reserved[b.batch.id] ?? 0)),
    ];
    if (li.batchId != null) {
      stocks = stocks.where((b) => b.batch.id == li.batchId).toList();
      if (stocks.isEmpty) {
        lines.add(fail('Selected batch not found'));
        continue;
      }
    }
    List<Allocation> allocs;
    try {
      allocs = allocateFefo(stocks, li.qtyBase, today,
          unitLabel: pluralUnit(info.pack.base.name, 2), packSize: li.unitsPer);
    } on StockException catch (e) {
      lines.add(fail(e.message));
      continue;
    }
    for (final a in allocs) {
      reserved[a.batchId] = (reserved[a.batchId] ?? 0) + a.qty;
    }
    final batchById = {for (final b in info.batches) b.batch.id: b.batch};
    final batches = [for (final a in allocs) batchById[a.batchId]!];
    final mrpGross = [
      for (var k = 0; k < allocs.length; k++)
        priceForQty(
            pricePaise: batches[k].mrpPaise,
            pricePackUnits: batches[k].pricePackUnits,
            qtyBase: allocs[k].qty),
    ];
    final costs = [
      for (var k = 0; k < allocs.length; k++)
        priceForQty(
            pricePaise: batches[k].purchaseRatePaise,
            pricePackUnits: batches[k].pricePackUnits,
            qtyBase: allocs[k].qty),
    ];
    List<int> gross;
    if (li.pricePerUnitPaise != null) {
      final override = li.pricePerUnitPaise!;
      if (override < 0) {
        lines.add(fail('Price cannot be negative', allocs: allocs));
        continue;
      }
      final lineGross = override * li.qty;
      final mrpKnown = batches.every((b) => b.mrpPaise > 0);
      final mrpTotal = mrpGross.fold<int>(0, (s, x) => s + x);
      if (mrpKnown && lineGross > mrpTotal) {
        lines.add(fail('Price is above MRP (${formatRupees(mrpTotal)} for this quantity)', allocs: allocs));
        continue;
      }
      gross = distributeProportionally(lineGross, [for (final a in allocs) a.qty]);
    } else {
      final missing = batches.where((b) => b.mrpPaise <= 0).toList();
      if (missing.isNotEmpty) {
        lines.add(fail('MRP missing for batch ${missing.first.batchNo}. Tap the price to set it.',
            allocs: allocs));
        continue;
      }
      gross = mrpGross;
    }
    final lineGross = gross.fold<int>(0, (s, x) => s + x);
    final lineDisc = distributeProportionally(divRound(lineGross * li.discountBp, 10000), gross);
    lines.add(_WorkLine(lineNo, li, info, allocs, batches, gross, lineDisc, null, costs: costs));
  }

  // Bill discount on what is left after line discounts, spread over items.
  final nets = <int>[
    for (final l in lines)
      if (l.error == null)
        for (var k = 0; k < l.allocs.length; k++) l.gross[k] - l.lineDisc[k],
  ];
  final netTotal = nets.fold<int>(0, (s, x) => s + x);
  final d = input.billDiscount;
  var billDisc = d.isPercent ? divRound(netTotal * d.percentBp, 10000) : d.flatPaise;
  if (billDisc > netTotal) billDisc = netTotal;
  if (billDisc < 0) billDisc = 0;
  final billShares = distributeProportionally(billDisc, nets);

  var idx = 0;
  final priced = <PricedLine>[];
  final taxByRate = <int, (int, int)>{};
  var gross = 0, lineDiscTotal = 0, taxable = 0, tax = 0, subtotal = 0;
  for (final l in lines) {
    if (l.error != null) {
      priced.add(PricedLine(
          lineNo: l.lineNo, input: l.input, info: l.info, allocations: l.allocs, items: const [], error: l.error));
      continue;
    }
    final gstBp = input.isGst ? l.info!.product.gstBp : 0;
    final items = <PricedItem>[];
    for (var k = 0; k < l.allocs.length; k++) {
      final share = billShares[idx++];
      final amount = l.gross[k] - l.lineDisc[k] - share;
      final tv = taxableFromInclusive(amount, gstBp);
      items.add(PricedItem(
        lineNo: l.lineNo,
        productId: l.input.productId,
        batch: l.batches[k],
        qtyBase: l.allocs[k].qty,
        unitName: l.input.unitName,
        unitsPer: l.input.unitsPer,
        grossPaise: l.gross[k],
        lineDiscountPaise: l.lineDisc[k],
        billDiscountPaise: share,
        taxablePaise: tv,
        taxPaise: amount - tv,
        amountPaise: amount,
        costPaise: l.costs[k],
        gstBp: gstBp,
      ));
      gross += l.gross[k];
      lineDiscTotal += l.lineDisc[k];
      taxable += tv;
      tax += amount - tv;
      subtotal += amount;
      if (input.isGst) {
        final prev = taxByRate[gstBp] ?? (0, 0);
        taxByRate[gstBp] = (prev.$1 + tv, prev.$2 + amount - tv);
      }
    }
    priced.add(PricedLine(
        lineNo: l.lineNo, input: l.input, info: l.info, allocations: l.allocs, items: items));
  }
  final total = roundToRupee(subtotal);
  return PricedBill(
    lines: priced,
    grossPaise: gross,
    lineDiscountPaise: lineDiscTotal,
    billDiscountPaise: billDisc,
    taxablePaise: taxable,
    taxPaise: tax,
    subtotalPaise: subtotal,
    roundOffPaise: total - subtotal,
    totalPaise: total,
    taxByRate: taxByRate,
  );
}

class _WorkLine {
  _WorkLine(this.lineNo, this.input, this.info, this.allocs, this.batches, this.gross,
      this.lineDisc, this.error,
      {this.costs = const []});
  final int lineNo;
  final BillLineInput input;
  final ProductPricingInfo? info;
  final List<Allocation> allocs;
  final List<StockBatch> batches;
  final List<int> gross;
  final List<int> lineDisc;
  final List<int> costs;
  final String? error;
}

/// "2 strips", "7 tablets", or "1 strip + 3 tablets" for a sold quantity.
String describeQty(int qtyBase, String unitName, int unitsPer, PackUnits? pack) {
  if (unitsPer > 0 && qtyBase % unitsPer == 0) {
    final n = qtyBase ~/ unitsPer;
    return '$n ${pluralUnit(unitName, n)}';
  }
  return pack?.format(qtyBase) ?? '$qtyBase';
}

extension PaymentModeLabel on PaymentMode {
  String get label => switch (this) {
        PaymentMode.cash => 'Cash',
        PaymentMode.upi => 'UPI',
        PaymentMode.credit => 'Credit (Udhar)',
      };
}
