import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:printing/printing.dart';
import 'package:share_plus/share_plus.dart';

import '../../../app/providers.dart';
import '../../../core/money.dart';
import '../../../core/ui/feedback.dart';
import '../../../core/ui/inputs.dart';
import '../../inventory/domain/stock_models.dart';
import '../data/billing_service.dart';
import '../data/invoice_pdf.dart';
import '../domain/bill_calculator.dart';

final saleDetailProvider = FutureProvider.autoDispose.family<SaleDetail?, int>(
  (ref, id) => ref.watch(billingServiceProvider).saleDetail(id),
);

final invoicePdfProvider = FutureProvider.autoDispose.family<Uint8List, int>((ref, id) async {
  final d = await ref.watch(saleDetailProvider(id).future);
  if (d == null) throw const StockException('Bill not found');
  final shop = await ref.watch(shopProfileProvider.future);
  final (regular, bold) = await ref.watch(invoiceFontBytesProvider.future);
  return renderInvoicePdf(d, shop, regular, bold);
});

class InvoiceScreen extends ConsumerWidget {
  const InvoiceScreen({super.key, required this.saleId, this.justSaved = false});
  final int saleId;
  final bool justSaved;

  Future<void> _share(BuildContext context, WidgetRef ref, SaleDetail d, Uint8List bytes) async {
    await guard(context, () async {
      final dir = await getTemporaryDirectory();
      final f = File('${dir.path}${Platform.pathSeparator}${invoiceFileName(d.sale.invoiceNo)}');
      await f.writeAsBytes(bytes, flush: true);
      final shop = await ref.read(shopProfileProvider.future);
      await SharePlus.instance.share(ShareParams(
        files: [XFile(f.path, mimeType: 'application/pdf')],
        text: 'Bill ${d.sale.invoiceNo} from ${shop.name}: ${formatRupees(d.sale.totalPaise)}',
      ));
    });
  }

  Future<void> _print(BuildContext context, SaleDetail d, Uint8List bytes) => guard(
        context,
        () => Printing.layoutPdf(
          onLayout: (_) async => bytes,
          name: invoiceFileName(d.sale.invoiceNo),
          format: PdfPageFormat.a5,
        ),
      );

  Future<void> _cancel(BuildContext context, WidgetRef ref, SaleDetail d) async {
    final ok = await confirm(
      context,
      'Cancel bill ${d.sale.invoiceNo}?',
      'The medicines go back into stock and the bill is marked cancelled. This cannot be reversed.',
      ok: 'Cancel bill',
      cancel: 'Keep bill',
      destructive: true,
    );
    if (!ok || !context.mounted) return;
    await guard(context, () => ref.read(billingServiceProvider).cancelSale(d.sale.id),
        success: 'Bill cancelled. Stock returned.');
    ref.invalidate(saleDetailProvider(d.sale.id));
    ref.invalidate(todaySalesProvider);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final detail = ref.watch(saleDetailProvider(saleId));
    final pdf = ref.watch(invoicePdfProvider(saleId));
    return detail.when(
      loading: () => Scaffold(appBar: AppBar(), body: const Center(child: CircularProgressIndicator())),
      error: (e, _) => Scaffold(appBar: AppBar(), body: Center(child: Text('Could not load the bill: $e'))),
      data: (d) {
        if (d == null) {
          return Scaffold(appBar: AppBar(), body: const Center(child: Text('Bill not found')));
        }
        final bytes = pdf.value;
        return Scaffold(
          appBar: AppBar(
            title: Text(d.sale.invoiceNo),
            actions: [
              IconButton(
                tooltip: 'Print',
                icon: const Icon(Icons.print),
                onPressed: bytes == null ? null : () => _print(context, d, bytes),
              ),
              if (!d.isCancelled)
                PopupMenuButton<String>(
                  onSelected: (_) => _cancel(context, ref, d),
                  itemBuilder: (_) => const [PopupMenuItem(value: 'cancel', child: Text('Cancel this bill'))],
                ),
            ],
          ),
          body: Column(children: [
            if (justSaved && !d.isCancelled)
              _StatusBar(
                color: kOkColor,
                icon: Icons.check_circle,
                text: 'Bill saved · ${formatRupees(d.sale.totalPaise)} · ${d.sale.paymentMode.label}',
              ),
            if (d.isCancelled)
              const _StatusBar(color: kDangerColor, icon: Icons.cancel, text: 'Cancelled. The stock was returned.'),
            Expanded(
              child: pdf.when(
                loading: () => const Center(child: CircularProgressIndicator()),
                error: (e, _) => Center(child: Text('Could not make the PDF: $e')),
                data: (b) => PdfPreview(
                  build: (_) => b,
                  useActions: false,
                  canChangePageFormat: false,
                  canChangeOrientation: false,
                  canDebug: false,
                  allowPrinting: false,
                  allowSharing: false,
                  initialPageFormat: PdfPageFormat.a5,
                  pdfFileName: invoiceFileName(d.sale.invoiceNo),
                ),
              ),
            ),
          ]),
          bottomNavigationBar: SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Row(children: [
                Expanded(
                  child: FilledButton.icon(
                    onPressed: bytes == null ? null : () => _share(context, ref, d, bytes),
                    icon: const Icon(Icons.share),
                    label: const Text('Share PDF'),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () => context.pushReplacement('/bill'),
                    icon: const Icon(Icons.add),
                    label: const Text('New bill'),
                  ),
                ),
              ]),
            ),
          ),
        );
      },
    );
  }
}

class _StatusBar extends StatelessWidget {
  const _StatusBar({required this.color, required this.icon, required this.text});
  final Color color;
  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) => Container(
        width: double.infinity,
        color: color.withValues(alpha: 0.12),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        child: Row(children: [
          Icon(icon, color: color),
          const SizedBox(width: 8),
          Expanded(child: Text(text, style: TextStyle(color: color, fontWeight: FontWeight.w600, fontSize: 16))),
        ]),
      );
}
