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

/// "Mon–Fri", "Every Sat, Sun".
String daysText(List<Object?> days) {
  final set = days.toSet();
  if (set.length == 7) return 'Every day';
  if (set.length == 5 && !set.contains('sat') && !set.contains('sun')) {
    return 'Mon–Fri';
  }
  return 'Every ${[for (final d in weekdays)
    if (set.contains(d)) '${d[0].toUpperCase()}${d.substring(1)}'].join(', ')}';
}

/// An alarm as cards and the model read it: "Sun 27 Dec, 07:00, gym",
/// "Mon–Fri, 07:00, gym". The day comes first, as the part most easily
/// wrong.
String alarmText(Map<String, Object?> a) => [
  if (a['days'] case final List days) daysText(days),
  if (a['rings'] case final String day) cardDay(localDate(day)!),
  '${a['time']}',
  if (a['label'] case final String label) label,
].join(', ');

/// The days an alarm can be given: those it repeats on, or the one it rings
/// on. Without the second, the model puts "tomorrow" in the first; without
/// "tonight", it passes on eleven tonight as eleven today, in the morning.
final Map<String, Map<String, Object?>> alarmDays = {
  'days': stringListProp(
    'If it repeats, like every Saturday or on weekdays: its weekdays.',
    options: weekdays,
  ),
  for (final MapEntry(:key, :value) in dayProps(
    'If it rings once: the day.',
  ).entries)
    key: key == 'day' ? {...value, 'enum': _alarmDayWords} : value,
  'rings': {'type': 'string', 'format': 'date', settledKey: true},
};

const _tonight = 'tonight';

/// The words of an alarm's `day`. Weekdays are spelled as in `days`: with two
/// spellings the model mixes them, and the call is refused.
const _alarmDayWords = ['today', _tonight, 'tomorrow', ...weekdays];

/// The one of [dayWords] that [word], of [_alarmDayWords], means.
String _dayWord(String word) => dayWords.firstWhere((d) => d.startsWith(word));

/// [time], said of tonight, on the 24-hour clock: tonight is from five in the
/// evening to six in the morning, so eleven is 23:00 and twelve is 00:00.
/// Null when no reading of it is at night.
String? _tonightTime(String time) {
  final (h, m) = timeOfDay(time)!;
  final hour = switch (h) {
    < 6 || >= 17 => h,
    <= 12 => (h + 12) % 24,
    _ => null,
  };
  return hour == null ? null : '${two(hour)}:${two(m)}';
}

/// Settles `rings`, the day the alarm in [args] rings unless it repeats. Kept
/// apart from the day the user named, so that a time changed on the card finds
/// its own day. SET_ALARM takes no date: an alarm that does not repeat rings
/// the next time its hour comes round, so any other day cannot be set.
Resolution settleRing(Map<String, Object?> args, DateTime now) {
  final word = args['date'] == null ? args['day'] as String? : null;
  final tonight = word == _tonight;
  final named = tonight
      ? null
      : dayIn({
          'date': ?args['date'],
          if (word != null) 'day': _dayWord(word),
        }, now);
  if (args['days'] != null) {
    return named == null && !tonight
        ? Resolved({...args}..remove('rings'))
        : const Unresolved(
            'Give the day it rings or the weekdays it repeats on, not both.',
          );
  }
  final said = args['time']! as String;
  final time = tonight ? _tonightTime(said) : said;
  final next = time == null ? null : nextRing(now, timeOfDay(time)!);
  final morning = DateTime(now.year, now.month, now.day + 1, 6);
  if (next == null || (tonight && !next.isBefore(morning))) {
    return Unresolved(
      'No alarm was set: $said is not tonight.',
      failure: const Failure('That time isn’t tonight'),
    );
  }
  if (named != null && isoDay(named) != isoDay(next)) {
    return Unresolved(
      'No alarm was set. A one-time alarm can only be set for the next $time, '
      'which is ${cardDay(next)}, not ${cardDay(named)}.',
      failure: Failure(
        momentOf(isoDay(named), time).isBefore(now)
            ? 'That time has passed'
            : 'Your clock app can’t set a one-time alarm for '
                  '${cardDay(named)}',
      ),
    );
  }
  return Resolved({
    ...withDay(args, tonight ? next : named),
    'time': time,
    'rings': isoDay(next),
  });
}

/// Why the alarm in [a] can no longer be set: its time passed while its card
/// waited, so it would ring a day later than the card says.
ToolResult? ringPassed(Map<String, Object?> a, DateTime now) {
  if (a['rings'] == null) return null;
  final next = nextRing(now, timeOfDay(a['time']! as String)!);
  if (isoDay(next) == a['rings']) return null;
  return ToolResult.failed(
    'No alarm was set: ${alarmText(a)} has passed.',
    const Failure('That time has passed'),
  );
}

/// The next moment a one-time alarm at [time] rings after [now].
DateTime nextRing(DateTime now, (int, int) time) {
  final today = DateTime(now.year, now.month, now.day, time.$1, time.$2);
  return today.isAfter(now)
      ? today
      : DateTime(now.year, now.month, now.day + 1, time.$1, time.$2);
}

/// The SET_ALARM intent for [a] (time, label, days). It carries no date: see
/// [settleRing].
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
  'rings': ?a['rings'],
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
