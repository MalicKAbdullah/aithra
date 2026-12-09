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

const _showAlarms = {'action': 'android.intent.action.SHOW_ALARMS'};
const _showTimers = {'action': 'android.intent.action.SHOW_TIMERS'};

/// Where the request's result can be seen: [show] in the app that took it.
/// AlarmClock intents return nothing, so this is how the user checks.
Future<ViewSpec?> _view(
  ToolEnv env,
  AppRef? handler,
  Map<String, Object?> show,
) async {
  if (handler == null) return null;
  final viewer = await env.resolve(show);
  return viewer == handler ? ViewSpec(show, handler) : null;
}

String _length(int s) => [
  if (s ~/ 3600 > 0) '${s ~/ 3600} h',
  if (s % 3600 ~/ 60 > 0) '${s % 3600 ~/ 60} min',
  if (s % 60 > 0) '${s % 60} s',
].join(' ');

class SetAlarm extends Tool {
  const SetAlarm();

  @override
  String get name => 'set_alarm';
  @override
  String get description => 'Set an alarm in the clock app for a time of day.';
  @override
  String get title => 'Set an alarm';
  @override
  String verb(Map<String, Object?> a) => 'Set alarm';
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
  String summary(Map<String, Object?> a) => [
    '${two(a['hour']! as int)}:${two(a['minute']! as int)}',
    if (a['days'] case final List days) 'every ${days.join(', ')}',
    if (a['label'] case final String label) label,
  ].join(' · ');

  @override
  Future<ToolResult> run(
    ToolEnv env,
    Map<String, Object?> a,
    RunContext context,
  ) async {
    final launch = await env.startIntent({
      'action': 'android.intent.action.SET_ALARM',
      'extras': {
        'android.intent.extra.alarm.HOUR': a['hour'],
        'android.intent.extra.alarm.MINUTES': a['minute'],
        'android.intent.extra.alarm.MESSAGE': ?a['label'],
        if (a['days'] case final List days)
          'android.intent.extra.alarm.DAYS': [
            for (final d in days) _calendarDay[d]!,
          ],
        // A request: the clock app may still show its own screen.
        'android.intent.extra.alarm.SKIP_UI': true,
      },
    });
    final handler = launch is Launched ? launch.handler : null;
    final view = await _view(env, handler, _showAlarms);
    return launchResult(
      launch,
      outcome: (app) => Outcome(
        OutcomeKind.handedOff,
        'Alarm set${inApp(app)}',
        detail: summary(a),
        handler: app,
        view: view,
      ),
      model: (app) =>
          'The alarm request (${summary(a)}) went to '
          '${app?.label ?? 'the clock app'}, which sets it.',
    );
  }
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
  String verb(Map<String, Object?> a) => 'Start timer';
  @override
  String get blurb => 'Start a countdown timer in your clock app.';
  @override
  ToolRisk get risk => ToolRisk.confirm;
  @override
  Map<String, Object?> get inputSchema => objectSchema(
    {
      // AlarmClock.EXTRA_LENGTH takes 1 to 86400 seconds
      // (developer.android.com/reference/android/provider/AlarmClock).
      'seconds': intProp('Length in seconds.', min: 1, max: 86400),
      'label': stringProp('Timer name.'),
    },
    required: ['seconds'],
  );

  @override
  String summary(Map<String, Object?> a) => [
    _length(a['seconds']! as int),
    if (a['label'] case final String label) label,
  ].join(' · ');

  @override
  Future<ToolResult> run(
    ToolEnv env,
    Map<String, Object?> a,
    RunContext context,
  ) async {
    final launch = await env.startIntent({
      'action': 'android.intent.action.SET_TIMER',
      'extras': {
        'android.intent.extra.alarm.LENGTH': a['seconds'],
        'android.intent.extra.alarm.MESSAGE': ?a['label'],
        'android.intent.extra.alarm.SKIP_UI': true,
      },
    });
    final handler = launch is Launched ? launch.handler : null;
    final view = await _view(env, handler, _showTimers);
    return launchResult(
      launch,
      outcome: (app) => Outcome(
        OutcomeKind.handedOff,
        'Timer set${inApp(app)}',
        detail: summary(a),
        handler: app,
        view: view,
      ),
      model: (app) =>
          'The timer request (${summary(a)}) went to '
          '${app?.label ?? 'the clock app'}, which starts it.',
    );
  }
}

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
  List<Tool> get tools => const [SetAlarm(), SetTimer()];
  @override
  Map<String, Object?> get handlerIntent => _showAlarms;
}
