import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/providers.dart';
import '../../../core/dates.dart';
import '../../../core/db/app_database.dart';
import '../../../core/money.dart';
import '../../../core/ui/inputs.dart';
import '../../../core/ui/paged_list_view.dart';
import '../../../core/ui/search_field.dart';
import '../data/billing_service.dart';
import '../domain/bill_calculator.dart';

class SalesListScreen extends ConsumerStatefulWidget {
  const SalesListScreen({super.key});

  @override
  ConsumerState<SalesListScreen> createState() => _SalesListScreenState();
}

class _SalesListScreenState extends ConsumerState<SalesListScreen> {
  String _query = '';
  int _reload = 0;

  @override
  Widget build(BuildContext context) {
    final billing = ref.watch(billingServiceProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('Bills')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => context.push('/bill'),
        icon: const Icon(Icons.add),
        label: const Text('New bill'),
      ),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.all(12),
          child: SearchField(hint: 'Bill no, customer or mobile', onChanged: (q) => setState(() => _query = q.trim())),
        ),
        Expanded(
          child: PagedListView<SaleListItem>(
            reloadKey: (_query, _reload),
            fetch: (offset, limit) => billing.salesPage(offset: offset, limit: limit, query: _query),
            empty: Text(_query.isEmpty ? 'No bills yet.' : 'No bill matches "$_query".'),
            itemBuilder: (ctx, item) {
              final s = item.sale;
              final cancelled = s.status == SaleStatus.cancelled;
              return ListTile(
                onTap: () async {
                  await context.push('/bills/${s.id}');
                  if (mounted) setState(() => _reload++);
                },
                title: Text('${s.invoiceNo} · ${item.customerName ?? 'Walk-in'}',
                    style: const TextStyle(fontWeight: FontWeight.w600)),
                subtitle: Wrap(spacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
                  Text('${formatDateTime(s.createdAt)} · ${item.lineCount} items · ${s.paymentMode.label}'),
                  if (cancelled) const TagChip('Cancelled', color: kDangerColor),
                  if (!s.isGst) const TagChip('Non-GST'),
                ]),
                trailing: Text(
                  formatRupees(s.totalPaise),
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                    decoration: cancelled ? TextDecoration.lineThrough : null,
                  ),
                ),
              );
            },
          ),
        ),
      ]),
    );
  }
}
