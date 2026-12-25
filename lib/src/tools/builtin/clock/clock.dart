import '../../schema.dart';
import '../../tool.dart';
import 'cancel_alarm.dart';
import 'cancel_timer.dart';
import 'list_alarms.dart';
import 'list_timers.dart';
import 'set_alarm.dart';
import 'set_timer.dart';
import 'snooze_alarm.dart';
import 'update_alarm.dart';

/// The clock app, through Android's AlarmClock intents
/// (developer.android.com/reference/android/provider/AlarmClock). Clock
/// apps give other apps no list of their alarms or timers and no id for
/// what they set, so Aithra keeps a ledger of what it set itself
/// (`ledger.*`, encrypted on the phone) and says that its lists cover
/// only those.
class ClockProvider extends ToolProvider {
  const ClockProvider();

  @override
  String get id => 'clock';
  @override
  String get title => 'Clock';
  @override
  String get description => 'Alarms and timers';
  @override
  bool get builtIn => true;
  @override
  List<Tool> get tools => const [
    SetAlarm(),
    UpdateAlarm(),
    CancelAlarm(),
    ListAlarms(),
    SnoozeAlarm(),
    SetTimer(),
    CancelTimer(),
    ListTimers(),
  ];
  @override
  Map<String, Object?> get handlerIntent => showAlarms;
}

const showAlarms = {'action': 'android.intent.action.SHOW_ALARMS'};
const showTimers = {'action': 'android.intent.action.SHOW_TIMERS'};

const weekdays = ['mon', 'tue', 'wed', 'thu', 'fri', 'sat', 'sun'];

// Calendar.DAY_OF_WEEK values, which AlarmClock.EXTRA_DAYS takes.
const calendarDay = {
  'sun': 1,
  'mon': 2,
  'tue': 3,
  'wed': 4,
  'thu': 5,
  'fri': 6,
  'sat': 7,
};

const extra = 'android.intent.extra.alarm.';

/// Where a request's result can be seen: [show] in the app that took it.
/// AlarmClock intents return nothing, so this is how the user checks.
Future<ViewSpec?> clockView(
  ToolEnv env,
  AppRef? handler,
  Map<String, Object?> show,
) async {
  if (handler == null) return null;
  final viewer = await env.resolve(show);
  return viewer == handler ? ViewSpec(show, handler) : null;
}

/// "1 h 30 min".
String lengthText(int s) => [
  if (s ~/ 3600 > 0) '${s ~/ 3600} h',
  if (s % 3600 ~/ 60 > 0) '${s % 3600 ~/ 60} min',
  if (s % 60 > 0) '${s % 60} s',
].join(' ');

/// "Mon–Fri", "every Sat, Sun".
String daysText(List<Object?> days) {
  final set = days.toSet();
  if (set.length == 7) return 'every day';
  if (set.length == 5 && !set.contains('sat') && !set.contains('sun')) {
    return 'Mon–Fri';
  }
  return 'every ${[for (final d in weekdays)
    if (set.contains(d)) '${d[0].toUpperCase()}${d.substring(1)}'].join(', ')}';
}

/// An alarm as cards and the model read it: "07:00 · gym · Mon–Fri".
String alarmText(Map<String, Object?> a) => [
  '${a['time']}',
  if (a['label'] case final String label) label,
  if (a['days'] case final List days) daysText(days),
].join(' · ');

/// The next moment a one-time alarm at [time] rings after [now].
DateTime nextRing(DateTime now, (int, int) time) {
  final today = DateTime(now.year, now.month, now.day, time.$1, time.$2);
  return today.isAfter(now) ? today : today.add(const Duration(days: 1));
}

/// The SET_ALARM intent for [a] (time, label, days).
Map<String, Object?> setAlarmIntent(Map<String, Object?> a) {
  final (h, m) = timeOfDay(a['time']! as String)!;
  return {
    'action': 'android.intent.action.SET_ALARM',
    'extras': {
      '${extra}HOUR': h,
      '${extra}MINUTES': m,
      '${extra}MESSAGE': ?a['label'],
      if (a['days'] case final List days)
        '${extra}DAYS': [for (final d in days) calendarDay[d]!],
      // A request: the clock app may still show its own screen.
      '${extra}SKIP_UI': true,
    },
  };
}

/// The ledger entry of an alarm Aithra set: a one-time alarm leaves the
/// ledger once it has rung.
Map<String, Object?> alarmEntry(Map<String, Object?> a, DateTime now) => {
  'time': a['time'],
  'label': ?a['label'],
  'days': ?a['days'],
  if (a['days'] == null)
    'expires': nextRing(
      now,
      timeOfDay(a['time']! as String)!,
    ).millisecondsSinceEpoch,
};

/// The DISMISS_ALARM intent for the alarm [which] names: its time (HH:MM)
/// or a word of its label (ALARM_SEARCH_MODE_TIME or _LABEL).
Map<String, Object?> dismissAlarmIntent(String which) {
  final time = timeOfDay(which);
  return {
    'action': 'android.intent.action.DISMISS_ALARM',
    'extras': time == null
        ? {'${extra}SEARCH_MODE': 'android.label', '${extra}MESSAGE': which}
        : {
            '${extra}SEARCH_MODE': 'android.time',
            '${extra}HOUR': time.$1,
            '${extra}MINUTES': time.$2,
            // Without IS_PM the hour is ambiguous to the clock app, which
            // then asks the user.
            '${extra}IS_PM': time.$1 >= 12,
          },
  };
}

/// The alarms Aithra set that [which] names (a time or a word of a label).
Future<List<Map<String, Object?>>> ledgerAlarms(
  ToolEnv env,
  String which,
) async {
  final r = await env.device('ledger.list', {'kind': 'alarm'});
  final items = [
    for (final i in r.data['items']! as List)
      Map<String, Object?>.from(i as Map),
  ];
  final time = timeOfDay(which);
  if (time != null) {
    return [
      for (final i in items)
        if (timeOfDay(i['time']! as String) == time) i,
    ];
  }
  final (items: named, :sure) = namedBy(
    which,
    items,
    (i) => '${i['label'] ?? ''}',
  );
  return sure ? named : const [];
}

/// Settles "the gym alarm" to the name the clock app holds, "gym": it finds
/// an alarm by its label. One Aithra did not set keeps the user's words.
Future<Resolution> settleAlarm(ToolEnv env, Map<String, Object?> args) async {
  final which = args['which']! as String;
  if (timeOfDay(which) != null) return Resolved(args);
  return switch (await ledgerAlarms(env, which)) {
    [final one] => Resolved({...args, 'which': one['label']}),
    _ => Resolved(args),
  };
}

/// The timers Aithra started that are still counting down at [now].
Future<List<Map<String, Object?>>> runningTimers(
  ToolEnv env,
  DateTime now,
) async {
  final r = await env.device('ledger.list', {'kind': 'timer'});
  return [
    for (final i in r.data['items']! as List)
      if ((i as Map)['ends']! as int > now.millisecondsSinceEpoch)
        Map<String, Object?>.from(i),
  ];
}
