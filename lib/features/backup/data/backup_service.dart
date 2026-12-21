import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:path/path.dart' as p;

import '../../../core/audit/audit_logger.dart';
import '../../../core/db/app_database.dart';
import '../../../core/log/app_log.dart';

class BackupException implements Exception {
  const BackupException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// What a backup file contains, read before restoring it.
class BackupInfo {
  const BackupInfo({
    required this.schemaVersion,
    required this.products,
    required this.sales,
    required this.customers,
    required this.lastActivity,
    required this.auditOk,
    required this.auditRows,
    required this.sizeBytes,
  });
  final int schemaVersion;
  final int products;
  final int sales;
  final int customers;
  final DateTime? lastActivity;

  /// False if the audit chain in the file does not verify (edited outside the app).
  final bool auditOk;
  final int auditRows;
  final int sizeBytes;
}

/// Opens a database file for inspection. Tests use an in-isolate connection.
typedef BackupOpener = AppDatabase Function(File file);

AppDatabase _openInBackground(File f) => AppDatabase(NativeDatabase.createInBackground(f));

/// Single-file backup and restore of the shop database.
///
/// Export: `VACUUM INTO` writes a consistent, compact copy while the app keeps
/// running. Restore: the chosen file is copied into app storage, checked
/// (SQLite header, schema version, integrity, required tables, audit chain),
/// then — only after the live database is closed — swapped in. The data it
/// replaces is kept as a "before restore" backup; nothing is deleted.
/// Photos and voice clips are not part of the backup (evidence paths stay in
/// the audit log).
class BackupService {
  BackupService(
    this.db, {
    required this.dbPath,
    required this.backupDir,
    this.actor,
    this.freeBytes,
    BackupOpener? opener,
    DateTime Function()? clock,
  })  : _open = opener ?? _openInBackground,
        _clock = clock ?? DateTime.now;

  final AppDatabase db;
  final String dbPath;
  final String backupDir;
  final ActorContext? actor;
  final Future<int> Function(String path)? freeBytes;
  final BackupOpener _open;
  final DateTime Function() _clock;

  static const _header = 'SQLite format 3\u0000';
  static const _requiredTables = [
    'users', 'products', 'batches', 'stock_movements', 'sales', 'sale_items', 'khata_entries', 'audit_log', 'settings',
  ];
  static const kStagedName = 'restore-incoming.sqlite';

  String _stamp() {
    final d = _clock();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${d.year}-${two(d.month)}-${two(d.day)}-${two(d.hour)}${two(d.minute)}${two(d.second)}';
  }

  Future<void> _ensureSpace(int needed) async {
    final f = freeBytes;
    if (f == null) return;
    try {
      final free = await f(backupDir);
      if (free > 0 && free < needed + 20 * 1024 * 1024) {
        throw const BackupException('Phone storage is almost full. Free some space and try again.');
      }
    } on BackupException {
      rethrow;
    } catch (_) {
      // Unknown free space: try anyway; write errors are reported below.
    }
  }

  Future<String> _vacuumInto(String name) async {
    await Directory(backupDir).create(recursive: true);
    final target = p.join(backupDir, name);
    final f = File(target);
    if (await f.exists()) throw BackupException('A backup named $name already exists');
    final size = await File(dbPath).exists() ? await File(dbPath).length() : 0;
    await _ensureSpace(size);
    try {
      await db.customStatement('VACUUM INTO ?', [target]);
    } catch (e) {
      AppLog.error('Backup write failed', e);
      if (await f.exists()) await f.delete();
      throw const BackupException('Could not write the backup. Is the phone storage full?');
    }
    return target;
  }

  /// Writes a backup file and returns it. Audited.
  Future<File> export() async {
    final path = await _vacuumInto('ChemistVoice-backup-${_stamp()}.sqlite');
    final info = await inspect(File(path));
    if (actor != null) {
      await AuditLogger(db, clock: _clock).append(actor!, AuditEntryData(
        action: 'backup.export',
        entity: 'database',
        entityId: p.basename(path),
        source: StockSource.manual.name,
        after: {'bytes': info.sizeBytes, 'products': info.products, 'sales': info.sales},
      ));
    }
    AppLog.info('Backup written: ${p.basename(path)} (${info.sizeBytes} bytes)');
    return File(path);
  }

  /// Backups made on this phone, newest first.
  Future<List<File>> localBackups() async {
    final d = Directory(backupDir);
    if (!await d.exists()) return [];
    final files = await d
        .list()
        .where((e) => e is File && e.path.endsWith('.sqlite') && p.basename(e.path) != kStagedName)
        .cast<File>()
        .toList();
    files.sort((a, b) => p.basename(b.path).compareTo(p.basename(a.path)));
    return files;
  }

