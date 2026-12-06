import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:timezone/data/latest.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

import '../models/classroom.dart';

/// Pure reminder occurrence representation (also used in unit tests).
class ReminderOccurrence {
  const ReminderOccurrence({
    required this.notificationId,
    required this.classId,
    required this.className,
    required this.subject,
    required this.offsetMinutes,
    required this.classStartLocal,
    required this.fireAtUtc,
    required this.title,
    required this.body,
  });

  final int notificationId;
  final String classId;
  final String className;
  final String subject;
  final int offsetMinutes;
  final tz.TZDateTime classStartLocal;
  final tz.TZDateTime fireAtUtc;
  final String title;
  final String body;
}

/// Schedules & manages local class reminders (15 min & 10 min before class) for students.
class ReminderService {
  ReminderService._();

  static final ReminderService instance = ReminderService._();

  static const String _channelId = 'class_reminders_channel';
  static const String _channelName = 'Class Reminders';
  static const String _channelDescription =
      'Notifications 15 and 10 minutes before your scheduled classes.';

  static const String _ownerKey = 'reminder_owner_user_id';
  static const String _idsMapKey = 'reminder_scheduled_ids_by_class';
  static String _enabledKey(String userId) => 'reminder_enabled_$userId';
  static String _blockedNoticeKey(String userId) =>
      'reminder_blocked_notice_shown_$userId';

  static const List<int> defaultOffsetsMinutes = [15, 10];
  static const int iosMaxScheduledNotifications = 60;

  final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();

  bool _initialized = false;
  bool _tzInitialized = false;
  bool _exactAllowed = true;

  RealtimeChannel? _studentRealtimeChannel;
  Timer? _realtimeDebounce;
  String? _activeRealtimeStudentId;
  Future<void> Function()? _realtimeRefreshCallback;

  /// Ensures timezone database is initialized (safe to call in tests or background).
  static void ensureTimezonesInitialized() {
    // tz.timeZoneDatabase is populated by tzdata.initializeTimeZones().
    if (tz.timeZoneDatabase.locations.isEmpty) {
      tzdata.initializeTimeZones();
    }
  }

  /// Initializes notification plugin and native timezone. Safe to call repeatedly.
  Future<void> initialize() async {
    ensureTimezonesInitialized();
    if (!_tzInitialized) {
      try {
        final info = await FlutterTimezone.getLocalTimezone();
        tz.setLocalLocation(tz.getLocation(info.identifier));
      } catch (_) {
        tz.setLocalLocation(tz.getLocation('Asia/Kolkata'));
      }
      _tzInitialized = true;
    }

    if (_initialized || kIsWeb) return;

    const androidSettings = AndroidInitializationSettings(
      '@drawable/ic_launcher_foreground',
    );
    const darwinSettings = DarwinInitializationSettings(
      requestAlertPermission: false,
      requestBadgePermission: false,
      requestSoundPermission: false,
    );
    const initSettings = InitializationSettings(
      android: androidSettings,
      iOS: darwinSettings,
    );

    await _plugin.initialize(settings: initSettings);

    final androidPlugin = _plugin
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >();
    if (androidPlugin != null) {
      await androidPlugin.createNotificationChannel(
        const AndroidNotificationChannel(
          _channelId,
          _channelName,
          description: _channelDescription,
          importance: Importance.high,
        ),
      );
    }

    _initialized = true;
  }

  /// Deterministic non-negative 31-bit notification ID derived from class + date + offset.
  static int buildStableNotificationId({
    required String classId,
    required String yyyymmdd,
    required int offsetMinutes,
  }) {
    final key = '${classId}_${yyyymmdd}_$offsetMinutes';
    int hash = 0x811c9dc5;
    for (final unit in key.codeUnits) {
      hash ^= unit;
      hash = (hash * 0x01000193) & 0xFFFFFFFF;
    }
    final positive = hash & 0x7FFFFFFF;
    return positive == 0 ? 1 : positive;
  }

