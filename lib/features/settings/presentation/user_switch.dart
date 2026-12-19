import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/providers.dart';
import '../../../core/db/app_database.dart';
import '../../../core/db/seed.dart';
import '../../../core/ui/feedback.dart';
import '../data/settings_repository.dart';

/// Simple PIN switch (owner / staff) so every stock change records who did it.
/// No permissions yet (out of scope for the demo).
Future<void> showSwitchUserDialog(BuildContext context, WidgetRef ref) async {
  final users = await ref.read(usersProvider.future);
  if (!context.mounted) return;
  final current = ref.read(actorProvider).userId;
  final picked = await showDialog<User>(
    context: context,
    builder: (ctx) => SimpleDialog(
      title: const Text('Who is using the app?'),
      children: [
        for (final u in users)
          ListTile(
            leading: Icon(u.role == UserRole.owner ? Icons.verified_user : Icons.person),
            title: Text(u.name, style: const TextStyle(fontSize: 18)),
            subtitle: Text(u.role == UserRole.owner ? 'Owner' : 'Staff'),
            trailing: u.id == current ? const Icon(Icons.check) : null,
            onTap: () => Navigator.pop(ctx, u),
          ),
      ],
    ),
  );
  if (picked == null || picked.id == current || !context.mounted) return;
  final pin = await _askPin(context, picked.name);
  if (pin == null || !context.mounted) return;
  if (hashPin(pin) != picked.pinHash) {
    showError(context, 'Wrong PIN');
    return;
  }
  ref.read(actorProvider.notifier).switchUser(picked.id);
  await ref.read(databaseProvider).putSetting(kSettingCurrentUser, '${picked.id}');
  if (context.mounted) showMessage(context, 'Now working as ${picked.name}');
}

Future<String?> _askPin(BuildContext context, String name) {
  final c = TextEditingController();
  return showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text('PIN for $name'),
      content: TextField(
        controller: c,
        autofocus: true,
        obscureText: true,
        keyboardType: TextInputType.number,
        inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(6)],
        style: const TextStyle(fontSize: 24, letterSpacing: 8),
        onSubmitted: (v) => Navigator.pop(ctx, v),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(ctx, c.text), child: const Text('OK')),
      ],
    ),
  );
}
