import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import '../../../app/providers.dart';
import '../../../core/dates.dart';
import '../../../core/db/app_database.dart';
import '../../../core/money.dart';
import '../../../core/ui/feedback.dart';
import '../../../core/ui/inputs.dart';
import '../../inventory/domain/pack_units.dart';
import '../../inventory/domain/stock_models.dart';
import '../../parties/presentation/party_dialogs.dart';
import '../domain/purchase_line_form.dart';

const _gstRates = [0, 500, 1200, 1800];

class PurchaseEntryScreen extends ConsumerStatefulWidget {
  const PurchaseEntryScreen({super.key, this.productId});

  /// Opens the item editor for this medicine straight away.
  final int? productId;

  @override
  ConsumerState<PurchaseEntryScreen> createState() => _PurchaseEntryScreenState();
}

class _PurchaseEntryScreenState extends ConsumerState<PurchaseEntryScreen> {
  final _uuid = const Uuid().v4();
  final _invoiceNo = TextEditingController();
  final _lines = <PurchaseLineForm>[];
  List<Supplier> _suppliers = const [];
  int? _supplierId;
  DateTime _date = DateTime.now();
  bool _saving = false;

  int get _total => _lines.fold(0, (s, l) => s + l.amountPaise);

  @override
  void initState() {
    super.initState();
    _loadSuppliers();
    if (widget.productId != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _addProduct(widget.productId!));
    }
  }

  @override
  void dispose() {
    _invoiceNo.dispose();
    super.dispose();
  }

  Future<void> _loadSuppliers() async {
    final list = await ref.read(partyRepositoryProvider).suppliers();
    if (mounted) setState(() => _suppliers = list);
  }

  Future<void> _newSupplier() async {
    final s = await editSupplierDialog(context, ref);
    if (s == null) return;
    await _loadSuppliers();
    setState(() => _supplierId = s.id);
  }

  Future<void> _pickProduct() async {
    final id = await context.push<int>('/pick-product');
    if (id != null && mounted) await _addProduct(id);
  }

  /// Starts a line prefilled from the medicine's latest batch prices.
  Future<void> _addProduct(int productId) async {
    final d = await ref.read(productRepositoryProvider).detail(productId);
    if (d == null || !mounted) return;
    final level = d.pack.levels.length > 1 ? d.pack.defaultSale : d.pack.base;
    final last = ([...d.batches]..sort((a, b) => b.batch.id.compareTo(a.batch.id)))
        .where((b) => b.batch.mrpPaise > 0)
        .firstOrNull
        ?.batch;
    int per(int paise, int ppu) => priceForQty(pricePaise: paise, pricePackUnits: ppu, qtyBase: level.unitsPer);
    final line = PurchaseLineForm(
      productId: productId,
      name: d.displayName,
      pack: d.pack,
      level: level,
      gstBp: d.product.gstBp,
      mrpPaise: last == null ? 0 : per(last.mrpPaise, last.pricePackUnits),
      ratePaise: last == null ? 0 : per(last.purchaseRatePaise, last.pricePackUnits),
    );
    final edited = await _editLine(line);
    if (edited != null) setState(() => _lines.add(edited));
  }

  Future<PurchaseLineForm?> _editLine(PurchaseLineForm line) => showModalBottomSheet<PurchaseLineForm>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        showDragHandle: true,
        builder: (_) => _LineEditor(initial: line.copy()),
      );

  Future<void> _save() async {
    if (_lines.isEmpty) return showError(context, 'Add at least one item');
    final today = DateTime.now();
    for (var i = 0; i < _lines.length; i++) {
      final p = purchaseLineProblems(_lines[i], today);
      if (p.isNotEmpty) return showError(context, 'Item ${i + 1} (${_lines[i].name}): ${p.first}');
    }
    setState(() => _saving = true);
    final r = await guard(
      context,
      () => ref.read(inventoryServiceProvider).recordPurchase(PurchaseDraft(
            uuid: _uuid,
            supplierId: _supplierId,
            invoiceNo: _invoiceNo.text.trim(),
            invoiceDate: _date,
            totalPaise: _total,
            source: StockSource.manual,
            lines: [for (final l in _lines) l.toDraft()],
          )),
    );
    if (!mounted) return;
    setState(() => _saving = false);
    if (r != null) {
      showMessage(context, 'Purchase saved. Stock added for ${_lines.length} ${_lines.length == 1 ? 'item' : 'items'}.');
      _lines.clear();
      context.pop(true);
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: _lines.isEmpty,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        final leave = await confirm(context, 'Discard this purchase?', 'The items you entered will be lost.',
            ok: 'Discard', cancel: 'Stay', destructive: true);
        if (leave && context.mounted) {
          setState(_lines.clear);
          context.pop();
        }
      },
      child: Scaffold(
        appBar: AppBar(title: const Text('Add purchase'), actions: [
          if (_lines.isEmpty)
            TextButton.icon(
              onPressed: () => context.pushReplacement('/purchase/photo'),
              icon: const Icon(Icons.document_scanner),
              label: const Text('From photo'),
            ),
        ]),
        bottomNavigationBar: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Row(children: [
              Expanded(
                child: Text('Total ${formatRupees(_total)}',
                    style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
              ),
              FilledButton(
                onPressed: _saving || _lines.isEmpty ? null : _save,
                child: const Text('Save purchase'),
              ),
            ]),
          ),
        ),
        body: ListView(padding: const EdgeInsets.all(12), children: [
          Row(children: [
            Expanded(
              child: DropdownButtonFormField<int?>(
                key: ValueKey(('supplier', _supplierId, _suppliers.length)),
                initialValue: _supplierId,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Supplier'),
                items: [
                  const DropdownMenuItem<int?>(value: null, child: Text('None (opening stock)')),
                  for (final s in _suppliers) DropdownMenuItem<int?>(value: s.id, child: Text(s.name)),
                ],
                onChanged: (v) => setState(() => _supplierId = v),
              ),
            ),
            IconButton(tooltip: 'New supplier', icon: const Icon(Icons.add_business), onPressed: _newSupplier),
          ]),
          const SizedBox(height: 12),
          Row(children: [
            Expanded(
              child: TextField(
                controller: _invoiceNo,
                textCapitalization: TextCapitalization.characters,
                decoration: const InputDecoration(labelText: 'Supplier invoice no.'),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: InkWell(
                onTap: () async {
                  final d = await showDatePicker(
                    context: context,
                    initialDate: _date,
                    firstDate: DateTime(2020),
                    lastDate: DateTime.now(),
                  );
                  if (d != null) setState(() => _date = d);
                },
                child: InputDecorator(
                  decoration: const InputDecoration(labelText: 'Invoice date'),
                  child: Text(formatDate(_date)),
                ),
              ),
            ),
          ]),
          const SizedBox(height: 16),
          Text('Items', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 4),
          for (var i = 0; i < _lines.length; i++) _lineCard(i),
          const SizedBox(height: 8),
          OutlinedButton.icon(onPressed: _pickProduct, icon: const Icon(Icons.add), label: const Text('Add item')),
        ]),
      ),
    );
  }

  Widget _lineCard(int i) {
    final l = _lines[i];
    final problems = purchaseLineProblems(l, DateTime.now());
    return Card(
      shape: problems.isEmpty
          ? null
          : RoundedRectangleBorder(
              side: const BorderSide(color: kDangerColor, width: 1.5), borderRadius: BorderRadius.circular(12)),
      child: ListTile(
        onTap: () async {
          final e = await _editLine(l);
          if (e != null) setState(() => _lines[i] = e);
        },
        title: Text(l.name, style: const TextStyle(fontWeight: FontWeight.w600)),
        subtitle: Text([
          l.summary,
          'Rate ${formatRupees(l.ratePaise)} · MRP ${formatRupees(l.mrpPaise)} per ${l.level.name}',
          if (problems.isNotEmpty) problems.first,
        ].join('\n')),
        isThreeLine: true,
        trailing: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
          Text(formatRupees(l.amountPaise), style: const TextStyle(fontWeight: FontWeight.w600)),
          InkWell(
            onTap: () => setState(() => _lines.removeAt(i)),
            child: const Padding(padding: EdgeInsets.all(4), child: Icon(Icons.delete_outline, size: 20)),
          ),
        ]),
      ),
    );
  }
}

