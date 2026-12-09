import '../../tool.dart';
import 'apps.dart';

class OpenApp extends Tool {
  const OpenApp();

  @override
  String get name => 'open_app';
  @override
  String get description => 'Open an installed app by name.';
  @override
  String get title => 'Open an app';
  @override
  String verb(Map<String, Object?> a) => 'Open';
  @override
  String get blurb => 'Open an app on your phone by name.';
  @override
  ToolRisk get risk => ToolRisk.confirm;
  @override
  Map<String, Object?> get inputSchema =>
      objectSchema({'app': stringProp('App name.')}, required: ['app']);

  @override
  String summary(Map<String, Object?> a) => '${a['app']}';

  @override
  Future<Resolution> resolve(ToolEnv env, Map<String, Object?> args) =>
      resolveApp(env, args, name);

  @override
  Future<ToolResult> run(
    ToolEnv env,
    Map<String, Object?> a,
    RunContext context,
  ) async {
    final label = a['app']! as String;
    final r = await env.device('app.open', {'label': label});
    if (!r.ok) {
      return ToolResult.failed(r.text, Failure('Couldn’t open $label.'));
    }
    return ToolResult.ok(
      'Opened $label.',
      Outcome(
        OutcomeKind.completed,
        'Opened $label',
        handler: AppRef(r.data['package']! as String, label),
      ),
    );
  }
}
