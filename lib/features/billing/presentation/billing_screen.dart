import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/providers.dart';
import '../../../core/dates.dart';
import '../../../core/db/app_database.dart';
import '../../../core/log/app_log.dart';
import '../../../core/money.dart';
import '../../../core/ui/feedback.dart';
import '../../../core/ui/inputs.dart';
import '../../inventory/domain/pack_units.dart';
import '../../inventory/presentation/product_widgets.dart';
import '../../parties/presentation/party_dialogs.dart';
import '../domain/bill_models.dart';
import '../../voice/presentation/voice_controller.dart';
import 'bill_controller.dart';

class BillingScreen extends ConsumerStatefulWidget {
  const BillingScreen({super.key});

  @override
  ConsumerState<BillingScreen> createState() => _BillingScreenState();
}

class _BillingScreenState extends ConsumerState<BillingScreen> implements VoiceSaleTarget {
  final _search = TextEditingController();
  String _query = '';
  bool _saving = false;
  Object? _initError;
  late final VoiceController _voice;

  BillController get _c => ref.read(billControllerProvider.notifier);

  @override
  void initState() {
    super.initState();
    // While a bill is open, "Dolo do patta" by voice adds a bill line.
    _voice = ref.read(voiceControllerProvider.notifier)..saleTarget = this;
    WidgetsBinding.instance.addPostFrameCallback((_) => _init());
  }

  @override
  void dispose() {
    if (identical(_voice.saleTarget, this)) _voice.saleTarget = null;
    _search.dispose();
    super.dispose();
  }

  @override
  Future<Future<void> Function()> addToBill(int productId, PackLevel level, int qtyBase) async {
    final before = ref.read(billControllerProvider).draft.lines;
    if (qtyBase % level.unitsPer == 0) {
      await _c.addProduct(productId, unitName: level.name, qty: qtyBase ~/ level.unitsPer);
    } else {
      final pack = await ref.read(productRepositoryProvider).packUnits(productId);
      await _c.addProduct(productId, unitName: pack.base.name, qty: qtyBase);
    }
    return () async => _c.setLines(before);
  }

  Future<void> _init() async {
    try {
      final shop = await ref.read(shopProfileProvider.future);
      await _c.init(defaultGst: shop.isGstRegistered);
    } catch (e, st) {
      AppLog.error('Billing init failed', e, st);
      if (mounted) setState(() => _initError = e);
    }
  }

  Future<void> _add(int productId) async {
    _search.clear();
    setState(() => _query = '');
    await guard(context, () => _c.addProduct(productId));
  }

  Future<void> _scan() async {
    final code = await context.push<String>('/scan');
    if (code == null || !mounted) return;
    final repo = ref.read(productRepositoryProvider);
    final p = await repo.byBarcode(code);
    if (!mounted) return;
    if (p != null) return _add(p.id);
    final link = await confirm(context, 'Unknown barcode',
        'No medicine has barcode $code yet. Link it to a medicine now?', ok: 'Link', cancel: 'Not now');
    if (!link || !mounted) return;
    final id = await context.push<int>('/pick-product');
    if (id == null || !mounted) return;
    final ok = await guard(context, () async {
      await repo.linkBarcode(id, code);
      return true;
    });
    ref.invalidate(productIndexProvider);
    if (ok == true) await _add(id);
  }

  Future<void> _pickCustomer() async {
    final c = await pickCustomer(context);
    if (c != null) _c.setCustomer(CustomerRef(id: c.id, name: c.name, phone: c.phone));
  }

