import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../core/money.dart';
import '../core/ui/inputs.dart';
import '../features/alerts/presentation/alerts_screen.dart';
import '../features/settings/presentation/user_switch.dart';
import '../features/voice/presentation/voice_overlay.dart';
import 'providers.dart';

class HomeScreen extends ConsumerWidget {
  const HomeScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final shop = ref.watch(shopProfileProvider).value;
    final user = ref.watch(currentUserProvider).value;
    final today = ref.watch(todaySalesProvider);
    final alerts = ref.watch(alertCountsProvider).value;
    final cs = Theme.of(context).colorScheme;

    Future<void> go(String route) async {
      await context.push(route);
      ref.invalidate(todaySalesProvider);
      ref.invalidate(alertCountsProvider);
    }

    return Scaffold(
      appBar: AppBar(
        title: Text(shop?.name ?? 'ChemistVoice', overflow: TextOverflow.ellipsis),
        actions: [
          ActionChip(
            avatar: const Icon(Icons.person, size: 18),
            label: Text(user?.name ?? '-'),
            onPressed: () => showSwitchUserDialog(context, ref),
          ),
          IconButton(tooltip: 'Settings', icon: const Icon(Icons.settings), onPressed: () => go('/settings')),
        ],
      ),
      body: ListView(padding: const EdgeInsets.all(12), children: [
        if (shop != null && !shop.isConfigured)
          Card(
            color: cs.tertiaryContainer,
            child: ListTile(
              leading: const Icon(Icons.store),
              title: const Text('Add your shop details'),
              subtitle: const Text('Name, address, GSTIN and drug licence are printed on bills.'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => go('/settings/shop'),
            ),
          ),
        InkWell(
          onTap: () => go('/search'),
          borderRadius: BorderRadius.circular(28),
          child: InputDecorator(
            decoration: InputDecoration(
              prefixIcon: const Icon(Icons.search),
              hintText: 'Search medicine, customer or bill',
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(28)),
            ),
            child: const Text('Search medicine, customer or bill', style: TextStyle(fontSize: 16, color: Colors.grey)),
          ),
        ),
        const SizedBox(height: 12),
        const HomeVoicePanel(),
        Card(
          child: ListTile(
            leading: const Icon(Icons.today, size: 32),
            title: const Text('Today'),
            subtitle: today.when(
              loading: () => const Text('…'),
              error: (_, _) => const Text('-'),
              data: (t) => Text('${t.$1} ${t.$1 == 1 ? 'bill' : 'bills'}', style: const TextStyle(fontSize: 16)),
            ),
            trailing: Text(
              today.value == null ? '' : formatRupees(today.value!.$2),
              style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
            ),
            onTap: () => go('/bills'),
          ),
        ),
        if (alerts != null && !alerts.isEmpty)
          Card(
            child: ListTile(
              leading: Icon(Icons.notification_important, size: 32,
                  color: alerts.expired > 0 ? kDangerColor : kWarnColor),
              title: const Text('Needs attention'),
              subtitle: Text([
                if (alerts.lowStock > 0) '${alerts.lowStock} low stock',
                if (alerts.expiring > 0) '${alerts.expiring} expiring soon',
                if (alerts.expired > 0) '${alerts.expired} expired',
              ].join(' · '), style: const TextStyle(fontSize: 15)),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => go(alerts.lowStock == 0 ? '/alerts?tab=expiry' : '/alerts'),
            ),
          ),
        const SizedBox(height: 8),
        _TileGrid(tiles: [
          _Tile(icon: Icons.receipt_long, label: 'New bill', onTap: () => go('/bill'), primary: true),
          _Tile(icon: Icons.flash_on, label: 'Quick sale', sub: 'No bill, just stock', onTap: () => go('/quick-sale')),
          _Tile(icon: Icons.inventory_2, label: 'Stock', onTap: () => go('/stock')),
          _Tile(icon: Icons.document_scanner, label: 'Bill photo', sub: 'Purchase from invoice', onTap: () => go('/purchase/photo')),
          _Tile(icon: Icons.add_a_photo, label: 'Strip photo', sub: 'Add stock from pack', onTap: () => go('/stock-photo')),
          _Tile(icon: Icons.add_box, label: 'Add purchase', onTap: () => go('/purchase/new')),
          _Tile(icon: Icons.history, label: 'Bills', onTap: () => go('/bills')),
          _Tile(icon: Icons.local_shipping, label: 'Purchases', onTap: () => go('/purchases')),
          _Tile(icon: Icons.people, label: 'Customers', onTap: () => go('/customers')),
          _Tile(icon: Icons.store, label: 'Suppliers', onTap: () => go('/suppliers')),
          _Tile(icon: Icons.bar_chart, label: 'Reports', sub: 'Sales, profit, stock value', onTap: () => go('/reports')),
          _Tile(icon: Icons.notifications, label: 'Alerts', sub: 'Low stock, expiry', onTap: () => go('/alerts')),
        ]),
      ]),
    );
  }
}

/// Two tiles per row; each row is as tall as its tallest label needs, so large
/// system fonts and narrow phones wrap text instead of overflowing.
class _TileGrid extends StatelessWidget {
  const _TileGrid({required this.tiles});
  final List<Widget> tiles;

  @override
  Widget build(BuildContext context) {
    return Column(children: [
      for (var i = 0; i < tiles.length; i += 2)
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: IntrinsicHeight(
            child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Expanded(child: tiles[i]),
              const SizedBox(width: 10),
              Expanded(child: i + 1 < tiles.length ? tiles[i + 1] : const SizedBox.shrink()),
            ]),
          ),
        ),
    ]);
  }
}

class _Tile extends StatelessWidget {
  const _Tile({required this.icon, required this.label, required this.onTap, this.sub, this.primary = false});
  final IconData icon;
  final String label;
  final String? sub;
  final VoidCallback onTap;
  final bool primary;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final fg = primary ? cs.onPrimary : cs.onSecondaryContainer;
    return Material(
      color: primary ? cs.primary : cs.secondaryContainer,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 104),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(mainAxisAlignment: MainAxisAlignment.center, mainAxisSize: MainAxisSize.min, children: [
              Icon(icon, size: 36, color: fg),
              const SizedBox(height: 6),
              Text(label,
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600, color: fg)),
              if (sub != null) Text(sub!, textAlign: TextAlign.center, style: TextStyle(fontSize: 12, color: fg)),
            ]),
          ),
        ),
      ),
    );
  }
}
