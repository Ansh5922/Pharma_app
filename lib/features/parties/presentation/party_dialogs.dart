import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/providers.dart';
import '../../../core/db/app_database.dart';
import '../../../core/log/app_log.dart';
import '../../inventory/domain/stock_models.dart';
import '../../../core/ui/search_field.dart';

final _gstinPattern = RegExp(r'^\d{2}[A-Z]{5}\d{4}[A-Z][1-9A-Z]Z[0-9A-Z]$');

String? _phoneProblem(String phone) {
  final digits = phone.replaceAll(RegExp(r'\D'), '');
  if (digits.isEmpty) return null;
  return digits.length < 10 ? 'Enter a 10-digit mobile number' : null;
}

/// Bottom sheet to choose (or create) a customer.
Future<Customer?> pickCustomer(BuildContext context) => showModalBottomSheet<Customer>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (_) => const _CustomerPickerSheet(),
    );

class _CustomerPickerSheet extends ConsumerStatefulWidget {
  const _CustomerPickerSheet();

  @override
  ConsumerState<_CustomerPickerSheet> createState() => _CustomerPickerSheetState();
}

class _CustomerPickerSheetState extends ConsumerState<_CustomerPickerSheet> {
  String _query = '';
  late Future<List<Customer>> _results = _recent();

  Future<List<Customer>> _recent() async =>
      [for (final c in await ref.read(partyRepositoryProvider).customersPage(limit: 30)) c.customer];

  void _search(String q) => setState(() {
        _query = q.trim();
        _results = _query.isEmpty ? _recent() : ref.read(partyRepositoryProvider).searchCustomers(_query, limit: 20);
      });

  Future<void> _create() async {
    final isPhone = RegExp(r'^[\d\s+]+$').hasMatch(_query);
    final c = await editCustomerDialog(context, ref,
        initialName: isPhone ? '' : _query, initialPhone: isPhone ? _query : '');
    if (c != null && mounted) Navigator.pop(context, c);
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SizedBox(
        height: MediaQuery.sizeOf(context).height * 0.75,
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(children: [
              Expanded(child: Text('Choose customer', style: Theme.of(context).textTheme.titleLarge)),
              FilledButton.tonalIcon(onPressed: _create, icon: const Icon(Icons.person_add), label: const Text('New')),
            ]),
          ),
          Padding(
            padding: const EdgeInsets.all(12),
            child: SearchField(autofocus: true, hint: 'Name or mobile number', onChanged: _search),
          ),
          Expanded(
            child: FutureBuilder<List<Customer>>(
              future: _results,
              builder: (ctx, snap) {
                if (snap.hasError) return const Center(child: Text('Could not load customers'));
                if (!snap.hasData) return const Center(child: CircularProgressIndicator());
                final list = snap.data!;
                if (list.isEmpty) {
                  return Center(
                    child: TextButton.icon(
                      onPressed: _create,
                      icon: const Icon(Icons.person_add),
                      label: Text(_query.isEmpty ? 'Add the first customer' : 'Add "$_query" as a new customer'),
                    ),
                  );
                }
                return ListView.separated(
                  itemCount: list.length,
                  separatorBuilder: (_, _) => const Divider(height: 1),
                  itemBuilder: (ctx, i) => ListTile(
                    leading: const Icon(Icons.person),
                    title: Text(list[i].name, style: const TextStyle(fontSize: 17)),
                    subtitle: list[i].phone.isEmpty ? null : Text(list[i].phone),
                    onTap: () => Navigator.pop(context, list[i]),
                  ),
                );
              },
            ),
          ),
        ]),
      ),
    );
  }
}

