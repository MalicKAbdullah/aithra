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

/// When it rings, as set_reminder and update_reminder take it: a day and a
/// time, or a wait from now.
final Map<String, Map<String, Object?>> reminderTimeProps = {
  ...dayProps('The day.'),
  'time': timeProp('The time of day; leave out if the user gave none.'),
  ...waitProps('after'),
};

/// When a reminder with settled arguments [a] rings; null when they name no
/// moment.
DateTime? reminderTime(Map<String, Object?> a, DateTime now) =>
    a['time'] == null ? _wait(a, now) : momentOf(a['date'], a['time']);

DateTime? _wait(Map<String, Object?> a, DateTime now) =>
    a['in'] == null ? null : now.add(lengthOf(a['in']));

/// Settles a reminder's day to a date and checks that it names a moment to
/// come. A time alone is its next occurrence. [current] is when the reminder
/// rings now, for a change that names only a day or only a time.
Resolution settleReminderTime(
  Map<String, Object?> args,
  DateTime now, {
  DateTime? current,
}) {
  if (waitAfter(args, now, other: args['after']) case final moment?) {
    return Resolved({
      for (final MapEntry(:key, :value) in args.entries)
        if (key != 'in' && key != 'after' && key != 'day') key: value,
      'date': isoDay(moment),
      'time': clock(moment),
    });
  }
  final named = dayIn(args, now);
  final wait = _wait(args, now);
  if (wait != null) {
    if (args['time'] == null && named == null) return Resolved(args);
    // "in three days at ten": the day comes from the wait, the hour as said.
    if (named != null || wait.difference(now).inHours < 24) {
      return const Unresolved('Give a day and time, or a wait from now.');
    }
  }
  final time =
      args['time'] as String? ?? (current == null ? null : clock(current));
  if (time == null) {
    return const Unresolved(
      'No time was given. Ask for what time.',
      card: 'For what time?',
    );
  }
  final day =
      named ??
      wait ??
      current ??
      (momentOf(isoDay(now), time).isAfter(now) ? now : dayOf('tomorrow', now));
  final when = momentOf(isoDay(day), time);
  if (!when.isAfter(now)) {
    return Unresolved(
      'That time has passed; it is now ${cardDayTime(now)}.',
      card: 'That time has passed',
    );
  }
  return Resolved({...withDay(args, day)..remove('in'), 'time': time});
}

/// "2 d 1 h 30 min".
String _lengthText(Duration d) => [
  if (d.inDays > 0) '${d.inDays} d',
  if (d.inHours % 24 > 0) '${d.inHours % 24} h',
  if (d.inMinutes % 60 > 0) '${d.inMinutes % 60} min',
  if (d.inSeconds % 60 > 0) '${d.inSeconds % 60} s',
].join(' ');

/// The settled time of [a] as a card shows it.
String? reminderTimeText(Map<String, Object?> a) => a['time'] != null
    ? cardDayTime(momentOf(a['date'], a['time']))
    : a['in'] == null
    ? null
    : 'in ${_lengthText(lengthOf(a['in']))}';

/// "Tue 8 Dec · 16:00 Call the bank".
String reminderLine(Map<String, Object?> r) =>
    '${cardDayTime(DateTime.fromMillisecondsSinceEpoch(r['at']! as int))} '
    '${r['text']}';

/// Which reminder a call means.
final Map<String, Map<String, Object?>> whichReminder = {
  'which': stringProp('The reminder: words of its text, as the user said.'),
  'id': {'type': 'string', settledKey: true},
};

/// Settles `which` to one reminder: [found] gives the outcome for it, with
/// its text and id in the arguments.
Future<Resolution> settleReminder(
  ToolEnv env,
  Map<String, Object?> args,
  Resolution Function(Map<String, Object?> reminder, Map<String, Object?> args)
  found,
) async {
  final all = await listReminders(env);
  final which = args['which']! as String;
  final (items: named, :sure) = namedBy(which, all, (r) => '${r['text']}');
  // Picked before: the same words can name several.
  final picked = named.where((r) => r['id'] == args['id']);
  final matches = picked.isEmpty ? named : picked.toList();
  Resolution of(Map<String, Object?> r) =>
      found(r, {...args, 'which': r['text'], 'id': r['id']});
  switch (matches) {
    case []:
      return Unresolved(
        all.isEmpty
            ? 'No reminders are set.'
            : 'No reminder is called "$which". Call again with the one the '
                  'user means: '
                  '${all.map((r) => '"${r['text']}"').join(', ')}.',
        card: 'No reminder is called “$which”',
      );
    case [final one] when sure || picked.isNotEmpty:
      return of(one);
  }
  final choices = <Choice>[];
  for (final r in matches) {
    switch (of(r)) {
      case Resolved(:final args):
        choices.add(
          Choice(
            '${r['text']}',
            args,
            detail: cardDayTime(
              DateTime.fromMillisecondsSinceEpoch(r['at']! as int),
            ),
          ),
        );
      case final other:
        return other;
    }
  }
  return Ambiguous(
    which,
    choices,
    'The card asks the user which reminder "$which" is.',
  );
}

Future<List<Map<String, Object?>>> listReminders(ToolEnv env) async {
  final r = await env.device('reminder.list', {});
  return [
    for (final i in r.data['items']! as List)
      Map<String, Object?>.from(i as Map),
  ];
}