  /// Copies a chosen backup into app storage (streamed, never fully in memory).
  Future<File> stage(Stream<List<int>> bytes, {int? length}) async {
    await Directory(backupDir).create(recursive: true);
    await _ensureSpace(length ?? 0);
    final f = File(p.join(backupDir, kStagedName));
    if (await f.exists()) await f.delete(); // our own scratch copy
    final sink = f.openWrite();
    try {
      await sink.addStream(bytes);
      await sink.flush();
    } catch (e) {
      AppLog.error('Could not copy backup', e);
      throw const BackupException('Could not read that file. Pick the backup again.');
    } finally {
      await sink.close();
    }
    return f;
  }

  /// Checks a backup file without changing the live database.
  Future<BackupInfo> inspect(File file) async {
    if (!await file.exists()) throw const BackupException('Backup file not found');
    final size = await file.length();
    final raf = await file.open();
    final Uint8List head;
    try {
      head = await raf.read(100);
    } finally {
      await raf.close();
    }
    if (head.length < 100 || String.fromCharCodes(head.sublist(0, 16)) != _header) {
      throw const BackupException('This is not a ChemistVoice backup file.');
    }
    final version = ByteData.sublistView(head, 60, 64).getUint32(0);
    if (version == 0) throw const BackupException('This is not a ChemistVoice backup file.');
    if (version > db.schemaVersion) {
      throw const BackupException('This backup was made by a newer version of the app. Update the app first.');
    }
    final copy = _open(file);
    try {
      final ok = await copy.customSelect('PRAGMA integrity_check').get();
      if (ok.isEmpty || ok.first.data.values.first != 'ok') {
        throw const BackupException('The backup file is damaged.');
      }
      final tables = (await copy.customSelect("SELECT name FROM sqlite_master WHERE type = 'table'").get())
          .map((r) => r.read<String>('name'))
          .toSet();
      final missing = _requiredTables.where((t) => !tables.contains(t)).toList();
      if (missing.isNotEmpty) throw const BackupException('This is not a ChemistVoice backup file.');
      Future<int> count(String t) async =>
          (await copy.customSelect('SELECT COUNT(*) AS n FROM $t').getSingle()).read<int>('n');
      final last = await copy.customSelect('SELECT MAX(created_at_ms) AS t FROM audit_log').getSingle();
      final chain = await AuditLogger(copy).verify();
      return BackupInfo(
        schemaVersion: version,
        products: await count('products'),
        sales: await count('sales'),
        customers: await count('customers'),
        lastActivity: last.readNullable<int>('t') == null
            ? null
            : DateTime.fromMillisecondsSinceEpoch(last.read<int>('t'), isUtc: true).toLocal(),
        auditOk: chain.ok,
        auditRows: chain.checked,
        sizeBytes: size,
      );
    } on BackupException {
      rethrow;
    } catch (e) {
      AppLog.error('Backup check failed', e);
      throw const BackupException('The backup file is damaged or not a ChemistVoice backup.');
    } finally {
      await copy.close();
    }
  }

  /// Step 1 of a restore, with the live database still open: logs the
  /// restore in the current audit chain, then keeps a copy of the current
  /// data (including that log entry).
  Future<String> prepareRestore(File staged, BackupInfo info) async {
    final name = 'before-restore-${_stamp()}.sqlite';
    if (actor != null) {
      await AuditLogger(db, clock: _clock).append(actor!, AuditEntryData(
        action: 'backup.restore',
        entity: 'database',
        entityId: name,
        source: StockSource.manual.name,
        before: {'keptAs': name},
        after: {'products': info.products, 'sales': info.sales, 'auditOk': info.auditOk},
      ));
    }
    return _vacuumInto(name);
  }

  /// Step 2, after the live database is CLOSED: swaps the staged file in.
  /// Static so it does not touch [db].
  static Future<void> swapIn(File staged, String dbPath) async {
    for (final suffix in ['-journal', '-wal', '-shm']) {
      final f = File('$dbPath$suffix');
      if (await f.exists()) await f.delete(); // belongs to the closed database, already kept above
    }
    await staged.rename(dbPath);
    await File(p.join(p.dirname(staged.path), _markerName)).writeAsString(DateTime.now().toIso8601String(), flush: true);
    AppLog.info('Database restored from backup');
  }

  static const _markerName = 'restored.marker';

  /// Called at boot with the (restored) database open: records the restore
  /// in that database's own audit chain, once.
  static Future<void> recordPendingRestore(AppDatabase db, ActorContext actor, String backupDir) async {
    final marker = File(p.join(backupDir, _markerName));
    try {
      if (!await marker.exists()) return;
      final at = await marker.readAsString();
      await AuditLogger(db).append(actor, AuditEntryData(
        action: 'backup.restored',
        entity: 'database',
        entityId: kDatabaseFileName,
        source: StockSource.manual.name,
        after: {'restoredAt': at},
      ));
      await marker.delete();
    } catch (e, st) {
      AppLog.error('Could not record the restore', e, st);
    }
  }
}
