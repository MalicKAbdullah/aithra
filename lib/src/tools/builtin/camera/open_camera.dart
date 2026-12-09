import '../../tool.dart';
import 'camera.dart';

class OpenCamera extends Tool {
  const OpenCamera();

  @override
  String get name => 'open_camera';
  @override
  String get description => 'Open the camera to take a photo or video.';
  @override
  String get title => 'Camera';
  @override
  String verb(Map<String, Object?> a) => 'Open camera';
  @override
  String get blurb => 'Open the camera for a photo or a video.';
  @override
  ToolRisk get risk => ToolRisk.confirm;
  @override
  Map<String, Object?> get inputSchema => objectSchema(
    {
      'mode': stringProp('Photo or video.', options: ['photo', 'video']),
    },
    required: ['mode'],
  );

  @override
  String summary(Map<String, Object?> a) =>
      a['mode'] == 'video' ? 'Video' : 'Photo';

  @override
  Future<ToolResult> run(
    ToolEnv env,
    Map<String, Object?> a,
    RunContext context,
  ) async => launchResult(
    await env.startIntent(a['mode'] == 'video' ? videoCamera : stillCamera),
    outcome: (app) => Outcome(
      OutcomeKind.awaitingUser,
      'Camera open',
      detail: '${summary(a)} · Take it there',
      handler: app,
    ),
    model: (app) =>
        '${app?.label ?? 'The camera'} is open for a '
        '${summary(a).toLowerCase()}; the user takes it.',
  );
}
