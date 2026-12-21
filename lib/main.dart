import 'dart:async';

import 'package:drift/drift.dart' show TableOrViewStatements;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'app/providers.dart';
import 'app/router.dart';
import 'app/theme.dart';
import 'core/audit/audit_logger.dart';
import 'core/db/app_database.dart';
import 'core/db/seed.dart';
import 'core/log/app_log.dart';
import 'features/alerts/presentation/alerts_screen.dart';
import 'features/backup/data/backup_service.dart';
import 'features/settings/data/settings_repository.dart';
import 'features/voice/presentation/voice_overlay.dart';
import 'features/voice/presentation/voice_providers.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    await AppLog.init(await getApplicationSupportDirectory());
  } catch (_) {
    // Logging is best effort; never block startup on it.
  }
  AppLog.installGlobalHandlers();
  runApp(const BootApp());
}

class BootResult {
  const BootResult(this.db, this.deviceId, this.userId);
  final AppDatabase db;
  final String deviceId;
  final int userId;
}

/// Opens the database, seeds the catalogue on first launch, restores the last user.
Future<BootResult> boot({AppDatabase? database, String? seedJson}) async {
  final db = database ?? AppDatabase();
  try {
    final seeder = Seeder(db);
    final deviceId = await seeder.ensureDeviceId();
    await seeder.ensureUsers();
    await seeder.seedProducts(seedJson ?? await rootBundle.loadString('assets/seed/medicines.json'));
    final saved = int.tryParse(await db.getSetting(kSettingCurrentUser) ?? '');
    final users = await db.users.select().get();
    final user = users.where((u) => u.id == saved && u.active).firstOrNull ??
        users.firstWhere((u) => u.role == UserRole.owner);
    AppLog.info('Started. user=${user.id}');
    if (database == null) {
      final support = await getApplicationSupportDirectory();
      await BackupService.recordPendingRestore(
          db, ActorContext(userId: user.id, deviceId: deviceId), p.join(support.path, 'backups'));
    }
    // Audio evidence is kept 90 days; transcripts stay in the audit log.
    if (database == null) {
      unawaited(getApplicationSupportDirectory()
          .then((d) => purgeVoiceClips(VoicePaths(models: '', clips: '${d.path}/voice_clips')))
          .catchError((Object e) => AppLog.warn('Clip purge failed: $e')));
    }
    return BootResult(db, deviceId, user.id);
  } catch (e, st) {
    AppLog.error('Startup failed', e, st);
    await db.close();
    rethrow;
  }
}

class BootApp extends StatefulWidget {
  const BootApp({super.key});

  @override
  State<BootApp> createState() => _BootAppState();
}

class _BootAppState extends State<BootApp> {
  late Future<BootResult> _boot = boot();
  int _generation = 0;
  String? _notice;

  /// Used by restore: drop the whole provider tree, wait for it to be gone,
  /// run [between] (close DB, swap file), then boot again.
  void _restart(Future<String?> Function() between) {
    setState(() {
      _generation++;
      _notice = null;
      _boot = () async {
        await Future<void>.delayed(const Duration(milliseconds: 400));
        try {
          _notice = await between();
        } catch (e, st) {
          AppLog.error('Restart step failed', e, st);
          _notice = 'Restore failed: $e. Your data was not changed.';
        }
        return boot();
      }();
    });
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<BootResult>(
        future: _boot,
        builder: (context, snap) {
          if (snap.hasError) {
            return MaterialApp(
              theme: buildTheme(),
              home: _BootError(onRetry: () => setState(() => _boot = boot())),
            );
          }
          if (!snap.hasData) return MaterialApp(theme: buildTheme(), home: const _Splash());
          final b = snap.data!;
          return ProviderScope(
            key: ValueKey(_generation),
            overrides: [
              appRestartProvider.overrideWithValue(_restart),
              bootNoticeProvider.overrideWithValue(_notice),
              databaseProvider.overrideWithValue(b.db),
              actorProvider.overrideWith(() => ActorNotifier(ActorContext(userId: b.userId, deviceId: b.deviceId))),
            ],
            child: const ChemistVoiceApp(),
          );
        },
      );
}

class ChemistVoiceApp extends ConsumerWidget {
  const ChemistVoiceApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) => MaterialApp.router(
        title: 'ChemistVoice',
        debugShowCheckedModeBanner: false,
        theme: buildTheme(),
        routerConfig: ref.watch(routerProvider),
        builder: (context, child) => VoiceOverlayHost(
          child: AlertsLauncher(child: BootNotice(child: child ?? const SizedBox.shrink())),
        ),
      );
}

/// Shows [bootNoticeProvider] once, as a dialog over the first screen.
class BootNotice extends ConsumerStatefulWidget {
  const BootNotice({super.key, required this.child});
  final Widget child;
  @override
  ConsumerState<BootNotice> createState() => _BootNoticeState();
}

class _BootNoticeState extends ConsumerState<BootNotice> {
  @override
  void initState() {
    super.initState();
    final notice = ref.read(bootNoticeProvider);
    if (notice == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final nav = ref.read(routerProvider).routerDelegate.navigatorKey.currentContext;
      if (nav == null) return;
      showDialog<void>(
        context: nav,
        builder: (c) => AlertDialog(
          content: Text(notice, style: const TextStyle(fontSize: 17)),
          actions: [FilledButton(onPressed: () => Navigator.pop(c), child: const Text('OK'))],
        ),
      );
    });
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class _Splash extends StatelessWidget {
  const _Splash();
  @override
  Widget build(BuildContext context) => const Scaffold(
        body: Center(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            CircularProgressIndicator(),
            SizedBox(height: 16),
            Text('Getting your shop ready…', style: TextStyle(fontSize: 18)),
          ]),
        ),
      );
}

class _BootError extends StatelessWidget {
  const _BootError({required this.onRetry});
  final VoidCallback onRetry;
  @override
  Widget build(BuildContext context) => Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const Icon(Icons.error_outline, size: 48),
              const SizedBox(height: 12),
              const Text(
                'The app could not open its data. If the phone is almost full, free some space and try again.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 18),
              ),
              const SizedBox(height: 16),
              FilledButton(onPressed: onRetry, child: const Text('Try again')),
            ]),
          ),
        ),
      );
}