  /// Computes reminder occurrences for [classes] over [horizonDays] from [nowUtc].
  ///
  /// Handles class timezones, day-of-week matching (`1=Mon..7=Sun`), midnight
  /// rollovers (e.g. a 00:05 Tuesday class fires at 23:50 / 23:55 Monday), and
  /// sorting chronologically so iOS callers can cap to [iosMaxScheduledNotifications].
  static List<ReminderOccurrence> computeReminderOccurrences({
    required List<Classroom> classes,
    required DateTime nowUtc,
    int horizonDays = 14,
    List<int> offsetsMinutes = defaultOffsetsMinutes,
  }) {
    ensureTimezonesInitialized();
    final nowTz = tz.TZDateTime.from(nowUtc.toUtc(), tz.UTC);
    final cutoffUtc = nowTz.add(Duration(days: horizonDays));
    final occurrences = <ReminderOccurrence>[];

    for (final cls in classes) {
      if (!cls.hasSchedule) continue;
      final timeParts = Classroom.parseTimeParts(cls.startTime);
      if (timeParts == null) continue;
      final (startHour, startMinute) = timeParts;

      tz.Location location;
      try {
        location = tz.getLocation(cls.timezone);
      } catch (_) {
        location = tz.getLocation('Asia/Kolkata');
      }

      final classNow = tz.TZDateTime.from(nowUtc.toUtc(), location);
      final baseDate = tz.TZDateTime(
        location,
        classNow.year,
        classNow.month,
        classNow.day,
      );
      final formattedStart = Classroom.formatTimeString(cls.startTime);

      // Iterate [0 .. horizonDays] so an early-morning class on day 14 still gets
      // its late-night reminder on day 13 if crossing midnight.
      for (int dayOffset = 0; dayOffset <= horizonDays; dayOffset++) {
        final candidateDate = baseDate.add(Duration(days: dayOffset));
        if (!cls.daysOfWeek.contains(candidateDate.weekday)) {
          continue;
        }

        final classStartLocal = tz.TZDateTime(
          location,
          candidateDate.year,
          candidateDate.month,
          candidateDate.day,
          startHour,
          startMinute,
        );
        final yyyymmdd =
            '${classStartLocal.year.toString().padLeft(4, '0')}'
            '${classStartLocal.month.toString().padLeft(2, '0')}'
            '${classStartLocal.day.toString().padLeft(2, '0')}';

        for (final offset in offsetsMinutes) {
          final fireLocal = classStartLocal.subtract(Duration(minutes: offset));
          final fireUtc = tz.TZDateTime.from(fireLocal, tz.UTC);
          if (!fireUtc.isAfter(nowTz) || fireUtc.isAfter(cutoffUtc)) {
            continue;
          }

          occurrences.add(
            ReminderOccurrence(
              notificationId: buildStableNotificationId(
                classId: cls.id,
                yyyymmdd: yyyymmdd,
                offsetMinutes: offset,
              ),
              classId: cls.id,
              className: cls.name,
              subject: cls.subject,
              offsetMinutes: offset,
              classStartLocal: classStartLocal,
              fireAtUtc: fireUtc,
              title: '${cls.name} starts in $offset min',
              body:
                  '${cls.name} class starts in $offset minutes ($formattedStart, ${cls.subject})',
            ),
          );
        }
      }
    }

    occurrences.sort((a, b) => a.fireAtUtc.compareTo(b.fireAtUtc));
    return occurrences;
  }

