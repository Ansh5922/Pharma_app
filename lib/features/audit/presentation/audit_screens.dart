import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../../../app/providers.dart';
import '../../../core/dates.dart';
import '../../../core/db/app_database.dart';
import '../../../core/money.dart';
import '../../../core/ui/feedback.dart';
import '../../../core/ui/inputs.dart';
import '../../../core/ui/paged_list_view.dart';
import '../../inventory/domain/pack_units.dart';
import '../../inventory/presentation/product_detail_screen.dart';
import '../../inventory/presentation/labels.dart';
import '../../vision/presentation/photo_capture.dart';
import '../data/audit_export.dart';
import '../data/timeline_repository.dart';

final timelineRepositoryProvider = Provider<TimelineRepository>((ref) => TimelineRepository(ref.watch(databaseProvider)));

final _packProvider = FutureProvider.autoDispose.family<PackUnits, int>(
  (ref, productId) async => (await ref.watch(productRepositoryProvider).packUnitsFor([productId]))[productId]!,
);

final _batchHeaderProvider = FutureProvider.autoDispose.family<BatchHeader?, int>(
  (ref, id) => ref.watch(timelineRepositoryProvider).batchHeader(id),
);

Future<void> _shareFile(BuildContext context, File f, String mime, String text) => guard(
      context,
      () => SharePlus.instance.share(ShareParams(files: [XFile(f.path, mimeType: mime)], text: text)),
    );

Future<File> _writeTemp(String name, Uint8List bytes) async {
  final dir = await getTemporaryDirectory();
  final f = File(p.join(dir.path, name));
  await f.writeAsBytes(bytes, flush: true);
  return f;
}

// --------------------------------------------------------------- timelines

/// Product Timeline: every purchase, bill, return, adjustment and undo of a
/// medicine, newest first, with the stock after each step.
class ProductTimelineScreen extends ConsumerWidget {
  const ProductTimelineScreen({super.key, required this.productId});
  final int productId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final detail = ref.watch(productDetailProvider(productId)).value;
    final pack = ref.watch(_packProvider(productId)).value;
    return Scaffold(
      appBar: AppBar(title: Text(detail == null ? 'History' : 'History · ${detail.displayName}')),
      body: pack == null
          ? const Center(child: CircularProgressIndicator())
          : Column(children: [
              if (detail != null)
                ListTile(
                  title: const Text('In stock now'),
                  trailing: Text(pack.format(detail.stock), style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
                ),
              const Divider(height: 1),
              Expanded(
                child: PagedListView<TimelineEntry>(
                  fetch: (o, l) => ref.read(timelineRepositoryProvider).timeline(productId: productId, offset: o, limit: l),
                  empty: const Center(child: Text('No stock activity yet.')),
                  itemBuilder: (c, e) => TimelineTile(e, pack, showBatch: true),
                ),
              ),
            ]),
    );
  }
}

