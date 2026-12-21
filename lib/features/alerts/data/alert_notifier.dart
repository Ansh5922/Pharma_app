import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import '../../../core/db/app_database.dart';
import '../../../core/log/app_log.dart';
import 'alerts_repository.dart';

const kSettingAlertsNotify = 'alerts_notify';
const kSettingAlertsNotifiedOn = 'alerts_notified_on';
const kAlertsPayload = 'alerts';

/// Posts notifications. Abstract so tests and phones without the plugin work.
abstract class AlertPoster {
  Future<void> init(void Function(String? payload) onTap);

  /// Payload of the notification that launched the app, if any.
  Future<String?> launchPayload();
  Future<bool> enabled();
  Future<bool> requestPermission();
  Future<void> post({required int id, required String title, required String body, String? payload});
}

/// Android local notifications (flutter_local_notifications).
class LocalNotificationPoster implements AlertPoster {
  final _plugin = FlutterLocalNotificationsPlugin();
  bool _ready = false;

  static const _details = NotificationDetails(
    android: AndroidNotificationDetails(
      'stock_alerts',
      'Stock and expiry alerts',
      channelDescription: 'Daily reminder of medicines running low or expiring soon',
      importance: Importance.defaultImportance,
      priority: Priority.defaultPriority,
      icon: 'ic_stat_alert',
    ),
  );

  AndroidFlutterLocalNotificationsPlugin? get _android =>
      _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();

  @override
  Future<void> init(void Function(String? payload) onTap) async {
    if (_ready) return;
    await _plugin.initialize(
      settings: const InitializationSettings(android: AndroidInitializationSettings('ic_stat_alert')),
      onDidReceiveNotificationResponse: (r) => onTap(r.payload),
    );
    _ready = true;
  }

  @override
  Future<String?> launchPayload() async {
    final d = await _plugin.getNotificationAppLaunchDetails();
    return d?.didNotificationLaunchApp == true ? d!.notificationResponse?.payload : null;
  }

  @override
  Future<bool> enabled() async => await _android?.areNotificationsEnabled() ?? false;

  @override
  Future<bool> requestPermission() async => await _android?.requestNotificationsPermission() ?? false;

  @override
  Future<void> post({required int id, required String title, required String body, String? payload}) =>
      _plugin.show(id: id, title: title, body: body, notificationDetails: _details, payload: payload);
}

/// Once a day, when the shop opens the app, posts one summary notification
/// of low stock and expiring batches. Android design note: nothing runs in
/// the background or at boot; the reminder is posted while the app is open
/// (on start and when it comes back to the foreground).
class AlertNotifier {
  AlertNotifier(this.db, this.alerts, this.poster, {DateTime Function()? clock}) : _clock = clock ?? DateTime.now;
  final AppDatabase db;
  final AlertsRepository alerts;
  final AlertPoster poster;
  final DateTime Function() _clock;

  Future<bool> isOn() async => (await db.getSetting(kSettingAlertsNotify)) != '0';

  /// Turns the daily reminder on/off. Turning it on asks for the Android 13+
  /// notification permission; returns whether notifications can be shown.
  Future<bool> setOn(bool on) async {
    await db.putSetting(kSettingAlertsNotify, on ? '1' : '0');
    if (!on) return false;
    if (await poster.enabled()) return true;
    return poster.requestPermission();
  }

  String _day(DateTime d) => '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  /// Posts today's summary if there is something to say and it was not posted
  /// today. Never throws. Returns the counts it posted, or null.
  Future<AlertCounts?> maybeNotify({bool force = false}) async {
    try {
      if (!await isOn()) return null;
      final today = _day(_clock());
      if (!force && await db.getSetting(kSettingAlertsNotifiedOn) == today) return null;
      final c = await alerts.counts();
      if (c.isEmpty) return null;
      if (!await poster.enabled()) return null; // never nag from here; the Alerts screen asks
      await poster.post(id: 1, title: alertTitle(c), body: alertBody(c), payload: kAlertsPayload);
      await db.putSetting(kSettingAlertsNotifiedOn, today);
      return c;
    } catch (e, st) {
      AppLog.error('Alert notification failed', e, st);
      return null;
    }
  }

  static String alertTitle(AlertCounts c) => c.expired > 0
      ? '${c.expired} expired ${c.expired == 1 ? 'batch' : 'batches'} still in stock'
      : c.lowStock > 0
          ? '${c.lowStock} ${c.lowStock == 1 ? 'medicine' : 'medicines'} running low'
          : '${c.expiring} ${c.expiring == 1 ? 'batch expires' : 'batches expire'} within 90 days';

  static String alertBody(AlertCounts c) => [
        if (c.lowStock > 0) '${c.lowStock} low or out of stock',
        if (c.expiring > 0) '${c.expiring} expiring within 90 days',
        if (c.expired > 0) '${c.expired} already expired',
      ].join(' · ');
}
