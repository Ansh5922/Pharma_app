import 'dart:async';

import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../../core/log/app_log.dart';
import 'voice_controller.dart';
import 'voice_providers.dart';

/// "Start Shop": a foreground service of type microphone with a persistent
/// notification ("Speak" / "Stop" buttons).
///
/// Android rules this follows (not worked around):
/// * The service is only started from the app while it is on screen and the
///   microphone permission is granted (Android 14+ requires both for a
///   microphone FGS). Never at boot: RECEIVE_BOOT_COMPLETED and the plugin's
///   boot receiver are removed in the manifest.
/// * Notification buttons cannot open an activity (Android 12 "trampoline"
///   rule). So "Speak" listens in the background inside the running app (the
///   while-in-use microphone FGS allows that) and replies on the
///   notification + by voice. Tapping the notification itself opens the app
///   and listens there.
/// * If Android or the user kills the service, nothing restarts it behind the
///   user's back (allowAutoRestart off). On next open the app shows
///   "Voice paused, tap to resume".
class ShopService {
  static const _serviceId = 4271;
  static bool _initialized = false;

  static void init() {
    if (_initialized) return;
    _initialized = true;
    FlutterForegroundTask.initCommunicationPort();
    FlutterForegroundTask.init(
      androidNotificationOptions: AndroidNotificationOptions(
        channelId: 'shop_voice',
        channelName: 'Shop voice',
        channelDescription: 'Shown while the shop is open for voice commands',
        channelImportance: NotificationChannelImportance.LOW,
        priority: NotificationPriority.LOW,
        onlyAlertOnce: true,
      ),
      iosNotificationOptions: const IOSNotificationOptions(showNotification: false),
      foregroundTaskOptions: ForegroundTaskOptions(
        eventAction: ForegroundTaskEventAction.nothing(),
        autoRunOnBoot: false,
        autoRunOnMyPackageReplaced: false,
        allowWakeLock: false,
        allowWifiLock: false,
        allowAutoRestart: false,
        stopWithTask: true,
      ),
    );
  }

  static Future<bool> get isRunning async {
    try {
      return await FlutterForegroundTask.isRunningService;
    } catch (e) {
      AppLog.warn('Service state check failed: $e');
      return false;
    }
  }

  static const _buttons = [
    NotificationButton(id: 'speak', text: 'Speak'),
    NotificationButton(id: 'stop', text: 'Close shop'),
  ];

  /// Returns null on success, else a message for the user.
  static Future<String?> start() async {
    init();
    if (!await FlutterForegroundTask.isAppOnForeground) {
      return 'Open the app to start the shop.';
    }
    var mic = await Permission.microphone.status;
    if (!mic.isGranted) mic = await Permission.microphone.request();
    if (!mic.isGranted) return 'Allow the microphone first. Voice cannot start without it.';
    // Android 13+: without this the notification is hidden (service still runs).
    final n = await FlutterForegroundTask.checkNotificationPermission();
    if (n != NotificationPermission.granted) await FlutterForegroundTask.requestNotificationPermission();

    if (await isRunning) return null;
    final r = await FlutterForegroundTask.startService(
      serviceId: _serviceId,
      serviceTypes: const [ForegroundServiceTypes.microphone],
      notificationTitle: 'Shop is open',
      notificationText: 'Tap here or "Speak" to give a voice command',
      notificationButtons: _buttons,
      callback: shopTaskCallback,
    );
    if (r is ServiceRequestFailure) {
      AppLog.error('Could not start shop service', r.error);
      return 'Could not start voice in the background. Voice still works with the mic button.';
    }
    AppLog.info('Shop service started');
    return null;
  }

  static Future<void> stop() async {
    if (!await isRunning) return;
    final r = await FlutterForegroundTask.stopService();
    if (r is ServiceRequestFailure) AppLog.warn('Stop service failed: ${r.error}');
  }

  static Future<void> showText(String text, {bool undo = false}) async {
    if (!await isRunning) return;
    await FlutterForegroundTask.updateService(
      notificationTitle: 'Shop is open',
      notificationText: text,
      notificationButtons: [
        _buttons.first,
        if (undo) const NotificationButton(id: 'undo', text: 'Undo') else _buttons.last,
      ],
    );
  }

