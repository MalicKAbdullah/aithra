import '../../tool.dart';
import 'clock.dart';

class ListTimers extends Tool {
  const ListTimers();

  @override
  String get name => 'list_timers';
  @override
  String get description => 'List running timers you started and time left.';
  @override
  String get title => 'Your timers';
  @override
  String verb(Map<String, Object?> a) => 'Check';
  @override
  String get blurb => 'See the timers Aithra started and the time left.';
  @override
  ToolRisk get risk => ToolRisk.readOnly;
  @override
  Map<String, Object?> get inputSchema => objectSchema({});

  @override
  String summary(Map<String, Object?> a) => 'Timers Aithra started';

  @override
  Future<ToolResult> run(
    ToolEnv env,
    Map<String, Object?> a,
    RunContext context,
  ) async {
    final now = env.now();
    final running = await runningTimers(env, now);
    String line(Map<String, Object?> t) {
      final left = (t['ends']! as int) - now.millisecondsSinceEpoch;
      return [
        if (t['label'] case final String label) label,
        '${lengthText((left / 1000).ceil())} left of '
            '${lengthText(t['seconds']! as int)}',
      ].join(': ');
    }

    final lines = running.map(line).toList();
    return ToolResult.ok(
      '${lines.isEmpty ? 'No timer you started is running.' : 'Running timers you started: ${lines.join('; ')}.'} '
      'Timers started in the clock app itself are not visible to you.',
      Outcome(OutcomeKind.read, switch (lines.length) {
        0 => 'No timers running',
        1 => lines.single,
        final n => '$n timers running',
      }, detail: lines.length > 1 ? lines.join(', ') : null),
    );
  }
}
