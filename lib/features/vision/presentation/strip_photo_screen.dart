import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import '../../../app/providers.dart';
import '../../../core/audit/audit_logger.dart';
import '../../../core/dates.dart';
import '../../../core/db/app_database.dart';
import '../../../core/log/app_log.dart';
import '../../../core/money.dart';
import '../../../core/ui/feedback.dart';
import '../../../core/ui/inputs.dart';
import '../../inventory/data/product_repository.dart';
import '../../inventory/domain/pack_units.dart';
import '../../inventory/domain/stock_models.dart';
import '../../inventory/presentation/product_edit_screen.dart';
import '../../purchase/domain/purchase_line_form.dart';
import '../data/strip_reader.dart';
import '../data/vision_services.dart';
import 'photo_capture.dart';
import 'vision_providers.dart';

/// Add stock from a photo of a strip or carton: barcode if present, else the
/// printed name, batch, expiry and MRP. Everything is shown for confirmation.
class StripPhotoScreen extends ConsumerStatefulWidget {
  const StripPhotoScreen({super.key});

  @override
  ConsumerState<StripPhotoScreen> createState() => _StripPhotoScreenState();
}

class _StripPhotoScreenState extends ConsumerState<StripPhotoScreen> {
  final _opId = const Uuid().v4();
  String? _photo;
  StripResult? _result;
  bool _reading = false;
  bool _saving = false;

