import 'dart:io';
import 'dart:math';

import 'package:chemist_voice/core/audit/audit_logger.dart';
import 'package:chemist_voice/core/db/app_database.dart';
import 'package:chemist_voice/core/db/seed.dart';
import 'package:chemist_voice/features/backup/data/backup_service.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory dir;
  late String dbPath;
  late AppDatabase db;
  late ActorContext actor;
  late BackupService svc;
  var clock = DateTime(2026, 12, 19, 10);

  AppDatabase open(File f) => AppDatabase(NativeDatabase(f));

  Future<int> addProduct(String name) =>
      db.into(db.products).insert(ProductsCompanion.insert(name: name, nameNorm: name.toLowerCase(), form: 'tablet'));

  Future<int> productCount(AppDatabase d) => d.products.count().getSingle();

  setUp(() async {
    clock = DateTime(2026, 12, 19, 10);
    dir = await Directory.systemTemp.createTemp('backup');
    dbPath = p.join(dir.path, kDatabaseFileName);
    db = open(File(dbPath));
    final seeder = Seeder(db);
    await seeder.ensureUsers();
    final device = await seeder.ensureDeviceId();
    final owner = await (db.select(db.users)..where((u) => u.role.equalsValue(UserRole.owner))).getSingle();
    actor = ActorContext(userId: owner.id, deviceId: device);
    svc = BackupService(db, dbPath: dbPath, backupDir: p.join(dir.path, 'backups'), actor: actor, opener: open, clock: () => clock);
  });

  tearDown(() async {
    try {
      await db.close();
    } catch (_) {}
    await dir.delete(recursive: true);
  });

  test('export writes one checked file and audits it', () async {
    await addProduct('Dolo');
    final f = await svc.export();
    expect(p.basename(f.path), 'ChemistVoice-backup-2026-12-19-100000.sqlite');
    final info = await svc.inspect(f);
    expect(info.products, 1);
    expect(info.auditOk, isTrue);
    expect(info.schemaVersion, db.schemaVersion);
    final audit = await (db.select(db.auditLog)..where((a) => a.action.equals('backup.export'))).getSingle();
    expect(audit.entityId, p.basename(f.path));
    expect((await svc.localBackups()).single.path, f.path);
    await expectLater(svc.export(), throwsA(isA<BackupException>()), reason: 'never overwrites a backup');
  });

  test('restore brings back exactly the backed-up data and keeps the replaced data', () async {
    await addProduct('Dolo');
    final backup = await svc.export();
    await addProduct('Added after backup');
    expect(await productCount(db), 2);

    final staged = await svc.stage(backup.openRead(), length: await backup.length());
    final info = await svc.inspect(staged);
    clock = clock.add(const Duration(minutes: 5));
    final kept = await svc.prepareRestore(staged, info);
    await db.close();
    await BackupService.swapIn(staged, dbPath);

    db = open(File(dbPath));
    expect(await productCount(db), 1);
    await BackupService.recordPendingRestore(db, actor, p.join(dir.path, 'backups'));
    await BackupService.recordPendingRestore(db, actor, p.join(dir.path, 'backups')); // once only
    expect(await (db.select(db.auditLog)..where((a) => a.action.equals('backup.restored'))).get(), hasLength(1));
    expect((await AuditLogger(db).verify()).ok, isTrue);

    final before = open(File(kept));
    addTearDown(before.close);
    expect(await productCount(before), 2, reason: 'the replaced data is kept, nothing deleted');
    final restoreAudit = await (before.select(before.auditLog)..where((a) => a.action.equals('backup.restore'))).get();
    expect(restoreAudit.length, 1);
    expect(await staged.exists(), isFalse);
  });

  test('rejects files that are not backups, damaged, or from a newer app', () async {
    final junk = File(p.join(dir.path, 'photo.jpg'));
    await junk.writeAsBytes(List.generate(4096, (i) => Random(1).nextInt(256)));
    await expectLater(svc.inspect(junk), throwsA(isA<BackupException>()));

    // A valid SQLite file with a schema version but none of our tables.
    final raw = NativeDatabase(File(p.join(dir.path, 'plain.sqlite')));
    final plain = _Plain(raw);
    await plain.customStatement('CREATE TABLE notes(x)');
    await plain.close();
    await expectLater(svc.inspect(File(p.join(dir.path, 'plain.sqlite'))),
        throwsA(isA<BackupException>().having((e) => e.message, 'm', contains('not a ChemistVoice backup'))));

    final good = await svc.export();
    final newer = File(p.join(dir.path, 'newer.sqlite'));
    await good.copy(newer.path);
    final n = open(newer);
    await n.customStatement('PRAGMA user_version = 99');
    await n.close();
    await expectLater(svc.inspect(newer),
        throwsA(isA<BackupException>().having((e) => e.message, 'm', contains('newer version'))));

    final cut = File(p.join(dir.path, 'cut.sqlite'));
    final bytes = await good.readAsBytes();
    await cut.writeAsBytes(bytes.sublist(0, bytes.length ~/ 2));
    await expectLater(svc.inspect(cut), throwsA(isA<BackupException>()));
  });

  test('refuses to back up when storage is almost full', () async {
    final tight = BackupService(db,
        dbPath: dbPath, backupDir: p.join(dir.path, 'backups'), freeBytes: (_) async => 1024, opener: open);
    await expectLater(tight.export(), throwsA(isA<BackupException>().having((e) => e.message, 'm', contains('storage'))));
  });
}

/// Minimal database over a raw executor, for writing a non-ChemistVoice file.
class _Plain extends GeneratedDatabase {
  _Plain(super.e);
  @override
  Iterable<TableInfo<Table, dynamic>> get allTables => const [];
  @override
  int get schemaVersion => 1;
}
