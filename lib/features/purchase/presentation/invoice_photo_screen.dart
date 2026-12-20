import 'dart:async';

import 'package:flutter/services.dart';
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
import '../../inventory/presentation/product_edit_screen.dart';
import '../../parties/presentation/party_dialogs.dart';
import '../../vision/data/vision_services.dart';
import '../../vision/domain/invoice_parser.dart';
import '../../vision/presentation/photo_capture.dart';
import '../../vision/presentation/vision_providers.dart';
import '../data/invoice_importer.dart';
import '../domain/invoice_review.dart';

/// Purchase from a supplier invoice photo: take photo -> read -> review
/// every row (red = needs fixing) -> save one purchase.
class InvoicePhotoScreen extends ConsumerStatefulWidget {
  const InvoicePhotoScreen({super.key});

  @override
  ConsumerState<InvoicePhotoScreen> createState() => _InvoicePhotoScreenState();
}

class _InvoicePhotoScreenState extends ConsumerState<InvoicePhotoScreen> {
  InvoiceReviewDraft? _draft;
  InvoiceReviewDraft? _unfinished;
  bool _reading = false;
  bool _checked = false;

  InvoiceImporter get _importer => ref.read(invoiceImporterProvider);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _start());
  }

  Future<void> _start() async {
    // A photo taken just before Android closed the app comes first.
    final lost = await recoverLostPhoto(context, ref, kind: 'invoice');
    if (lost != null) return _read(lost);
    final d = await _importer.loadDraft();
    if (mounted) {
      setState(() {
        _unfinished = d;
        _checked = true;
      });
    }
  }

  Future<void> _capture({bool gallery = false}) async {
    final path = await takePhoto(context, ref, kind: 'invoice', gallery: gallery);
    if (path != null) await _read(path);
  }

  Future<void> _read(String path) async {
    setState(() => _reading = true);
    try {
      final index = await ref.read(productIndexProvider.future);
      final d = await _importer.analyze(path, index);
      if (!mounted) return;
      if (d.rows.isEmpty) {
        showError(context, 'No medicine rows found on this photo. Take it again: flat, in good light, '
            'with the whole table in view. Or add the items by hand.');
      }
      setState(() => _draft = d.rows.isEmpty ? null : d);
    } on VisionException catch (e) {
      if (mounted) showError(context, e.message);
    } catch (e, st) {
      AppLog.error('Invoice read failed', e, st);
      if (mounted) showError(context, 'Could not read this photo. Please try again.');
    } finally {
      if (mounted) setState(() => _reading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final d = _draft;
    if (d != null) {
      return InvoiceReviewView(
        draft: d,
        onDiscard: () async {
          await _importer.saveDraft(null);
          if (mounted) setState(() => _draft = null);
        },
      );
    }
    return Scaffold(
      appBar: AppBar(title: const Text('Purchase from bill photo')),
      body: _reading
          ? const Center(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                CircularProgressIndicator(),
                SizedBox(height: 16),
                Text('Reading the bill…', style: TextStyle(fontSize: 18)),
              ]),
            )
          : ListView(padding: const EdgeInsets.all(16), children: [
              if (_unfinished != null)
                Card(
                  color: Theme.of(context).colorScheme.tertiaryContainer,
                  child: ListTile(
                    leading: const Icon(Icons.restore),
                    title: const Text('Continue the bill you were checking'),
                    subtitle: Text('${_unfinished!.rows.length} items'
                        '${_unfinished!.invoiceNo.isEmpty ? '' : ' · Inv ${_unfinished!.invoiceNo}'}'),
                    trailing: TextButton(
                      onPressed: () async {
                        await _importer.saveDraft(null);
                        setState(() => _unfinished = null);
                      },
                      child: const Text('Discard'),
                    ),
                    onTap: () => setState(() {
                      _draft = _unfinished;
                      _unfinished = null;
                    }),
                  ),
                ),
              const SizedBox(height: 8),
              const Text('Tips for a good photo', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
              const SizedBox(height: 6),
              const Text(
                '• Put the bill flat on the counter, in good light.\n'
                '• Hold the phone straight above it.\n'
                '• Fit the whole items table in the photo.\n'
                'Nothing is saved until you check every row.',
                style: TextStyle(fontSize: 16, height: 1.5),
              ),
              const SizedBox(height: 24),
              FilledButton.icon(
                onPressed: _checked ? () => _capture() : null,
                icon: const Icon(Icons.photo_camera),
                label: const Text('Take photo of bill', style: TextStyle(fontSize: 18)),
              ),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: _checked ? () => _capture(gallery: true) : null,
                icon: const Icon(Icons.photo_library),
                label: const Text('Choose from gallery'),
              ),
              const SizedBox(height: 12),
              TextButton(
                onPressed: () => context.pushReplacement('/purchase/new'),
                child: const Text('Type the items instead'),
              ),
            ]),
    );
  }
}

