import 'dart:ui' show IsolateNameServer;

import 'package:drift/drift.dart';
import 'package:drift_flutter/drift_flutter.dart';
import 'package:path_provider/path_provider.dart';

import 'enums.dart';
import 'tables.dart';

export 'enums.dart';

part 'app_database.g.dart';

const kDatabaseName = 'chemist_voice';

/// File name drift_flutter gives the database inside the app support directory.
const kDatabaseFileName = '$kDatabaseName.sqlite';

/// After [AppDatabase.close], drift_flutter's shared server isolate shuts down
/// asynchronously and then unregisters this port name (drift_flutter 0.3.x,
/// `portName()` in src/native.dart, not exported). Waiting for it guarantees
/// that the next open really opens the file on disk again (needed by restore).
Future<bool> waitForDatabaseServerExit({Duration timeout = const Duration(seconds: 5)}) async {
  final end = DateTime.now().add(timeout);
  while (IsolateNameServer.lookupPortByName('drift-db/$kDatabaseName') != null) {
    if (DateTime.now().isAfter(end)) return false;
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
  return true;
}

@DriftDatabase(tables: [
  Users,
  Products,
  PackLevels,
  Batches,
  StockMovements,
  Suppliers,
  Customers,
  Purchases,
  PurchaseItems,
  Sales,
  SaleItems,
  KhataEntries,
  VoiceAliases,
  Settings,
  AuditLog,
])
class AppDatabase extends _$AppDatabase {
  AppDatabase([QueryExecutor? executor]) : super(executor ?? _openConnection());

  @override
  int get schemaVersion => 1;

  static QueryExecutor _openConnection() => driftDatabase(
        name: kDatabaseName,
        native: const DriftNativeOptions(
          databaseDirectory: getApplicationSupportDirectory,
          shareAcrossIsolates: true,
        ),
      );

  /// Tables that are append-only ledgers. Any UPDATE/DELETE aborts.
  static const appendOnlyTables = ['stock_movements', 'audit_log', 'khata_entries'];

  @override
  MigrationStrategy get migration => MigrationStrategy(
        onCreate: (m) async {
          await m.createAll();
          await _createAppendOnlyTriggers();
        },
        onUpgrade: (m, from, to) async {
          // Future schema changes: add `if (from < 2) { ... }` blocks here and
          // generate step-by-step helpers with `dart run drift_dev make-migrations`.
        },
        beforeOpen: (details) async {
          await customStatement('PRAGMA foreign_keys = ON');
        },
      );

  Future<void> _createAppendOnlyTriggers() async {
    for (final t in appendOnlyTables) {
      await customStatement('''
CREATE TRIGGER IF NOT EXISTS trg_${t}_no_update BEFORE UPDATE ON $t
BEGIN SELECT RAISE(ABORT, '$t is append-only'); END''');
      await customStatement('''
CREATE TRIGGER IF NOT EXISTS trg_${t}_no_delete BEFORE DELETE ON $t
BEGIN SELECT RAISE(ABORT, '$t is append-only'); END''');
    }
  }

  // ---------------------------------------------------------------- settings

  Future<String?> getSetting(String key) async {
    final row = await (select(settings)..where((s) => s.key.equals(key)))
        .getSingleOrNull();
    return row?.value;
  }

  Future<void> putSetting(String key, String value) => into(settings)
      .insertOnConflictUpdate(SettingsCompanion.insert(key: key, value: value));
}
