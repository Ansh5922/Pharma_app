import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/providers.dart';
import '../../../core/dates.dart';
import '../../../core/money.dart';
import '../../../core/ui/feedback.dart';
import '../../../core/ui/inputs.dart';
import '../data/product_repository.dart';
import '../domain/pack_units.dart';
import '../domain/stock_models.dart';
import 'batch_dialogs.dart';
import 'labels.dart';

final productDetailProvider = StreamProvider.autoDispose.family<ProductDetail?, int>(
  (ref, id) => ref.watch(productRepositoryProvider).watchDetail(id),
);

final recentMovementsProvider = FutureProvider.autoDispose.family<List<MovementView>, int>((ref, id) {
  ref.watch(productDetailProvider(id)); // refresh whenever stock changes
  return ref.watch(productRepositoryProvider).recentMovements(id);
});

class ProductDetailScreen extends ConsumerWidget {
  const ProductDetailScreen({super.key, required this.productId});
  final int productId;

  Future<void> _linkBarcode(BuildContext context, WidgetRef ref) async {
    final code = await context.push<String>('/scan');
    if (code == null || !context.mounted) return;
    await guard(context, () => ref.read(productRepositoryProvider).linkBarcode(productId, code),
        success: 'Barcode linked');
    ref.invalidate(productIndexProvider);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final detail = ref.watch(productDetailProvider(productId));
    return detail.when(
      loading: () => Scaffold(appBar: AppBar(), body: const Center(child: CircularProgressIndicator())),
      error: (e, _) => Scaffold(appBar: AppBar(), body: Center(child: Text('Could not load: $e'))),
      data: (d) {
        if (d == null) {
          return Scaffold(appBar: AppBar(), body: const Center(child: Text('Medicine not found')));
        }
        return Scaffold(
          appBar: AppBar(
            title: Text(d.displayName),
            actions: [
              IconButton(
                tooltip: 'Edit medicine',
                icon: const Icon(Icons.edit),
                onPressed: () async {
                  await context.push<int>('/stock/$productId/edit');
                  ref.invalidate(productDetailProvider(productId));
                },
              ),
              PopupMenuButton<String>(
                onSelected: (v) {
                  if (v == 'barcode') _linkBarcode(context, ref);
                  if (v == 'timeline') context.push('/stock/$productId/timeline');
                },
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'timeline', child: Text('Full history (timeline)')),
                  PopupMenuItem(value: 'barcode', child: Text('Scan & link barcode')),
                ],
              ),
            ],
          ),
          bottomNavigationBar: SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: FilledButton.icon(
                onPressed: () => context.push('/purchase/new?productId=$productId'),
                icon: const Icon(Icons.add_box),
                label: const Text('Add stock (purchase)'),
              ),
            ),
          ),
          body: ListView(padding: const EdgeInsets.only(bottom: 24), children: [
            _Header(d),
            if (d.batches.any((b) => b.batch.needsVerification))
              const _Banner(
                icon: Icons.mic,
                text: 'Some stock was added by voice. Tap "Verify" on the batch and enter its batch no. and expiry.',
              ),
            const _Section('Batches'),
            if (d.batches.isEmpty)
              const Padding(padding: EdgeInsets.all(16), child: Text('No stock yet. Use "Add stock".')),
            for (final b in d.batches) _BatchTile(b, d.pack),
            Row(children: [
              const Expanded(child: _Section('Recent activity')),
              TextButton(
                onPressed: () => context.push('/stock/$productId/timeline'),
                child: const Text('Full history'),
              ),
            ]),
            _Movements(productId: productId, pack: d.pack),
          ]),
        );
      },
    );
  }
}

class _Header extends StatelessWidget {
  const _Header(this.d);
  final ProductDetail d;

  @override
  Widget build(BuildContext context) {
    final p = d.product;
    final t = Theme.of(context).textTheme;
    final low = p.lowStockThreshold > 0 && d.stock <= p.lowStockThreshold;
    return Card(
      margin: const EdgeInsets.all(12),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(d.displayName, style: t.headlineSmall),
          Text([p.form, if (p.manufacturer.isNotEmpty) p.manufacturer].join(' · '), style: t.bodyMedium),
          if (p.composition.isNotEmpty) Text(p.composition, style: t.bodySmall),
          const SizedBox(height: 12),
          Text('In stock', style: t.labelLarge),
          Text(d.stock <= 0 ? 'Out of stock' : d.pack.format(d.stock),
              style: t.headlineMedium?.copyWith(
                  color: d.stock <= 0 ? kDangerColor : (low ? kWarnColor : null), fontWeight: FontWeight.bold)),
          if (d.pack.levels.length > 1)
            Text('Pack: ${d.pack.levels.skip(1).map((l) => '1 ${l.name} = ${l.unitsPer} ${pluralUnit(d.pack.base.name, l.unitsPer)}').join(', ')}',
                style: t.bodySmall),
          const SizedBox(height: 8),
          Wrap(spacing: 8, runSpacing: 4, children: [
            if (p.rack.isNotEmpty) TagChip('Rack ${p.rack}', icon: Icons.shelves),
            TagChip('GST ${p.gstBp ~/ 100}%'),
            if (p.lowStockThreshold > 0) TagChip('Alert below ${d.pack.format(p.lowStockThreshold)}', color: kWarnColor),
            if (p.barcode != null) TagChip(p.barcode!, icon: Icons.qr_code),
          ]),
        ]),
      ),
    );
  }
}

