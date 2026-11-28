import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../state/background_activity.dart';
import 'app_log.dart';

/// Native helpers that no plugin covers: a CPU wake lock and the battery optimization settings on
/// Android, and background execution time on iOS. Implemented in MainActivity.kt / AppDelegate.swift.
abstract final class NativeBackground {
  static const channel = MethodChannel('io.github.project614.multiplex/background');

  static Future<void> acquireWakeLock() => channel.invokeMethod<void>('acquireWakeLock');
  static Future<void> releaseWakeLock() => channel.invokeMethod<void>('releaseWakeLock');
  static Future<void> openBatterySettings() => channel.invokeMethod<void>('openBatterySettings');

  static Future<bool> isIgnoringBatteryOptimizations() async =>
      await channel.invokeMethod<bool>('isIgnoringBatteryOptimizations') ?? false;

  /// [notice] (`id`, `title`, `body`) is shown natively when iOS ends the extra time, since the
  /// Dart side may not get to run anymore by then.
  static Future<void> beginBackgroundTask(Map<String, Object>? notice) =>
      channel.invokeMethod<void>('beginBackgroundTask', notice);
  static Future<void> endBackgroundTask() => channel.invokeMethod<void>('endBackgroundTask');
}

/// [BackgroundPlatform] on top of flutter_local_notifications:
///
/// * Android runs a `dataSync` foreground service whose notification is the live status, plus a
///   partial wake lock, so the process keeps running with the screen off.
/// * iOS asks for background execution time and shows the status as a passive notification. iOS
///   suspends the app when that time runs out; a notification then asks to reopen it.
/// * Desktops keep the machine from sleeping while generating and show a notification while the
///   window does not have focus.
class NotificationBackgroundPlatform implements BackgroundPlatform {
  NotificationBackgroundPlatform();

  static const _statusId = 1001;
  static const _finishedId = 1002;
  static const _progressChannel = 'generation_progress';
  static const _doneChannel = 'generation_done';
  static const _windowsAppId = 'io.github.project614.multiplex';
  static const _windowsGuid = '6d1a2f4e-8b3c-4f7a-9e21-5c0b7d3a9f14';

  final FlutterLocalNotificationsPlugin _plugin = FlutterLocalNotificationsPlugin();
  bool _initialized = false;
  bool _foregroundService = false;

  /// Linux notifications and the sleep inhibitor talk to the D-Bus session bus, which minimal
  /// sessions (containers, some WSL setups) don't have; connecting there fails asynchronously.
  static final bool _available = !Platform.isLinux || _linuxSessionBusExists();

  static bool _linuxSessionBusExists() {
    final address = Platform.environment['DBUS_SESSION_BUS_ADDRESS'];
    if (address != null && address.trim().isNotEmpty) {
      return true;
    }

    final runtime = Platform.environment['XDG_RUNTIME_DIR'];
    return runtime != null && runtime.isNotEmpty && File('$runtime/bus').existsSync();
  }

  // Unpackaged Windows apps cannot replace or remove a toast.
  @override
  bool get canUpdateStatus => !Platform.isWindows;

  @override
  bool get keepAliveShowsStatus => Platform.isAndroid;

  @override
  Future<void> initialize() async {
    if (_initialized || !_available) {
      return;
    }

    _initialized = true;
    const darwin = DarwinInitializationSettings(
      requestAlertPermission: false,
      requestBadgePermission: false,
      requestSoundPermission: false,
    );
    await _plugin.initialize(
      settings: InitializationSettings(
        android: const AndroidInitializationSettings('ic_stat_multiplex'),
        iOS: darwin,
        macOS: darwin,
        linux: LinuxInitializationSettings(
          defaultActionName: 'Open Multiplex',
          defaultIcon: AssetsLinuxIcon('assets/icon/multiplex.png'),
        ),
        windows: const WindowsInitializationSettings(
          appName: 'Multiplex',
          appUserModelId: _windowsAppId,
          guid: _windowsGuid,
        ),
      ),
    );
  }

  @override
  Future<void> requestPermission() async {
    if (!_available) {
      return;
    }

    await initialize();
    if (Platform.isAndroid) {
      await _plugin
          .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
          ?.requestNotificationsPermission();
    } else if (Platform.isIOS) {
      await _plugin.resolvePlatformSpecificImplementation<IOSFlutterLocalNotificationsPlugin>()?.requestPermissions(
        alert: true,
        sound: true,
      );
    } else if (Platform.isMacOS) {
      await _plugin.resolvePlatformSpecificImplementation<MacOSFlutterLocalNotificationsPlugin>()?.requestPermissions(
        alert: true,
        sound: true,
      );
    }
  }

