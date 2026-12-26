import '../../tool.dart';
import 'clock.dart';

class CancelAlarm extends Tool {
  const CancelAlarm();

  @override
  String get name => 'cancel_alarm';
  @override
  String get description => 'Turn off an alarm.';
  @override
  String get title => 'Turn off an alarm';
  @override
  String verb(Map<String, Object?> a) => 'Turn off';
  @override
  String get blurb => 'Turn off an alarm by its time or name.';
  @override
  ToolRisk get risk => ToolRisk.confirm;
  @override
  Map<String, Object?> get inputSchema => objectSchema(
    {'which': stringProp('The alarm: its HH:MM time or its name.')},
    required: ['which'],
  );

  @override
  String summary(Map<String, Object?> a) => '${a['which']}';

  @override
  Future<Resolution> resolve(ToolEnv env, Map<String, Object?> args) =>
      settleAlarm(env, args);

  @override
  Future<ToolResult> run(
    ToolEnv env,
    Map<String, Object?> a,
    RunContext context,
  ) async {
    final which = a['which']! as String;
    final known = await ledgerAlarms(env, which);
    final launch = await env.startIntent(dismissAlarmIntent(which));
    final handler = launch is Launched ? launch.handler : null;
    if (launch is Launched && known.length == 1) {
      await env.device('ledger.remove', {
        'kind': 'alarm',
        'id': known.single['id'],
      });
    }
    // DISMISS_ALARM on a repeating alarm skips only its next ring
    // (AlarmClock.ACTION_DISMISS_ALARM).
    final repeating = known.length == 1 && known.single['days'] != null;
    final view = await clockView(env, handler, showAlarms);
    return launchResult(
      launch,
      outcome: (app) => Outcome(
        OutcomeKind.handedOff,
        repeating ? 'Next ring skipped${inApp(app)}' : 'Alarm off${inApp(app)}',
        detail: repeating
            ? '$which · It still repeats; turn it off in the clock app'
            : which,
        handler: app,
        view: view,
      ),
      model: (app) =>
          '${app?.label ?? 'The clock app'} was asked to turn off the $which '
          'alarm${repeating ? '; it repeats, so only its next ring is skipped and the user turns it off for good in the clock app' : ''}. '
          'If several alarms match, it shows them for the user to pick.',
    );
  }
}
