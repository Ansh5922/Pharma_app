import '../../../core/db/app_database.dart';
import '../../inventory/domain/pack_units.dart';
import '../../inventory/domain/stock_models.dart';

/// Bill-level discount: a percentage (basis points, 1000 = 10%) or flat paise.
class BillDiscount {
  const BillDiscount.none()
      : percentBp = 0,
        flatPaise = 0;
  const BillDiscount.percent(this.percentBp) : flatPaise = 0;
  const BillDiscount.flat(this.flatPaise) : percentBp = 0;

  final int percentBp;
  final int flatPaise;

  bool get isNone => percentBp == 0 && flatPaise == 0;
  bool get isPercent => percentBp > 0;

  Map<String, Object?> toJson() => {'bp': percentBp, 'flat': flatPaise};
  static BillDiscount fromJson(Map<String, Object?> j) {
    final bp = (j['bp'] as num?)?.toInt() ?? 0;
    final flat = (j['flat'] as num?)?.toInt() ?? 0;
    if (bp > 0) return BillDiscount.percent(bp);
    if (flat > 0) return BillDiscount.flat(flat);
    return const BillDiscount.none();
  }
}

/// One line as the chemist entered it: "2 strips of Dolo 650, 10% off".
class BillLineInput {
  const BillLineInput({
    required this.productId,
    required this.unitName,
    required this.unitsPer,
    required this.qty,
    this.discountBp = 0,
    this.pricePerUnitPaise,
    this.batchId,
  });

  final int productId;

  /// Pack level the line is sold in ("strip", "tablet").
  final String unitName;
  final int unitsPer;

  /// Quantity in [unitName] units.
  final int qty;

  /// Line discount, basis points (0..10000).
  final int discountBp;

  /// Manual selling price per [unitName] (e.g. MRP missing). Never above MRP.
  final int? pricePerUnitPaise;

  /// Force a specific batch instead of FEFO.
  final int? batchId;

  int get qtyBase => qty * unitsPer;

  BillLineInput copyWith({
    String? unitName,
    int? unitsPer,
    int? qty,
    int? discountBp,
    int? Function()? pricePerUnitPaise,
    int? Function()? batchId,
  }) =>
      BillLineInput(
        productId: productId,
        unitName: unitName ?? this.unitName,
        unitsPer: unitsPer ?? this.unitsPer,
        qty: qty ?? this.qty,
        discountBp: discountBp ?? this.discountBp,
        pricePerUnitPaise: pricePerUnitPaise != null ? pricePerUnitPaise() : this.pricePerUnitPaise,
        batchId: batchId != null ? batchId() : this.batchId,
      );

  Map<String, Object?> toJson() => {
        'p': productId,
        'u': unitName,
        'up': unitsPer,
        'q': qty,
        'd': discountBp,
        'pr': pricePerUnitPaise,
        'b': batchId,
      };

  static BillLineInput fromJson(Map<String, Object?> j) => BillLineInput(
        productId: (j['p'] as num).toInt(),
        unitName: j['u'] as String,
        unitsPer: (j['up'] as num).toInt(),
        qty: (j['q'] as num).toInt(),
        discountBp: (j['d'] as num?)?.toInt() ?? 0,
        pricePerUnitPaise: (j['pr'] as num?)?.toInt(),
        batchId: (j['b'] as num?)?.toInt(),
      );
}

class BillInput {
  const BillInput({
    required this.uuid,
    required this.lines,
    this.isGst = true,
    this.paymentMode = PaymentMode.cash,
    this.customerId,
    this.billDiscount = const BillDiscount.none(),
  });

  /// Client-generated idempotency key; also the stock opId of the sale.
  final String uuid;
  final List<BillLineInput> lines;
  final bool isGst;
  final PaymentMode paymentMode;
  final int? customerId;
  final BillDiscount billDiscount;
}

/// What pricing needs to know about a product, loaded from the database.
class ProductPricingInfo {
  const ProductPricingInfo({required this.product, required this.pack, required this.batches});
  final Product product;
  final PackUnits pack;
  final List<BatchStock> batches;

  String get displayName =>
      [product.name, product.strength].where((s) => s.isNotEmpty).join(' ');

  int sellableStock(DateTime today) =>
      batches.where((b) => !b.isExpiredOn(today)).fold(0, (s, b) => s + (b.qty > 0 ? b.qty : 0));
}

/// One (line x batch) row, exactly what is stored in sale_items.
class PricedItem {
  const PricedItem({
    required this.lineNo,
    required this.productId,
    required this.batch,
    required this.qtyBase,
    required this.unitName,
    required this.unitsPer,
    required this.grossPaise,
    required this.lineDiscountPaise,
    required this.billDiscountPaise,
    required this.taxablePaise,
    required this.taxPaise,
    required this.amountPaise,
    required this.costPaise,
    required this.gstBp,
  });

  final int lineNo;
  final int productId;
  final StockBatch batch;
  final int qtyBase;
  final String unitName;
  final int unitsPer;
  final int grossPaise;
  final int lineDiscountPaise;
  final int billDiscountPaise;
  final int taxablePaise;
  final int taxPaise;

  /// Final amount the customer pays for this item (GST inclusive).
  final int amountPaise;
  final int costPaise;
  final int gstBp;

  int get discountPaise => lineDiscountPaise + billDiscountPaise;
}

class PricedLine {
  const PricedLine({
    required this.lineNo,
    required this.input,
    required this.info,
    required this.allocations,
    required this.items,
    this.error,
  });

  final int lineNo;
  final BillLineInput input;
  final ProductPricingInfo? info;
  final List<Allocation> allocations;
  final List<PricedItem> items;

  /// Why this line cannot be billed (shown in red on the line).
  final String? error;

  int get grossPaise => items.fold(0, (s, i) => s + i.grossPaise);
  int get lineDiscountPaise => items.fold(0, (s, i) => s + i.lineDiscountPaise);
  int get amountPaise => items.fold(0, (s, i) => s + i.amountPaise);
}

class PricedBill {
  const PricedBill({
    required this.lines,
    required this.grossPaise,
    required this.lineDiscountPaise,
    required this.billDiscountPaise,
    required this.taxablePaise,
    required this.taxPaise,
    required this.subtotalPaise,
    required this.roundOffPaise,
    required this.totalPaise,
    required this.taxByRate,
  });

  final List<PricedLine> lines;
  final int grossPaise;
  final int lineDiscountPaise;
  final int billDiscountPaise;
  final int taxablePaise;
  final int taxPaise;
  final int subtotalPaise;
  final int roundOffPaise;
  final int totalPaise;

  /// gstBp -> (taxable, tax), for the GST summary on the invoice.
  final Map<int, (int, int)> taxByRate;

  List<PricedItem> get items => [for (final l in lines) ...l.items];
  List<String> get errors => [
        for (final l in lines)
          if (l.error != null) '${l.info?.displayName ?? 'Item ${l.lineNo}'}: ${l.error}',
      ];
  bool get isValid => lines.isNotEmpty && errors.isEmpty;
  int get discountPaise => lineDiscountPaise + billDiscountPaise;
  int get costPaise => items.fold(0, (s, i) => s + i.costPaise);
}

/// Raised when the stock or prices changed between preview and save.
class BillChangedException extends StockException {
  const BillChangedException()
      : super('Stock or price changed since this bill was prepared. Please check the bill again.');
}
