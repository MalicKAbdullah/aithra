import '../../tool.dart';
import 'device.dart';

class SetBrightness extends Tool {
  const SetBrightness();

  @override
  String get name => 'set_brightness';
  @override
  String get description => 'Set the screen brightness, in percent.';
  @override
  String get title => 'Brightness';
  @override
  String verb(Map<String, Object?> a) => 'Set brightness';
  @override
  String get blurb => 'Set the screen brightness.';
  @override
  ToolRisk get risk => ToolRisk.confirm;
  @override
  Map<String, Object?> get inputSchema => objectSchema(
    {'percent': intProp('0 to 100.', min: 0, max: 100)},
    required: ['percent'],
  );

  @override
  String summary(Map<String, Object?> a) => '${a['percent']}%';

  @override
  Future<ToolResult> run(
    ToolEnv env,
    Map<String, Object?> a,
    RunContext context,
  ) async {
    final r = await env.device('brightness.set', {'percent': a['percent']});
    if (!r.ok) {
      return r.problem == 'write_settings'
          ? ToolResult.failed(
              r.text,
              Failure(
                'Aithra isn’t allowed to change the brightness.',
                fix: IntentFix('Allow', writeSettingsAccess.settings),
                retry: true,
              ),
            )
          : deviceFailed(r, 'Couldn’t change the brightness.');
    }
    return ToolResult.ok(
      r.text,
      Outcome(
        OutcomeKind.completed,
        'Brightness ${a['percent']}%',
        undo: DeviceUndo('brightness.restore', {
          'value': r.data['previous'],
          'auto': r.data['previousAuto'],
        }),
      ),
    );
  }
}