// ============================================================ review

class InvoiceReviewView extends ConsumerStatefulWidget {
  const InvoiceReviewView({super.key, required this.draft, required this.onDiscard});
  final InvoiceReviewDraft draft;
  final Future<void> Function() onDiscard;

  @override
  ConsumerState<InvoiceReviewView> createState() => _InvoiceReviewViewState();
}

class _InvoiceReviewViewState extends ConsumerState<InvoiceReviewView> {
  InvoiceReviewDraft get d => widget.draft;
  late final _invoiceNo = TextEditingController(text: d.invoiceNo);
  List<Supplier> _suppliers = const [];
  final _packs = <int, PackUnits>{};
  Timer? _persist;
  bool _saving = false;
  // Rows get a stable key so their text fields survive deletes above them.
  final _keys = Expando<Key>();

  late final InvoiceImporter _importer;
  bool _saved = false;

  @override
  void initState() {
    super.initState();
    _importer = ref.read(invoiceImporterProvider);
    _loadSuppliers();
    _loadPacks();
  }

  @override
  void dispose() {
    // Flush the last edits (unless the purchase was saved or discarded).
    if (_persist?.isActive ?? false) {
      _persist!.cancel();
      if (!_saved) unawaited(_importer.saveDraft(d));
    }
    _invoiceNo.dispose();
    super.dispose();
  }

  Future<void> _loadSuppliers() async {
    final list = await ref.read(partyRepositoryProvider).suppliers();
    if (mounted) setState(() => _suppliers = list);
  }

  Future<void> _loadPacks() async {
    final ids = {for (final r in d.rows) ?r.productId};
    final packs = await ref.read(productRepositoryProvider).packUnitsFor(ids);
    if (mounted) setState(() => _packs.addAll(packs));
  }

  /// Every edit is kept, so a killed app can continue the review.
  void _changed() {
    setState(() {});
    _persist?.cancel();
    _persist = Timer(const Duration(milliseconds: 400), () => _importer.saveDraft(d));
  }

