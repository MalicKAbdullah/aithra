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
  Map<String, Object?> get inputSchema => objectSchema({
    'time': timeProp('When it rings; leave out if the user gave no time.'),
    // The name update_alarm has for an alarm that is there.
    ...waitProps('which'),
    'label': stringProp(
      'What it is for, like pasta, if they said; never the time.',
    ),
    ...alarmDays,
  });

  @override
  Future<Resolution> resolve(ToolEnv env, Map<String, Object?> args) async {
    final after = waitAfter(args, env.now(), other: args['which']);
    if (after == null && args['time'] != null) {
      return settleRing(args, env.now());
    }
    if (args['in'] == null && args['which'] != null) {
      return const Unresolved(
        '"which" only says what "in" counts from, and "in" is missing: write '
        'how long after it.',
      );
    }
    if (args['in'] == null) {
      return const Unresolved(
        'No time was given. Ask for what time.',
        card: 'For what time?',
      );
    }
    final wait = lengthOf(args['in']);
    if (wait.inHours >= 24) {
      return const Unresolved(
        'An alarm rings within a day. Offer a reminder instead.',
      );
    }
    return settleRing({
      for (final MapEntry(:key, :value) in args.entries)
        // The day of the alarm it counts from is part of the wait.
        if (key != 'in' && key != 'which' && !(after != null && key == 'day'))
          key: value,
      'time': clock(after ?? env.now().add(wait)),
    }, env.now());
  }

  @override
  String summary(Map<String, Object?> a) => alarmText(a);

  @override
  Future<ToolResult> run(
    ToolEnv env,
    Map<String, Object?> a,
    RunContext context,
  ) async {
    if (ringPassed(a, env.now()) case final passed?) return passed;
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
