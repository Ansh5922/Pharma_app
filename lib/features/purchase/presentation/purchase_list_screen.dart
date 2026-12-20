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
import '../../../core/ui/paged_list_view.dart';
import '../../inventory/domain/pack_units.dart';
import '../../vision/presentation/photo_capture.dart';
import '../data/purchase_repository.dart';

class PurchaseListScreen extends ConsumerStatefulWidget {
  const PurchaseListScreen({super.key});

  @override
  ConsumerState<PurchaseListScreen> createState() => _PurchaseListScreenState();
}

class _PurchaseListScreenState extends ConsumerState<PurchaseListScreen> {
  int _reload = 0;

  Future<void> _go(String route) async {
    await context.push(route);
    if (mounted) setState(() => _reload++);
  }

  @override
  Widget build(BuildContext context) {
    final repo = ref.watch(purchaseRepositoryProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('Purchases')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _go('/purchase/new'),
        icon: const Icon(Icons.add),
        label: const Text('Add purchase'),
      ),
      body: PagedListView<PurchaseListItem>(
        reloadKey: _reload,
        fetch: (offset, limit) => repo.page(offset: offset, limit: limit),
        empty: const Text('No purchases yet.'),
        itemBuilder: (ctx, item) {
          final p = item.purchase;
          final cancelled = p.status == PurchaseStatus.cancelled;
          return ListTile(
            onTap: () => _go('/purchases/${p.id}'),
            title: Text(item.supplierName ?? 'No supplier (opening stock)',
                style: const TextStyle(fontWeight: FontWeight.w600)),
            subtitle: Wrap(spacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
              Text([
                if (p.invoiceNo.isNotEmpty) 'Inv ${p.invoiceNo}',
                formatDate(p.invoiceDate ?? p.createdAt),
                '${item.itemCount} items',
              ].join(' · ')),
              if (cancelled) const TagChip('Cancelled', color: kDangerColor),
              if (p.photoPath != null) const TagChip('Photo', icon: Icons.photo_camera),
            ]),
            trailing: Text(formatRupees(p.totalPaise),
                style: TextStyle(
                    fontWeight: FontWeight.w600, decoration: cancelled ? TextDecoration.lineThrough : null)),
          );
        },
      ),
    );
  }
}

final purchaseDetailProvider = FutureProvider.autoDispose.family<PurchaseDetail?, int>(
  (ref, id) => ref.watch(purchaseRepositoryProvider).detail(id),
);

String _qtyLabel(int qtyBase, String unitName, int unitsPer) {
  if (unitName.isNotEmpty && unitsPer > 0 && qtyBase % unitsPer == 0) {
    final n = qtyBase ~/ unitsPer;
    return '$n ${pluralUnit(unitName, n)}';
  }
  return '$qtyBase units';
}

class PurchaseDetailScreen extends ConsumerWidget {
  const PurchaseDetailScreen({super.key, required this.purchaseId});
  final int purchaseId;

  Future<void> _cancel(BuildContext context, WidgetRef ref, PurchaseDetail d) async {
    final ok = await confirm(context, 'Cancel this purchase?',
        'Its stock will be removed again. This is only possible if none of it was sold.',
        ok: 'Cancel purchase', cancel: 'Keep', destructive: true);
    if (!ok || !context.mounted) return;
    await guard(
      context,
      () => ref.read(inventoryServiceProvider).undo(opId: const Uuid().v4(), targetOpId: d.purchase.uuid),
      success: 'Purchase cancelled',
    );
    ref.invalidate(purchaseDetailProvider(purchaseId));
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final detail = ref.watch(purchaseDetailProvider(purchaseId));
    return detail.when(
      loading: () => Scaffold(appBar: AppBar(), body: const Center(child: CircularProgressIndicator())),
      error: (e, _) => Scaffold(appBar: AppBar(), body: Center(child: Text('Could not load: $e'))),
      data: (d) {
        if (d == null) return Scaffold(appBar: AppBar(), body: const Center(child: Text('Purchase not found')));
        final p = d.purchase;
        final cancelled = p.status == PurchaseStatus.cancelled;
        return Scaffold(
          appBar: AppBar(
            title: Text(p.invoiceNo.isEmpty ? 'Purchase' : 'Inv ${p.invoiceNo}'),
            actions: [
              if (!cancelled)
                PopupMenuButton<String>(
                  onSelected: (_) => _cancel(context, ref, d),
                  itemBuilder: (_) => const [PopupMenuItem(value: 'cancel', child: Text('Cancel purchase'))],
                ),
            ],
          ),
          body: ListView(children: [
            ListTile(
              title: Text(d.supplier?.name ?? 'No supplier (opening stock)', style: const TextStyle(fontSize: 18)),
              subtitle: Text('${formatDate(p.invoiceDate ?? p.createdAt)} · Total ${formatRupees(p.totalPaise)}'
                  '${cancelled ? ' · CANCELLED' : ''}'),
            ),
            if (p.photoPath != null) PhotoEvidenceTile(path: p.photoPath!, label: 'Invoice photo'),
            const Divider(),
            for (final it in d.items)
              ListTile(
                onTap: () => context.push('/stock/${it.product.id}'),
                title: Text(it.productName, style: const TextStyle(fontWeight: FontWeight.w600)),
                subtitle: Text(
                  '${_qtyLabel(it.item.qtyBase, it.item.unitName, it.item.pricePackUnits)}'
                  '${it.item.freeBase > 0 ? ' + ${_qtyLabel(it.item.freeBase, it.item.unitName, it.item.pricePackUnits)} free' : ''}'
                  ' · Batch ${it.batch.batchNo} · Exp ${formatExpiry(it.batch.expiry)}\n'
                  'Rate ${formatRupees(it.item.ratePaise)} · MRP ${formatRupees(it.item.mrpPaise)}'
                  '${it.item.unitName.isEmpty ? '' : ' per ${it.item.unitName}'}',
                ),
                isThreeLine: true,
                trailing: Text(formatRupees(it.item.amountPaise), style: const TextStyle(fontWeight: FontWeight.w600)),
              ),
          ]),
        );
      },
    );
  }
}
