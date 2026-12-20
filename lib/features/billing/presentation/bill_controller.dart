import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../../app/providers.dart';
import '../../../core/db/app_database.dart';
import '../../../core/log/app_log.dart';
import '../../inventory/domain/pack_units.dart';
import '../data/billing_service.dart';
import '../domain/bill_calculator.dart';
import '../domain/bill_models.dart';

const _uuid = Uuid();

class CustomerRef {
  const CustomerRef({required this.id, required this.name, this.phone = ''});
  final int id;
  final String name;
  final String phone;

  Map<String, Object?> toJson() => {'id': id, 'name': name, 'phone': phone};
  static CustomerRef fromJson(Map<String, Object?> j) =>
      CustomerRef(id: (j['id'] as num).toInt(), name: j['name'] as String, phone: j['phone'] as String? ?? '');
}

/// The bill being built. Persisted after every change so it survives the app
/// being killed; nothing touches stock until it is saved.
class BillDraft {
  const BillDraft({
    required this.uuid,
    this.lines = const [],
    this.customer,
    this.isGst = true,
    this.payment = PaymentMode.cash,
    this.discount = const BillDiscount.none(),
  });

  final String uuid;
  final List<BillLineInput> lines;
  final CustomerRef? customer;
  final bool isGst;
  final PaymentMode payment;
  final BillDiscount discount;

  bool get isEmpty => lines.isEmpty && customer == null;

  BillInput toInput() => BillInput(
        uuid: uuid,
        lines: lines,
        isGst: isGst,
        paymentMode: payment,
        customerId: customer?.id,
        billDiscount: discount,
      );

  BillDraft copyWith({
    List<BillLineInput>? lines,
    CustomerRef? Function()? customer,
    bool? isGst,
    PaymentMode? payment,
    BillDiscount? discount,
  }) =>
      BillDraft(
        uuid: uuid,
        lines: lines ?? this.lines,
        customer: customer != null ? customer() : this.customer,
        isGst: isGst ?? this.isGst,
        payment: payment ?? this.payment,
        discount: discount ?? this.discount,
      );

  Map<String, Object?> toJson() => {
        'uuid': uuid,
        'lines': [for (final l in lines) l.toJson()],
        'customer': customer?.toJson(),
        'gst': isGst,
        'pay': payment.name,
        'disc': discount.toJson(),
      };

  static BillDraft fromJson(Map<String, Object?> j) => BillDraft(
        uuid: j['uuid'] as String,
        lines: [for (final l in (j['lines'] as List)) BillLineInput.fromJson((l as Map).cast<String, Object?>())],
        customer: j['customer'] == null ? null : CustomerRef.fromJson((j['customer'] as Map).cast<String, Object?>()),
        isGst: j['gst'] as bool? ?? true,
        payment: PaymentMode.values.byName(j['pay'] as String? ?? 'cash'),
        discount: BillDiscount.fromJson((j['disc'] as Map?)?.cast<String, Object?>() ?? const {}),
      );
}

class BillState {
  const BillState({
    required this.draft,
    this.info = const {},
    this.priced,
    this.ready = false,
    this.restored = false,
  });

  final BillDraft draft;
  final Map<int, ProductPricingInfo> info;
  final PricedBill? priced;
  final bool ready;

  /// True when an unsaved bill from before (e.g. app was killed) was restored.
  final bool restored;

  BillState copyWith({BillDraft? draft, Map<int, ProductPricingInfo>? info, PricedBill? priced, bool? restored}) =>
      BillState(
        draft: draft ?? this.draft,
        info: info ?? this.info,
        priced: priced ?? this.priced,
        ready: ready,
        restored: restored ?? this.restored,
      );
}

class BillController extends Notifier<BillState> {
  @override
  BillState build() => BillState(draft: BillDraft(uuid: _uuid.v4()));

  BillingService get _billing => ref.read(billingServiceProvider);

  Future<void> init({required bool defaultGst}) async {
    if (state.ready) return;
    var draft = BillDraft(uuid: _uuid.v4(), isGst: defaultGst);
    var restored = false;
    try {
      final raw = await ref.read(settingsRepositoryProvider).billDraft();
      if (raw != null) {
        final saved = BillDraft.fromJson((jsonDecode(raw) as Map).cast<String, Object?>());
        // Killed right after saving? Then that bill exists; start fresh.
        if (await _billing.saleByUuid(saved.uuid) == null) {
          draft = saved;
          restored = !saved.isEmpty;
        } else {
          await _persist(null);
        }
      }
    } catch (e, st) {
      AppLog.error('Could not restore bill draft', e, st);
      await _persist(null);
    }
    final info = await _billing.loadPricingInfo(draft.lines.map((l) => l.productId));
    draft = draft.copyWith(lines: draft.lines.where((l) => info.containsKey(l.productId)).toList());
    state = BillState(draft: draft, info: info, ready: true, restored: restored, priced: _price(draft, info));
  }

