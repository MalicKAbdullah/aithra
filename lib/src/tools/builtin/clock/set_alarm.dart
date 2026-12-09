import '../../tool.dart';
import 'clock.dart';

class SetAlarm extends Tool {
  const SetAlarm();

  @override
  String get name => 'set_alarm';
  @override
  String get description => 'Set an alarm for a time of day.';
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
      'time': timeProp('When it rings.'),
      'label': stringProp('Alarm name.'),
      'days': stringListProp(
        'Weekdays it repeats on; leave out for once.',
        options: weekdays,
      ),
    },
    required: ['time'],
  );

  @override
  String summary(Map<String, Object?> a) => alarmText(a);

  @override
  Future<ToolResult> run(
    ToolEnv env,
    Map<String, Object?> a,
    RunContext context,
  ) async {
    final launch = await env.startIntent(setAlarmIntent(a));
    final handler = launch is Launched ? launch.handler : null;
    if (launch is Launched) {
      await env.device('ledger.add', {
        'kind': 'alarm',
        'item': alarmEntry(a, env.now()),
      });
    }
    final view = await clockView(env, handler, showAlarms);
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
