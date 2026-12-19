import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/providers.dart';
import '../../../core/ui/paged_list_view.dart';
import '../data/product_repository.dart';
import 'product_widgets.dart';

class ProductListScreen extends ConsumerStatefulWidget {
  const ProductListScreen({super.key, this.initialFilter = ProductFilter.all});
  final ProductFilter initialFilter;

  @override
  ConsumerState<ProductListScreen> createState() => _ProductListScreenState();
}

class _ProductListScreenState extends ConsumerState<ProductListScreen> {
  String _query = '';
  late ProductFilter _filter = widget.initialFilter;
  int _reload = 0;

  Future<void> _open(int id) async {
    await context.push('/stock/$id');
    if (mounted) setState(() => _reload++);
  }

  @override
  Widget build(BuildContext context) {
    final repo = ref.watch(productRepositoryProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('Stock')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () async {
          final id = await context.push<int>('/stock/new');
          if (id != null && mounted) await _open(id);
        },
        icon: const Icon(Icons.add),
        label: const Text('Add medicine'),
      ),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
          child: SearchField(onChanged: (q) => setState(() => _query = q.trim()), hint: 'Search name, salt or barcode'),
        ),
        if (_query.isEmpty)
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(children: [
              for (final f in ProductFilter.values)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(
                    label: Text(switch (f) {
                      ProductFilter.all => 'All',
                      ProductFilter.lowStock => 'Low stock',
                      ProductFilter.outOfStock => 'Out of stock',
                      ProductFilter.needsVerification => 'Verify batch',
                    }),
                    selected: _filter == f,
                    onSelected: (_) => setState(() => _filter = f),
                  ),
                ),
            ]),
          ),
        Expanded(
          child: _query.isNotEmpty
              ? ProductSearchResults(query: _query, onPick: (i) => _open(i.product.id))
              : PagedListView<ProductListItem>(
                  reloadKey: (_filter, _reload),
                  fetch: (offset, limit) => repo.page(offset: offset, limit: limit, filter: _filter),
                  itemBuilder: (ctx, item) => ProductTile(item: item, onTap: () => _open(item.product.id)),
                  empty: Text(_filter == ProductFilter.all ? 'No medicines yet.' : 'Nothing in this list.'),
                ),
        ),
      ]),
    );
  }
}
