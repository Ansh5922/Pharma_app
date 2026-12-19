import 'package:drift/drift.dart' show TableOrViewStatements;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'app/providers.dart';
import 'core/audit/audit_logger.dart';
import 'core/db/app_database.dart';
import 'core/db/seed.dart';

// M1 bootstrap: opens the database, seeds on first launch, and shows a status
// screen. Navigation, theming and the real screens arrive in M2.
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final db = AppDatabase();
  final seeder = Seeder(db);
  final deviceId = await seeder.ensureDeviceId();
  await seeder.ensureUsers();
  await seeder.seedProducts(await rootBundle.loadString('assets/seed/medicines.json'));
  final owner = await (db.select(db.users)..where((u) => u.role.equalsValue(UserRole.owner)))
      .getSingle();

  runApp(ProviderScope(
    overrides: [
      databaseProvider.overrideWithValue(db),
      actorProvider.overrideWith(() => ActorNotifier(ActorContext(userId: owner.id, deviceId: deviceId))),
    ],
    child: const ChemistVoiceApp(),
  ));
}

class ChemistVoiceApp extends StatelessWidget {
  const ChemistVoiceApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'ChemistVoice',
        theme: ThemeData(colorSchemeSeed: Colors.teal, useMaterial3: true),
        home: const _StatusScreen(),
      );
}

class _StatusScreen extends ConsumerWidget {
  const _StatusScreen();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final db = ref.watch(databaseProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('ChemistVoice')),
      body: Center(
        child: FutureBuilder<int>(
          future: db.products.count().getSingle(),
          builder: (context, snap) => Text(
            snap.hasData ? '${snap.data} medicines loaded' : 'Loading…',
            style: Theme.of(context).textTheme.headlineSmall,
          ),
        ),
      ),
    );
  }
}
