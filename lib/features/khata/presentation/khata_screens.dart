import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:share_plus/share_plus.dart';
import 'package:uuid/uuid.dart';

import '../../../app/providers.dart';
import '../../../core/dates.dart';
import '../../../core/db/app_database.dart';
import '../../../core/money.dart';
import '../../../core/ui/feedback.dart';
import '../../../core/ui/inputs.dart';
import '../../parties/presentation/party_dialogs.dart';
import '../data/khata_repository.dart';

final khataRepositoryProvider = Provider<KhataRepository>(
  (ref) => KhataRepository(ref.watch(databaseProvider), ref.watch(actorProvider)),
);

final khataLedgerProvider = FutureProvider.autoDispose.family<(Customer?, List<KhataLine>), int>((ref, id) async {
  final c = await ref.watch(partyRepositoryProvider).customer(id);
  return (c, await ref.watch(khataRepositoryProvider).ledger(id));
});

final khataSummaryProvider = FutureProvider.autoDispose<KhataSummary>((ref) => ref.watch(khataRepositoryProvider).summary());

class CustomerKhataScreen extends ConsumerWidget {
  const CustomerKhataScreen({super.key, required this.customerId});
  final int customerId;

  Future<void> _pay(BuildContext context, WidgetRef ref, Customer c, int due) async {
    final r = await showModalBottomSheet<(int, String, String)>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _PaymentSheet(due: due),
    );
    if (r == null || !context.mounted) return;
    final repo = ref.read(khataRepositoryProvider);
    final uuid = const Uuid().v4();
    var advance = false;
    if (r.$1 > due) {
      advance = await confirm(context, 'More than the due',
          'Due is ${formatRupees(due < 0 ? 0 : due)}. Keep the extra ${formatRupees(r.$1 - (due < 0 ? 0 : due))} as advance?',
          ok: 'Keep as advance', cancel: 'Change amount');
      if (!advance || !context.mounted) return;
    }
    final ok = await guard(
      context,
      () => repo.recordPayment(uuid: uuid, customerId: c.id, amountPaise: r.$1, mode: r.$2, note: r.$3, allowAdvance: advance),
      success: 'Payment of ${formatRupees(r.$1)} recorded',
    );
    if (ok != null) ref.invalidate(khataLedgerProvider(customerId));
  }

  Future<void> _adjust(BuildContext context, WidgetRef ref, Customer c) async {
    final amount = TextEditingController();
    final reason = TextEditingController();
    var add = true;
    final go = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => AlertDialog(
          title: const Text('Correct the khata'),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            SegmentedButton<bool>(
              segments: const [
                ButtonSegment(value: true, label: Text('Add to due')),
                ButtonSegment(value: false, label: Text('Reduce due')),
              ],
              selected: {add},
              onSelectionChanged: (s) => set(() => add = s.first),
            ),
            const SizedBox(height: 12),
            RupeeField(controller: amount, label: 'Amount'),
            const SizedBox(height: 8),
            TextField(
              controller: reason,
              decoration: const InputDecoration(labelText: 'Reason *', hintText: 'e.g. old balance from notebook'),
            ),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Save')),
          ],
        ),
      ),
    );
    if (go != true || !context.mounted) return;
    final p = parseRupees(amount.text) ?? 0;
    final ok = await guard(
      context,
      () => ref.read(khataRepositoryProvider).adjust(
            uuid: const Uuid().v4(),
            customerId: c.id,
            deltaPaise: add ? p : -p,
            reason: reason.text,
          ),
      success: 'Khata corrected',
    );
    if (ok != null) ref.invalidate(khataLedgerProvider(customerId));
  }

  Future<void> _share(BuildContext context, WidgetRef ref, Customer c) async {
    final shop = await ref.read(shopProfileProvider.future);
    final text = await ref.read(khataRepositoryProvider).statementText(c, shop.name);
    await SharePlus.instance.share(ShareParams(text: text, subject: 'Udhar statement'));
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final data = ref.watch(khataLedgerProvider(customerId));
    return data.when(
      loading: () => Scaffold(appBar: AppBar(), body: const Center(child: CircularProgressIndicator())),
      error: (e, _) => Scaffold(appBar: AppBar(), body: Center(child: Text('Could not load: $e'))),
      data: (d) {
        final (c, lines) = d;
        if (c == null) return Scaffold(appBar: AppBar(), body: const Center(child: Text('Customer not found')));
        final due = lines.isEmpty ? 0 : lines.first.balancePaise;
        return Scaffold(
          appBar: AppBar(
            title: Text(c.name),
            actions: [
              IconButton(
                tooltip: 'Edit customer',
                icon: const Icon(Icons.edit),
                onPressed: () async {
                  await editCustomerDialog(context, ref, existing: c);
                  ref.invalidate(khataLedgerProvider(customerId));
                },
              ),
              PopupMenuButton<String>(
                onSelected: (v) => v == 'adjust' ? _adjust(context, ref, c) : _share(context, ref, c),
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'share', child: Text('Share statement')),
                  PopupMenuItem(value: 'adjust', child: Text('Correct khata')),
                ],
              ),
            ],
          ),
          bottomNavigationBar: SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: FilledButton.icon(
                onPressed: () => _pay(context, ref, c, due),
                icon: const Icon(Icons.payments),
                label: const Text('Record payment', style: TextStyle(fontSize: 18)),
              ),
            ),
          ),
          body: ListView(padding: const EdgeInsets.only(bottom: 100), children: [
            Card(
              margin: const EdgeInsets.all(12),
              color: due > 0 ? const Color(0xFFFDECEA) : const Color(0xFFE8F5E9),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Row(children: [
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(due > 0 ? 'Udhar (due)' : due < 0 ? 'Advance' : 'No dues', style: const TextStyle(fontSize: 16)),
                      if (c.phone.isNotEmpty) Text(c.phone, style: const TextStyle(fontSize: 15)),
                    ]),
                  ),
                  Text(formatRupees(due.abs()),
                      style: TextStyle(
                          fontSize: 26, fontWeight: FontWeight.bold, color: due > 0 ? kDangerColor : kOkColor)),
                ]),
              ),
            ),
            if (lines.isEmpty)
              const Padding(
                padding: EdgeInsets.all(24),
                child: Text('No udhar yet. Credit bills for this customer appear here.', textAlign: TextAlign.center),
              ),
            for (final l in lines)
              ListTile(
                onTap: l.entry.saleId == null ? null : () => context.push('/bills/${l.entry.saleId}'),
                leading: Icon(switch (l.entry.kind) {
                  KhataKind.creditSale => Icons.receipt_long,
                  KhataKind.payment => Icons.payments,
                  KhataKind.adjustment => Icons.tune,
                }),
                title: Text(switch (l.entry.kind) {
                  KhataKind.creditSale => 'Bill ${l.invoiceNo ?? ''}'.trim(),
                  KhataKind.payment => 'Payment received',
                  KhataKind.adjustment => l.entry.note.isEmpty ? 'Correction' : l.entry.note,
                }),
                subtitle: Text([
                  formatDateTime(l.entry.createdAt),
                  if (l.entry.kind == KhataKind.payment && l.entry.note.isNotEmpty) l.entry.note,
                  if (l.userName.isNotEmpty) l.userName,
                  'Balance ${formatRupees(l.balancePaise)}',
                ].join(' · ')),
                trailing: Text(
                  '${l.entry.amountPaise > 0 ? '+' : '−'}${formatRupees(l.entry.amountPaise.abs())}',
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w600,
                    color: l.entry.amountPaise > 0 ? kDangerColor : kOkColor,
                  ),
                ),
              ),
          ]),
        );
      },
    );
  }
}

