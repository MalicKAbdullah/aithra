import '../../schema.dart';
import '../../tool.dart';
import 'cancel_reminder.dart';
import 'list_reminders.dart';
import 'set_reminder.dart';
import 'update_reminder.dart';

/// Reminders Aithra owns: a notification at the time, scheduled with an
/// exact alarm (AlarmManager.setExactAndAllowWhileIdle), kept in Aithra's
/// encrypted ledger and scheduled again after a restart, with Snooze and
/// Done on the notification. Owning them lets Aithra list, change, cancel
/// and snooze each one by id, which a calendar event with an alert
/// written to the user's calendar would not allow without mixing
/// reminders into their events.
class RemindersProvider extends ToolProvider {
  const RemindersProvider();

  @override
  String get id => 'reminders';
  @override
  String get title => 'Reminders';
  @override
  String get description => 'Notifications at a time you choose';
  @override
  bool get builtIn => true;
  @override
  List<Tool> get tools => const [
    SetReminder(),
    UpdateReminder(),
    CancelReminder(),
    ListReminders(),
  ];
  @override
  List<String> get permissions => const [postNotifications];
  @override
  List<SpecialAccess> get access => const [exactAlarmAccess];
}

const postNotifications = 'android.permission.POST_NOTIFICATIONS';

/// "Alarms & reminders": SCHEDULE_EXACT_ALARM is granted by the user and
/// can be taken back; USE_EXACT_ALARM is kept by Google Play for alarm
/// clock and calendar apps (developer.android.com/develop/background-work/
/// services/alarms/schedule).
const exactAlarmAccess = SpecialAccess(
  'exact_alarm',
  'Alarms & reminders',
  'Rings reminders on time',
  {
    'action': 'android.settings.REQUEST_SCHEDULE_EXACT_ALARM',
    'uri': 'package:dev.abdullah.aithra',
  },
);

const _notificationSettings = {
  'action': 'android.settings.APP_NOTIFICATION_SETTINGS',
  'extras': {'android.provider.extra.APP_PACKAGE': 'dev.abdullah.aithra'},
};

/// The card's failure for a reminder Android won't let Aithra schedule.
ToolResult reminderBlocked(DeviceReply r) => switch (r.problem) {
  'exact_alarm' => ToolResult.failed(
    'Aithra is not allowed to set alarms and reminders on this phone. The '
    'card offers the user the setting.',
    Failure(
      'Aithra isn’t allowed to ring reminders on time.',
      fix: IntentFix('Allow', exactAlarmAccess.settings),
      retry: true,
    ),
  ),
  'notifications' => ToolResult.failed(
    "Aithra's notifications are off, so a reminder could not show. The card "
    'offers the user the setting.',
    const Failure(
      'Aithra’s notifications are off.',
      fix: IntentFix('Turn on', _notificationSettings),
      retry: true,
    ),
  ),
  _ => ToolResult.failed(
    r.text,
    const Failure('Couldn’t set the reminder.', retry: true),
  ),
};

/// When a reminder rings: [at] (a local date and time) or [after] (an
/// ISO 8601 length from now), whichever the call gave.
DateTime? reminderTime(Map<String, Object?> a, DateTime now) =>
    switch ((a['at'], a['in'])) {
      (final String at, _) => localTime(at),
      (null, final String after) => now.add(
        Duration(seconds: durationSeconds(after)!),
      ),
      _ => null,
    };

/// The one-of-two check the schema can't state, and a time not passed.
Resolution checkReminderTime(
  Map<String, Object?> args,
  DateTime now, {
  required bool needed,
}) {
  if (args['at'] != null && args['in'] != null) {
    return const Unresolved('Give either "at" or "in", not both.');
  }
  final when = reminderTime(args, now);
  if (when == null) {
    return needed ? const Unresolved('Give "at" or "in".') : Resolved(args);
  }
  if (!when.isAfter(now)) {
    return Unresolved('That time has passed; it is now ${cardDayTime(now)}.');
  }
  return Resolved(args);
}

/// "id r3: Tue 8 Dec · 16:00 Call the bank".
String reminderLine(Map<String, Object?> r) =>
    'id ${r['id']}: '
    '${cardDayTime(DateTime.fromMillisecondsSinceEpoch(r['at']! as int))} '
    '${r['text']}';

Future<List<Map<String, Object?>>> listReminders(ToolEnv env) async {
  final r = await env.device('reminder.list', {});
  return [
    for (final i in r.data['items']! as List)
      Map<String, Object?>.from(i as Map),
  ];
}
