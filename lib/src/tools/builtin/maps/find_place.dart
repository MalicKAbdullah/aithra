import '../../tool.dart';
import 'maps.dart';

class FindPlace extends Tool {
  const FindPlace();

  @override
  String get name => 'find_place';
  @override
  String get description =>
      'Show where places are on the map, without directions.';
  @override
  String get title => 'Find a place';
  @override
  String verb(Map<String, Object?> a) => 'Open map';
  @override
  String get blurb => 'Find a place or search nearby in your maps app.';
  @override
  ToolRisk get risk => ToolRisk.confirm;
  @override
  Map<String, Object?> get inputSchema => objectSchema(
    {'query': stringProp('Place, address, or what to look for.')},
    required: ['query'],
  );

  @override
  String summary(Map<String, Object?> a) => '${a['query']}';

  @override
  Future<ToolResult> run(
    ToolEnv env,
    Map<String, Object?> a,
    RunContext context,
  ) async => launchResult(
    await env.startIntent(geoSearch(a['query']! as String)),
    outcome: (app) => Outcome(
      OutcomeKind.handedOff,
      'Opened${inApp(app)}',
      detail: summary(a),
      handler: app,
    ),
    model: (app) =>
        '${app?.label ?? 'The maps app'} shows results for "${a['query']}". '
        'Aithra does not see them.',
  );
}
