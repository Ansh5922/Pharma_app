import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import '../../../app/providers.dart';
import '../../../core/dates.dart';
import '../../../core/db/app_database.dart';
import '../../../core/log/app_log.dart';
import '../../../core/ui/feedback.dart';
import '../../../core/ui/inputs.dart';
import '../../inventory/data/product_repository.dart';
import '../../inventory/domain/pack_units.dart';
import '../../inventory/domain/stock_models.dart';
import '../../inventory/presentation/labels.dart';
import '../../inventory/presentation/product_widgets.dart';

final recentQuickSalesProvider = FutureProvider.autoDispose<List<(OpSummary, PackUnits)>>((ref) async {
  final ops = await ref.watch(inventoryServiceProvider).recentOps(MovementType.quickSale, limit: 30);
  final packs = await ref.watch(productRepositoryProvider).packUnitsFor(ops.map((o) => o.productId));
  return [for (final o in ops) (o, packs[o.productId]!)];
});

/// Sale without a bill: pick, choose quantity, sell. Stock only.
class QuickSaleScreen extends ConsumerStatefulWidget {
  const QuickSaleScreen({super.key});

  @override
  ConsumerState<QuickSaleScreen> createState() => _QuickSaleScreenState();
}

class _QuickSaleScreenState extends ConsumerState<QuickSaleScreen> {
  final _search = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _open(int productId, {StockSource source = StockSource.manual}) async {
    _search.clear();
    setState(() => _query = '');
    final sold = await showModalBottomSheet<_Sold>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => QuickSellSheet(productId: productId, source: source),
    );
    if (sold == null || !mounted) return;
    ref.invalidate(recentQuickSalesProvider);
    showMessage(context, sold.message,
        actionLabel: 'UNDO', duration: const Duration(seconds: 6), onAction: () => _undo(sold.opId));
  }

  Future<void> _undo(String opId) async {
    await guard(context, () => ref.read(inventoryServiceProvider).undo(opId: const Uuid().v4(), targetOpId: opId),
        success: 'Undone. Stock restored.');
    ref.invalidate(recentQuickSalesProvider);
  }

  Future<void> _scan() async {
    final code = await context.push<String>('/scan');
    if (code == null || !mounted) return;
    final p = await ref.read(productRepositoryProvider).byBarcode(code);
    if (!mounted) return;
    if (p == null) {
      showMessage(context, 'No medicine has barcode $code. Search by name, or link the barcode from the Stock screen.');
      return;
    }
    await _open(p.id, source: StockSource.barcode);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Quick sale (no bill)')),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.all(12),
          child: SearchField(
            controller: _search,
            autofocus: true,
            hint: 'Which medicine was sold?',
            onChanged: (q) => setState(() => _query = q.trim()),
            trailing: IconButton(tooltip: 'Scan barcode', icon: const Icon(Icons.qr_code_scanner), onPressed: _scan),
          ),
        ),
        Expanded(
          child: _query.isNotEmpty
              ? ProductSearchResults(query: _query, onPick: (i) => _open(i.product.id))
              : _RecentQuickSales(onUndo: _undo),
        ),
      ]),
    );
  }
}

class _RecentQuickSales extends ConsumerWidget {
  const _RecentQuickSales({required this.onUndo});
  final ValueChanged<String> onUndo;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final recent = ref.watch(recentQuickSalesProvider);
    return recent.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (e, _) => Center(child: Text('Could not load: $e')),
      data: (list) => list.isEmpty
          ? const Padding(
              padding: EdgeInsets.all(24),
              child: Text('Sales made without a bill appear here. Search a medicine to sell.',
                  style: TextStyle(fontSize: 16)),
            )
          : ListView(children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
                child: Text('Recent quick sales', style: Theme.of(context).textTheme.titleMedium),
              ),
              for (final (o, pack) in list)
                ListTile(
                  leading: Icon(o.undone ? Icons.undo : Icons.flash_on, color: o.undone ? Colors.grey : null),
                  title: Text('${pack.format(-o.qtyDelta)} · ${o.productName}',
                      style: TextStyle(decoration: o.undone ? TextDecoration.lineThrough : null)),
                  subtitle: Text('${formatDateTime(o.createdAt)} · ${o.source.label}'),
                  trailing: o.undone
                      ? const TagChip('Undone')
                      : TextButton(onPressed: () => onUndo(o.opId), child: const Text('Undo')),
                ),
            ]),
    );
  }
}

