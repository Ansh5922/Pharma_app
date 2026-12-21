import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/audit/audit_logger.dart';
import '../core/db/app_database.dart';
import '../features/billing/data/billing_service.dart';
import '../features/inventory/data/inventory_service.dart';
import '../features/inventory/data/product_repository.dart';
import '../features/inventory/domain/product_search.dart';
import '../features/parties/data/party_repository.dart';
import '../features/purchase/data/purchase_repository.dart';
import '../features/settings/data/settings_repository.dart';
import '../features/settings/domain/shop_profile.dart';

/// Overridden in main() with the opened database.
final databaseProvider = Provider<AppDatabase>(
  (ref) => throw UnimplementedError('databaseProvider must be overridden'),
);

/// Restarts the app in place: the UI is torn down, [between] runs (it must
/// close the database first if it touches the file), then the app boots
/// again. Overridden by BootApp.
final appRestartProvider = Provider<void Function(Future<String?> Function() between)>(
  (ref) => (_) => throw UnimplementedError('appRestartProvider must be overridden'),
);

/// One-off message shown after boot (e.g. the result of a restore).
final bootNoticeProvider = Provider<String?>((ref) => null);

/// Current device + user. Seeded in main(); changed by the PIN switch.
class ActorNotifier extends Notifier<ActorContext> {
  ActorNotifier([this._initial]);
  final ActorContext? _initial;

  @override
  ActorContext build() =>
      _initial ?? (throw UnimplementedError('actorProvider must be overridden'));

  void switchUser(int userId) =>
      state = ActorContext(userId: userId, deviceId: state.deviceId);
}

final actorProvider = NotifierProvider<ActorNotifier, ActorContext>(ActorNotifier.new);

/// The single writer of stock. Rebuilt when the acting user changes.
final inventoryServiceProvider = Provider<InventoryService>(
  (ref) => InventoryService(ref.watch(databaseProvider), ref.watch(actorProvider)),
);

final productRepositoryProvider = Provider<ProductRepository>(
  (ref) => ProductRepository(ref.watch(databaseProvider), ref.watch(actorProvider)),
);

final billingServiceProvider = Provider<BillingService>(
  (ref) => BillingService(ref.watch(databaseProvider), ref.watch(inventoryServiceProvider)),
);

final partyRepositoryProvider = Provider<PartyRepository>(
  (ref) => PartyRepository(ref.watch(databaseProvider), ref.watch(actorProvider)),
);

final purchaseRepositoryProvider = Provider<PurchaseRepository>(
  (ref) => PurchaseRepository(ref.watch(databaseProvider)),
);

final settingsRepositoryProvider = Provider<SettingsRepository>(
  (ref) => SettingsRepository(ref.watch(databaseProvider)),
);

final shopProfileProvider = FutureProvider<ShopProfile>(
  (ref) => ref.watch(settingsRepositoryProvider).shopProfile(),
);

/// In-memory product search index. Invalidate after adding/editing products.
final productIndexProvider = FutureProvider<ProductSearchIndex>((ref) {
  final db = ref.watch(databaseProvider);
  // Reads only; any actor works for loading.
  return ProductRepository(db, const ActorContext(userId: 0, deviceId: '')).loadSearchIndex();
});

final currentUserProvider = FutureProvider<User?>((ref) {
  final db = ref.watch(databaseProvider);
  final id = ref.watch(actorProvider).userId;
  return (db.select(db.users)..where((u) => u.id.equals(id))).getSingleOrNull();
});

final usersProvider = FutureProvider<List<User>>((ref) {
  final db = ref.watch(databaseProvider);
  return (db.select(db.users)..where((u) => u.active.equals(true))).get();
});

/// Roboto (bundled, has the ₹ glyph) for invoices: (regular, bold).
final invoiceFontBytesProvider = FutureProvider<(ByteData, ByteData)>((ref) async => (
      await rootBundle.load('assets/fonts/Roboto-Regular.ttf'),
      await rootBundle.load('assets/fonts/Roboto-Bold.ttf'),
    ));

/// Today's bills total for the home screen; refreshed after each sale.
final todaySalesProvider = FutureProvider<(int, int)>(
  (ref) => ref.watch(billingServiceProvider).todaySummary(),
);
