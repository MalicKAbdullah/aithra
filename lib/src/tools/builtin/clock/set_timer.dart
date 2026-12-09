import '../../schema.dart';
import '../../tool.dart';
import 'clock.dart';

/// AlarmClock.EXTRA_LENGTH takes 1 to 86400 seconds
/// (developer.android.com/reference/android/provider/AlarmClock).
const maxTimerSeconds = 86400;

class SetTimer extends Tool {
  const SetTimer();

  @override
  String get name => 'set_timer';
  @override
  String get description => 'Start a countdown timer.';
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
    {'duration': durationProp('How long.'), 'label': stringProp('Timer name.')},
    required: ['duration'],
  );

  @override
  String summary(Map<String, Object?> a) => [
    lengthText(durationSeconds(a['duration']! as String)!),
    if (a['label'] case final String label) label,
  ].join(' · ');

  @override
  Future<Resolution> resolve(ToolEnv env, Map<String, Object?> args) async {
    final s = durationSeconds(args['duration']! as String)!;
    return s > maxTimerSeconds
        ? const Unresolved(
            'Android timers run at most 24 hours. Tell the user; set an '
            'alarm instead if they want one.',
          )
        : Resolved(args);
  }

  @override
  Future<ToolResult> run(
    ToolEnv env,
    Map<String, Object?> a,
    RunContext context,
  ) async {
    final seconds = durationSeconds(a['duration']! as String)!;
    final launch = await env.startIntent({
      'action': 'android.intent.action.SET_TIMER',
      'extras': {
        '${extra}LENGTH': seconds,
        '${extra}MESSAGE': ?a['label'],
        '${extra}SKIP_UI': true,
      },
    });
    final handler = launch is Launched ? launch.handler : null;
    if (launch is Launched) {
      final ends = env.now().add(Duration(seconds: seconds));
      await env.device('ledger.add', {
        'kind': 'timer',
        'item': {
          'label': ?a['label'],
          'seconds': seconds,
          'ends': ends.millisecondsSinceEpoch,
          'expires': ends.millisecondsSinceEpoch,
        },
      });
    }
    final view = await clockView(env, handler, showTimers);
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