  @override
  Future<void> startKeepAlive(GenerationStatus status) async {
    if (!_available) {
      return;
    }

    await initialize();
    if (Platform.isAndroid) {
      await _plugin
          .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
          ?.startForegroundService(
            id: _statusId,
            title: status.title,
            body: status.body,
            notificationDetails: _androidProgress(status),
            startType: AndroidServiceStartType.startNotSticky,
            foregroundServiceTypes: {AndroidServiceForegroundType.foregroundServiceTypeDataSync},
          );
      _foregroundService = true;
      await _logged('acquiring the wake lock', NativeBackground.acquireWakeLock);
    } else if (Platform.isWindows || Platform.isMacOS || Platform.isLinux) {
      await _logged('keeping the computer awake', WakelockPlus.enable);
    }
  }

  @override
  Future<void> updateKeepAlive(GenerationStatus status) async {
    if (Platform.isAndroid && _foregroundService) {
      await _plugin.show(
        id: _statusId,
        title: status.title,
        body: status.body,
        notificationDetails: NotificationDetails(android: _androidProgress(status)),
      );
    }
  }

  @override
  Future<void> stopKeepAlive() async {
    if (!_available) {
      return;
    }

    if (Platform.isAndroid) {
      if (_foregroundService) {
        _foregroundService = false;
        await _plugin
            .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
            ?.stopForegroundService();
      }

      await _logged('releasing the wake lock', NativeBackground.releaseWakeLock);
    } else if (Platform.isWindows || Platform.isMacOS || Platform.isLinux) {
      await _logged('letting the computer sleep again', WakelockPlus.disable);
    }
  }

  @override
  Future<void> enterBackground({required bool notify}) async {
    if (Platform.isIOS) {
      final notice = notify
          ? <String, Object>{
              'id': _statusId,
              'title': 'Generation paused',
              'body': 'iOS paused Multiplex in the background. Open it to continue the remaining images.',
            }
          : null;
      await _logged('asking for background time', () => NativeBackground.beginBackgroundTask(notice));
    }
  }

  @override
  Future<void> leaveBackground() async {
    if (Platform.isIOS) {
      await _logged('ending background time', NativeBackground.endBackgroundTask);
    }
  }

  @override
  Future<void> showStatus(GenerationStatus status) => _show(
    _statusId,
    status.title,
    status.body,
    NotificationDetails(
      android: _androidProgress(status),
      iOS: const DarwinNotificationDetails(presentSound: false, interruptionLevel: InterruptionLevel.passive),
      macOS: const DarwinNotificationDetails(presentSound: false, interruptionLevel: InterruptionLevel.passive),
      linux: const LinuxNotificationDetails(urgency: LinuxNotificationUrgency.low, suppressSound: true),
      windows: WindowsNotificationDetails(audio: WindowsNotificationAudio.silent()),
    ),
  );

  @override
  Future<void> cancelStatus() async {
    if (!_available) {
      return;
    }

    await initialize();
    await _plugin.cancel(id: _statusId);
  }

  @override
  Future<void> showFinished(GenerationSummary summary) =>
      _show(_finishedId, summary.title, summary.body, _alertDetails());

  Future<void> _show(int id, String title, String body, NotificationDetails details) async {
    if (!_available) {
      return;
    }

    await initialize();
    await _plugin.show(id: id, title: title, body: body, notificationDetails: details);
  }

  static NotificationDetails _alertDetails() => const NotificationDetails(
    android: AndroidNotificationDetails(
      _doneChannel,
      'Finished generations',
      channelDescription: 'Tells you when generation that ran in the background has finished',
      importance: Importance.high,
      priority: Priority.high,
    ),
    iOS: DarwinNotificationDetails(presentSound: true, interruptionLevel: InterruptionLevel.active),
    macOS: DarwinNotificationDetails(presentSound: true),
    linux: LinuxNotificationDetails(urgency: LinuxNotificationUrgency.normal),
  );

  static AndroidNotificationDetails _androidProgress(GenerationStatus status) {
    final progress = status.progress;
    return AndroidNotificationDetails(
      _progressChannel,
      'Generation progress',
      channelDescription: 'Shows what is being generated while Multiplex is in the background',
      importance: Importance.low,
      priority: Priority.low,
      ongoing: true,
      autoCancel: false,
      onlyAlertOnce: true,
      silent: true,
      showProgress: true,
      maxProgress: 100,
      progress: progress == null ? 0 : (progress * 100).round(),
      indeterminate: progress == null,
      category: AndroidNotificationCategory.progress,
    );
  }

  static Future<void> _logged(String what, Future<void> Function() action) async {
    try {
      await action();
    } catch (error, stackTrace) {
      AppLog.write('Background: $what', error, stackTrace);
    }
  }
}