/// Batch Timeline: purchase invoice → sales, returns, adjustments → current stock.
class BatchTimelineScreen extends ConsumerWidget {
  const BatchTimelineScreen({super.key, required this.batchId});
  final int batchId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final header = ref.watch(_batchHeaderProvider(batchId));
    return header.when(
      loading: () => Scaffold(appBar: AppBar(), body: const Center(child: CircularProgressIndicator())),
      error: (e, _) => Scaffold(appBar: AppBar(), body: Center(child: Text('Could not load: $e'))),
      data: (h) {
        if (h == null) return Scaffold(appBar: AppBar(), body: const Center(child: Text('Batch not found')));
        final pack = ref.watch(_packProvider(h.product.id)).value;
        final name = [h.product.name, h.product.strength].where((s) => s.isNotEmpty).join(' ');
        return Scaffold(
          appBar: AppBar(
            title: Text('Batch ${h.batch.batchNo}'),
            actions: [
              TextButton.icon(
                onPressed: () => context.push('/batches/$batchId/recall'),
                icon: const Icon(Icons.campaign),
                label: const Text('Recall'),
              ),
            ],
          ),
          body: pack == null
              ? const Center(child: CircularProgressIndicator())
              : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  ListTile(
                    title: Text(name, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
                    subtitle: Text('Exp ${formatExpiry(h.batch.expiry)} · MRP ${formatRupees(h.batch.mrpPaise)}'
                        '/${pack.levelName(h.batch.pricePackUnits)}'),
                    trailing: Text(pack.format(h.stock), style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
                    onTap: () => context.push('/stock/${h.product.id}'),
                  ),
                  for (final (pu, supplier) in h.purchases.take(3))
                    ListTile(
                      dense: true,
                      leading: const Icon(Icons.local_shipping),
                      title: Text('Bought from ${supplier ?? 'supplier'}'
                          '${pu.invoiceNo.isEmpty ? '' : ' · invoice ${pu.invoiceNo}'}'),
                      subtitle: Text(formatDate(pu.invoiceDate ?? pu.createdAt)),
                      trailing: pu.photoPath == null ? null : const Icon(Icons.photo),
                      onTap: () => context.push('/purchases/${pu.id}'),
                    ),
                  const Divider(height: 1),
                  Expanded(
                    child: PagedListView<TimelineEntry>(
                      fetch: (o, l) => ref.read(timelineRepositoryProvider).timeline(batchId: batchId, offset: o, limit: l),
                      empty: const Center(child: Text('No stock activity for this batch.')),
                      itemBuilder: (c, e) => TimelineTile(e, pack),
                    ),
                  ),
                ]),
        );
      },
    );
  }
}

class TimelineTile extends StatelessWidget {
  const TimelineTile(this.e, this.pack, {super.key, this.showBatch = false});
  final TimelineEntry e;
  final PackUnits pack;
  final bool showBatch;

  String get _what {
    final m = e.movement;
    return switch (m.type) {
      MovementType.sale => 'Bill ${e.invoiceNo ?? ''}${e.customerName == null ? '' : ' · ${e.customerName}'}'
          '${e.saleCancelled ? ' (cancelled)' : ''}',
      MovementType.purchase => 'Purchase${e.supplierName == null ? '' : ' · ${e.supplierName}'}'
          '${(e.purchaseInvoiceNo ?? '').isEmpty ? '' : ' · ${e.purchaseInvoiceNo}'}',
      MovementType.returned => 'Returned${e.invoiceNo == null ? '' : ' · bill ${e.invoiceNo}'}',
      _ => '${m.type.label}${m.reason == null ? '' : ' · ${m.reason}'}',
    };
  }

  @override
  Widget build(BuildContext context) {
    final m = e.movement;
    final route = m.refType == 'sale' && m.refId != null
        ? '/bills/${m.refId}'
        : m.refType == 'purchase' && m.refId != null
            ? '/purchases/${m.refId}'
            : null;
    return ListTile(
      leading: Icon(m.type.icon),
      title: Text(_what, maxLines: 2, overflow: TextOverflow.ellipsis),
      subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text([
          formatDateTime(m.createdAt),
          if (showBatch) 'Batch ${e.batchNo}',
          m.source.label,
          if (e.userName.isNotEmpty) e.userName,
        ].join(' · ')),
        if (e.transcript != null)
          Text('“${e.transcript}”${e.confidence == null ? '' : ' · ${(e.confidence! * 100).round()}% sure'}',
              style: const TextStyle(fontStyle: FontStyle.italic)),
        if (e.photoPath != null) PhotoEvidenceTile(path: e.photoPath!),
      ]),
      trailing: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.end, children: [
        Text('${m.qtyDelta > 0 ? '+' : '−'}${pack.format(m.qtyDelta.abs())}',
            style: TextStyle(fontWeight: FontWeight.w600, color: m.qtyDelta > 0 ? kOkColor : kDangerColor)),
        Text('= ${pack.format(e.balanceAfter)}', style: const TextStyle(fontSize: 12)),
      ]),
      onTap: route == null ? null : () => context.push(route),
    );
  }
}

