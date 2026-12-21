import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

/// On-device mirror of server reminders (task 1.9b). The server inbox +
/// Telegram remain the source of truth; these fire even when the server is
/// unreachable — as long as they were scheduled while data was synced.
class LocalNotifications {
  final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();
  bool _initialized = false;

  Future<void> initialize() async {
    if (_initialized) return;
    tzdata.initializeTimeZones();
    const android = AndroidInitializationSettings('@mipmap/ic_launcher');
    const darwin = DarwinInitializationSettings(
      requestAlertPermission: true,
      requestBadgePermission: true,
      requestSoundPermission: true,
    );
    final linux = LinuxInitializationSettings(
      defaultActionName: 'Open HomeOps',
    );
    final windows = WindowsInitializationSettings(
      appName: 'HomeOps',
      appUserModelId: 'app.homeops.HomeOps',
      guid: '8d9b2f5c-3f4a-4c2e-9b1a-7e5d6c0a1234',
    );
    await _plugin.initialize(
      settings: InitializationSettings(
        android: android,
        iOS: darwin,
        macOS: darwin,
        linux: linux,
        windows: windows,
      ),
    );
    await _plugin
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >()
        ?.requestNotificationsPermission();
    _initialized = true;
  }

  /// Schedules one notification per future reminder. Ids are stable hashes
  /// of the reminder id, so re-syncing replaces rather than duplicates —
  /// but IDs must fit int32 and differ per reminder.
  Future<void> scheduleReminders(
    List<({String id, String title, String? body, DateTime when})> items,
  ) async {
    // Browsers cannot schedule notifications for later.
    if (kIsWeb) return;
    await initialize();
    // Completed or snoozed reminders must not still fire.
    try {
      await _plugin.cancelAllPendingNotifications();
    } catch (_) {}
    final now = tz.TZDateTime.now(tz.local);
    for (final r in items) {
      if (!r.when.isAfter(DateTime.now())) continue;
      final id = r.id.hashCode & 0x7fffffff;
      final when = tz.TZDateTime.from(r.when.toLocal(), tz.local);
      if (!when.isAfter(now)) continue;
      try {
        await _plugin.zonedSchedule(
          id: id,
          title: r.title,
          body: r.body ?? '',
          scheduledDate: when,
          notificationDetails: const NotificationDetails(
            android: AndroidNotificationDetails(
              'homeops_reminders',
              'HomeOps reminders',
              channelDescription: 'Bill, expiry and low-stock reminders',
              importance: Importance.high,
              priority: Priority.high,
            ),
            iOS: DarwinNotificationDetails(),
            macOS: DarwinNotificationDetails(),
            linux: LinuxNotificationDetails(),
            windows: WindowsNotificationDetails(),
          ),
          androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
          payload: r.id,
        );
      } catch (_) {
        // Scheduling is best-effort (permissions, battery modes); the
        // in-app inbox remains authoritative.
      }
    }
  }
}