class _Sold {
  const _Sold(this.opId, this.message);
  final String opId;
  final String message;
}

/// Bottom sheet: choose unit + quantity and sell. Idempotent: the operation id
/// is fixed when the sheet opens, so a double tap cannot sell twice.
class QuickSellSheet extends ConsumerStatefulWidget {
  const QuickSellSheet({super.key, required this.productId, this.source = StockSource.manual});
  final int productId;
  final StockSource source;

  @override
  ConsumerState<QuickSellSheet> createState() => _QuickSellSheetState();
}

class _QuickSellSheetState extends ConsumerState<QuickSellSheet> {
  final _opId = const Uuid().v4();
  ProductDetail? _d;
  PackLevel? _level;
  int _qty = 1;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final d = await ref.read(productRepositoryProvider).detail(widget.productId);
    if (!mounted) return;
    setState(() {
      _d = d;
      _level = d?.pack.defaultSale;
    });
  }

  int get _sellable {
    final today = DateTime.now();
    return _d!.batches.where((b) => !b.isExpiredOn(today) && b.qty > 0).fold(0, (s, b) => s + b.qty);
  }

  Future<void> _sell() async {
    final d = _d!, level = _level!;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final r = await ref.read(inventoryServiceProvider).sell(
            opId: _opId,
            productId: d.product.id,
            qtyBase: _qty * level.unitsPer,
            source: widget.source,
            type: MovementType.quickSale,
            unitLabel: pluralUnit(d.pack.base.name, 2),
            packSize: level.unitsPer,
          );
      final left = r.newStockByProduct[d.product.id] ?? 0;
      if (mounted) {
        Navigator.pop(
          context,
          _Sold(r.opId,
              'Sold $_qty ${pluralUnit(level.name, _qty)} ${d.displayName}. Left: ${d.pack.format(left)}'),
        );
      }
    } on StockException catch (e) {
      setState(() {
        _busy = false;
        _error = e.message;
      });
    } catch (e, st) {
      AppLog.error('Quick sale failed', e, st);
      setState(() {
        _busy = false;
        _error = 'Could not save. Please try again.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final d = _d;
    return Padding(
      padding: EdgeInsets.fromLTRB(20, 0, 20, 20 + MediaQuery.viewInsetsOf(context).bottom),
      child: d == null
          ? const SizedBox(height: 160, child: Center(child: CircularProgressIndicator()))
          : Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(d.displayName, style: Theme.of(context).textTheme.headlineSmall),
              Text('${d.product.form} · In stock: ${d.pack.format(_sellable)}',
                  style: TextStyle(fontSize: 16, color: _sellable <= 0 ? kDangerColor : null)),
              const SizedBox(height: 16),
              Wrap(spacing: 8, children: [
                for (final l in d.pack.levels)
                  ChoiceChip(
                    label: Text(pluralUnit(l.name, 2), style: const TextStyle(fontSize: 16)),
                    selected: _level?.name == l.name,
                    onSelected: (_) => setState(() => _level = l),
                  ),
              ]),
              const SizedBox(height: 12),
              QtyStepper(value: _qty, onChanged: (v) => setState(() => _qty = v)),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(_error!, style: const TextStyle(color: kDangerColor, fontSize: 16)),
                ),
              const SizedBox(height: 16),
              SizedBox(
                width: double.infinity,
                height: 56,
                child: FilledButton.icon(
                  onPressed: _busy || _level == null ? null : _sell,
                  icon: const Icon(Icons.check),
                  label: Text('Sell $_qty ${pluralUnit(_level?.name ?? '', _qty)}', style: const TextStyle(fontSize: 20)),
                ),
              ),
            ]),
    );
  }
}
