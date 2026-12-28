import 'package:aithra/src/tools/phone_areas.dart';
import 'package:aithra/src/tools/tool.dart';
import 'package:aithra/src/tools/tool_run.dart';
import 'package:aithra/src/ui/widgets/session_actions.dart';
import 'package:flutter_test/flutter_test.dart';

ToolRun _run(RunState state, {Handoff? handoff}) => ToolRun(
  name: 'set_reminder',
  arguments: const {},
  app: 'reminders',
  title: 'Reminders',
  verb: 'Set a reminder',
  summary: '',
  risk: ToolRisk.confirm,
  state: state,
  handoff: handoff,
);

void main() {
  final nothing = _run(
    RunState.rejected,
    handoff: const Handoff('reminders', 'call Ana at 6'),
  );
  final done = _run(RunState.done);

  test('a request that came to nothing says so', () {
    expect(
      shownRuns([
        [nothing],
        [],
      ], 0),
      [(0, nothing)],
    );
  });

  test('it is silent once a later reply called something', () {
    final chain = [
      [nothing, done],
      [done],
    ];
    expect(shownRuns(chain, 0), [(1, done)]);
    expect(shownRuns(chain, 1), [(0, done)]);
  });
}
