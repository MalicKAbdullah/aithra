import '../../tool.dart';
import 'apps.dart';

/// Android's page for an app (Settings.ACTION_APPLICATION_DETAILS_SETTINGS),
/// where the user stops it, clears its storage or changes its permissions.
class AppInfo extends Tool {
  const AppInfo();

  @override
  String get name => 'app_info';
  @override
  String get description =>
      "Open an app's settings page: storage, permissions, force stop.";
  @override
  String get title => 'App info';
  @override
  String verb(Map<String, Object?> a) => 'Open';
  @override
  String get blurb => "Open an app's settings page.";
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
    final r = await env.device('app.info', {'label': label});
    if (!r.ok) {
      return ToolResult.failed(r.text, Failure('Couldn’t open $label’s page.'));
    }
    return ToolResult.ok(
      'The settings page of $label is open for the user.',
      Outcome(
        OutcomeKind.awaitingUser,
        '$label app info',
        detail: 'Open in Settings',
      ),
    );
  }
}