Future<Customer?> editCustomerDialog(BuildContext context, WidgetRef ref,
    {Customer? existing, String initialName = '', String initialPhone = ''}) {
  final name = TextEditingController(text: existing?.name ?? initialName);
  final phone = TextEditingController(text: existing?.phone ?? initialPhone);
  final address = TextEditingController(text: existing?.address ?? '');
  String? error;
  var saving = false;
  return showDialog<Customer>(
    context: context,
    builder: (ctx) => StatefulBuilder(builder: (ctx, setState) {
      Future<void> save() async {
        final p = _phoneProblem(phone.text);
        if (p != null) return setState(() => error = p);
        setState(() => saving = true);
        try {
          final c = await ref.read(partyRepositoryProvider).saveCustomer(
                id: existing?.id,
                name: name.text,
                phone: phone.text,
                address: address.text,
              );
          if (ctx.mounted) Navigator.pop(ctx, c);
        } on StockException catch (e) {
          setState(() {
            saving = false;
            error = e.message;
          });
        } catch (e, st) {
          AppLog.error('Save customer failed', e, st);
          setState(() {
            saving = false;
            error = 'Could not save. Please try again.';
          });
        }
      }

      return AlertDialog(
        title: Text(existing == null ? 'New customer' : 'Edit customer'),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(
              controller: name,
              autofocus: initialName.isEmpty && existing == null && initialPhone.isEmpty,
              textCapitalization: TextCapitalization.words,
              decoration: const InputDecoration(labelText: 'Name *'),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: phone,
              keyboardType: TextInputType.phone,
              decoration: const InputDecoration(labelText: 'Mobile number'),
            ),
            const SizedBox(height: 12),
            TextField(controller: address, decoration: const InputDecoration(labelText: 'Address')),
            if (error != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(error!, style: TextStyle(color: Theme.of(ctx).colorScheme.error)),
              ),
          ]),
        ),
        actions: [
          TextButton(onPressed: saving ? null : () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: saving ? null : save, child: const Text('Save')),
        ],
      );
    }),
  );
}

Future<Supplier?> editSupplierDialog(BuildContext context, WidgetRef ref, {Supplier? existing}) {
  final name = TextEditingController(text: existing?.name ?? '');
  final phone = TextEditingController(text: existing?.phone ?? '');
  final gstin = TextEditingController(text: existing?.gstin ?? '');
  final address = TextEditingController(text: existing?.address ?? '');
  String? error;
  var saving = false;
  return showDialog<Supplier>(
    context: context,
    builder: (ctx) => StatefulBuilder(builder: (ctx, setState) {
      Future<void> save() async {
        final p = _phoneProblem(phone.text);
        if (p != null) return setState(() => error = p);
        final g = gstin.text.trim().toUpperCase();
        if (g.isNotEmpty && !_gstinPattern.hasMatch(g)) {
          return setState(() => error = 'GSTIN looks wrong. It has 15 characters, like 08ABCDE1234F1Z5');
        }
        setState(() => saving = true);
        try {
          final s = await ref.read(partyRepositoryProvider).saveSupplier(
                id: existing?.id,
                name: name.text,
                phone: phone.text,
                gstin: g,
                address: address.text,
              );
          if (ctx.mounted) Navigator.pop(ctx, s);
        } on StockException catch (e) {
          setState(() {
            saving = false;
            error = e.message;
          });
        } catch (e, st) {
          AppLog.error('Save supplier failed', e, st);
          setState(() {
            saving = false;
            error = 'Could not save. Please try again.';
          });
        }
      }

      return AlertDialog(
        title: Text(existing == null ? 'New supplier' : 'Edit supplier'),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(
              controller: name,
              autofocus: existing == null,
              textCapitalization: TextCapitalization.words,
              decoration: const InputDecoration(labelText: 'Supplier / distributor name *'),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: phone,
              keyboardType: TextInputType.phone,
              decoration: const InputDecoration(labelText: 'Phone'),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: gstin,
              textCapitalization: TextCapitalization.characters,
              decoration: const InputDecoration(labelText: 'GSTIN'),
            ),
            const SizedBox(height: 12),
            TextField(controller: address, decoration: const InputDecoration(labelText: 'Address')),
            if (error != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(error!, style: TextStyle(color: Theme.of(ctx).colorScheme.error)),
              ),
          ]),
        ),
        actions: [
          TextButton(onPressed: saving ? null : () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: saving ? null : save, child: const Text('Save')),
        ],
      );
    }),
  );
}
