import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/audit/audit_logger.dart';
import '../core/db/app_database.dart';
import '../features/inventory/data/inventory_service.dart';

/// Overridden in main() with the opened database.
final databaseProvider = Provider<AppDatabase>(
  (ref) => throw UnimplementedError('databaseProvider must be overridden'),
);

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
