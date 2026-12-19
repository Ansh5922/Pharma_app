import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../core/db/app_database.dart';
import '../core/money.dart';
import '../features/billing/data/billing_service.dart';
import '../features/inventory/presentation/product_widgets.dart';
import '../features/parties/presentation/party_dialogs.dart';
import 'providers.dart';

/// One search box across medicines, customers and bills.
class GlobalSearchScreen extends ConsumerStatefulWidget {
  const GlobalSearchScreen({super.key});

  @override
  ConsumerState<GlobalSearchScreen> createState() => _GlobalSearchScreenState();
}

class _GlobalSearchScreenState extends ConsumerState<GlobalSearchScreen> {
  String _q = '';
  Future<List<Customer>>? _customers;
  Future<List<SaleListItem>>? _bills;

  void _search(String q) => setState(() {
        _q = q.trim();
        if (_q.isEmpty) {
          _customers = null;
          _bills = null;
        } else {
          _customers = ref.read(partyRepositoryProvider).searchCustomers(_q, limit: 5);
          _bills = ref.read(billingServiceProvider).salesPage(limit: 5, query: _q);
        }
      });

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Search')),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.all(12),
          child: SearchField(autofocus: true, hint: 'Medicine, salt, customer, mobile or bill no', onChanged: _search),
        ),
        Expanded(
          child: _q.isEmpty
              ? const Center(child: Text('Type to search everything'))
              : ListView(keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag, children: [
                  const _Header('Medicines'),
                  ref.watch(productSearchProvider(_q)).when(
                        loading: () => const LinearProgressIndicator(),
                        error: (e, _) => Text('$e'),
                        data: (items) => items.isEmpty
                            ? const _None()
                            : Column(children: [
                                for (final i in items.take(8))
                                  ProductTile(item: i, onTap: () => context.push('/stock/${i.product.id}')),
                              ]),
                      ),
                  const _Header('Customers'),
                  FutureBuilder<List<Customer>>(
                    future: _customers,
                    builder: (ctx, snap) => !snap.hasData
                        ? const LinearProgressIndicator()
                        : snap.data!.isEmpty
                            ? const _None()
                            : Column(children: [
                                for (final c in snap.data!)
                                  ListTile(
                                    leading: const Icon(Icons.person),
                                    title: Text(c.name),
                                    subtitle: c.phone.isEmpty ? null : Text(c.phone),
                                    onTap: () => editCustomerDialog(context, ref, existing: c),
                                  ),
                              ]),
                  ),
                  const _Header('Bills'),
                  FutureBuilder<List<SaleListItem>>(
                    future: _bills,
                    builder: (ctx, snap) => !snap.hasData
                        ? const LinearProgressIndicator()
                        : snap.data!.isEmpty
                            ? const _None()
                            : Column(children: [
                                for (final b in snap.data!)
                                  ListTile(
                                    leading: const Icon(Icons.receipt_long),
                                    title: Text('${b.sale.invoiceNo} · ${b.customerName ?? 'Walk-in'}'),
                                    subtitle: b.sale.status == SaleStatus.cancelled ? const Text('Cancelled') : null,
                                    trailing: Text(formatRupees(b.sale.totalPaise)),
                                    onTap: () => context.push('/bills/${b.sale.id}'),
                                  ),
                              ]),
                  ),
                  const SizedBox(height: 24),
                ]),
        ),
      ]),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
        child: Text(text, style: Theme.of(context).textTheme.titleMedium),
      );
}

class _None extends StatelessWidget {
  const _None();
  @override
  Widget build(BuildContext context) =>
      const Padding(padding: EdgeInsets.fromLTRB(16, 4, 16, 4), child: Text('No match', style: TextStyle(color: Colors.grey)));
}