// ------------------------------------------------------------------ recall

/// Find a batch by its number (from a recall notice), then open its recall list.
class RecallSearchScreen extends ConsumerStatefulWidget {
  const RecallSearchScreen({super.key});
  @override
  ConsumerState<RecallSearchScreen> createState() => _RecallSearchScreenState();
}

class _RecallSearchScreenState extends ConsumerState<RecallSearchScreen> {
  List<(StockBatch, Product)> _found = const [];
  String _q = '';

  Future<void> _search(String q) async {
    _q = q;
    final r = await ref.read(timelineRepositoryProvider).findBatches(q);
    if (mounted && q == _q) setState(() => _found = r);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Batch recall')),
        body: Column(children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: TextField(
              autofocus: true,
              textCapitalization: TextCapitalization.characters,
              decoration: const InputDecoration(
                prefixIcon: Icon(Icons.search),
                labelText: 'Batch number from the recall notice',
                border: OutlineInputBorder(),
              ),
              onChanged: _search,
            ),
          ),
          Expanded(
            child: _found.isEmpty
                ? Center(child: Text(_q.trim().isEmpty ? 'Type a batch number' : 'No batch matches "$_q"'))
                : ListView(children: [
                    for (final (b, prod) in _found)
                      ListTile(
                        title: Text('Batch ${b.batchNo}'),
                        subtitle: Text('${[prod.name, prod.strength].where((s) => s.isNotEmpty).join(' ')} · '
                            'Exp ${formatExpiry(b.expiry)}'),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () => context.push('/batches/${b.id}/recall'),
                      ),
                  ]),
          ),
        ]),
      );
}

final _recallProvider = FutureProvider.autoDispose.family<List<RecallRow>, int>(
  (ref, id) => ref.watch(timelineRepositoryProvider).recall(id),
);

/// Batch Recall: every bill and customer that got this batch.
class BatchRecallScreen extends ConsumerWidget {
  const BatchRecallScreen({super.key, required this.batchId});
  final int batchId;