  ProductDetail? _product;
  PackLevel? _level;
  bool _linkBarcode = true;
  final _batch = TextEditingController();
  final _expiry = TextEditingController();
  final _qty = TextEditingController(text: '1');
  final _mrp = TextEditingController();
  final _rate = TextEditingController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final lost = await recoverLostPhoto(context, ref, kind: 'strip');
      if (lost != null) await _read(lost);
    });
  }

  @override
  void dispose() {
    for (final c in [_batch, _expiry, _qty, _mrp, _rate]) {
      c.dispose();
    }
    super.dispose();
  }

  static String _rupees(int? p) => p == null || p == 0 ? '' : formatRupees(p, symbol: false).replaceAll(',', '');

  Future<void> _capture({bool gallery = false}) async {
    final path = await takePhoto(context, ref, kind: 'strip', gallery: gallery);
    if (path != null) await _read(path);
  }

  Future<void> _read(String path) async {
    setState(() {
      _reading = true;
      _photo = path;
    });
    try {
      final index = await ref.read(productIndexProvider.future);
      final r = await ref.read(stripReaderProvider).read(path, index);
      if (!mounted) return;
      _result = r;
      _batch.text = r.reading.batch;
      _expiry.text = r.reading.expiry == null ? '' : formatExpiry(r.reading.expiry);
      if (r.productId != null) await _setProduct(r.productId!);
      if (!mounted) return;
      // Printed MRP is per pack ("per strip of 15"), i.e. per the default sale pack.
      if (r.reading.mrpPaise != null) _mrp.text = _rupees(r.reading.mrpPaise);
      if (r.reading.isEmpty && r.productId == null) {
        showMessage(context, 'Could not read this photo well. Fill in the details, or try a sharper photo.');
      }
    } on VisionException catch (e) {
      if (mounted) showError(context, e.message);
    } catch (e, st) {
      AppLog.error('Strip read failed', e, st);
      if (mounted) showError(context, 'Could not read this photo. Please try again.');
    } finally {
      if (mounted) setState(() => _reading = false);
    }
  }

  Future<void> _setProduct(int id) async {
    final d = await ref.read(productRepositoryProvider).detail(id);
    if (d == null || !mounted) return;
    final last = ([...d.batches]..sort((a, b) => b.batch.id.compareTo(a.batch.id)))
        .where((b) => b.batch.mrpPaise > 0)
        .firstOrNull
        ?.batch;
    final level = d.pack.levels.length > 1 ? d.pack.defaultSale : d.pack.base;
    int per(int paise, int ppu) => priceForQty(pricePaise: paise, pricePackUnits: ppu, qtyBase: level.unitsPer);
    setState(() {
      _product = d;
      _level = level;
      if (_mrp.text.isEmpty && last != null) _mrp.text = _rupees(per(last.mrpPaise, last.pricePackUnits));
      if (_rate.text.isEmpty && last != null) _rate.text = _rupees(per(last.purchaseRatePaise, last.pricePackUnits));
      // Already linked to this barcode: nothing to link.
      _linkBarcode = _result?.barcode != null && d.product.barcode == null;
    });
  }

  Future<void> _pickOther() async {
    final r = _result;
    final choice = await showModalBottomSheet<Object>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: ListView(shrinkWrap: true, children: [
          for (final s in r?.suggestions ?? const <StripSuggestion>[])
            ListTile(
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
    } else {
      final line = r?.reading.lines.isEmpty ?? true ? '' : _bestNameLine(r!);
      final tokens = line.split(RegExp(r'\s+')).where((t) => t.isNotEmpty).toList();
      final numIdx = tokens.indexWhere((t) => RegExp(r'^\d').hasMatch(t));
      id = await context.push<int>(
        '/stock/new',
        extra: ProductPrefill(
          name: (numIdx <= 0 ? tokens : tokens.sublist(0, numIdx)).join(' '),
          strength: numIdx < 0 ? '' : tokens[numIdx],
          barcode: r?.barcode ?? '',
          unitsPerPack: r?.reading.unitsPerPack,
        ),
      );
    }
    if (id != null && mounted) await _setProduct(id);
  }

  /// The printed line most likely to be the brand name: the first that is not
  /// legal or batch text.
  String _bestNameLine(StripResult r) {
    const skip = ['batch', 'b.no', 'exp', 'mfg', 'mrp', 'm.r.p', 'tablets ip', 'each', 'composition'];
    return r.reading.lines.firstWhere(
      (l) => RegExp('[A-Za-z]{3}').hasMatch(l) && !skip.any(l.toLowerCase().contains),
      orElse: () => '',
    );
  }

  PurchaseLineForm? _form() {
    final d = _product, lv = _level;
    if (d == null || lv == null) return null;
    return PurchaseLineForm(
      productId: d.product.id,
      name: d.displayName,
      pack: d.pack,
      level: lv,
      qty: int.tryParse(_qty.text) ?? 0,
      batchNo: _batch.text.trim().toUpperCase(),
      expiry: parseExpiry(_expiry.text),
      ratePaise: parseRupees(_rate.text) ?? 0,
      mrpPaise: parseRupees(_mrp.text) ?? 0,
      gstBp: d.product.gstBp,
    );
  }

  Future<void> _save() async {
    final f = _form();
    if (f == null) return showError(context, 'Choose the medicine first');
    final problems = purchaseLineProblems(f, DateTime.now());
    if (_expiry.text.trim().isNotEmpty && f.expiry == null) problems.insert(0, 'Write expiry like 03/27');
    if (problems.isNotEmpty) return showError(context, problems.first);
    setState(() => _saving = true);
    final code = _result?.barcode;
    final ok = await guard(context, () async {
      await ref.read(inventoryServiceProvider).recordPurchase(
            PurchaseDraft(
              uuid: _opId,
              totalPaise: f.amountPaise,
              photoPath: _photo,
              source: StockSource.image,
              lines: [f.toDraft()],
            ),
            evidence: Evidence(path: _photo, transcript: _result?.reading.lines.take(6).join(' | ')),
          );
      if (_linkBarcode && code != null && _product!.product.barcode == null) {
        try {
          await ref.read(productRepositoryProvider).linkBarcode(_product!.product.id, code);
        } on StockException catch (e) {
          AppLog.warn('Barcode not linked: $e');
        }
      }
      return true;
    }, success: 'Added ${f.qty} ${pluralUnit(f.level.name, f.qty)} ${f.name}');
    if (!mounted) return;
    setState(() => _saving = false);
    if (ok == true) {
      ref.invalidate(productIndexProvider);
      context.pushReplacement('/stock/${f.productId}');
    }
  }

  @override
  Widget build(BuildContext context) {
    final r = _result;
    final d = _product;
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Add stock from photo')),
      bottomNavigationBar: _photo == null || _reading
          ? null
          : SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: FilledButton(
                  onPressed: _saving || d == null ? null : _save,
                  child: const Text('Add stock', style: TextStyle(fontSize: 18)),
                ),
              ),
            ),
      body: _reading
          ? const Center(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                CircularProgressIndicator(),
                SizedBox(height: 16),
                Text('Reading the pack…', style: TextStyle(fontSize: 18)),
              ]),
            )
          : _photo == null
              ? ListView(padding: const EdgeInsets.all(16), children: [
                  const Text(
                    'Take a photo of the strip or box where the batch number, expiry and MRP are printed. '
                    'If it has a barcode, include it.',
                    style: TextStyle(fontSize: 17),
                  ),
                  const SizedBox(height: 24),
                  FilledButton.icon(
                    onPressed: () => _capture(),
                    icon: const Icon(Icons.photo_camera),
                    label: const Text('Take photo', style: TextStyle(fontSize: 18)),
                  ),
                  const SizedBox(height: 12),
                  OutlinedButton.icon(
                    onPressed: () => _capture(gallery: true),
                    icon: const Icon(Icons.photo_library),
                    label: const Text('Choose from gallery'),
                  ),
                ])
              : ListView(padding: const EdgeInsets.fromLTRB(12, 4, 12, 120), children: [
                  PhotoEvidenceTile(path: _photo!, label: 'Pack photo'),
                  if (r?.barcodeProductId != null)
                    const ListTile(
                      dense: true,
                      leading: Icon(Icons.qr_code, color: kOkColor),
                      title: Text('Found by barcode'),
                    ),
                  Card(
                    shape: RoundedRectangleBorder(
                      side: BorderSide(
                        color: d == null || !(r?.confident ?? false) ? kDangerColor : cs.outlineVariant,
                        width: d == null || !(r?.confident ?? false) ? 2 : 1,
                      ),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: ListTile(
                      leading: const Icon(Icons.medication),
                      title: Text(d?.displayName ?? 'Choose medicine',
                          style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
                      subtitle: Text(d == null
                          ? 'The name could not be read'
                          : (r?.confident ?? false)
                              ? 'Stock now ${d.pack.format(d.stock)}'
                              : 'Please check this is the right medicine'),
                      trailing: const Text('Change'),
                      onTap: _pickOther,
                    ),
                  ),
                  if (r?.barcode != null && d != null && d.product.barcode == null)
                    CheckboxListTile(
                      value: _linkBarcode,
                      onChanged: (v) => setState(() => _linkBarcode = v ?? false),
                      title: Text('Remember barcode ${r!.barcode} for this medicine'),
                    ),
                  const SizedBox(height: 8),
                  Row(children: [
                    Expanded(
                      child: TextField(
                        controller: _batch,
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
                    Expanded(
                      child: TextField(
                        controller: _qty,
                        keyboardType: TextInputType.number,
                        inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                        decoration: const InputDecoration(labelText: 'How many *'),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: d == null || d.pack.levels.length < 2
                          ? InputDecorator(
                              decoration: const InputDecoration(labelText: 'Unit'),
                              child: Text(_level == null ? '-' : pluralUnit(_level!.name, 2)),
                            )
                          : DropdownButtonFormField<String>(
                              initialValue: _level?.name,
                              decoration: const InputDecoration(labelText: 'Unit'),
                              items: [
                                for (final lv in d.pack.levels)
                                  DropdownMenuItem(value: lv.name, child: Text(pluralUnit(lv.name, 2))),
                              ],
                              onChanged: (n) {
                                final lv = n == null ? null : d.pack.level(n);
                                if (lv == null || _level == null || lv.unitsPer == _level!.unitsPer) return;
                                int conv(String t) => priceForQty(
                                    pricePaise: parseRupees(t) ?? 0, pricePackUnits: _level!.unitsPer, qtyBase: lv.unitsPer);
                                setState(() {
                                  _mrp.text = _rupees(conv(_mrp.text));
                                  _rate.text = _rupees(conv(_rate.text));
                                  _level = lv;
                                });
                              },
                            ),
                    ),
                  ]),
                  const SizedBox(height: 12),
                  Row(children: [
                    Expanded(child: RupeeField(controller: _mrp, label: 'MRP / ${_level?.name ?? 'pack'} *')),
                    const SizedBox(width: 12),
                    Expanded(child: RupeeField(controller: _rate, label: 'Buying rate')),
                  ]),
                  if (r != null && r.reading.unitsPerPack != null && d != null && d.pack.levels.length > 1 &&
                      d.pack.defaultSale.unitsPer != r.reading.unitsPerPack)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(
                        'The pack says ${r.reading.unitsPerPack} per strip; this medicine is saved with '
                        '${d.pack.defaultSale.unitsPer}. Please check.',
                        style: const TextStyle(color: kDangerColor, fontSize: 15),
                      ),
                    ),
                  const SizedBox(height: 16),
                  OutlinedButton.icon(
                    onPressed: () => _capture(),
                    icon: const Icon(Icons.refresh),
                    label: const Text('Take the photo again'),
                  ),
                ]),
    );
  }
}
