import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/providers.dart';
import '../../../core/ui/feedback.dart';
import '../data/product_repository.dart';
import '../domain/pack_units.dart';

const _baseUnits = ['tablet', 'capsule', 'bottle', 'tube', 'vial', 'sachet', 'piece', 'inhaler', 'respule', 'ml'];
const _packNames = ['strip', 'bottle', 'packet', 'none'];
const _gstRates = [0, 500, 1200, 1800];

/// Values to start a new medicine with.
class ProductPrefill {
  const ProductPrefill({this.name = '', this.strength = '', this.barcode = '', this.form, this.unitsPerPack});
  final String name;
  final String strength;
  final String barcode;
  final String? form;
  final int? unitsPerPack;
}

class ProductEditScreen extends ConsumerStatefulWidget {
  const ProductEditScreen({super.key, this.productId, this.prefill});
  final int? productId;

  /// New medicine started from a photo: what was read (name, strength, pack size, barcode).
  final ProductPrefill? prefill;

  @override
  ConsumerState<ProductEditScreen> createState() => _ProductEditScreenState();
}

class _ProductEditScreenState extends ConsumerState<ProductEditScreen> {
  final _formKey = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _strength = TextEditingController();
  final _composition = TextEditingController();
  final _manufacturer = TextEditingController();
  final _rack = TextEditingController();
  final _barcode = TextEditingController();
  final _hsn = TextEditingController(text: '3004');
  final _perPack = TextEditingController(text: '10');
  final _perBox = TextEditingController();
  final _lowAlert = TextEditingController();