  PricedBill _price(BillDraft d, Map<int, ProductPricingInfo> info) => priceBill(d.toInput(), info, _billing.today);

  void _update(BillDraft d, {Map<int, ProductPricingInfo>? info}) {
    final i = info ?? state.info;
    state = state.copyWith(draft: d, info: i, priced: _price(d, i));
    _persist(d);
  }

  Future<void> _persist(BillDraft? d) async {
    try {
      await ref
          .read(settingsRepositoryProvider)
          .saveBillDraft(d == null || d.isEmpty ? null : jsonEncode(d.toJson()));
    } catch (e, st) {
      AppLog.error('Could not save bill draft', e, st);
    }
  }

  /// Adds a medicine (default pack, e.g. 1 strip) or bumps its quantity.
  Future<void> addProduct(int productId, {String? unitName, int qty = 1}) async {
    var info = state.info;
    if (!info.containsKey(productId)) {
      info = {...info, ...await _billing.loadPricingInfo([productId])};
    }
    final pi = info[productId];
    if (pi == null) return;
    final lines = [...state.draft.lines];
    final idx = lines.indexWhere((l) => l.productId == productId);
    final level = unitName == null ? null : pi.pack.level(unitName);
    if (idx >= 0) {
      final l = lines[idx];
      if (level == null || level.name == l.unitName) {
        lines[idx] = l.copyWith(qty: l.qty + qty);
      } else {
        lines[idx] = l.copyWith(
          unitName: pi.pack.base.name,
          unitsPer: 1,
          qty: l.qtyBase + qty * level.unitsPer,
          pricePerUnitPaise: () => null,
        );
      }
    } else {
      final lv = level ?? pi.pack.defaultSale;
      lines.add(BillLineInput(productId: productId, unitName: lv.name, unitsPer: lv.unitsPer, qty: qty));
    }
    _update(state.draft.copyWith(lines: lines), info: info);
  }

  void setQty(int index, int qty) => _setLine(index, state.draft.lines[index].copyWith(qty: qty));

  void setUnit(int index, PackLevel level) => _setLine(
        index,
        state.draft.lines[index].copyWith(unitName: level.name, unitsPer: level.unitsPer, pricePerUnitPaise: () => null),
      );

  void setLineDiscount(int index, int bp) => _setLine(index, state.draft.lines[index].copyWith(discountBp: bp));

  void setLinePrice(int index, int? pricePerUnitPaise) =>
      _setLine(index, state.draft.lines[index].copyWith(pricePerUnitPaise: () => pricePerUnitPaise));

  void _setLine(int index, BillLineInput line) {
    final lines = [...state.draft.lines]..[index] = line;
    _update(state.draft.copyWith(lines: lines));
  }

  /// Puts the lines back as they were (undo of a voice-added line).
  void setLines(List<BillLineInput> lines) => _update(state.draft.copyWith(lines: lines));

  void removeLine(int index) {
    final lines = [...state.draft.lines]..removeAt(index);
    _update(state.draft.copyWith(lines: lines));
  }

  void setCustomer(CustomerRef? c) => _update(state.draft.copyWith(customer: () => c));
  void setPayment(PaymentMode m) => _update(state.draft.copyWith(payment: m));
  void setGst(bool v) => _update(state.draft.copyWith(isGst: v));
  void setDiscount(BillDiscount d) => _update(state.draft.copyWith(discount: d));
  void dismissRestored() => state = state.copyWith(restored: false);

  Future<void> refreshStock() async {
    final info = await _billing.loadPricingInfo(state.draft.lines.map((l) => l.productId));
    state = state.copyWith(info: info, priced: _price(state.draft, info));
  }

  /// Saves the bill. On success the cart is cleared for the next customer.
  Future<SaleResult> save() async {
    try {
      final r = await _billing.recordSale(state.draft.toInput(), expectedTotalPaise: state.priced?.totalPaise);
      await clear();
      return r;
    } on BillChangedException {
      await refreshStock();
      rethrow;
    }
  }

  Future<void> clear() async {
    final d = BillDraft(uuid: _uuid.v4(), isGst: state.draft.isGst);
    state = BillState(draft: d, ready: true, priced: _price(d, const {}));
    await _persist(null);
  }
}

final billControllerProvider = NotifierProvider<BillController, BillState>(BillController.new);
