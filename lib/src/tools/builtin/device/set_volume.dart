import '../../tool.dart';
import 'device.dart';

class SetVolume extends Tool {
  const SetVolume();

  @override
  String get name => 'set_volume';
  @override
  String get description => 'Set a volume, in percent.';
  @override
  String get title => 'Set the volume';
  @override
  String verb(Map<String, Object?> a) => 'Set volume';
  @override
  String get blurb => 'Set the media, ring, alarm or notification volume.';
  @override
  ToolRisk get risk => ToolRisk.confirm;
  @override
  Map<String, Object?> get inputSchema => objectSchema(
    {
      'percent': intProp('0 to 100.', min: 0, max: 100),
      'stream': stringProp(
        'Which volume.',
        options: ['media', 'ring', 'alarm', 'notification'],
      ),
    },
    required: ['percent', 'stream'],
  );

  @override
  String summary(Map<String, Object?> a) =>
      '${switch (a['stream']) {
        'media' => 'Media',
        'ring' => 'Ring',
        'alarm' => 'Alarm',
        _ => 'Notification',
      }} ${a['percent']}%';

  @override
  Future<ToolResult> run(
    ToolEnv env,
    Map<String, Object?> a,
    RunContext context,
  ) async {
    final r = await env.device('volume.set', {
      'stream': a['stream'],
      'percent': a['percent'],
    });
    if (!r.ok) {
      return r.problem == 'dnd_access'
          ? needsDnd(r, 'Android needs Do Not Disturb access for this.')
          : deviceFailed(r, 'Couldn’t change the volume.');
    }
    return ToolResult.ok(
      r.text,
      Outcome(
        OutcomeKind.completed,
        summary(a).replaceFirst(' ', ' volume '),
        undo: DeviceUndo('volume.restore', {
          'stream': a['stream'],
          'index': r.data['previous'],
        }),
      ),
    );
  }
}