  String _form = 'tablet';
  String _base = 'tablet';
  String _packName = 'strip';
  int _gstBp = 500;
  bool _loading = true;
  bool _baseLocked = false;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final pre = widget.prefill;
    if (pre != null && widget.productId == null) {
      _name.text = pre.name;
      _strength.text = pre.strength;
      _barcode.text = pre.barcode;
      if (pre.form != null && kProductForms.contains(pre.form)) {
        _form = pre.form!;
        _base = baseUnitForForm(_form);
      }
      if (pre.unitsPerPack != null && pre.unitsPerPack! > 0) _perPack.text = '${pre.unitsPerPack}';
    }
    final id = widget.productId;
    if (id != null) {
      final repo = ref.read(productRepositoryProvider);
      final d = await repo.detail(id);
      if (d != null) {
        final p = d.product;
        _name.text = p.name;
        _strength.text = p.strength;
        _composition.text = p.composition;
        _manufacturer.text = p.manufacturer;
        _rack.text = p.rack;
        _barcode.text = p.barcode ?? '';
        _hsn.text = p.hsn;
        _form = kProductForms.contains(p.form) ? p.form : 'piece';
        _gstBp = _gstRates.contains(p.gstBp) ? p.gstBp : 500;
        final levels = d.pack.levels;
        _base = levels.first.name;
        if (levels.length >= 2 && !(levels.length == 2 && levels[1].name == 'box')) {
          _packName = levels[1].name;
          _perPack.text = '${levels[1].unitsPer}';
          _perBox.text = levels.length >= 3 ? '${levels[2].unitsPer ~/ levels[1].unitsPer}' : '';
        } else {
          _packName = 'none';
          _perPack.text = '';
          _perBox.text = levels.length == 2 ? '${levels[1].unitsPer}' : '';
        }
        final sale = d.pack.defaultSale.unitsPer;
        _lowAlert.text = p.lowStockThreshold == 0 ? '' : '${(p.lowStockThreshold / sale).ceil()}';
        _baseLocked = await repo.hasMovements(id);
      }
    }
    if (mounted) setState(() => _loading = false);
  }

  PackUnits _pack() => buildPackUnits(
        base: _base,
        unitsPerPack: _packName == 'none' ? 1 : (int.tryParse(_perPack.text) ?? 1),
        packName: _packName,
        packsPerBox: int.tryParse(_perBox.text) ?? 0,
      );

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    final pack = _pack();
    final alertUnits = int.tryParse(_lowAlert.text) ?? 0;
    setState(() => _saving = true);
    final id = await guard(
      context,
      () => ref.read(productRepositoryProvider).save(ProductForm(
            id: widget.productId,
            name: _name.text,
            strength: _strength.text,
            form: _form,
            composition: _composition.text,
            manufacturer: _manufacturer.text,
            hsn: _hsn.text,
            gstBp: _gstBp,
            barcode: _barcode.text,
            rack: _rack.text,
            lowStockThreshold: alertUnits * pack.defaultSale.unitsPer,
            pack: pack,
          )),
      success: 'Medicine saved',
    );
    if (!mounted) return;
    setState(() => _saving = false);
    if (id != null) {
      ref.invalidate(productIndexProvider);
      context.pop(id);
    }
  }

  Future<void> _scan() async {
    final code = await context.push<String>('/scan');
    if (code != null) setState(() => _barcode.text = code);
  }

  @override
  Widget build(BuildContext context) {
    final digits = [FilteringTextInputFormatter.digitsOnly];
    String? positive(String? v) {
      if (v == null || v.trim().isEmpty) return null;
      final n = int.tryParse(v);
      return n == null || n < 1 ? 'Enter a number' : null;
    }

    PackUnits? preview;
    try {
      preview = _pack();
    } catch (_) {}

    return Scaffold(
      appBar: AppBar(title: Text(widget.productId == null ? 'Add medicine' : 'Edit medicine')),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: FilledButton(onPressed: _loading || _saving ? null : _save, child: const Text('Save')),
        ),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : Form(
              key: _formKey,
              child: ListView(padding: const EdgeInsets.all(16), children: [
                TextFormField(
                  controller: _name,
                  textCapitalization: TextCapitalization.words,
                  decoration: const InputDecoration(labelText: 'Medicine name *'),
                  validator: (v) => (v == null || v.trim().isEmpty) ? 'Required' : null,
                ),
                const SizedBox(height: 12),
                Row(children: [
                  Expanded(
                    child: TextFormField(
                      controller: _strength,
                      decoration: const InputDecoration(labelText: 'Strength', hintText: '650 / 500mg'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      initialValue: _form,
                      decoration: const InputDecoration(labelText: 'Form'),
                      items: [for (final f in kProductForms) DropdownMenuItem(value: f, child: Text(f))],
                      onChanged: (f) => setState(() {
                        _form = f ?? _form;
                        if (!_baseLocked) _base = baseUnitForForm(_form);
                        if (_base != 'tablet' && _base != 'capsule') _packName = 'none';
                      }),
                    ),
                  ),
                ]),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _composition,
                  decoration: const InputDecoration(labelText: 'Salt / composition', hintText: 'Paracetamol 650mg'),
                ),
                const SizedBox(height: 12),
                TextFormField(controller: _manufacturer, decoration: const InputDecoration(labelText: 'Company')),
                const SizedBox(height: 20),
                Text('Pack', style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 8),
                Row(children: [
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      initialValue: _baseUnits.contains(_base) ? _base : null,
                      decoration: InputDecoration(
                        labelText: 'Counted in',
                        helperText: _baseLocked ? 'Locked: stock exists' : null,
                      ),
                      items: [
                        for (final u in {..._baseUnits, _base}) DropdownMenuItem(value: u, child: Text(u)),
                      ],
                      onChanged: _baseLocked ? null : (u) => setState(() => _base = u ?? _base),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      initialValue: {..._packNames, _packName}.contains(_packName) ? _packName : 'none',
                      decoration: const InputDecoration(labelText: 'Sold in'),
                      items: [
                        for (final n in {..._packNames, _packName})
                          DropdownMenuItem(value: n, child: Text(n == 'none' ? 'single ${_base}s' : n)),
                      ],
                      onChanged: (n) => setState(() => _packName = n ?? _packName),
                    ),
                  ),
                ]),
                const SizedBox(height: 12),
                Row(children: [
                  if (_packName != 'none') ...[
                    Expanded(
                      child: TextFormField(
                        controller: _perPack,
                        keyboardType: TextInputType.number,
                        inputFormatters: digits,
                        decoration: InputDecoration(labelText: '${pluralUnit(_base, 2)} per $_packName'),
                        validator: (v) {
                          final n = int.tryParse(v ?? '');
                          return n == null || n < 2 ? 'At least 2' : null;
                        },
                        onChanged: (_) => setState(() {}),
                      ),
                    ),
                    const SizedBox(width: 12),
                  ],
                  Expanded(
                    child: TextFormField(
                      controller: _perBox,
                      keyboardType: TextInputType.number,
                      inputFormatters: digits,
                      decoration: InputDecoration(
                          labelText: '${_packName == 'none' ? pluralUnit(_base, 2) : pluralUnit(_packName, 2)} per box'),
                      validator: positive,
                      onChanged: (_) => setState(() {}),
                    ),
                  ),
                ]),
                if (preview != null && preview.levels.length > 1)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      preview.levels.skip(1).map((l) => '1 ${l.name} = ${l.unitsPer} ${pluralUnit(_base, l.unitsPer)}').join(' · '),
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                const SizedBox(height: 20),
                Text('Shop details', style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 8),
                Row(children: [
                  Expanded(child: TextFormField(controller: _rack, decoration: const InputDecoration(labelText: 'Rack / shelf'))),
                  const SizedBox(width: 12),
                  Expanded(
                    child: TextFormField(
                      controller: _lowAlert,
                      keyboardType: TextInputType.number,
                      inputFormatters: digits,
                      decoration: InputDecoration(
                          labelText: 'Low stock alert',
                          suffixText: preview == null ? null : pluralUnit(preview.defaultSale.name, 2)),
                    ),
                  ),
                ]),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _barcode,
                  decoration: InputDecoration(
                    labelText: 'Barcode',
                    suffixIcon: IconButton(tooltip: 'Scan', icon: const Icon(Icons.qr_code_scanner), onPressed: _scan),
                  ),
                ),
                const SizedBox(height: 12),
                Row(children: [
                  Expanded(
                    child: DropdownButtonFormField<int>(
                      initialValue: _gstBp,
                      decoration: const InputDecoration(labelText: 'GST'),
                      items: [for (final g in _gstRates) DropdownMenuItem(value: g, child: Text('${g ~/ 100}%'))],
                      onChanged: (g) => setState(() => _gstBp = g ?? _gstBp),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(child: TextFormField(controller: _hsn, decoration: const InputDecoration(labelText: 'HSN'))),
                ]),
                const SizedBox(height: 24),
              ]),
            ),
    );
  }
}