  Future<void> _save() async {
    final s = ref.read(billControllerProvider);
    if (s.draft.payment == PaymentMode.credit && s.draft.customer == null) {
      showError(context, 'Choose the customer for an udhar bill');
      await _pickCustomer();
      return;
    }
    setState(() => _saving = true);
    final r = await guard(context, () => _c.save());
    if (!mounted) return;
    setState(() => _saving = false);
    if (r != null) {
      ref.invalidate(todaySalesProvider);
      context.pushReplacement('/bills/${r.saleId}?saved=1');
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(billControllerProvider);
    if (_initError != null) {
      return Scaffold(
        appBar: AppBar(title: const Text('New bill')),
        body: Center(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Text('Could not open billing.'),
            const SizedBox(height: 8),
            FilledButton(
              onPressed: () {
                setState(() => _initError = null);
                _init();
              },
              child: const Text('Try again'),
            ),
          ]),
        ),
      );
    }
    if (!s.ready || s.priced == null) {
      return Scaffold(appBar: AppBar(title: const Text('New bill')), body: const Center(child: CircularProgressIndicator()));
    }
    final lines = s.draft.lines;
    final priced = s.priced!;
    return Scaffold(
      appBar: AppBar(
        title: const Text('New bill'),
        actions: [
          if (lines.isNotEmpty)
            IconButton(
              tooltip: 'Clear bill',
              icon: const Icon(Icons.delete_sweep),
              onPressed: () async {
                if (await confirm(context, 'Clear this bill?', 'All items will be removed.',
                    ok: 'Clear', destructive: true)) {
                  await _c.clear();
                }
              },
            ),
          IconButton(
            tooltip: 'Old bills',
            icon: const Icon(Icons.receipt_long),
            onPressed: () => context.push('/bills'),
          ),
        ],
      ),
      body: Column(children: [
        if (s.restored)
          MaterialBanner(
            leading: const Icon(Icons.restore),
            content: const Text('Your unsaved bill was restored.'),
            actions: [
              TextButton(onPressed: () => _c.clear(), child: const Text('Discard')),
              TextButton(onPressed: _c.dismissRestored, child: const Text('Keep')),
            ],
          ),
        _CustomerTile(customer: s.draft.customer, onTap: _pickCustomer, onClear: () => _c.setCustomer(null)),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
          child: SearchField(
            controller: _search,
            hint: 'Add medicine: name or salt',
            onChanged: (q) => setState(() => _query = q.trim()),
            trailing: IconButton(tooltip: 'Scan barcode', icon: const Icon(Icons.qr_code_scanner), onPressed: _scan),
          ),
        ),
        Expanded(
          child: _query.isNotEmpty
              ? ProductSearchResults(query: _query, onPick: (i) => _add(i.product.id))
              : lines.isEmpty
                  ? const _EmptyCart()
                  : ListView.builder(
                      padding: const EdgeInsets.only(bottom: 8),
                      itemCount: lines.length,
                      itemBuilder: (ctx, i) => _LineCard(
                        index: i,
                        line: lines[i],
                        priced: priced.lines[i],
                        info: s.info[lines[i].productId],
                      ),
                    ),
        ),
        if (_query.isEmpty && lines.isNotEmpty) _Summary(state: s, saving: _saving, onSave: _save),
      ]),
    );
  }
}

class _CustomerTile extends StatelessWidget {
  const _CustomerTile({required this.customer, required this.onTap, required this.onClear});
  final CustomerRef? customer;
  final VoidCallback onTap;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) => ListTile(
        leading: const Icon(Icons.person),
        title: Text(customer?.name ?? 'Walk-in customer', style: const TextStyle(fontWeight: FontWeight.w600)),
        subtitle: Text(customer == null
            ? 'Tap to add name / mobile (needed for udhar)'
            : (customer!.phone.isEmpty ? 'No mobile number' : customer!.phone)),
        trailing: customer == null
            ? const Icon(Icons.chevron_right)
            : IconButton(tooltip: 'Remove customer', icon: const Icon(Icons.close), onPressed: onClear),
        onTap: onTap,
      );
}

class _EmptyCart extends StatelessWidget {
  const _EmptyCart();

  @override
  Widget build(BuildContext context) => Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.shopping_basket_outlined, size: 64, color: Theme.of(context).colorScheme.outline),
          const SizedBox(height: 8),
          const Text('Search or scan to add medicines', style: TextStyle(fontSize: 16)),
        ]),
      );
}

class _LineCard extends ConsumerWidget {
  const _LineCard({required this.index, required this.line, required this.priced, required this.info});

  final int index;
  final BillLineInput line;
  final PricedLine priced;
  final ProductPricingInfo? info;

  /// MRP for one unit of the line's pack level, from the first sellable batch.
  int? _mrpPerUnit() {
    final b = info?.batches.where((b) => b.qty > 0 && b.batch.mrpPaise > 0).firstOrNull;
    if (b == null) return null;
    return priceForQty(pricePaise: b.batch.mrpPaise, pricePackUnits: b.batch.pricePackUnits, qtyBase: line.unitsPer);
  }

