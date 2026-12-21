import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/providers.dart';
import '../../../app/router.dart';
import '../../../core/dates.dart';
import '../../../core/log/app_log.dart';
import '../../../core/money.dart';
import '../../../core/ui/feedback.dart';
import '../../../core/ui/inputs.dart';
import '../../../core/ui/paged_list_view.dart';
import '../data/alert_notifier.dart';
import '../data/alerts_repository.dart';

final alertsRepositoryProvider = Provider<AlertsRepository>(
  (ref) => AlertsRepository(ref.watch(databaseProvider), ref.watch(productRepositoryProvider)),
);

/// Overridable in tests.
final alertPosterProvider = Provider<AlertPoster>((ref) => LocalNotificationPoster());

final alertNotifierProvider = Provider<AlertNotifier>(
  (ref) => AlertNotifier(ref.watch(databaseProvider), ref.watch(alertsRepositoryProvider), ref.watch(alertPosterProvider)),
);

final alertCountsProvider = FutureProvider.autoDispose<AlertCounts>((ref) => ref.watch(alertsRepositoryProvider).counts());

final alertsNotifyOnProvider = FutureProvider.autoDispose<bool>((ref) => ref.watch(alertNotifierProvider).isOn());

/// Posts the daily alert summary when the app starts and when it comes back
/// to the foreground, and opens the Alerts screen when that notification is
/// tapped. Failures are logged, never shown.
class AlertsLauncher extends ConsumerStatefulWidget {
  const AlertsLauncher({super.key, required this.child});
  final Widget child;

  @override
  ConsumerState<AlertsLauncher> createState() => _AlertsLauncherState();
}

class _AlertsLauncherState extends ConsumerState<AlertsLauncher> {
  AppLifecycleListener? _life;

  @override
  void initState() {
    super.initState();
    _life = AppLifecycleListener(onResume: _check);
    WidgetsBinding.instance.addPostFrameCallback((_) => _start());
  }

  Future<void> _start() async {
    try {
      final poster = ref.read(alertPosterProvider);
      await poster.init(_open);
      if (await poster.launchPayload() == kAlertsPayload) _open(kAlertsPayload);
    } catch (e, st) {
      AppLog.error('Notifications unavailable', e, st);
    }
    await _check();
  }

  Future<void> _check() async {
    if (!mounted) return;
    await ref.read(alertNotifierProvider).maybeNotify();
  }

  void _open(String? payload) {
    if (payload != kAlertsPayload || !mounted) return;
    ref.read(routerProvider).push('/alerts');
  }

  @override
  void dispose() {
    _life?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class AlertsScreen extends ConsumerStatefulWidget {
  const AlertsScreen({super.key, this.initialTab = 0});
  final int initialTab;

  @override
  ConsumerState<AlertsScreen> createState() => _AlertsScreenState();
}

class _AlertsScreenState extends ConsumerState<AlertsScreen> {
  int _reload = 0;

  Future<void> _open(int productId) async {
    await context.push('/stock/$productId');
    if (!mounted) return;
    setState(() => _reload++);
    ref.invalidate(alertCountsProvider);
  }

  Future<void> _toggle(bool on) async {
    final notifier = ref.read(alertNotifierProvider);
    final ok = await guard(context, () => notifier.setOn(on));
    ref.invalidate(alertsNotifyOnProvider);
    if (!mounted || !on || ok == null) return;
    if (ok) {
      final posted = await notifier.maybeNotify(force: true);
      if (mounted) showMessage(context, posted == null ? 'Daily reminder is on' : 'Daily reminder is on – sent one now');
    } else {
      showError(context, 'Notifications are blocked for this app. Allow them in phone Settings › Apps › ChemistVoice.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final counts = ref.watch(alertCountsProvider).value;
    final notifyOn = ref.watch(alertsNotifyOnProvider).value ?? true;
    final repo = ref.watch(alertsRepositoryProvider);
    return DefaultTabController(
      length: 2,
      initialIndex: widget.initialTab,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Alerts'),
          bottom: TabBar(tabs: [
            Tab(text: counts == null ? 'Low stock' : 'Low stock (${counts.lowStock})'),
            Tab(text: counts == null ? 'Expiry' : 'Expiry (${counts.expiring + counts.expired})'),
          ]),
        ),
        body: Column(children: [
          SwitchListTile(
            secondary: const Icon(Icons.notifications_active),
            title: const Text('Daily reminder'),
            subtitle: const Text('One notification a day when you open the app'),
            value: notifyOn,
            onChanged: _toggle,
          ),
          const Divider(height: 1),
          Expanded(
            child: TabBarView(children: [
              PagedListView<LowStockAlert>(
                reloadKey: _reload,
                fetch: (offset, limit) => repo.lowStock(offset: offset, limit: limit),
                empty: const _Empty('No medicine is running low.\nSet "Alert when stock falls below" on a medicine to watch it.'),
                itemBuilder: (context, a) => ListTile(
                  leading: Icon(a.isOut ? Icons.remove_shopping_cart : Icons.trending_down,
                      color: a.isOut ? kDangerColor : kWarnColor),
                  title: Text(a.name, style: const TextStyle(fontSize: 17)),
                  subtitle: Text([a.stockLabel, if (a.thresholdLabel.isNotEmpty) a.thresholdLabel].join(' · ')),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => _open(a.productId),
                ),
              ),
              PagedListView<ExpiryAlert>(
                reloadKey: _reload,
                fetch: (offset, limit) => repo.expiring(offset: offset, limit: limit),
                empty: const _Empty('Nothing expires in the next 90 days.'),
                itemBuilder: (context, a) => ListTile(
                  leading: Icon(a.expired ? Icons.dangerous : Icons.event_busy,
                      color: a.expired ? kDangerColor : kWarnColor),
                  title: Text(a.name, style: const TextStyle(fontSize: 17)),
                  subtitle: Text('Batch ${a.batchNo} · ${a.qtyLabel} · ${formatRupees(a.mrpValuePaise)} at MRP'),
                  trailing: TagChip('${a.expired ? 'Expired' : 'Exp'} ${formatExpiry(a.expiry)}',
                      color: a.expired ? kDangerColor : kWarnColor),
                  onTap: () => _open(a.productId),
                ),
              ),
            ]),
          ),
        ]),
      ),
    );
  }
}

class _Empty extends StatelessWidget {
  const _Empty(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(text, textAlign: TextAlign.center, style: const TextStyle(fontSize: 16)),
        ),
      );
}
