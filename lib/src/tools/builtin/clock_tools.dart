import '../tool.dart';

const _weekdays = ['mon', 'tue', 'wed', 'thu', 'fri', 'sat', 'sun'];

// Calendar.DAY_OF_WEEK values, which AlarmClock.EXTRA_DAYS takes.
const _calendarDay = {
  'sun': 1,
  'mon': 2,
  'tue': 3,
  'wed': 4,
  'thu': 5,
  'fri': 6,
  'sat': 7,
};

class SetAlarm extends Tool {
  const SetAlarm();

  @override
  String get name => 'set_alarm';
  @override
  String get description => 'Set an alarm in the clock app for a time of day.';
  @override
  String get title => 'Set an alarm';

  @override
  String get blurb => 'Set an alarm in your clock app.';
  @override
  ToolRisk get risk => ToolRisk.confirm;
  @override
  Map<String, Object?> get inputSchema => objectSchema(
    {
      'hour': intProp('Hour, 0-23.', min: 0, max: 23),
      'minute': intProp('Minute, 0-59.', min: 0, max: 59),
      'label': stringProp('Alarm name.'),
      'days': stringListProp(
        'Weekdays to repeat on; leave out for a one-time alarm.',
        options: _weekdays,
      ),
    },
    required: ['hour', 'minute'],
  );

  @override
  String summary(Map<String, Object?> a) =>
      '${two(a['hour']! as int)}:${two(a['minute']! as int)}'
      '${a['label'] == null ? '' : ' "${a['label']}"'}'
      '${a['days'] == null ? '' : ', every ${(a['days']! as List).join(', ')}'}';

  @override
  Future<ToolResult> run(ToolEnv env, Map<String, Object?> a) =>
      env.startIntent({
        'action': 'android.intent.action.SET_ALARM',
        'extras': {
          'android.intent.extra.alarm.HOUR': a['hour'],
          'android.intent.extra.alarm.MINUTES': a['minute'],
          'android.intent.extra.alarm.MESSAGE': ?a['label'],
          if (a['days'] case final List days)
            'android.intent.extra.alarm.DAYS': [
              for (final d in days) _calendarDay[d]!,
            ],
          'android.intent.extra.alarm.SKIP_UI': false,
        },
      });
}

class SetTimer extends Tool {
  const SetTimer();

  @override
  String get name => 'set_timer';
  @override
  String get description => 'Start a countdown timer in the clock app.';
  @override
  String get title => 'Start a timer';

  @override
  String get blurb => 'Start a countdown timer in your clock app.';
  @override
  ToolRisk get risk => ToolRisk.confirm;
  @override
  Map<String, Object?> get inputSchema => objectSchema(
    {
      'seconds': intProp('Length in seconds.', min: 1),
      'label': stringProp('Timer name.'),
    },
    required: ['seconds'],
  );

  @override
  String summary(Map<String, Object?> a) {
    final s = a['seconds']! as int;
    final text = [
      if (s ~/ 3600 > 0) '${s ~/ 3600} h',
      if (s % 3600 ~/ 60 > 0) '${s % 3600 ~/ 60} min',
      if (s % 60 > 0) '${s % 60} s',
    ].join(' ');
    return text + (a['label'] == null ? '' : ' "${a['label']}"');
  }

  @override
  Future<ToolResult> run(ToolEnv env, Map<String, Object?> a) =>
      env.startIntent({
        'action': 'android.intent.action.SET_TIMER',
        'extras': {
          'android.intent.extra.alarm.LENGTH': a['seconds'],
          'android.intent.extra.alarm.MESSAGE': ?a['label'],
          'android.intent.extra.alarm.SKIP_UI': false,
        },
      });
}

class ClockProvider extends ToolProvider {
  const ClockProvider();

  @override
  String get id => 'clock';
  @override
  String get title => 'Alarms and timers';
  @override
  String get description => 'Set alarms and timers in the clock app.';
  @override
  bool get builtIn => true;
  @override
  List<Tool> get tools => const [SetAlarm(), SetTimer()];
}