  Future<void> _menu(BuildContext context, BillController c, String v) async {
    switch (v) {
      case 'discount':
        final bp = await _askLineDiscount(context, line.discountBp);
        if (bp != null) c.setLineDiscount(index, bp);
      case 'price':
        final mrp = _mrpPerUnit();
        final p = await askRupees(context, 'Price per ${line.unitName}',
            initialPaise: line.pricePerUnitPaise,
            helper: mrp == null ? 'MRP not known for this stock' : 'MRP ${formatRupees(mrp)} per ${line.unitName}. Leave empty to use MRP.');
        if (p != null) c.setLinePrice(index, p < 0 ? null : p);
      case 'remove':
        c.removeLine(index);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = ref.read(billControllerProvider.notifier);
    final pack = info?.pack;
    final name = info?.displayName ?? 'Medicine #${line.productId}';
    final stock = info?.sellableStock(DateTime.now()) ?? 0;
    final err = priced.error;
    final small = Theme.of(context).textTheme.bodySmall;
    final unitPickable = pack != null && pack.levels.length > 1 && pack.levels.any((l) => l.name == line.unitName);
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      shape: err == null
          ? null
          : RoundedRectangleBorder(
              side: const BorderSide(color: kDangerColor, width: 1.5), borderRadius: BorderRadius.circular(12)),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 6, 0, 8),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(child: Text(name, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600))),
            Text(err == null ? formatRupees(priced.amountPaise) : '—',
                style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
            PopupMenuButton<String>(
              tooltip: 'More',
              onSelected: (v) => _menu(context, c, v),
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'discount', child: Text('Discount on this item')),
                PopupMenuItem(value: 'price', child: Text('Change price')),
                PopupMenuItem(value: 'remove', child: Text('Remove')),
              ],
            ),
          ]),
          Text('${info?.product.form ?? ''} · In stock: ${pack == null ? '-' : pack.format(stock)}', style: small),
          const SizedBox(height: 6),
          Row(children: [
            QtyStepper(value: line.qty, onChanged: (v) => c.setQty(index, v)),
            const SizedBox(width: 12),
            if (unitPickable)
              DropdownButton<String>(
                value: line.unitName,
                items: [
                  for (final l in pack.levels)
                    DropdownMenuItem(value: l.name, child: Text(pluralUnit(l.name, line.qty), style: const TextStyle(fontSize: 17))),
                ],
                onChanged: (n) {
                  final l = n == null ? null : pack.level(n);
                  if (l != null) c.setUnit(index, l);
                },
              )
            else
              Text(pluralUnit(line.unitName, line.qty), style: const TextStyle(fontSize: 17)),
          ]),
          if (line.discountBp > 0 || line.pricePerUnitPaise != null)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Wrap(spacing: 6, children: [
                if (line.discountBp > 0) TagChip('${formatPercentBp(line.discountBp)} off', color: kOkColor),
                if (line.pricePerUnitPaise != null)
                  TagChip('Price ${formatRupees(line.pricePerUnitPaise!)}/${line.unitName}'),
              ]),
            ),
          if (err == null && priced.items.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                priced.items
                    .map((it) => 'Batch ${it.batch.batchNo} · Exp ${formatExpiry(it.batch.expiry)} · '
                        '${pack?.format(it.qtyBase) ?? it.qtyBase}')
                    .join('\n'),
                style: small,
              ),
            ),
          if (err != null)
            Padding(
              padding: const EdgeInsets.only(top: 4, right: 12),
              child: Text(err, style: const TextStyle(color: kDangerColor, fontWeight: FontWeight.w600)),
            ),
        ]),
      ),
    );
  }
}

Future<int?> _askLineDiscount(BuildContext context, int currentBp) {
  final c = TextEditingController(text: currentBp == 0 ? '' : formatPercentBp(currentBp).replaceAll('%', ''));
  String? error;
  return showDialog<int>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) => AlertDialog(
        title: const Text('Discount on this item'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          Wrap(spacing: 8, children: [
            for (final p in const [0, 5, 10, 15, 20])
              ChoiceChip(
                label: Text('$p%'),
                selected: currentBp == p * 100,
                onSelected: (_) => Navigator.pop(ctx, p * 100),
              ),
          ]),
          const SizedBox(height: 12),
          TextField(
            controller: c,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(labelText: 'Other', suffixText: '%', errorText: error),
          ),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(
            onPressed: () {
              final v = c.text.trim().isEmpty ? 0 : parseRupees(c.text);
              if (v == null || v < 0 || v > 10000) return setState(() => error = 'Enter 0 to 100');
              Navigator.pop(ctx, v);
            },
            child: const Text('Apply'),
          ),
        ],
      ),
    ),
  );
}

