import '../../tool.dart';
import '../device/device.dart';

class DoNotDisturb extends Tool {
  const DoNotDisturb();

  @override
  String get name => 'do_not_disturb';
  @override
  String get description => 'Turn Do Not Disturb on or off.';
  @override
  String get title => 'Do Not Disturb';
  @override
  String verb(Map<String, Object?> a) => summary(a);
  @override
  String get blurb => 'Turn Do Not Disturb on or off.';
  @override
  ToolRisk get risk => ToolRisk.confirm;
  @override
  Map<String, Object?> get inputSchema =>
      objectSchema({'on': boolProp('On or off.')}, required: ['on']);

  @override
  String summary(Map<String, Object?> a) =>
      (a['on']! as bool) ? 'Turn on' : 'Turn off';

  @override
  Future<ToolResult> run(
    ToolEnv env,
    Map<String, Object?> a,
    RunContext context,
  ) async {
    final on = a['on']! as bool;
    final r = await env.device('dnd.set', {'on': on});
    if (!r.ok) {
      return r.problem == 'dnd_access'
          ? needsDnd(r, 'Aithra isn’t allowed to change Do Not Disturb.')
          : deviceFailed(r, 'Couldn’t change Do Not Disturb.');
    }
    return ToolResult.ok(
      r.text,
      Outcome(
        OutcomeKind.completed,
        on ? 'Do Not Disturb on' : 'Do Not Disturb off',
        undo: DeviceUndo('dnd.restore', {'filter': r.data['previous']}),
      ),
    );
  }
}