  Future<void> _export(BuildContext context, WidgetRef ref, BatchHeader h, List<RecallRow> rows, PackUnits pack,
      {required bool pdf}) async {
    final title = '${[h.product.name, h.product.strength].where((s) => s.isNotEmpty).join(' ')} · batch ${h.batch.batchNo}';
    final file = await guard(context, () async {
      if (!pdf) return writeRecallCsv((await getTemporaryDirectory()).path, title, rows, pack.format);
      final shop = await ref.read(shopProfileProvider.future);
      final (regular, bold) = await ref.read(invoiceFontBytesProvider.future);
      final bytes = await renderTableReport(recallReport(title, rows, pack.format, shop: shop.name), regular, bold);
      return _writeTemp('recall-${h.batch.batchNo.replaceAll(RegExp(r'[^A-Za-z0-9]'), '')}.pdf', bytes);
    });
    if (file == null || !context.mounted) return;
    await _shareFile(context, file, pdf ? 'application/pdf' : 'text/csv', 'Recall list: $title');
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final header = ref.watch(_batchHeaderProvider(batchId)).value;
    final rows = ref.watch(_recallProvider(batchId));
    final pack = header == null ? null : ref.watch(_packProvider(header.product.id)).value;
    final list = rows.value;
    final ready = header != null && pack != null && list != null;
    final customers = list?.where((r) => r.customerName != null && !r.cancelled).map((r) => r.customerName).toSet().length ?? 0;
    return Scaffold(
      appBar: AppBar(
        title: Text(header == null ? 'Recall' : 'Recall · ${header.batch.batchNo}'),
        actions: [
          IconButton(
            tooltip: 'Share PDF',
            icon: const Icon(Icons.picture_as_pdf),
            onPressed: !ready ? null : () => _export(context, ref, header, list, pack, pdf: true),
          ),
          IconButton(
            tooltip: 'Share CSV',
            icon: const Icon(Icons.table_view),
            onPressed: !ready ? null : () => _export(context, ref, header, list, pack, pdf: false),
          ),
        ],
      ),
      body: rows.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(child: Text('Could not load: $e')),
        data: (list) => !ready
            ? const Center(child: CircularProgressIndicator())
            : ListView(children: [
                ListTile(
                  title: Text([header.product.name, header.product.strength].where((s) => s.isNotEmpty).join(' '),
                      style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
                  subtitle: Text('Batch ${header.batch.batchNo} · Exp ${formatExpiry(header.batch.expiry)}\n'
                      '${list.where((r) => !r.quickSale).length} bills · $customers named customers · '
                      '${pack.format(header.stock)} still in the shop'),
                  isThreeLine: true,
                  onTap: () => context.push('/batches/$batchId'),
                ),
                const Divider(height: 1),
                if (list.isEmpty) const Padding(padding: EdgeInsets.all(24), child: Text('Nothing from this batch was sold.')),
                for (final r in list)
                  ListTile(
                    leading: Icon(r.quickSale ? Icons.flash_on : Icons.receipt_long,
                        color: r.cancelled ? Colors.grey : null),
                    title: Text(r.quickSale ? 'Quick sale (no bill)' : '${r.invoiceNo} · ${r.customerName ?? 'Walk-in'}',
                        style: TextStyle(decoration: r.cancelled ? TextDecoration.lineThrough : null)),
                    subtitle: Text([formatDateTime(r.date), if ((r.customerPhone ?? '').isNotEmpty) r.customerPhone!,
                      if (r.cancelled) 'cancelled'].join(' · ')),
                    trailing: Text(pack.format(r.qtyBase), style: const TextStyle(fontWeight: FontWeight.w600)),
                    onTap: r.saleId == null ? null : () => context.push('/bills/${r.saleId}'),
                  ),
              ]),
      ),
    );
  }
}

// --------------------------------------------------------------- audit log

class AuditLogScreen extends ConsumerStatefulWidget {
  const AuditLogScreen({super.key});
  @override
  ConsumerState<AuditLogScreen> createState() => _AuditLogScreenState();
}

class _AuditLogScreenState extends ConsumerState<AuditLogScreen> {
  AuditFilter _f = const AuditFilter();
  int _count = -1;

  @override
  void initState() {
    super.initState();
    _recount();
  }

  Future<void> _recount() async {
    final n = await ref.read(timelineRepositoryProvider).auditCount(_f);
    if (mounted) setState(() => _count = n);
  }

  void _set(AuditFilter f) {
    setState(() {
      _f = f;
      _count = -1;
    });
    _recount();
  }

  String _label(List<User> users) => [
        if (_f.category != null) kAuditCategories[_f.category] ?? _f.category!,
        if (_f.source != null) StockSource.values.byName(_f.source!).label,
        if (_f.userId != null) users.where((u) => u.id == _f.userId).firstOrNull?.name ?? 'user ${_f.userId}',
        if (_f.from != null) 'from ${formatDate(_f.from!)}',
        if (_f.to != null) 'to ${formatDate(_f.to!.subtract(const Duration(days: 1)))}',
        if (_f.text.trim().isNotEmpty) '"${_f.text.trim()}"',
      ].join(' · ');