  Future<void> _chooseProduct(ReviewRow r) async {
    final choice = await showModalBottomSheet<Object>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: ListView(shrinkWrap: true, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Text('On the bill: "${r.itemText}"', style: const TextStyle(fontSize: 17)),
          ),
          for (final s in r.suggestions)
            ListTile(
              leading: Icon(s.productId == r.productId ? Icons.radio_button_checked : Icons.radio_button_off),
              title: Text(s.name, style: const TextStyle(fontSize: 18)),
              subtitle: Text('Match ${(s.score * 100).round()}%'),
              onTap: () => Navigator.pop(ctx, s.productId),
            ),
          ListTile(
            leading: const Icon(Icons.search),
            title: const Text('Search all medicines'),
            onTap: () => Navigator.pop(ctx, 'search'),
          ),
          ListTile(
            leading: const Icon(Icons.add_circle_outline),
            title: const Text('Create new medicine'),
            subtitle: Text(r.itemText),
            onTap: () => Navigator.pop(ctx, 'new'),
          ),
        ]),
      ),
    );
    if (!mounted || choice == null) return;
    int? id;
    if (choice is int) {
      id = choice;
    } else if (choice == 'search') {
      id = await context.push<int>('/pick-product');
    } else if (choice == 'new') {
      id = await context.push<int>('/stock/new', extra: _prefill(r));
    }
    if (id == null || !mounted) return;
    await _setProduct(r, id);
  }

  ProductPrefill _prefill(ReviewRow r) {
    final words = r.itemText.split(RegExp(r'\s+'));
    // "DOLO 650 TAB": name = words before the first number, strength = the number.
    final firstNum = words.indexWhere((w) => RegExp(r'^\d').hasMatch(w));
    final name = (firstNum <= 0 ? words : words.sublist(0, firstNum))
        .where((w) => !const {'TAB', 'TABS', 'CAP', 'CAPS', 'SYP', 'INJ'}.contains(w.toUpperCase()))
        .join(' ');
    String title(String s) => s.isEmpty ? s : s[0].toUpperCase() + s.substring(1).toLowerCase();
    final lower = r.itemText.toLowerCase();
    return ProductPrefill(
      name: name.split(' ').map(title).join(' '),
      strength: firstNum < 0 ? '' : words[firstNum].toLowerCase(),
      form: lower.contains('cap') ? 'capsule' : lower.contains('syp') || lower.contains('syrup') ? 'syrup' : 'tablet',
      unitsPerPack: InvoiceLine(itemText: '', packHint: r.packHint).unitsPerPackHint,
    );
  }

  Future<void> _setProduct(ReviewRow r, int id) async {
    final repo = ref.read(productRepositoryProvider);
    final detail = await repo.detail(id);
    if (detail == null || !mounted) return;
    _packs[id] = detail.pack;
    final keepLevel = r.productId != null && detail.pack.level(r.levelName) != null;
    r.choose(
      id,
      detail.displayName,
      keepLevel ? detail.pack.level(r.levelName)! : detail.pack.defaultSale,
      perStrip: detail.pack.levels.length > 1 ? detail.pack.defaultSale.unitsPer : null,
      gstBp: detail.product.gstBp,
    );
    _changed();
  }

  Future<void> _save() async {
    final today = DateTime.now();
    d.invoiceNo = _invoiceNo.text.trim();
    final issues = InvoiceImporter.issues(d, today);
    final errors = issues.entries.where((e) => e.value.any((i) => i.isError)).toList();
    if (errors.isNotEmpty) {
      final e = errors.first;
      showError(context, 'Fix row ${e.key + 1} first: ${e.value.firstWhere((i) => i.isError).message}'
          '${errors.length > 1 ? ' (${errors.length} rows need fixing)' : ''}');
      return;
    }
    final checks = issues.length;
    final total = checkInvoiceTotal(d);
    if (checks > 0 || (total != null && !total.ok)) {
      final ok = await confirm(
        context,
        'Save with red marks?',
        [
          if (checks > 0) '$checks ${checks == 1 ? 'row is' : 'rows are'} marked red (check medicine, amount or pack).',
          if (total != null && !total.ok)
            'Items add up to ${formatRupees(total.sum)}, the bill total is ${formatRupees(total.total)}.',
          'Save anyway?',
        ].join('\n\n'),
        ok: 'Save',
        cancel: 'Check again',
      );
      if (!ok || !mounted) return;
    }
    setState(() => _saving = true);
    _persist?.cancel();
    final r = await guard(context, () => _importer.save(d));
    if (!mounted) return;
    setState(() => _saving = false);
    if (r != null) {
      _saved = true;
      ref.invalidate(productIndexProvider);
      final units = d.rows.length;
      showMessage(context, 'Purchase saved. Stock added for $units ${units == 1 ? 'item' : 'items'}.');
      context.pushReplacement('/purchases/${r.purchaseId}');
    }
  }

  @override
  Widget build(BuildContext context) {
    final today = DateTime.now();
    final issues = InvoiceImporter.issues(d, today);
    final errorRows = issues.values.where((l) => l.any((i) => i.isError)).length;
    final total = checkInvoiceTotal(d);
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        final leave = await confirm(
          context,
          'Leave this bill?',
          'Your checking is kept. You can continue from "Bill photo" later.',
          ok: 'Keep and leave',
          cancel: 'Stay',
        );
        if (leave && context.mounted) context.pop();
      },
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Check the bill'),
          actions: [
            PopupMenuButton<String>(
              onSelected: (v) async {
                if (v == 'discard' &&
                    await confirm(context, 'Discard this bill?', 'Nothing has been saved from it.',
                        ok: 'Discard', destructive: true)) {
                  _persist?.cancel();
                  _saved = true;
                  await widget.onDiscard();
                }
              },
              itemBuilder: (_) => const [PopupMenuItem(value: 'discard', child: Text('Discard and retake'))],
            ),
          ],
        ),
        bottomNavigationBar: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
            child: Row(children: [
              Expanded(
                child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(formatRupees(d.sumPaise), style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
                  Text(
                    errorRows > 0 ? '$errorRows to fix' : '${d.rows.length} items',
                    style: TextStyle(color: errorRows > 0 ? kDangerColor : null, fontSize: 15),
                  ),
                ]),
              ),
              FilledButton(
                onPressed: _saving || d.rows.isEmpty ? null : _save,
                child: const Text('Save purchase'),
              ),
            ]),
          ),
        ),
        body: ListView(padding: const EdgeInsets.fromLTRB(12, 4, 12, 140), children: [
          PhotoEvidenceTile(path: d.photoPath, label: 'Bill photo'),
          Row(children: [
            Expanded(
              child: DropdownButtonFormField<int?>(
                key: ValueKey(('supplier', d.supplierId, _suppliers.length)),
                initialValue: _suppliers.any((s) => s.id == d.supplierId) ? d.supplierId : null,
                isExpanded: true,
                decoration: InputDecoration(
                  labelText: 'Supplier',
                  helperText: d.supplierId == null && d.supplierText.isNotEmpty ? 'On the bill: ${d.supplierText}' : null,
                ),
                items: [
                  const DropdownMenuItem<int?>(value: null, child: Text('None')),
                  for (final s in _suppliers) DropdownMenuItem<int?>(value: s.id, child: Text(s.name)),
                ],
                onChanged: (v) {
                  d.supplierId = v;
                  _changed();
                },
              ),
            ),
            IconButton(
              tooltip: 'New supplier',
              icon: const Icon(Icons.add_business),
              onPressed: () async {
                final s = await editSupplierDialog(context, ref);
                if (s == null) return;
                await _loadSuppliers();
                d.supplierId = s.id;
                _changed();
              },
            ),
          ]),
          const SizedBox(height: 8),
          Row(children: [
            Expanded(
              child: TextField(
                controller: _invoiceNo,
                textCapitalization: TextCapitalization.characters,
                decoration: const InputDecoration(labelText: 'Invoice no.'),
                onChanged: (v) {
                  d.invoiceNo = v.trim();
                  _changed();
                },
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: InkWell(
                onTap: () async {
                  final picked = await showDatePicker(
                    context: context,
                    initialDate: d.invoiceDate ?? DateTime.now(),
                    firstDate: DateTime(2020),
                    lastDate: DateTime.now().add(const Duration(days: 1)),
                  );
                  if (picked != null) {
                    d.invoiceDate = picked;
                    _changed();
                  }
                },
                child: InputDecorator(
                  decoration: const InputDecoration(labelText: 'Invoice date'),
                  child: Text(d.invoiceDate == null ? 'Not read' : formatDate(d.invoiceDate!)),
                ),
              ),
            ),
          ]),
          if (total != null)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(
                total.ok
                    ? 'Items match the bill total ${formatRupees(total.total)}'
                    : 'Items add up to ${formatRupees(total.sum)}; bill total ${formatRupees(total.total)} '
                        '(difference ${formatRupees((total.total - total.sum).abs())}: tax, discount or a misread row?)',
                style: TextStyle(fontSize: 15, color: total.ok ? kOkColor : kDangerColor),
              ),
            ),
          const SizedBox(height: 12),
          for (var i = 0; i < d.rows.length; i++)
            _RowCard(
              key: _keys[d.rows[i]] ??= UniqueKey(),
              index: i,
              row: d.rows[i],
              pack: d.rows[i].productId == null ? null : _packs[d.rows[i].productId],
              issues: issues[i] ?? const [],
              onChanged: _changed,
              onChooseProduct: () => _chooseProduct(d.rows[i]),
              onDelete: () {
                d.rows.removeAt(i);
                _changed();
              },
            ),
          OutlinedButton.icon(
            onPressed: () {
              d.rows.add(ReviewRow(itemText: '', userPicked: true));
              _changed();
            },
            icon: const Icon(Icons.add),
            label: const Text('Add a row the photo missed'),
          ),
        ]),
      ),
    );
  }
}

