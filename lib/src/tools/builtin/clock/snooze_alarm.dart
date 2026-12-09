import '../../tool.dart';
import 'clock.dart';

class SnoozeAlarm extends Tool {
  const SnoozeAlarm();

  @override
  String get name => 'snooze_alarm';
  @override
  String get description => 'Snooze the alarm that is ringing.';
  @override
  String get title => 'Snooze';
  @override
  String verb(Map<String, Object?> a) => 'Snooze';
  @override
  String get blurb => 'Snooze a ringing alarm.';
  @override
  ToolRisk get risk => ToolRisk.confirm;
  @override
  Map<String, Object?> get inputSchema => objectSchema({
    'minutes': intProp('How long; leave out for the clock app’s own.', min: 1),
  });

  @override
  String summary(Map<String, Object?> a) =>
      a['minutes'] == null ? 'Ringing alarm' : '${a['minutes']} min';

  @override
  Future<ToolResult> run(
    ToolEnv env,
    Map<String, Object?> a,
    RunContext context,
  ) async => launchResult(
    await env.startIntent({
      'action': 'android.intent.action.SNOOZE_ALARM',
      'extras': {'${extra}SNOOZE_DURATION': ?a['minutes']},
    }),
    // SNOOZE_ALARM acts only on an alarm that is ringing; the clock app
    // reports nothing back (AlarmClock.ACTION_SNOOZE_ALARM).
    outcome: (app) => Outcome(
      OutcomeKind.handedOff,
      'Snooze sent${inApp(app)}',
      detail: '${summary(a)} · Applies if an alarm is ringing',
      handler: app,
    ),
    model: (app) =>
        '${app?.label ?? 'The clock app'} was asked to snooze the ringing '
        'alarm; if none is ringing, nothing happens.',
  );
}