class _BatchTile extends ConsumerWidget {
  const _BatchTile(this.b, this.pack);
  final BatchStock b;
  final PackUnits pack;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final batch = b.batch;
    final days = batch.expiry == null ? null : daysToExpiry(batch.expiry!, DateTime.now());
    final unit = pack.levelName(batch.pricePackUnits);
    return ListTile(
      title: Wrap(spacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
        Text('Batch ${batch.batchNo}', style: const TextStyle(fontWeight: FontWeight.w600)),
        if (batch.needsVerification) const TagChip('Verify', color: kWarnColor, icon: Icons.mic),
        if (days != null && days < 0) const TagChip('Expired', color: kDangerColor),
        if (days != null && days >= 0 && days <= 90) TagChip('Expires in $days days', color: kWarnColor),
      ]),
      subtitle: Text('Exp ${formatExpiry(batch.expiry)} · MRP ${formatRupees(batch.mrpPaise)}/$unit'
          '${batch.purchaseRatePaise > 0 ? ' · Rate ${formatRupees(batch.purchaseRatePaise)}' : ''}'),
      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
        Text(pack.format(b.qty), style: const TextStyle(fontWeight: FontWeight.w600)),
        PopupMenuButton<String>(
          onSelected: (v) async {
            if (v == 'edit') {
              final ok = await showBatchEditDialog(context, ref, b, pack);
              if (ok && context.mounted) showMessage(context, 'Batch saved');
            } else if (v == 'adjust') {
              final ok = await showAdjustDialog(context, ref, b, pack);
              if (ok && context.mounted) showMessage(context, 'Stock adjusted');
            } else if (v == 'history') {
              await context.push('/batches/${batch.id}');
            } else if (v == 'recall') {
              await context.push('/batches/${batch.id}/recall');
            }
          },
          itemBuilder: (_) => [
            PopupMenuItem(value: 'edit', child: Text(batch.needsVerification ? 'Verify batch' : 'Edit batch')),
            const PopupMenuItem(value: 'adjust', child: Text('Adjust stock (damage, count...)')),
            const PopupMenuItem(value: 'history', child: Text('Batch history')),
            const PopupMenuItem(value: 'recall', child: Text('Recall: who bought it')),
          ],
        ),
      ]),
    );
  }
}

class _Movements extends ConsumerWidget {
  const _Movements({required this.productId, required this.pack});
  final int productId;
  final PackUnits pack;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final moves = ref.watch(recentMovementsProvider(productId));
    return moves.when(
      loading: () => const Padding(padding: EdgeInsets.all(16), child: LinearProgressIndicator()),
      error: (e, _) => Padding(padding: const EdgeInsets.all(16), child: Text('Could not load: $e')),
      data: (list) => list.isEmpty
          ? const Padding(padding: EdgeInsets.all(16), child: Text('No activity yet.'))
          : Column(children: [
              for (final v in list)
                ListTile(
                  dense: true,
                  leading: Icon(v.movement.type.icon),
                  title: Text('${v.movement.type.label}${v.movement.reason == null ? '' : ' · ${v.movement.reason}'}'),
                  subtitle: Text('Batch ${v.batchNo} · ${v.movement.source.label}'
                      '${v.userName.isEmpty ? '' : ' · ${v.userName}'} · ${formatDateTime(v.movement.createdAt)}'),
                  trailing: Text(
                    '${v.movement.qtyDelta > 0 ? '+' : '−'}${pack.format(v.movement.qtyDelta.abs())}',
                    style: TextStyle(
                        fontWeight: FontWeight.w600, color: v.movement.qtyDelta > 0 ? kOkColor : kDangerColor),
                  ),
                ),
            ]),
    );
  }
}

class _Section extends StatelessWidget {
  const _Section(this.title);
  final String title;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
        child: Text(title, style: Theme.of(context).textTheme.titleMedium),
      );
}

class _Banner extends StatelessWidget {
  const _Banner({required this.icon, required this.text});
  final IconData icon;
  final String text;
  @override
  Widget build(BuildContext context) => Container(
        margin: const EdgeInsets.symmetric(horizontal: 12),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(color: kWarnColor.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(8)),
        child: Row(children: [
          Icon(icon, color: kWarnColor),
          const SizedBox(width: 8),
          Expanded(child: Text(text)),
        ]),
      );
}
