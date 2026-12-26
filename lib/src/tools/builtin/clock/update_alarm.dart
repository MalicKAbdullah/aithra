import '../../tool.dart';
import 'clock.dart';

/// A change to an alarm. Android offers no intent that edits an alarm, so
/// this is DISMISS_ALARM for the old one and SET_ALARM for the new one,
/// shown as one card.
class UpdateAlarm extends Tool {
  const UpdateAlarm();

  @override
  String get name => 'update_alarm';
  @override
  String get description => 'Change the time or name of an alarm.';
  @override
  String get title => 'Change an alarm';
  @override
  String verb(Map<String, Object?> a) => 'Change alarm';
  @override
  String get blurb => 'Move an alarm to another time.';
  @override
  ToolRisk get risk => ToolRisk.confirm;
  @override
  Map<String, Object?> get inputSchema => objectSchema(
    {
      'which': stringProp('The alarm now: its HH:MM time or its name.'),
      'time': timeProp('The new time.'),
      'label': stringProp('A new name.'),
      ...alarmDays,
    },
    required: ['which', 'time'],
  );

  @override
  String summary(Map<String, Object?> a) => '${a['which']} → ${alarmText(a)}';

  @override
  Future<Resolution> resolve(ToolEnv env, Map<String, Object?> args) async {
    final settled = await settleAlarm(env, args);
    if (settled is! Resolved) return settled;
    final a = settled.args;
    if (a['days'] == null && a['day'] == null && a['date'] == null) {
      // The days it repeats on carry over unless changed.
      if (await ledgerAlarms(env, a['which']! as String) case [
        {'days': final List days},
      ]) {
        return Resolved({...a, 'days': days});
      }
    }
    return settleRing(a, env.now());
  }

  @override
  Future<ToolResult> run(
    ToolEnv env,
    Map<String, Object?> a,
    RunContext context,
  ) async {
    if (ringPassed(a, env.now()) case final passed?) return passed;
    final which = a['which']! as String;
    // The old alarm's name carries over unless changed.
    final known = await ledgerAlarms(env, which);
    final old = known.length == 1 ? known.single : null;
    final next = {
      'time': a['time'],
      'label': a['label'] ?? old?['label'],
      'days': a['days'],
      'rings': a['rings'],
    };
    final dismissed = await env.startIntent(dismissAlarmIntent(which));
    if (launchFailed(dismissed) case final failed?) return failed;
    final launch = await env.startIntent(setAlarmIntent(next));
    final handler = launch is Launched ? launch.handler : null;
    if (launch is Launched) {
      if (old != null) {
        await env.device('ledger.remove', {'kind': 'alarm', 'id': old['id']});
      }
      await env.device('ledger.add', {
        'kind': 'alarm',
        'item': alarmEntry(next, env.now()),
      });
    }
    final view = await clockView(env, handler, showAlarms);
    return launchResult(
      launch,
      outcome: (app) => Outcome(
        OutcomeKind.handedOff,
        'Alarm moved${inApp(app)}',
        detail: '$which → ${alarmText(next)}',
        handler: app,
        view: view,
      ),
      model: (app) =>
          '${app?.label ?? 'The clock app'} was asked to turn off the $which '
          'alarm and set one for ${alarmText(next)}. If several alarms '
          'match $which, it shows them for the user to pick.',
    );
  }
}
