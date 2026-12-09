import '../../tool.dart';
import 'device.dart';

class SetRinger extends Tool {
  const SetRinger();

  @override
  String get name => 'set_ringer';
  @override
  String get description => 'Set the ringer to ring, vibrate or silent.';
  @override
  String get title => 'Ringer';
  @override
  String verb(Map<String, Object?> a) => 'Set ringer';
  @override
  String get blurb => 'Switch between ring, vibrate and silent.';
  @override
  ToolRisk get risk => ToolRisk.confirm;
  @override
  Map<String, Object?> get inputSchema => objectSchema(
    {
      'mode': stringProp('Mode.', options: ['normal', 'vibrate', 'silent']),
    },
    required: ['mode'],
  );

  @override
  String summary(Map<String, Object?> a) => switch (a['mode']) {
    'normal' => 'Ring',
    'vibrate' => 'Vibrate',
    _ => 'Silent',
  };

  @override
  Future<ToolResult> run(
    ToolEnv env,
    Map<String, Object?> a,
    RunContext context,
  ) async {
    final r = await env.device('ringer.set', {'mode': a['mode']});
    if (!r.ok) {
      return r.problem == 'dnd_access'
          ? needsDnd(r, 'Android needs Do Not Disturb access for silent.')
          : deviceFailed(r, 'Couldn’t change the ringer.');
    }
    return ToolResult.ok(
      r.text,
      Outcome(
        OutcomeKind.completed,
        'Ringer: ${summary(a).toLowerCase()}',
        undo: DeviceUndo('ringer.restore', {'mode': r.data['previous']}),
      ),
    );
  }
}