class _Summary extends ConsumerWidget {
  const _Summary({required this.state, required this.saving, required this.onSave});
  final BillState state;
  final bool saving;
  final VoidCallback onSave;

  Future<void> _editDiscount(BuildContext context, BillController c) async {
    final cur = state.draft.discount;
    var percent = cur.isNone || cur.isPercent;
    final ctl = TextEditingController(
      text: cur.isNone
          ? ''
          : cur.isPercent
              ? formatPercentBp(cur.percentBp).replaceAll('%', '')
              : formatRupees(cur.flatPaise, symbol: false).replaceAll(',', ''),
    );
    String? error;
    final r = await showDialog<BillDiscount>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setState) => AlertDialog(
          title: const Text('Discount on whole bill'),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            SegmentedButton<bool>(
              segments: const [
                ButtonSegment(value: true, label: Text('Percent %')),
                ButtonSegment(value: false, label: Text('Amount ₹')),
              ],
              selected: {percent},
              onSelectionChanged: (v) => setState(() => percent = v.first),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: ctl,
              autofocus: true,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: InputDecoration(
                prefixText: percent ? null : '₹ ',
                suffixText: percent ? '%' : null,
                errorText: error,
              ),
              style: const TextStyle(fontSize: 22),
            ),
          ]),
          actions: [
            if (!cur.isNone)
              TextButton(onPressed: () => Navigator.pop(ctx, const BillDiscount.none()), child: const Text('Remove')),
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            FilledButton(
              onPressed: () {
                final v = ctl.text.trim().isEmpty ? 0 : parseRupees(ctl.text);
                if (v == null || v < 0) return setState(() => error = 'Enter a number');
                if (percent && v > 10000) return setState(() => error = 'Cannot be more than 100%');
                Navigator.pop(
                    ctx, v == 0 ? const BillDiscount.none() : (percent ? BillDiscount.percent(v) : BillDiscount.flat(v)));
              },
              child: const Text('Apply'),
            ),
          ],
        ),
      ),
    );
    if (r != null) c.setDiscount(r);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = ref.read(billControllerProvider.notifier);
    final p = state.priced!;
    final d = state.draft;
    final small = Theme.of(context).textTheme.bodyMedium;
    return Material(
      elevation: 8,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Row(children: [
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('${d.lines.length} ${d.lines.length == 1 ? 'item' : 'items'} · MRP ${formatRupees(p.grossPaise)}',
                      style: small),
                  if (p.discountPaise > 0)
                    Text('Discount −${formatRupees(p.discountPaise)}', style: small?.copyWith(color: kOkColor)),
                  if (d.isGst && p.taxPaise > 0) Text('Includes GST ${formatRupees(p.taxPaise)}', style: small),
                  if (p.roundOffPaise != 0)
                    Text('Round off ${p.roundOffPaise > 0 ? '+' : '−'}${formatRupees(p.roundOffPaise.abs())}',
                        style: small),
                ]),
              ),
              TextButton.icon(
                onPressed: () => _editDiscount(context, c),
                icon: const Icon(Icons.percent),
                label: Text(d.discount.isNone ? 'Discount' : 'Edit discount'),
              ),
            ]),
            const SizedBox(height: 6),
            Row(children: [
              Expanded(
                child: SegmentedButton<PaymentMode>(
                  showSelectedIcon: false,
                  segments: const [
                    ButtonSegment(value: PaymentMode.cash, label: Text('Cash')),
                    ButtonSegment(value: PaymentMode.upi, label: Text('UPI')),
                    ButtonSegment(value: PaymentMode.credit, label: Text('Udhar')),
                  ],
                  selected: {d.payment},
                  onSelectionChanged: (v) => c.setPayment(v.first),
                ),
              ),
              const SizedBox(width: 8),
              FilterChip(label: const Text('GST bill'), selected: d.isGst, onSelected: c.setGst),
            ]),
            const SizedBox(height: 8),
            if (p.errors.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Text('Fix the items marked in red to save', style: TextStyle(color: kDangerColor)),
              ),
            SizedBox(
              width: double.infinity,
              height: 56,
              child: FilledButton(
                onPressed: saving || !p.isValid ? null : onSave,
                child: saving
                    ? const SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 3))
                    : Text('Save bill   ${formatRupees(p.totalPaise)}', style: const TextStyle(fontSize: 20)),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}
