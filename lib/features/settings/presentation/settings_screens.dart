import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:share_plus/share_plus.dart';

import '../../../app/providers.dart';
import '../../../core/audit/audit_logger.dart';
import '../../../core/log/app_log.dart';
import '../../../core/ui/feedback.dart';
import '../domain/shop_profile.dart';
import 'user_switch.dart';

class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key});

  Future<void> _verifyChain(BuildContext context, WidgetRef ref) async {
    final r = await guard(context, () => AuditLogger(ref.read(databaseProvider)).verify());
    if (r == null || !context.mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        icon: Icon(r.ok ? Icons.verified : Icons.gpp_bad, color: r.ok ? Colors.green : Colors.red, size: 40),
        title: Text(r.ok ? 'Audit log is intact' : 'Audit log was changed'),
        content: Text(r.ok
            ? 'All ${r.checked} records checked. None has been edited or removed.'
            : 'Record #${r.firstBadId} does not match. The ${r.checked} records before it are fine.'),
        actions: [FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('OK'))],
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final user = ref.watch(currentUserProvider).value;
    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: ListView(children: [
        ListTile(
          leading: const Icon(Icons.store),
          title: const Text('Shop details'),
          subtitle: const Text('Name, address, GSTIN and drug licence on bills'),
          onTap: () => context.push('/settings/shop'),
        ),
        ListTile(
          leading: const Icon(Icons.mic),
          title: const Text('Voice'),
          subtitle: const Text('Speech model, shop mode, teach names'),
          onTap: () => context.push('/settings/voice'),
        ),
        ListTile(
          leading: const Icon(Icons.switch_account),
          title: const Text('Switch user'),
          subtitle: Text('Now: ${user?.name ?? '-'}'),
          onTap: () => showSwitchUserDialog(context, ref),
        ),
        ListTile(
          leading: const Icon(Icons.backup),
          title: const Text('Backup and restore'),
          subtitle: const Text('Save all data as one file, or bring it back'),
          onTap: () => context.push('/settings/backup'),
        ),
        ListTile(
          leading: const Icon(Icons.policy),
          title: const Text('Audit log'),
          subtitle: const Text('Every change: who, when, voice or photo'),
          onTap: () => context.push('/audit'),
        ),
        ListTile(
          leading: const Icon(Icons.campaign),
          title: const Text('Batch recall'),
          subtitle: const Text('Find every bill and customer for a batch number'),
          onTap: () => context.push('/recall'),
        ),
        ListTile(
          leading: const Icon(Icons.verified),
          title: const Text('Verify audit chain'),
          subtitle: const Text('Check that no stock record was edited or deleted'),
          onTap: () => _verifyChain(context, ref),
        ),
        ListTile(
          leading: const Icon(Icons.article),
          title: const Text('App log'),
          subtitle: const Text('Errors and events saved on this phone'),
          onTap: () => context.push('/settings/log'),
        ),
        const ListTile(
          leading: Icon(Icons.info_outline),
          title: Text('ChemistVoice demo'),
          subtitle: Text('Works fully offline. All data stays on this phone.'),
        ),
      ]),
    );
  }
}

class ShopProfileScreen extends ConsumerStatefulWidget {
  const ShopProfileScreen({super.key});

  @override
  ConsumerState<ShopProfileScreen> createState() => _ShopProfileScreenState();
}

class _ShopProfileScreenState extends ConsumerState<ShopProfileScreen> {
  final _name = TextEditingController();
  final _address = TextEditingController();
  final _phone = TextEditingController();
  final _gstin = TextEditingController();
  final _dl = TextEditingController();
  final _prefix = TextEditingController();
  final _footer = TextEditingController();
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    ref.read(settingsRepositoryProvider).shopProfile().then((p) {
      if (!mounted) return;
      _name.text = p.name;
      _address.text = p.address;
      _phone.text = p.phone;
      _gstin.text = p.gstin;
      _dl.text = p.dlNumbers;
      _prefix.text = p.invoicePrefix;
      _footer.text = p.footer;
      setState(() => _loading = false);
    });
  }

  Future<void> _save() async {
    if (_name.text.trim().isEmpty) return showError(context, 'Shop name is required');
    final ok = await guard(context, () async {
      await ref.read(settingsRepositoryProvider).saveShopProfile(ShopProfile(
            name: _name.text.trim(),
            address: _address.text.trim(),
            phone: _phone.text.trim(),
            gstin: _gstin.text.trim().toUpperCase(),
            dlNumbers: _dl.text.trim(),
            invoicePrefix: _prefix.text,
            footer: _footer.text.trim(),
          ));
      return true;
    }, success: 'Shop details saved');
    ref.invalidate(shopProfileProvider);
    if (ok == true && mounted) context.pop();
  }

  @override
  Widget build(BuildContext context) {
    Widget field(TextEditingController c, String label, {String? hint, int lines = 1, TextCapitalization caps = TextCapitalization.sentences}) =>
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: TextField(
            controller: c,
            maxLines: lines,
            textCapitalization: caps,
            decoration: InputDecoration(labelText: label, hintText: hint),
          ),
        );
    return Scaffold(
      appBar: AppBar(title: const Text('Shop details')),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: FilledButton(onPressed: _loading ? null : _save, child: const Text('Save')),
        ),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(padding: const EdgeInsets.all(16), children: [
              field(_name, 'Shop name *', caps: TextCapitalization.words),
              field(_address, 'Address', lines: 2),
              field(_phone, 'Phone'),
              field(_gstin, 'GSTIN', hint: 'Leave empty if not registered', caps: TextCapitalization.characters),
              field(_dl, 'Drug licence no(s).', hint: '20B/..., 21B/...', caps: TextCapitalization.characters),
              field(_prefix, 'Bill number prefix', hint: 'Up to 4 letters, e.g. SMS', caps: TextCapitalization.characters),
              field(_footer, 'Note at the bottom of bills', lines: 2),
            ]),
    );
  }
}

class LogScreen extends StatefulWidget {
  const LogScreen({super.key});

  @override
  State<LogScreen> createState() => _LogScreenState();
}

class _LogScreenState extends State<LogScreen> {
  late Future<String> _text = AppLog.read();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('App log'),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            icon: const Icon(Icons.refresh),
            onPressed: () => setState(() => _text = AppLog.read()),
          ),
          IconButton(
            tooltip: 'Share log',
            icon: const Icon(Icons.share),
            onPressed: () => guard(context, () async {
              final p = AppLog.path;
              if (p == null || !File(p).existsSync()) throw StateError('No log file yet');
              await SharePlus.instance.share(ShareParams(files: [XFile(p, mimeType: 'text/plain')]));
            }),
          ),
        ],
      ),
      body: FutureBuilder<String>(
        future: _text,
        builder: (ctx, snap) => snap.hasData
            ? SingleChildScrollView(
                padding: const EdgeInsets.all(12),
                child: SelectableText(snap.data!, style: const TextStyle(fontFamily: 'monospace', fontSize: 12)),
              )
            : const Center(child: CircularProgressIndicator()),
      ),
    );
  }
}
