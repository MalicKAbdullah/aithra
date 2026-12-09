import '../../schema.dart';
import '../../tool.dart';
import 'media.dart';

class MediaControl extends Tool {
  const MediaControl();

  @override
  String get name => 'media_control';
  @override
  String get description => 'Play, pause, skip or seek what is playing.';
  @override
  String get title => 'Control what’s playing';
  @override
  String verb(Map<String, Object?> a) => summary(a);
  @override
  String get blurb => "Play, pause, skip or seek what's playing.";
  @override
  ToolRisk get risk => ToolRisk.confirm;
  @override
  Map<String, Object?> get inputSchema => objectSchema(
    {
      'action': stringProp(
        'What to do.',
        options: ['play', 'pause', 'next', 'previous', 'seek'],
      ),
      'position': durationProp('For seek: where in the track.'),
    },
    required: ['action'],
  );

  @override
  String summary(Map<String, Object?> a) => switch (a['action']) {
    'play' => 'Play',
    'pause' => 'Pause',
    'next' => 'Next track',
    'previous' => 'Previous track',
    _ => 'Go to ${a['position']}',
  };

  @override
  Future<Resolution> resolve(ToolEnv env, Map<String, Object?> args) async =>
      args['action'] == 'seek' && args['position'] == null
      ? const Unresolved('Seek needs a position.')
      : Resolved(args);

  @override
  Future<ToolResult> run(
    ToolEnv env,
    Map<String, Object?> a,
    RunContext context,
  ) async {
    final seek = a['action'] == 'seek';
    final r = seek
        ? await env.device('media.seek', {
            'ms': durationSeconds(a['position']! as String)! * 1000,
          })
        : await env.device('media.key', {'command': a['action']});
    if (!r.ok) {
      return switch (r.problem) {
        'listener' => noListener,
        'nothing' => const ToolResult.failed(
          'Nothing is playing.',
          Failure('Nothing is playing'),
        ),
        _ => ToolResult.failed(
          r.text,
          const Failure('Couldn’t reach what’s playing.', retry: true),
        ),
      };
    }
    final app = r.data['app'] as String?;
    // A media key reports nothing back from the player.
    return ToolResult.ok(
      r.text,
      Outcome(
        OutcomeKind.handedOff,
        summary(a),
        detail: app == null ? 'Sent to what’s playing' : 'Sent to $app',
      ),
    );
  }
}