  Future<bool> isEnabledForUser(String userId) async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_enabledKey(userId)) ?? true;
  }

  Future<void> setEnabledForUser({
    required String userId,
    required bool enabled,
    required List<Classroom> classes,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_enabledKey(userId), enabled);
    if (!enabled) {
      await _cancelAllTrackedReminders(prefs);
    } else {
      await syncStudentReminders(
        userId: userId,
        classes: classes,
        requestPermissionsIfNeeded: true,
      );
    }
  }

  Future<bool> areNotificationsAllowed() async {
    if (kIsWeb) return false;
    await initialize();
    if (defaultTargetPlatform == TargetPlatform.android) {
      final androidPlugin = _plugin
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >();
      if (androidPlugin == null) return true;
      return await androidPlugin.areNotificationsEnabled() ?? true;
    }
    if (defaultTargetPlatform == TargetPlatform.iOS) {
      final status = await Permission.notification.status;
      return status.isGranted || status.isProvisional;
    }
    return true;
  }

  Future<bool> requestPermissions() async {
    if (kIsWeb) return false;
    await initialize();

    bool granted = true;
    if (defaultTargetPlatform == TargetPlatform.android) {
      final androidPlugin = _plugin
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >();
      if (androidPlugin != null) {
        granted = await androidPlugin.requestNotificationsPermission() ?? true;
        final canExact =
            await androidPlugin.canScheduleExactNotifications() ?? false;
        if (!canExact) {
          _exactAllowed =
              await androidPlugin.requestExactAlarmsPermission() ?? false;
        } else {
          _exactAllowed = true;
        }
      }
    } else if (defaultTargetPlatform == TargetPlatform.iOS) {
      final iosPlugin = _plugin
          .resolvePlatformSpecificImplementation<
            IOSFlutterLocalNotificationsPlugin
          >();
      granted =
          await iosPlugin?.requestPermissions(
            alert: true,
            badge: true,
            sound: true,
          ) ??
          true;
    }
    return granted;
  }

  /// Shows a one-time notice if system notifications are currently blocked.
  Future<bool> consumeOneTimeBlockedNotice(String userId) async {
    final enabled = await isEnabledForUser(userId);
    if (!enabled) return false;
    final allowed = await areNotificationsAllowed();
    if (allowed) return false;
    final prefs = await SharedPreferences.getInstance();
    final alreadyShown = prefs.getBool(_blockedNoticeKey(userId)) ?? false;
    if (alreadyShown) return false;
    await prefs.setBool(_blockedNoticeKey(userId), true);
    return true;
  }

  Future<void> openSystemNotificationSettings() async {
    await openAppSettings();
  }

  /// Called when a non-student (e.g., teacher) logs in: clears reminders ONLY
  /// if a different user previously owned the scheduled notifications.
  Future<void> handleNonStudentSignedIn(String userId) async {
    stopRealtimeSync();
    final prefs = await SharedPreferences.getInstance();
    final previousOwner = prefs.getString(_ownerKey);
    if (previousOwner != null && previousOwner != userId) {
      await _cancelAllTrackedReminders(prefs);
      await prefs.remove(_ownerKey);
    }
  }

  /// Syncs the next 14 days of class reminders for [userId].
  ///
  /// Cancels reminders for removed/deleted classes or modified schedules cleanly,
  /// and leaves existing reminders intact across 5-minute auto-logouts.
  Future<void> syncStudentReminders({
    required String userId,
    required List<Classroom> classes,
    bool requestPermissionsIfNeeded = false,
  }) async {
    if (kIsWeb) return;
    await initialize();

    final prefs = await SharedPreferences.getInstance();
    final previousOwner = prefs.getString(_ownerKey);
    if (previousOwner != null && previousOwner != userId) {
      await _cancelAllTrackedReminders(prefs);
    }
    await prefs.setString(_ownerKey, userId);

    final enabled = prefs.getBool(_enabledKey(userId)) ?? true;
    if (!enabled) {
      await _cancelAllTrackedReminders(prefs);
      return;
    }

    if (requestPermissionsIfNeeded) {
      final allowed = await requestPermissions();
      if (!allowed) {
        return;
      }
    } else {
      final allowed = await areNotificationsAllowed();
      if (!allowed) return;
      if (defaultTargetPlatform == TargetPlatform.android) {
        final androidPlugin = _plugin
            .resolvePlatformSpecificImplementation<
              AndroidFlutterLocalNotificationsPlugin
            >();
        _exactAllowed =
            await androidPlugin?.canScheduleExactNotifications() ?? false;
      }
    }

    // Cancel all previously scheduled tracked IDs first so edited schedules,
    // deleted classes, or dropped enrollments never leave stale alarms behind.
    await _cancelAllTrackedReminders(prefs);

    var occurrences = computeReminderOccurrences(
      classes: classes,
      nowUtc: DateTime.now().toUtc(),
      horizonDays: 14,
    );

    if (defaultTargetPlatform == TargetPlatform.iOS &&
        occurrences.length > iosMaxScheduledNotifications) {
      occurrences = occurrences.take(iosMaxScheduledNotifications).toList();
    }

    final scheduleMode = _exactAllowed
        ? AndroidScheduleMode.exactAllowWhileIdle
        : AndroidScheduleMode.inexactAllowWhileIdle;

    const details = NotificationDetails(
      android: AndroidNotificationDetails(
        _channelId,
        _channelName,
        channelDescription: _channelDescription,
        importance: Importance.high,
        priority: Priority.high,
      ),
      iOS: DarwinNotificationDetails(
        presentAlert: true,
        presentBadge: true,
        presentSound: true,
      ),
    );

    final idsByClass = <String, List<int>>{};
    for (final occ in occurrences) {
      try {
        await _plugin.zonedSchedule(
          id: occ.notificationId,
          title: occ.title,
          body: occ.body,
          scheduledDate: occ.fireAtUtc,
          notificationDetails: details,
          androidScheduleMode: scheduleMode,
          payload: occ.classId,
        );
        idsByClass
            .putIfAbsent(occ.classId, () => [])
            .add(occ.notificationId);
      } catch (e) {
        // Fallback once to inexact if Android rejects exact scheduling at runtime.
        if (scheduleMode == AndroidScheduleMode.exactAllowWhileIdle) {
          try {
            await _plugin.zonedSchedule(
              id: occ.notificationId,
              title: occ.title,
              body: occ.body,
              scheduledDate: occ.fireAtUtc,
              notificationDetails: details,
              androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
              payload: occ.classId,
            );
            idsByClass
                .putIfAbsent(occ.classId, () => [])
                .add(occ.notificationId);
          } catch (_) {
            // Skip failed occurrence without crashing app flow.
          }
        }
      }
    }

    await prefs.setString(_idsMapKey, jsonEncode(idsByClass));
  }

  /// Starts Supabase Realtime listeners on `classes` and `enrollments` so schedule
  /// edits, class deletions, or enrollment changes auto-resync notifications.
  void startRealtimeSync({
    required String studentId,
    required Future<void> Function() onChange,
  }) {
    if (_activeRealtimeStudentId == studentId &&
        _studentRealtimeChannel != null) {
      _realtimeRefreshCallback = onChange;
      return;
    }
    stopRealtimeSync();
    _activeRealtimeStudentId = studentId;
    _realtimeRefreshCallback = onChange;

    void scheduleSync() {
      _realtimeDebounce?.cancel();
      _realtimeDebounce = Timer(const Duration(milliseconds: 600), () {
        _realtimeRefreshCallback?.call();
      });
    }

    final client = Supabase.instance.client;
    _studentRealtimeChannel = client
        .channel('student_reminders_$studentId')
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'enrollments',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'student_id',
            value: studentId,
          ),
          callback: (_) => scheduleSync(),
        )
        .onPostgresChanges(
          event: PostgresChangeEvent.update,
          schema: 'public',
          table: 'classes',
          callback: (_) => scheduleSync(),
        )
        .onPostgresChanges(
          event: PostgresChangeEvent.delete,
          schema: 'public',
          table: 'classes',
          callback: (_) => scheduleSync(),
        )
        .subscribe();
  }

  void stopRealtimeSync() {
    _realtimeDebounce?.cancel();
    _realtimeDebounce = null;
    _activeRealtimeStudentId = null;
    _realtimeRefreshCallback = null;
    final channel = _studentRealtimeChannel;
    _studentRealtimeChannel = null;
    if (channel != null) {
      Supabase.instance.client.removeChannel(channel);
    }
  }

  Future<void> _cancelAllTrackedReminders(SharedPreferences prefs) async {
    final raw = prefs.getString(_idsMapKey);
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw) as Map<String, dynamic>;
        for (final value in decoded.values) {
          if (value is List) {
            for (final id in value) {
              if (id is num) {
                await _plugin.cancel(id: id.toInt());
              }
            }
          }
        }
      } catch (_) {
        // Ignore malformed cache.
      }
    }
    await prefs.remove(_idsMapKey);
  }
}

/// Reusable warning banner shown when OS notifications are disabled for a student.
class BlockedNotificationsNoticeCard extends StatelessWidget {
  const BlockedNotificationsNoticeCard({
    super.key,
    required this.onOpenSettings,
    required this.onDismiss,
  });

  final VoidCallback onOpenSettings;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      color: Colors.amber.withValues(alpha: 0.12),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Icon(
              Icons.notifications_off_outlined,
              color: Colors.amber,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Class reminders are blocked',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Enable notifications in system settings to receive 15-minute and 10-minute alerts before class.',
                    style: theme.textTheme.bodySmall,
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    children: [
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size(0, 42),
                        ),
                        onPressed: onOpenSettings,
                        icon: const Icon(Icons.settings_outlined, size: 18),
                        label: const Text('Open Settings'),
                      ),
                      TextButton(
                        onPressed: onDismiss,
                        child: const Text('Dismiss'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
