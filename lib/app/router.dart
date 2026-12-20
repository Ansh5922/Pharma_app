import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../features/billing/presentation/billing_screen.dart';
import '../features/billing/presentation/invoice_screen.dart';
import '../features/billing/presentation/quick_sale_screen.dart';
import '../features/billing/presentation/sales_list_screen.dart';
import '../features/inventory/presentation/product_detail_screen.dart';
import '../features/inventory/presentation/product_edit_screen.dart';
import '../features/inventory/presentation/product_list_screen.dart';
import '../features/inventory/presentation/product_picker_screen.dart';
import '../features/parties/presentation/parties_screens.dart';
import '../features/purchase/presentation/purchase_entry_screen.dart';
import '../features/purchase/presentation/purchase_list_screen.dart';
import '../features/settings/presentation/settings_screens.dart';
import '../features/purchase/presentation/invoice_photo_screen.dart';
import '../features/vision/presentation/barcode_scan_screen.dart';
import '../features/vision/presentation/strip_photo_screen.dart';
import '../features/voice/presentation/voice_screens.dart';
import 'global_search_screen.dart';
import 'home_screen.dart';

Widget _withId(GoRouterState s, Widget Function(int id) build) {
  final id = int.tryParse(s.pathParameters['id'] ?? '');
  return id == null ? const _NotFound() : build(id);
}

final routerProvider = Provider<GoRouter>((ref) => GoRouter(
      routes: [
        GoRoute(path: '/', builder: (c, s) => const HomeScreen()),
        GoRoute(path: '/search', builder: (c, s) => const GlobalSearchScreen()),
        GoRoute(
          path: '/stock',
          builder: (c, s) => const ProductListScreen(),
          routes: [
            GoRoute(path: 'new', builder: (c, s) => ProductEditScreen(prefill: s.extra is ProductPrefill ? s.extra as ProductPrefill : null)),
            GoRoute(
              path: ':id',
              builder: (c, s) => _withId(s, (id) => ProductDetailScreen(productId: id)),
              routes: [
                GoRoute(path: 'edit', builder: (c, s) => _withId(s, (id) => ProductEditScreen(productId: id))),
              ],
            ),
          ],
        ),
        GoRoute(path: '/pick-product', builder: (c, s) => const ProductPickerScreen()),
        GoRoute(path: '/scan', builder: (c, s) => const BarcodeScanScreen()),
        GoRoute(path: '/bill', builder: (c, s) => const BillingScreen()),
        GoRoute(
          path: '/bills',
          builder: (c, s) => const SalesListScreen(),
          routes: [
            GoRoute(
              path: ':id',
              builder: (c, s) =>
                  _withId(s, (id) => InvoiceScreen(saleId: id, justSaved: s.uri.queryParameters['saved'] == '1')),
            ),
          ],
        ),
        GoRoute(path: '/quick-sale', builder: (c, s) => const QuickSaleScreen()),
        GoRoute(
          path: '/purchase/new',
          builder: (c, s) => PurchaseEntryScreen(productId: int.tryParse(s.uri.queryParameters['productId'] ?? '')),
        ),
        GoRoute(path: '/purchase/photo', builder: (c, s) => const InvoicePhotoScreen()),
        GoRoute(path: '/stock-photo', builder: (c, s) => const StripPhotoScreen()),
        GoRoute(
          path: '/purchases',
          builder: (c, s) => const PurchaseListScreen(),
          routes: [
            GoRoute(path: ':id', builder: (c, s) => _withId(s, (id) => PurchaseDetailScreen(purchaseId: id))),
          ],
        ),
        GoRoute(path: '/customers', builder: (c, s) => const CustomersScreen()),
        GoRoute(path: '/suppliers', builder: (c, s) => const SuppliersScreen()),
        GoRoute(
          path: '/settings',
          builder: (c, s) => const SettingsScreen(),
          routes: [
            GoRoute(path: 'shop', builder: (c, s) => const ShopProfileScreen()),
            GoRoute(path: 'log', builder: (c, s) => const LogScreen()),
            GoRoute(
              path: 'voice',
              builder: (c, s) => const VoiceSettingsScreen(),
              routes: [
                GoRoute(path: 'teach', builder: (c, s) => const TeachNameScreen()),
                GoRoute(path: 'debug', builder: (c, s) => const VoiceDebugScreen()),
              ],
            ),
          ],
        ),
      ],
      errorBuilder: (c, s) => const _NotFound(),
    ));

class _NotFound extends StatelessWidget {
  const _NotFound();
  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(),
        body: const Center(child: Text('This page does not exist.', style: TextStyle(fontSize: 18))),
      );
}
