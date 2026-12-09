import '../../tool.dart';
import 'clock.dart';

/// Stops a timer as far as Android lets another app: DISMISS_TIMER without
/// a timer's deep link dismisses only timers that have gone off, and the
/// deep link of a running timer is given to no third-party app
/// (AlarmClock.ACTION_DISMISS_TIMER). A running timer Aithra started is
/// therefore cancelled by the user on the clock app's timers screen,
/// which this opens.
class CancelTimer extends Tool {
  const CancelTimer();

  @override
  String get name => 'cancel_timer';
  @override
  String get description => 'Stop or cancel a timer.';
  @override
  String get title => 'Stop a timer';
  @override
  String verb(Map<String, Object?> a) => 'Stop timer';
  @override
  String get blurb =>
      'Stop a timer that rang, or open your timers to cancel one.';
  @override
  ToolRisk get risk => ToolRisk.confirm;
  @override
  Map<String, Object?> get inputSchema =>
      objectSchema({'label': stringProp('Timer name, if it has one.')});

  @override
  String summary(Map<String, Object?> a) => '${a['label'] ?? 'Timer'}';

  @override
  Future<ToolResult> run(
    ToolEnv env,
    Map<String, Object?> a,
    RunContext context,
  ) async {
    final running = await runningTimers(env, env.now());
    if (running.isNotEmpty) {
      final launch = await env.startIntent(showTimers);
      return launchResult(
        launch,
        outcome: (app) => Outcome(
          OutcomeKind.awaitingUser,
          'Cancel it${inApp(app)}',
          detail: 'Android lets only the clock app cancel a running timer',
          handler: app,
        ),
        model: (app) =>
            'Android lets no other app cancel a running timer, so '
            '${app?.label ?? 'the clock app'} is open on its timers for the '
            'user to cancel it there. It is not cancelled yet.',
      );
    }
    final launch = await env.startIntent({
      'action': 'android.intent.action.DISMISS_TIMER',
    });
    return launchResult(
      launch,
      outcome: (app) => Outcome(
        OutcomeKind.handedOff,
        'Timer stopped${inApp(app)}',
        detail: 'Timers that went off',
        handler: app,
      ),
      model: (app) =>
          '${app?.label ?? 'The clock app'} was asked to stop the timers that '
          'went off.',
    );
  }
}