class _RowCard extends StatefulWidget {
  const _RowCard({
    super.key,
    required this.index,
    required this.row,
    required this.pack,
    required this.issues,
    required this.onChanged,
    required this.onChooseProduct,
    required this.onDelete,
  });

  final int index;
  final ReviewRow row;
  final PackUnits? pack;
  final List<RowIssue> issues;
  final VoidCallback onChanged;
  final VoidCallback onChooseProduct;
  final VoidCallback onDelete;

  @override
  State<_RowCard> createState() => _RowCardState();
}

class _RowCardState extends State<_RowCard> {
  ReviewRow get r => widget.row;
  late final _batch = TextEditingController(text: r.batch);
  late final _expiry = TextEditingController(text: r.expiry != null ? formatExpiry(r.expiry) : r.expiryText);
  late final _qty = TextEditingController(text: r.qty == 0 ? '' : '${r.qty}');
  late final _free = TextEditingController(text: r.free == 0 ? '' : '${r.free}');
  late final _rate = TextEditingController(text: _rupees(r.ratePaise));
  late final _mrp = TextEditingController(text: _rupees(r.mrpPaise));
  late final _amount = TextEditingController(text: _rupees(r.amountPaise));

  static String _rupees(int p) => p == 0 ? '' : formatRupees(p, symbol: false).replaceAll(',', '');