  Future<void> _export({required bool pdf}) async {
    final repo = ref.read(timelineRepositoryProvider);
    final users = ref.read(usersProvider).value ?? const [];
    final file = await guard(context, () async {
      final dir = (await getTemporaryDirectory()).path;
      if (!pdf) return writeAuditCsv(repo, _f, dir);
      final rows = await repo.auditPage(_f, limit: kAuditPdfMaxRows);
      final total = await repo.auditCount(_f);
      final shop = await ref.read(shopProfileProvider.future);
      final (regular, bold) = await ref.read(invoiceFontBytesProvider.future);
      final bytes = await renderTableReport(
          auditReport(rows, shop: shop.name, filterLabel: _label(users), total: total), regular, bold);
      return _writeTemp('audit-log.pdf', bytes);
    });
    if (file == null || !mounted) return;
    await _shareFile(context, file, pdf ? 'application/pdf' : 'text/csv', 'Audit log');
  }

  Future<void> _pickDates() async {
    final now = DateTime.now();
    final r = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2020),
      lastDate: now,
      initialDateRange: _f.from == null
          ? null
          : DateTimeRange(start: _f.from!, end: (_f.to ?? now).subtract(const Duration(days: 1))),
    );
    if (r == null) return;
    _set(_f.copyWith(from: () => dateOnly(r.start), to: () => dateOnly(r.end).add(const Duration(days: 1))));
  }

  @override
  Widget build(BuildContext context) {
    final users = ref.watch(usersProvider).value ?? const <User>[];
    return Scaffold(
      appBar: AppBar(
        title: const Text('Audit log'),
        actions: [
          IconButton(tooltip: 'Share PDF', icon: const Icon(Icons.picture_as_pdf), onPressed: () => _export(pdf: true)),
          IconButton(tooltip: 'Share CSV', icon: const Icon(Icons.table_view), onPressed: () => _export(pdf: false)),
        ],
      ),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
          child: TextField(
            decoration: const InputDecoration(
              prefixIcon: Icon(Icons.search),
              hintText: 'Search words, bill or product id',
              border: OutlineInputBorder(),
              isDense: true,
            ),
            onSubmitted: (t) => _set(_f.copyWith(text: t)),
          ),
        ),
        SizedBox(
          height: 52,
          child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 8), children: [
            _Menu<String>(
              label: _f.category == null ? 'All actions' : kAuditCategories[_f.category] ?? _f.category!,
              active: _f.category != null,
              items: {null: 'All actions', ...kAuditCategories},
              onSelected: (v) => _set(_f.copyWith(category: () => v)),
            ),
            _Menu<String>(
              label: _f.source == null ? 'Any source' : StockSource.values.byName(_f.source!).label,
              active: _f.source != null,
              items: {null: 'Any source', for (final s in StockSource.values) s.name: s.label},
              onSelected: (v) => _set(_f.copyWith(source: () => v)),
            ),
            _Menu<int>(
              label: _f.userId == null ? 'Everyone' : users.where((u) => u.id == _f.userId).firstOrNull?.name ?? 'User',
              active: _f.userId != null,
              items: {null: 'Everyone', for (final u in users) u.id: u.name},
              onSelected: (v) => _set(_f.copyWith(userId: () => v)),
            ),
            Padding(
              padding: const EdgeInsets.all(4),
              child: FilterChip(
                label: Text(_f.from == null
                    ? 'Any date'
                    : '${formatDate(_f.from!)} – ${formatDate((_f.to ?? DateTime.now()).subtract(const Duration(days: 1)))}'),
                selected: _f.from != null,
                onSelected: (_) => _pickDates(),
              ),
            ),
            if (!_f.isEmpty)
              Padding(
                padding: const EdgeInsets.all(4),
                child: ActionChip(label: const Text('Clear'), onPressed: () => _set(const AuditFilter())),
              ),
          ]),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Align(
            alignment: Alignment.centerLeft,
            child: Text(_count < 0 ? '…' : '$_count entries', style: Theme.of(context).textTheme.bodySmall),
          ),
        ),
        const Divider(height: 8),
        Expanded(
          child: PagedListView<AuditRow>(
            reloadKey: _f,
            fetch: (o, l) => ref.read(timelineRepositoryProvider).auditPage(_f, offset: o, limit: l),
            empty: const Center(child: Text('No entries match.')),
            itemBuilder: (c, r) => ListTile(
              leading: Icon(_icon(r.entry)),
              title: Text('${r.entry.action} · ${r.entry.entity} ${r.entry.entityId}'),
              subtitle: Text([
                formatDateTime(r.time),
                if (r.userName.isNotEmpty) r.userName,
                StockSource.values.asNameMap()[r.entry.source]?.label ?? r.entry.source,
                if (r.entry.transcript != null) '“${r.entry.transcript}”',
              ].join(' · '), maxLines: 2, overflow: TextOverflow.ellipsis),
              onTap: () => _details(r),
            ),
          ),
        ),
      ]),
    );
  }

  IconData _icon(AuditEntry e) => e.source == StockSource.voice.name
      ? Icons.mic
      : e.source == StockSource.image.name
          ? Icons.photo_camera
          : e.source == StockSource.barcode.name
              ? Icons.qr_code
              : Icons.edit_note;

  void _details(AuditRow r) {
    final e = r.entry;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (c) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.6,
        builder: (c, scroll) => ListView(controller: scroll, padding: const EdgeInsets.all(16), children: [
          Text('#${e.id} · ${e.action}', style: Theme.of(context).textTheme.titleLarge),
          Text('${formatDateTime(r.time)} · ${r.userName.isEmpty ? 'user ${e.userId}' : r.userName} · ${e.source}'),
          const SizedBox(height: 8),
          Text('${e.entity} ${e.entityId}'),
          if (e.transcript != null) ...[
            const SizedBox(height: 8),
            Text('Heard: “${e.transcript}”${e.confidence == null ? '' : ' (${(e.confidence! * 100).round()}% sure)'}',
                style: const TextStyle(fontStyle: FontStyle.italic)),
          ],
          if (e.evidencePath != null) ...[
            const SizedBox(height: 8),
            if (e.source == StockSource.voice.name)
              Text(File(e.evidencePath!).existsSync()
                  ? 'Voice clip kept: ${p.basename(e.evidencePath!)}'
                  : 'Voice clip removed after 90 days (transcript kept)')
            else
              PhotoEvidenceTile(path: e.evidencePath!),
          ],
          const SizedBox(height: 8),
          Text(auditSummary(e)),
          const Divider(),
          if (e.beforeJson != null) SelectableText('Before: ${e.beforeJson}', style: const TextStyle(fontSize: 12)),
          if (e.afterJson != null) SelectableText('After: ${e.afterJson}', style: const TextStyle(fontSize: 12)),
          const SizedBox(height: 8),
          SelectableText('Hash ${e.hash}\nPrevious ${e.prevHash}', style: const TextStyle(fontSize: 11, color: Colors.grey)),
          if (e.entity == 'sale')
            TextButton(onPressed: () => context.push('/bills/${e.entityId}'), child: const Text('Open bill')),
          if (e.entity == 'product')
            TextButton(onPressed: () => context.push('/stock/${e.entityId}'), child: const Text('Open medicine')),
          if (e.entity == 'customer')
            TextButton(onPressed: () => context.push('/customers/${e.entityId}'), child: const Text('Open customer')),
        ]),
      ),
    );
  }
}

class _Menu<T> extends StatelessWidget {
  const _Menu({required this.label, required this.active, required this.items, required this.onSelected});
  final String label;
  final bool active;
  final Map<T?, String> items;
  final void Function(T?) onSelected;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.all(4),
        child: MenuAnchor(
          menuChildren: [
            for (final e in items.entries) MenuItemButton(onPressed: () => onSelected(e.key), child: Text(e.value)),
          ],
          builder: (c, controller, _) => FilterChip(
            label: Text(label),
            selected: active,
            onSelected: (_) => controller.isOpen ? controller.close() : controller.open(),
          ),
        ),
      );
}
