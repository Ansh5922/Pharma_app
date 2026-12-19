import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/providers.dart';
import '../../../core/ui/feedback.dart';
import 'product_widgets.dart';

/// Full-screen medicine search. Pops with the chosen product id.
class ProductPickerScreen extends ConsumerStatefulWidget {
  const ProductPickerScreen({super.key});

  @override
  ConsumerState<ProductPickerScreen> createState() => _ProductPickerScreenState();
}

class _ProductPickerScreenState extends ConsumerState<ProductPickerScreen> {
  String _query = '';

  Future<void> _scan() async {
    final code = await context.push<String>('/scan');
    if (code == null || !mounted) return;
    final p = await ref.read(productRepositoryProvider).byBarcode(code);
    if (!mounted) return;
    if (p != null) {
      context.pop(p.id);
    } else {
      showMessage(context, 'No medicine has barcode $code. Search by name instead.');
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Choose medicine')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () async {
          final id = await context.push<int>('/stock/new');
          if (id != null && context.mounted) context.pop(id);
        },
        icon: const Icon(Icons.add),
        label: const Text('New medicine'),
      ),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.all(12),
          child: SearchField(
            autofocus: true,
            onChanged: (q) => setState(() => _query = q.trim()),
            trailing: IconButton(tooltip: 'Scan barcode', icon: const Icon(Icons.qr_code_scanner), onPressed: _scan),
          ),
        ),
        Expanded(
          child: _query.isEmpty
              ? const Center(child: Text('Type a few letters of the name or salt'))
              : ProductSearchResults(query: _query, onPick: (i) => context.pop(i.product.id)),
        ),
      ]),
    );
  }
}