class _LineEditor extends StatefulWidget {
  const _LineEditor({required this.initial});
  final PurchaseLineForm initial;

  @override
  State<_LineEditor> createState() => _LineEditorState();
}

class _LineEditorState extends State<_LineEditor> {
  late final PurchaseLineForm l = widget.initial;
  late final _batch = TextEditingController(text: l.batchNo);
  late final _expiry = TextEditingController(text: l.expiry == null ? '' : formatExpiry(l.expiry));
  late final _rate = TextEditingController(text: _rupees(l.ratePaise));
  late final _mrp = TextEditingController(text: _rupees(l.mrpPaise));
  late final _free = TextEditingController(text: l.free == 0 ? '' : '${l.free}');
  List<String> _problems = const [];

  static String _rupees(int p) => p == 0 ? '' : formatRupees(p, symbol: false).replaceAll(',', '');

  void _done() {
    l
      ..batchNo = _batch.text.trim().toUpperCase()
      ..expiry = parseExpiry(_expiry.text)
      ..ratePaise = parseRupees(_rate.text) ?? 0
      ..mrpPaise = parseRupees(_mrp.text) ?? 0
      ..free = int.tryParse(_free.text) ?? 0;
    final p = purchaseLineProblems(l, DateTime.now());
    if (_expiry.text.trim().isNotEmpty && l.expiry == null) p.insert(0, 'Write expiry like 03/27');
    if (p.isNotEmpty) return setState(() => _problems = p);
    Navigator.pop(context, l);
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(l.name, style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 12),
          Row(children: [
            Expanded(
              child: TextField(
                controller: _batch,
                autofocus: l.batchNo.isEmpty,
                textCapitalization: TextCapitalization.characters,
                decoration: const InputDecoration(labelText: 'Batch no. *'),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: TextField(
                controller: _expiry,
                keyboardType: TextInputType.datetime,
                decoration: const InputDecoration(labelText: 'Expiry *', hintText: 'MM/YY'),
              ),
            ),
          ]),
          const SizedBox(height: 12),
          Row(children: [
            QtyStepper(value: l.qty, min: 0, onChanged: (v) => setState(() => l.qty = v)),
            const SizedBox(width: 12),
            if (l.pack.levels.length > 1)
              DropdownButton<String>(
                value: l.level.name,
                items: [
                  for (final lv in l.pack.levels) DropdownMenuItem(value: lv.name, child: Text(pluralUnit(lv.name, 2))),
                ],
                onChanged: (n) => setState(() {
                  final lv = n == null ? null : l.pack.level(n);
                  if (lv == null || lv.name == l.level.name) return;
                  // Keep prices consistent when switching e.g. strip -> box.
                  int conv(String text) {
                    final p = parseRupees(text) ?? 0;
                    return priceForQty(pricePaise: p, pricePackUnits: l.level.unitsPer, qtyBase: lv.unitsPer);
                  }

                  _rate.text = _rupees(conv(_rate.text));
                  _mrp.text = _rupees(conv(_mrp.text));
                  l.level = lv;
                }),
              )
            else
              Text(pluralUnit(l.level.name, 2), style: const TextStyle(fontSize: 17)),
            const SizedBox(width: 12),
            Expanded(
              child: TextField(
                controller: _free,
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                decoration: const InputDecoration(labelText: 'Free'),
              ),
            ),
          ]),
          const SizedBox(height: 12),
          Row(children: [
            Expanded(child: RupeeField(controller: _rate, label: 'Rate / ${l.level.name}', onChanged: (_) => setState(() {}))),
            const SizedBox(width: 12),
            Expanded(child: RupeeField(controller: _mrp, label: 'MRP / ${l.level.name} *')),
          ]),
          const SizedBox(height: 12),
          Row(children: [
            Expanded(
              child: DropdownButtonFormField<int>(
                initialValue: _gstRates.contains(l.gstBp) ? l.gstBp : 500,
                decoration: const InputDecoration(labelText: 'GST'),
                items: [for (final g in _gstRates) DropdownMenuItem(value: g, child: Text(formatPercentBp(g)))],
                onChanged: (g) => setState(() => l.gstBp = g ?? l.gstBp),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                'Amount ${formatRupees(l.qty * (parseRupees(_rate.text) ?? 0))}',
                style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
              ),
            ),
          ]),
          for (final p in _problems)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(p, style: const TextStyle(color: kDangerColor, fontSize: 15)),
            ),
          const SizedBox(height: 16),
          SizedBox(width: double.infinity, child: FilledButton(onPressed: _done, child: const Text('Done'))),
        ]),
      ),
    );
  }
}
