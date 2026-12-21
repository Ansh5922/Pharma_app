import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/providers.dart';
import '../../../core/dates.dart';
import '../../../core/db/app_database.dart';
import '../../../core/money.dart';
import '../../../core/ui/inputs.dart';
import '../../billing/domain/bill_calculator.dart';
import '../data/reports_repository.dart';

final reportsRepositoryProvider = Provider<ReportsRepository>(
  (ref) => ReportsRepository(ref.watch(databaseProvider), ref.watch(productRepositoryProvider)),
);

final _periodReportProvider =
    FutureProvider.autoDispose.family<(SalesSummary, List<TopItem>, DateTime, DateTime), ReportPeriod>((ref, p) async {
  final repo = ref.watch(reportsRepositoryProvider);
  final (from, to) = repo.range(p);
  return (await repo.summary(from, to), await repo.topItems(from, to), from, to);
});

final _stockValueProvider = FutureProvider.autoDispose<StockValue>((ref) => ref.watch(reportsRepositoryProvider).stockValue());

class ReportsScreen extends ConsumerStatefulWidget {
  const ReportsScreen({super.key});

  @override
  ConsumerState<ReportsScreen> createState() => _ReportsScreenState();
}

class _ReportsScreenState extends ConsumerState<ReportsScreen> {
  ReportPeriod _period = ReportPeriod.today;

  @override
  Widget build(BuildContext context) {
    final report = ref.watch(_periodReportProvider(_period));
    final stock = ref.watch(_stockValueProvider);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Reports'),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            icon: const Icon(Icons.refresh),
            onPressed: () {
              ref.invalidate(_periodReportProvider);
              ref.invalidate(_stockValueProvider);
            },
          ),
        ],
      ),
      body: ListView(padding: const EdgeInsets.all(12), children: [
        SegmentedButton<ReportPeriod>(
          segments: [for (final p in ReportPeriod.values) ButtonSegment(value: p, label: Text(p.label))],
          selected: {_period},
          showSelectedIcon: false,
          onSelectionChanged: (s) => setState(() => _period = s.first),
        ),
        const SizedBox(height: 12),
        ...report.when(
          loading: () => [const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator()))],
          error: (e, _) => [Text('Could not make the report: $e')],
          data: (r) => _periodSection(context, r.$1, r.$2, r.$3, r.$4),
        ),
        const SizedBox(height: 8),
        const _Heading('Stock value (today)'),
        ...stock.when(
          loading: () => [const LinearProgressIndicator()],
          error: (e, _) => [Text('Could not compute stock value: $e')],
          data: (v) => [
            Card(
              child: Column(children: [
                _Row('At purchase rate', formatRupees(v.costPaise), big: true),
                _Row('At MRP', formatRupees(v.mrpPaise)),
                _Row('Medicines / batches in stock', '${v.products} / ${v.batches}'),
                if (v.expiredMrpPaise > 0)
                  _Row('Expired stock (MRP)', formatRupees(v.expiredMrpPaise), color: kDangerColor),
                if (v.batchesWithoutCost > 0)
                  _Note('${v.batchesWithoutCost} batches have no purchase rate, so the purchase value is lower than real.'),
              ]),
            ),
          ],
        ),
      ]),
    );
  }

  List<Widget> _periodSection(BuildContext context, SalesSummary s, List<TopItem> top, DateTime from, DateTime to) {
    final last = to.subtract(const Duration(days: 1));
    return [
      Text(from == last ? formatDate(from) : '${formatDate(from)} – ${formatDate(last)}',
          style: Theme.of(context).textTheme.bodyMedium),
      Card(
        child: Column(children: [
          _Row('Sales', formatRupees(s.totalPaise), big: true),
          _Row('Bills', '${s.bills}'),
          for (final m in PaymentMode.values)
            if ((s.byMode[m] ?? 0) > 0) _Row('  ${m.label}', formatRupees(s.byMode[m]!)),
          if (s.discountPaise > 0) _Row('Discount given', formatRupees(s.discountPaise)),
          if (s.taxPaise > 0) _Row('GST collected', formatRupees(s.taxPaise)),
          if (s.cancelled > 0) _Row('Cancelled bills', '${s.cancelled}'),
          if (s.quickSales > 0) _Row('Quick sales (no bill)', '${s.quickSales}'),
        ]),
      ),
      Card(
        child: Column(children: [
          _Row('Profit', formatRupees(s.profitPaise), big: true, color: s.profitPaise < 0 ? kDangerColor : kOkColor),
          if (s.profitBasePaise > 0) _Row('Margin', formatPercentBp(s.marginBp)),
          if (s.itemsWithoutCost > 0)
            _Note('${s.itemsWithoutCost} sold items have no purchase rate and are left out of profit.'),
        ]),
      ),
      const _Heading('Top medicines'),
      if (top.isEmpty)
        const Padding(padding: EdgeInsets.all(12), child: Text('No sales in this period.'))
      else
        Card(
          child: Column(children: [
            for (final (i, t) in top.indexed)
              ListTile(
                dense: true,
                leading: CircleAvatar(radius: 14, child: Text('${i + 1}')),
                title: Text(t.name, style: const TextStyle(fontSize: 16)),
                subtitle: Text(t.qtyLabel + (t.profitPaise == null ? '' : ' · profit ${formatRupees(t.profitPaise!)}')),
                trailing: Text(formatRupees(t.amountPaise), style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                onTap: () => context.push('/stock/${t.productId}'),
              ),
          ]),
        ),
    ];
  }
}

class _Heading extends StatelessWidget {
  const _Heading(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 12, 4, 4),
        child: Text(text, style: Theme.of(context).textTheme.titleMedium),
      );
}

class _Row extends StatelessWidget {
  const _Row(this.label, this.value, {this.big = false, this.color});
  final String label;
  final String value;
  final bool big;
  final Color? color;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
        child: Row(children: [
          Expanded(child: Text(label, style: TextStyle(fontSize: big ? 18 : 15))),
          Text(value,
              style: TextStyle(fontSize: big ? 22 : 15, fontWeight: big ? FontWeight.bold : FontWeight.w500, color: color)),
        ]),
      );
}

class _Note extends StatelessWidget {
  const _Note(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
        child: Text(text, style: const TextStyle(fontSize: 13, color: kWarnColor)),
      );
}
