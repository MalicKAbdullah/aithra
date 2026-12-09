import '../../tool.dart';
import 'device.dart';

class Flashlight extends Tool {
  const Flashlight();

  @override
  String get name => 'flashlight';
  @override
  String get description => 'Turn the flashlight on or off.';
  @override
  String get title => 'Flashlight';
  @override
  String verb(Map<String, Object?> a) => summary(a);
  @override
  String get blurb => 'Turn the flashlight on or off.';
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
    final r = await env.device('flashlight', {'on': on});
    if (!r.ok) {
      return r.problem == 'no_flash'
          ? ToolResult.failed(
              r.text,
              const Failure('This phone has no flashlight.'),
            )
          : deviceFailed(r, 'Couldn’t change the flashlight.');
    }
    // Undo puts back the state Android reported before the change; with
    // none reported, or no change, there is nothing to put back.
    final was = r.data['was'] as bool?;
    return ToolResult.ok(
      r.text,
      Outcome(
        OutcomeKind.completed,
        on ? 'Flashlight on' : 'Flashlight off',
        undo: was == null || was == on
            ? null
            : DeviceUndo('flashlight', {'on': was}),
      ),
    );
  }
}