  static Future<bool> get ignoringBatteryOptimizations async {
    try {
      return await FlutterForegroundTask.isIgnoringBatteryOptimizations;
    } catch (_) {
      return true;
    }
  }

  static Future<void> openBatterySettings() async {
    try {
      await FlutterForegroundTask.openIgnoreBatteryOptimizationSettings();
    } catch (e) {
      AppLog.warn('Battery settings failed: $e');
    }
  }
}

/// Main-isolate side: reacts to the notification while the app process is alive.
class ShopServiceBridge {
  ShopServiceBridge(this._container);
  final ProviderContainer _container;
  Future<void> Function()? _undo;

  void attach() => FlutterForegroundTask.addTaskDataCallback(_onData);
  void detach() => FlutterForegroundTask.removeTaskDataCallback(_onData);

  Future<void> _onData(Object data) async {
    if (data is! String) return;
    FlutterForegroundTask.sendDataToTask('ack:$data');
    final voice = _container.read(voiceControllerProvider.notifier);
    switch (data) {
      case 'tap':
        // The launch intent brings the app forward; listen there.
        await voice.listen();
      case 'speak':
        await speak();
      case 'undo':
        final u = _undo;
        _undo = null;
        if (u != null) await u();
        await ShopService.showText('Undone. Tap "Speak" for the next command.');
      case 'stop':
        await _container.read(voiceSettingsProvider.notifier).change((s) => s.copyWith(shopMode: false));
        await ShopService.stop();
    }
  }

  /// Listens for one command without opening the app (notification "Speak"
  /// button, or the wake phrase) and reports the result on the notification.
  Future<void> speak() async {
    await ShopService.showText('Listening…');
    await _container.read(voiceControllerProvider.notifier).listen(trigger: VoiceTrigger.notification);
    await _reportOnNotification(_container.read(voiceControllerProvider));
  }

  Future<void> _reportOnNotification(VoiceState s) async {
    switch (s) {
      case VoiceApplied():
        _undo = s.undo;
        await ShopService.showText('${s.title}. ${s.stockLine}', undo: true);
      case VoiceAnswer():
        await ShopService.showText(s.spoken);
      case VoiceChoose():
        await ShopService.showText('Heard "${s.heard}". Tap here to choose the medicine.');
      case VoiceConfirm():
        await ShopService.showText('${s.question} Tap here to confirm.');
      case VoiceMessage():
        await ShopService.showText(s.text);
      default:
        await ShopService.showText('Tap here or "Speak" to give a voice command');
    }
  }
}

// ============================================================ service isolate

@pragma('vm:entry-point')
void shopTaskCallback() {
  FlutterForegroundTask.setTaskHandler(ShopTaskHandler());
}

/// Runs in the service's own isolate. It only forwards notification events
/// to the app; all voice work happens in the app isolate (one database
/// connection, one loaded model).
class ShopTaskHandler extends TaskHandler {
  Timer? _ackTimeout;

  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) async {}

  @override
  void onRepeatEvent(DateTime timestamp) {}

  @override
  Future<void> onDestroy(DateTime timestamp, bool isTimeout) async {
    _ackTimeout?.cancel();
  }

  @override
  void onReceiveData(Object data) {
    if (data is String && data.startsWith('ack:')) _ackTimeout?.cancel();
  }

  void _forward(String event) {
    FlutterForegroundTask.sendDataToMain(event);
    _ackTimeout?.cancel();
    // No answer: the app's screen was closed by Android. The button cannot
    // open it (trampoline rule), so ask the user to.
    _ackTimeout = Timer(const Duration(milliseconds: 1500), () {
      FlutterForegroundTask.updateService(
        notificationTitle: 'Shop is open',
        notificationText: 'Tap here to open ChemistVoice, then speak.',
      );
    });
  }

  @override
  void onNotificationButtonPressed(String id) {
    if (id == 'stop') {
      // Works even if the app's screen is gone; the app clears "shop mode"
      // when it gets the message (or shows "Voice paused" next time).
      FlutterForegroundTask.sendDataToMain('stop');
      FlutterForegroundTask.stopService();
      return;
    }
    _forward(id);
  }

  @override
  void onNotificationPressed() => _forward('tap');
}