  @override
  void dispose() {
    for (final c in [_batch, _expiry, _qty, _free, _rate, _mrp, _amount]) {
      c.dispose();
    }
    super.dispose();
  }

  Widget _field(TextEditingController c, String label, void Function(String) set,
          {bool money = false, bool number = false, bool caps = false}) =>
      TextField(
        controller: c,
        keyboardType: money
            ? const TextInputType.numberWithOptions(decimal: true)
            : number
                ? TextInputType.number
                : TextInputType.text,
        inputFormatters: [
          if (money) FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
          if (number) FilteringTextInputFormatter.digitsOnly,
        ],
        textCapitalization: caps ? TextCapitalization.characters : TextCapitalization.none,
        decoration: InputDecoration(labelText: label, isDense: true, prefixText: money ? '₹' : null),
        onChanged: (v) {
          set(v);
          widget.onChanged();
        },
      );

  @override
  Widget build(BuildContext context) {
    final bad = widget.issues.isNotEmpty;
    final cs = Theme.of(context).colorScheme;
    final pack = widget.pack;
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      shape: RoundedRectangleBorder(
        side: BorderSide(color: bad ? kDangerColor : cs.outlineVariant, width: bad ? 2 : 1),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 4, 12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            CircleAvatar(
              radius: 13,
              backgroundColor: bad ? kDangerColor : cs.primary,
              child: Text('${widget.index + 1}', style: const TextStyle(color: Colors.white, fontSize: 13)),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                r.itemText.isEmpty ? 'Row added by hand' : 'Bill: ${r.itemText}${r.packHint.isEmpty ? '' : ' (${r.packHint})'}',
                style: TextStyle(color: cs.onSurfaceVariant, fontSize: 14),
              ),
            ),
            IconButton(tooltip: 'Remove row', icon: const Icon(Icons.delete_outline), onPressed: widget.onDelete),
          ]),
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: OutlinedButton(
              onPressed: widget.onChooseProduct,
              style: OutlinedButton.styleFrom(alignment: Alignment.centerLeft, padding: const EdgeInsets.all(10)),
              child: Row(children: [
                Icon(r.productId == null ? Icons.help_outline : Icons.medication,
                    color: r.productId == null ? kDangerColor : null),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    r.productId == null ? 'Choose medicine' : r.productName,
                    style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
                  ),
                ),
                const Text('Change'),
              ]),
            ),
          ),
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: Column(children: [
              Row(children: [
                Expanded(child: _field(_batch, 'Batch', (v) => r.batch = v.trim().toUpperCase(), caps: true)),
                const SizedBox(width: 8),
                Expanded(
                  child: _field(_expiry, 'Expiry MM/YY', (v) {
                    r.expiryText = v;
                    r.expiry = parseExpiry(v);
                  }),
                ),
              ]),
              const SizedBox(height: 8),
              Row(children: [
                Expanded(child: _field(_qty, 'Qty', (v) => r.qty = int.tryParse(v) ?? 0, number: true)),
                const SizedBox(width: 8),
                Expanded(
                  child: pack == null || pack.levels.length < 2
                      ? InputDecorator(
                          decoration: const InputDecoration(labelText: 'Unit', isDense: true),
                          child: Text(r.levelName.isEmpty ? '-' : pluralUnit(r.levelName, 2)),
                        )
                      : DropdownButtonFormField<String>(
                          initialValue: pack.level(r.levelName)?.name ?? pack.defaultSale.name,
                          isDense: true,
                          isExpanded: true,
                          decoration: const InputDecoration(labelText: 'Unit', isDense: true),
                          items: [
                            for (final lv in pack.levels)
                              DropdownMenuItem(value: lv.name, child: Text(pluralUnit(lv.name, 2))),
                          ],
                          onChanged: (n) {
                            final lv = n == null ? null : pack.level(n);
                            if (lv == null) return;
                            r.setLevel(lv);
                            _rate.text = _rupees(r.ratePaise);
                            _mrp.text = _rupees(r.mrpPaise);
                            widget.onChanged();
                          },
                        ),
                ),
                const SizedBox(width: 8),
                Expanded(child: _field(_free, 'Free', (v) => r.free = int.tryParse(v) ?? 0, number: true)),
              ]),
              const SizedBox(height: 8),
              Row(children: [
                Expanded(child: _field(_rate, 'Rate', (v) => r.ratePaise = parseRupees(v) ?? 0, money: true)),
                const SizedBox(width: 8),
                Expanded(child: _field(_mrp, 'MRP', (v) => r.mrpPaise = parseRupees(v) ?? 0, money: true)),
                const SizedBox(width: 8),
                Expanded(child: _field(_amount, 'Amount', (v) => r.amountPaise = parseRupees(v) ?? 0, money: true)),
              ]),
            ]),
          ),
          for (final i in widget.issues)
            Padding(
              padding: const EdgeInsets.only(top: 6, right: 8),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Icon(i.isError ? Icons.error : Icons.warning_amber, size: 18, color: kDangerColor),
                const SizedBox(width: 6),
                Expanded(child: Text(i.message, style: const TextStyle(color: kDangerColor, fontSize: 15))),
              ]),
            ),
        ]),
      ),
    );
  }
}
