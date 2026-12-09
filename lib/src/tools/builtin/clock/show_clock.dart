import '../../tool.dart';
import 'clock.dart';

class ShowClock extends Tool {
  const ShowClock();

  @override
  String get name => 'show_clock';
  @override
  String get description => "Open the clock app's alarms or timers.";
  @override
  String get title => 'Open the clock';
  @override
  String verb(Map<String, Object?> a) => 'Open';
  @override
  String get blurb => 'Open your alarms or timers in the clock app.';
  @override
  ToolRisk get risk => ToolRisk.confirm;
  @override
  Map<String, Object?> get inputSchema => objectSchema(
    {
      'screen': stringProp('Which screen.', options: ['alarms', 'timers']),
    },
    required: ['screen'],
  );

  @override
  String summary(Map<String, Object?> a) =>
      a['screen'] == 'alarms' ? 'Alarms' : 'Timers';

  @override
  Future<ToolResult> run(
    ToolEnv env,
    Map<String, Object?> a,
    RunContext context,
  ) async => launchResult(
    await env.startIntent(a['screen'] == 'alarms' ? showAlarms : showTimers),
    outcome: (app) => Outcome(
      OutcomeKind.handedOff,
      'Opened ${summary(a).toLowerCase()}${inApp(app)}',
      handler: app,
    ),
    model: (app) =>
        '${app?.label ?? 'The clock app'} is open on its '
        '${summary(a).toLowerCase()}.',
  );
}
