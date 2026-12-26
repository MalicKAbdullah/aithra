import '../../tool.dart';
import 'maps.dart';

/// Directions start in Google Maps' turn-by-turn navigation
/// (google.navigation:q=…&mode=…, developers.google.com/maps/documentation/
/// urls/android-intents). A phone without it shows the place in whatever
/// maps app takes a geo URI, where the user asks for directions.
class Navigate extends Tool {
  const Navigate();

  static const modes = {'drive': 'd', 'walk': 'w', 'bike': 'b', 'transit': 'l'};

  @override
  String get name => 'navigate';
  @override
  String get description =>
      'Give directions or a route to a place, or to the nearest of a kind.';
  @override
  String get title => 'Directions';
  @override
  String verb(Map<String, Object?> a) => 'Start directions';
  @override
  String get blurb => 'Get directions in your maps app.';
  @override
  ToolRisk get risk => ToolRisk.confirm;
  @override
  Map<String, Object?> get inputSchema => objectSchema(
    {
      'destination': stringProp('Place name or address.'),
      'mode': stringProp(
        'How, if the user said.',
        options: modes.keys.toList(),
      ),
    },
    required: ['destination'],
  );

  @override
  String summary(Map<String, Object?> a) =>
      [a['destination'], ?a['mode']].join(' · ');

  @override
  Future<ToolResult> run(
    ToolEnv env,
    Map<String, Object?> a,
    RunContext context,
  ) async {
    final to = a['destination']! as String;
    final launch = await env.startIntent({
      'action': 'android.intent.action.VIEW',
      'uri':
          'google.navigation:q=${Uri.encodeComponent(to)}'
          '${a['mode'] == null ? '' : '&mode=${modes[a['mode']]}'}',
    });
    if (launch is NoHandler) {
      return launchResult(
        await env.startIntent(geoSearch(to)),
        outcome: (app) => Outcome(
          OutcomeKind.awaitingUser,
          'Opened${inApp(app)}',
          detail: '$to · Ask for directions there',
          handler: app,
        ),
        model: (app) =>
            '${app?.label ?? 'The maps app'} shows "$to"; the user starts '
            'directions there.',
      );
    }
    return launchResult(
      launch,
      outcome: (app) => Outcome(
        OutcomeKind.handedOff,
        'Directions started${inApp(app)}',
        detail: summary(a),
        handler: app,
      ),
      model: (app) =>
          '${app?.label ?? 'The maps app'} is giving directions '
          '(${summary(a)}).',
    );
  }
}
