import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:voice_native/voice_native.dart';

import '../../../app/providers.dart';
import '../../../core/dates.dart';
import '../../../core/db/app_database.dart';
import '../../../core/log/app_log.dart';
import '../../../core/ui/feedback.dart';
import '../../../core/ui/inputs.dart';
import '../../voice/presentation/shop_service.dart';
import '../data/backup_service.dart';

final backupServiceProvider = FutureProvider<BackupService>((ref) async {
  final dir = (await getApplicationSupportDirectory()).path;
  return BackupService(
    ref.watch(databaseProvider),
    dbPath: p.join(dir, kDatabaseFileName),
    backupDir: p.join(dir, 'backups'),
    actor: ref.watch(actorProvider),
    freeBytes: const DeviceNative().freeBytes,
  );
});

final _localBackupsProvider = FutureProvider.autoDispose<List<File>>(
  (ref) async => (await ref.watch(backupServiceProvider.future)).localBackups(),
);

String _size(int bytes) =>
    bytes >= 1024 * 1024 ? '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB' : '${(bytes / 1024).ceil()} KB';

class BackupScreen extends ConsumerStatefulWidget {
  const BackupScreen({super.key});

  @override
  ConsumerState<BackupScreen> createState() => _BackupScreenState();
}

class _BackupScreenState extends ConsumerState<BackupScreen> {
  bool _busy = false;

  Future<void> _share(File f) => guard(context, () async {
        await SharePlus.instance.share(ShareParams(
          files: [XFile(f.path, mimeType: 'application/octet-stream')],
          text: 'ChemistVoice backup ${p.basenameWithoutExtension(f.path).replaceFirst('ChemistVoice-backup-', '')}',
        ));
      });

  Future<void> _export() async {
    setState(() => _busy = true);
    try {
      final svc = await ref.read(backupServiceProvider.future);
      if (!mounted) return;
      final f = await guard(context, svc.export);
      ref.invalidate(_localBackupsProvider);
      if (f == null) return;
      final size = _size(await f.length());
      if (!mounted) return;
      showMessage(context, 'Backup saved ($size). Now send it somewhere safe.');
      await _share(f);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _restore({File? local}) async {
    final svc = await ref.read(backupServiceProvider.future);
    if (!mounted) return;
    final Stream<List<int>> bytes;
    final int? length;
    final String name;
    if (local != null) {
      bytes = local.openRead();
      length = await local.length();
      name = p.basename(local.path);
    } else {
      final picked = await guard(context, () => FilePicker.pickFile(dialogTitle: 'Choose a ChemistVoice backup'));
      if (picked == null) return;
      bytes = picked.readAsByteStream();
      length = picked.lengthSync();
      name = picked.name;
    }
    if (!mounted) return;
    setState(() => _busy = true);
    File? staged;
    BackupInfo? info;
    try {
      staged = await guard(context, () => svc.stage(bytes, length: length));
      if (staged == null || !mounted) return;
      info = await guard(context, () => svc.inspect(staged!));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (info == null || !mounted) return;
    final ok = await _confirm(name, info);
    if (!ok || !mounted) return;

    setState(() => _busy = true);
    final kept = await guard(context, () async {
      try {
        await ShopService.stop(); // the shop-mode service must not hold the old data
      } catch (e) {
        AppLog.warn('Could not stop shop service before restore: $e');
      }
      return svc.prepareRestore(staged!, info!);
    });
    if (kept == null) {
      if (mounted) setState(() => _busy = false);
      return;
    }
    final db = ref.read(databaseProvider);
    final dbPath = svc.dbPath;
    final file = staged;
    ref.read(appRestartProvider)(() async {
      await db.close();
      if (!await waitForDatabaseServerExit()) {
        return 'Could not restore: the old data is still in use. Close the app fully and try again.';
      }
      await BackupService.swapIn(file, dbPath);
      return 'Backup restored. Your previous data was kept as ${p.basename(kept)}.';
    });
  }

  Future<bool> _confirm(String name, BackupInfo info) async {
    final r = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Replace all data on this phone?'),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(name, style: const TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 8),
            Text('${info.products} medicines · ${info.sales} bills · ${info.customers} customers'),
            if (info.lastActivity != null) Text('Last entry: ${formatDateTime(info.lastActivity!)}'),
            Text('Size: ${_size(info.sizeBytes)}'),
            const SizedBox(height: 8),
            if (!info.auditOk)
              const Text('Warning: the audit log inside this file does not verify. It may have been edited outside the app.',
                  style: TextStyle(color: kDangerColor)),
            const SizedBox(height: 8),
            const Text('Everything now on this phone will be replaced by this backup. '
                'A copy of the current data is kept first, so you can go back.'),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: kDangerColor),
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Restore'),
          ),
        ],
      ),
    );
    return r ?? false;
  }

  @override
  Widget build(BuildContext context) {
    final local = ref.watch(_localBackupsProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('Backup and restore')),
      body: AbsorbPointer(
        absorbing: _busy,
        child: ListView(padding: const EdgeInsets.all(12), children: [
          if (_busy) const LinearProgressIndicator(),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                const Text('All bills, stock, customers, udhar and the audit log in one file. '
                    'Send it to WhatsApp, Google Drive or a computer. Photos and voice clips are not included.',
                    style: TextStyle(fontSize: 15)),
                const SizedBox(height: 12),
                FilledButton.icon(
                  onPressed: _busy ? null : _export,
                  icon: const Icon(Icons.backup),
                  label: const Text('Make backup and send'),
                ),
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: _busy ? null : () => _restore(),
                  icon: const Icon(Icons.settings_backup_restore),
                  label: const Text('Restore from a file'),
                ),
              ]),
            ),
          ),
          const Padding(
            padding: EdgeInsets.fromLTRB(4, 16, 4, 4),
            child: Text('Backups on this phone', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
          ),
          ...local.when(
            loading: () => [const LinearProgressIndicator()],
            error: (e, _) => [Text('$e')],
            data: (files) => files.isEmpty
                ? [const Padding(padding: EdgeInsets.all(8), child: Text('None yet.'))]
                : [
                    for (final f in files)
                      Card(
                        child: ListTile(
                          leading: Icon(p.basename(f.path).startsWith('before-restore') ? Icons.history : Icons.save),
                          title: Text(p.basenameWithoutExtension(f.path)),
                          subtitle: Text(_size(f.lengthSync())),
                          trailing: PopupMenuButton<String>(
                            onSelected: (v) => v == 'share' ? _share(f) : _restore(local: f),
                            itemBuilder: (_) => const [
                              PopupMenuItem(value: 'share', child: Text('Send')),
                              PopupMenuItem(value: 'restore', child: Text('Restore this')),
                            ],
                          ),
                        ),
                      ),
                  ],
          ),
        ]),
      ),
    );
  }
}
