import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import '../../../app/providers.dart';
import '../../../core/dates.dart';
import '../../../core/db/app_database.dart';
import '../../../core/log/app_log.dart';
import '../../../core/money.dart';
import '../../../core/ui/feedback.dart';
import '../../../core/ui/inputs.dart';
import '../domain/pack_units.dart';
import '../domain/stock_models.dart';

/// Edit batch details, or verify a voice-added batch. Returns true if saved.
Future<bool> showBatchEditDialog(BuildContext context, WidgetRef ref, BatchStock b, PackUnits pack) async {
  final opId = const Uuid().v4();
  final batch = b.batch;
  final unit = pack.levelName(batch.pricePackUnits);
  final noC = TextEditingController(text: batch.batchNo == 'UNVERIFIED' ? '' : batch.batchNo);
  final expC = TextEditingController(text: batch.expiry == null ? '' : formatExpiry(batch.expiry));
  final mrpC = TextEditingController(text: batch.mrpPaise == 0 ? '' : formatRupees(batch.mrpPaise, symbol: false).replaceAll(',', ''));
  final rateC = TextEditingController(
      text: batch.purchaseRatePaise == 0 ? '' : formatRupees(batch.purchaseRatePaise, symbol: false).replaceAll(',', ''));
  String? error;
  var saving = false;

  final saved = await showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(builder: (ctx, setState) {
      Future<void> save({bool merge = false}) async {
        final expiry = parseExpiry(expC.text);
        final mrp = mrpC.text.trim().isEmpty ? 0 : parseRupees(mrpC.text);
        final rate = rateC.text.trim().isEmpty ? 0 : parseRupees(rateC.text);
        if (noC.text.trim().isEmpty) return setState(() => error = 'Enter the batch number printed on the strip');
        if (expiry == null) return setState(() => error = 'Enter expiry like 03/27');
        if (mrp == null || rate == null) return setState(() => error = 'Enter prices like 32.50');
        setState(() => saving = true);
        try {
          await ref.read(inventoryServiceProvider).updateBatch(
                opId: opId,
                batchId: batch.id,
                batchNo: noC.text,
                expiry: expiry,
                mrpPaise: mrp,
                purchaseRatePaise: rate,
                mergeIfExists: merge,
              );
          if (ctx.mounted) Navigator.pop(ctx, true);
        } on BatchExistsException catch (e) {
          setState(() => saving = false);
          if (!ctx.mounted) return;
          final ok = await confirm(ctx, 'Batch already exists',
              '${e.message}.\nMove this stock into that batch?', ok: 'Merge');
          if (ok) await save(merge: true);
        } on StockException catch (e) {
          setState(() {
            saving = false;
            error = e.message;
          });
        } catch (e, st) {
          AppLog.error('Batch update failed', e, st);
          setState(() {
            saving = false;
            error = 'Could not save. Please try again.';
          });
        }
      }

      return AlertDialog(
        title: Text(batch.needsVerification ? 'Verify batch' : 'Edit batch'),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            if (batch.needsVerification)
              const Padding(
                padding: EdgeInsets.only(bottom: 12),
                child: Text('This stock was added by voice. Check the strip and enter its batch and expiry.'),
              ),
            TextField(
              controller: noC,
              textCapitalization: TextCapitalization.characters,
              decoration: const InputDecoration(labelText: 'Batch number'),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: expC,
              keyboardType: TextInputType.datetime,
              decoration: const InputDecoration(labelText: 'Expiry (MM/YY)', hintText: '03/27'),
            ),
            const SizedBox(height: 12),
            RupeeField(controller: mrpC, label: 'MRP per $unit'),
            const SizedBox(height: 12),
            RupeeField(controller: rateC, label: 'Purchase rate per $unit'),
            if (error != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(error!, style: TextStyle(color: Theme.of(ctx).colorScheme.error)),
              ),
          ]),
        ),
        actions: [
          TextButton(onPressed: saving ? null : () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: saving ? null : save, child: Text(batch.needsVerification ? 'Verify' : 'Save')),
        ],
      );
    }),
  );
  return saved ?? false;
}

/// Stock correction with a mandatory reason (feature G).
Future<bool> showAdjustDialog(BuildContext context, WidgetRef ref, BatchStock b, PackUnits pack) async {
  final opId = const Uuid().v4();
  var remove = true;
  var qty = 1;
  var level = pack.base;
  AdjustReason? reason;
  final noteC = TextEditingController();
  String? error;
  var saving = false;

  final saved = await showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(builder: (ctx, setState) {
      Future<void> save() async {
        if (reason == null) return setState(() => error = 'Choose a reason');
        if (reason == AdjustReason.other && noteC.text.trim().isEmpty) {
          return setState(() => error = 'Write what happened');
        }
        setState(() => saving = true);
        try {
          await ref.read(inventoryServiceProvider).adjust(
                opId: opId,
                batchId: b.batch.id,
                qtyDelta: (remove ? -1 : 1) * qty * level.unitsPer,
                reason: reason!,
                note: noteC.text,
              );
          if (ctx.mounted) Navigator.pop(ctx, true);
        } on StockException catch (e) {
          setState(() {
            saving = false;
            error = e.message;
          });
        } catch (e, st) {
          AppLog.error('Adjust failed', e, st);
          setState(() {
            saving = false;
            error = 'Could not save. Please try again.';
          });
        }
      }

      return AlertDialog(
        title: Text('Adjust batch ${b.batch.batchNo}'),
        content: SingleChildScrollView(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Text('In stock: ${pack.format(b.qty)}', style: const TextStyle(fontSize: 16)),
            const SizedBox(height: 12),
            SegmentedButton<bool>(
              segments: const [
                ButtonSegment(value: true, label: Text('Remove'), icon: Icon(Icons.remove_circle_outline)),
                ButtonSegment(value: false, label: Text('Add'), icon: Icon(Icons.add_circle_outline)),
              ],
              selected: {remove},
              onSelectionChanged: (s) => setState(() => remove = s.first),
            ),
            const SizedBox(height: 12),
            Row(children: [
              QtyStepper(value: qty, onChanged: (v) => setState(() => qty = v)),
              const SizedBox(width: 8),
              Expanded(
                child: DropdownButton<PackLevel>(
                  isExpanded: true,
                  value: level,
                  items: [
                    for (final l in pack.levels)
                      DropdownMenuItem(value: l, child: Text(pluralUnit(l.name, qty))),
                  ],
                  onChanged: (l) => setState(() => level = l ?? level),
                ),
              ),
            ]),
            const SizedBox(height: 12),
            DropdownButtonFormField<AdjustReason>(
              initialValue: reason,
              decoration: const InputDecoration(labelText: 'Reason (required)'),
              items: [for (final r in AdjustReason.values) DropdownMenuItem(value: r, child: Text(r.label))],
              onChanged: (r) => setState(() => reason = r),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: noteC,
              decoration: const InputDecoration(labelText: 'Note'),
              inputFormatters: [LengthLimitingTextInputFormatter(200)],
            ),
            if (error != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(error!, style: TextStyle(color: Theme.of(ctx).colorScheme.error)),
              ),
          ]),
        ),
        actions: [
          TextButton(onPressed: saving ? null : () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: saving ? null : save, child: const Text('Save')),
        ],
      );
    }),
  );
  return saved ?? false;
}
