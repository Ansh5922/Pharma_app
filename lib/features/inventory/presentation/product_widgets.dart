import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/providers.dart';
import '../../../core/dates.dart';
import '../../../core/ui/inputs.dart';
import '../data/product_repository.dart';

export '../../../core/ui/search_field.dart';

/// Search results with live stock, from the in-memory index.
final productSearchProvider =
    FutureProvider.autoDispose.family<List<ProductListItem>, String>((ref, query) async {
  final index = await ref.watch(productIndexProvider.future);
  final hits = index.search(query, limit: 30);
  return ref.read(productRepositoryProvider).byIds([for (final h in hits) h.id]);
});

class ProductSearchResults extends ConsumerWidget {
  const ProductSearchResults({super.key, required this.query, required this.onPick, this.trailing});

  final String query;
  final void Function(ProductListItem item) onPick;
  final Widget Function(ProductListItem item)? trailing;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final results = ref.watch(productSearchProvider(query));
    return results.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (e, _) => Center(child: Text('Search failed: $e')),
      data: (items) => items.isEmpty
          ? Padding(
              padding: const EdgeInsets.all(24),
              child: Text('No medicine matches "$query".', style: const TextStyle(fontSize: 16)),
            )
          : ListView.separated(
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              itemCount: items.length,
              separatorBuilder: (_, _) => const Divider(height: 1),
              itemBuilder: (ctx, i) => ProductTile(
                item: items[i],
                onTap: () => onPick(items[i]),
                trailing: trailing?.call(items[i]),
              ),
            ),
    );
  }
}

class ProductTile extends StatelessWidget {
  const ProductTile({super.key, required this.item, this.onTap, this.trailing});

  final ProductListItem item;
  final VoidCallback? onTap;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final p = item.product;
    final today = DateTime.now();
    final exp = item.nearestExpiry;
    final expDays = exp == null ? null : daysToExpiry(exp, today);
    final stockColor = item.stock <= 0 ? kDangerColor : (item.isLow ? kWarnColor : null);
    return ListTile(
      onTap: onTap,
      title: Text(item.displayName, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 17)),
      subtitle: Wrap(spacing: 6, runSpacing: 2, crossAxisAlignment: WrapCrossAlignment.center, children: [
        Text([p.form, if (p.rack.isNotEmpty) 'Rack ${p.rack}'].join(' · ')),
        if (exp != null)
          TagChip('Exp ${formatExpiry(exp)}',
              color: expDays! < 0 ? kDangerColor : (expDays <= 90 ? kWarnColor : Colors.blueGrey)),
        if (item.needsVerification) const TagChip('Verify batch', color: kWarnColor, icon: Icons.mic),
      ]),
      trailing: trailing ??
          Text(item.stock <= 0 ? 'Out of stock' : item.stockLabel,
              textAlign: TextAlign.right,
              style: TextStyle(fontWeight: FontWeight.w600, color: stockColor)),
    );
  }
}
