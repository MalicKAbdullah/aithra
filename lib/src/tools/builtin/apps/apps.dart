import '../../tool.dart';
import 'app_info.dart';
import 'open_app.dart';

class AppsProvider extends ToolProvider {
  const AppsProvider();

  @override
  String get id => 'apps';
  @override
  String get title => 'Apps';
  @override
  String get description => 'Open any app by name';
  @override
  bool get builtIn => true;
  @override
  List<Tool> get tools => const [OpenApp(), AppInfo()];
}

/// The installed app [args]' `app` names: the label it equals, ignoring
/// case. Without one, the model hears which installed apps the embedding
/// model finds related, so it can pick one or tell the user.
Future<Resolution> resolveApp(
  ToolEnv env,
  Map<String, Object?> args,
  String tool,
) async {
  final asked = (args['app']! as String).trim();
  final labels = await env.appLabels();
  final key = asked.toLowerCase();
  for (final l in labels) {
    if (l.toLowerCase() == key) return Resolved({...args, 'app': l});
  }
  final related = await env.related(asked, labels);
  return Unresolved(
    related.isEmpty
        ? 'No app named "$asked" is installed on this phone.'
        : 'No app is named exactly "$asked". Installed apps with related '
              'names: ${related.join(', ')}. Call $tool again with one of '
              'them only if it is what the user meant.',
    card: 'No app is called “$asked”',
  );
}
