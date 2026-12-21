import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/providers.dart';
import '../../../core/db/app_database.dart';
import '../../../core/money.dart';
import '../../../core/ui/inputs.dart';
import '../../../core/ui/paged_list_view.dart';
import '../../../core/ui/search_field.dart';
import '../../khata/presentation/khata_screens.dart';
import '../data/party_repository.dart';
import 'party_dialogs.dart';

class CustomersScreen extends ConsumerStatefulWidget {
  const CustomersScreen({super.key});

  @override
  ConsumerState<CustomersScreen> createState() => _CustomersScreenState();
}

class _CustomersScreenState extends ConsumerState<CustomersScreen> {
  String _query = '';
  int _reload = 0;

  Future<void> _edit([Customer? c]) async {
    final saved = await editCustomerDialog(context, ref, existing: c);
    if (saved != null && mounted) setState(() => _reload++);
  }

  @override
  Widget build(BuildContext context) {
    final repo = ref.watch(partyRepositoryProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('Customers')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _edit,
        icon: const Icon(Icons.person_add),
        label: const Text('Add customer'),
      ),
      body: Column(children: [
        Consumer(builder: (context, ref, _) {
          final s = ref.watch(khataSummaryProvider).value;
          if (s == null || s.customers == 0) return const SizedBox.shrink();
          return ListTile(
            tileColor: const Color(0xFFFDECEA),
            leading: const Icon(Icons.menu_book, color: kDangerColor),
            title: Text('Total udhar ${formatRupees(s.totalDuePaise)}',
                style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
            subtitle: Text('${s.customers} ${s.customers == 1 ? 'customer owes' : 'customers owe'} money'),
          );
        }),
        Padding(
          padding: const EdgeInsets.all(12),
          child: SearchField(hint: 'Name or mobile', onChanged: (q) => setState(() => _query = q.trim())),
        ),
        Expanded(
          child: PagedListView<CustomerWithDue>(
            reloadKey: (_query, _reload),
            fetch: (offset, limit) => repo.customersPage(offset: offset, limit: limit, query: _query),
            empty: Text(_query.isEmpty ? 'No customers yet.' : 'No customer matches "$_query".'),
            itemBuilder: (ctx, c) => ListTile(
              onTap: () async {
                await context.push('/customers/${c.customer.id}');
                if (!mounted) return;
                ref.invalidate(khataSummaryProvider);
                setState(() => _reload++);
              },
              leading: const Icon(Icons.person),
              title: Text(c.customer.name, style: const TextStyle(fontWeight: FontWeight.w600)),
              subtitle: c.customer.phone.isEmpty ? null : Text(c.customer.phone),
              trailing: c.duePaise > 0
                  ? Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.end, children: [
                      const Text('Udhar', style: TextStyle(fontSize: 12)),
                      Text(formatRupees(c.duePaise),
                          style: const TextStyle(color: kDangerColor, fontWeight: FontWeight.w600)),
                    ])
                  : null,
            ),
          ),
        ),
      ]),
    );
  }
}

final suppliersProvider = FutureProvider.autoDispose.family<List<Supplier>, String>(
  (ref, query) => ref.watch(partyRepositoryProvider).suppliers(query: query),
);

class SuppliersScreen extends ConsumerStatefulWidget {
  const SuppliersScreen({super.key});

  @override
  ConsumerState<SuppliersScreen> createState() => _SuppliersScreenState();
}

class _SuppliersScreenState extends ConsumerState<SuppliersScreen> {
  String _query = '';

  Future<void> _edit([Supplier? s]) async {
    final saved = await editSupplierDialog(context, ref, existing: s);
    if (saved != null) ref.invalidate(suppliersProvider);
  }

  @override
  Widget build(BuildContext context) {
    final list = ref.watch(suppliersProvider(_query));
    return Scaffold(
      appBar: AppBar(title: const Text('Suppliers')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _edit,
        icon: const Icon(Icons.add_business),
        label: const Text('Add supplier'),
      ),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.all(12),
          child: SearchField(hint: 'Supplier name', onChanged: (q) => setState(() => _query = q.trim())),
        ),
        Expanded(
          child: list.when(
            loading: () => const Center(child: CircularProgressIndicator()),
            error: (e, _) => Center(child: Text('Could not load: $e')),
            data: (items) => items.isEmpty
                ? const Center(child: Text('No suppliers yet.'))
                : ListView.separated(
                    itemCount: items.length,
                    separatorBuilder: (_, _) => const Divider(height: 1),
                    itemBuilder: (ctx, i) {
                      final s = items[i];
                      return ListTile(
                        onTap: () => _edit(s),
                        leading: const Icon(Icons.local_shipping),
                        title: Text(s.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                        subtitle: Text([s.phone, if (s.gstin.isNotEmpty) 'GSTIN ${s.gstin}'].where((x) => x.isNotEmpty).join(' · ')),
                      );
                    },
                  ),
          ),
        ),
      ]),
    );
  }
}