class _PaymentSheet extends StatefulWidget {
  const _PaymentSheet({required this.due});
  final int due;

  @override
  State<_PaymentSheet> createState() => _PaymentSheetState();
}

class _PaymentSheetState extends State<_PaymentSheet> {
  late final _amount = TextEditingController(
      text: widget.due > 0 ? formatRupees(widget.due, symbol: false).replaceAll(',', '') : '');
  final _note = TextEditingController();
  String _mode = 'cash';
  String? _error;

  @override
  Widget build(BuildContext context) => Padding(
        padding: EdgeInsets.fromLTRB(16, 0, 16, 16 + MediaQuery.viewInsetsOf(context).bottom),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('Payment received', style: Theme.of(context).textTheme.titleLarge),
          if (widget.due > 0) Text('Due ${formatRupees(widget.due)}', style: const TextStyle(fontSize: 16)),
          const SizedBox(height: 12),
          TextField(
            controller: _amount,
            autofocus: true,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.]'))],
            style: const TextStyle(fontSize: 22),
            decoration: InputDecoration(labelText: 'Amount', prefixText: '₹ ', errorText: _error),
          ),
          const SizedBox(height: 12),
          SegmentedButton<String>(
            segments: const [
              ButtonSegment(value: 'cash', label: Text('Cash')),
              ButtonSegment(value: 'upi', label: Text('UPI')),
            ],
            selected: {_mode},
            onSelectionChanged: (s) => setState(() => _mode = s.first),
          ),
          const SizedBox(height: 8),
          TextField(controller: _note, decoration: const InputDecoration(labelText: 'Note (optional)')),
          const SizedBox(height: 16),
          FilledButton(
            onPressed: () {
              final p = parseRupees(_amount.text) ?? 0;
              if (p <= 0) return setState(() => _error = 'Enter the amount received');
              Navigator.pop(context, (p, _mode, _note.text));
            },
            child: const Text('Save payment', style: TextStyle(fontSize: 18)),
          ),
        ]),
      );
}
