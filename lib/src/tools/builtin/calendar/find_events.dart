import '../../schema.dart';
import '../../tool.dart';
import 'calendar.dart';

class FindEvents extends Tool {
  const FindEvents();

  @override
  String get name => 'find_events';
  @override
  String get description =>
      'Find calendar events between two dates, or by words in them.';
  @override
  String get title => 'Your calendar';
  @override
  String verb(Map<String, Object?> a) => 'Read calendar';
  @override
  String get blurb => "See what's on your calendar.";
  @override
  ToolRisk get risk => ToolRisk.readOnly;
  @override
  String? get permission => readCalendar;
  @override
  Map<String, Object?> get inputSchema => objectSchema({
    'from': dateProp('First day; leave out for from now.'),
    'to': dateProp('Last day, included.'),
    'query': stringProp('Words in the event, like dentist.'),
  });

  @override
  String summary(Map<String, Object?> a) => [
    if (a['query'] case final String q) '“$q”',
    if (a['from'] case final String f) cardDay(localDate(f)!),
    if (a['to'] case final String t when t != a['from'])
      'to ${cardDay(localDate(t)!)}',
  ].join(' · ');

  @override
  Future<Resolution> resolve(ToolEnv env, Map<String, Object?> args) async {
    if (args['query'] == null && args['from'] == null && args['to'] == null) {
      return const Unresolved('Give the days (from, to) or a query.');
    }
    final from = args['from'], to = args['to'];
    if (from is String &&
        to is String &&
        localDate(to)!.isBefore(localDate(from)!)) {
      return const Unresolved('"to" is before "from".');
    }
    return Resolved(args);
  }

  @override
  Future<ToolResult> run(
    ToolEnv env,
    Map<String, Object?> a,
    RunContext context,
  ) async {
    final now = env.now();
    final from = a['from'] == null ? now : localDate(a['from']! as String)!;
    // The last day is included: the span ends at the next midnight. A
    // single day given as "from" alone is that day; a query alone
    // searches everything ahead.
    final last = switch ((a['to'], a['from'], a['query'])) {
      (final String t, _, _) => localDate(t),
      (null, final String f, _) => localDate(f),
      (null, null, null) => DateTime(now.year, now.month, now.day),
      _ => null,
    };
    final to = last == null
        ? null
        : DateTime(last.year, last.month, last.day + 1);
    final r = await env.device('calendar.read', {
      'from': from.millisecondsSinceEpoch,
      'to': ?to?.millisecondsSinceEpoch,
      'query': ?a['query'],
    });
    if (!r.ok) {
      return ToolResult.failed(
        r.text,
        const Failure('Couldn’t read your calendar.', retry: true),
      );
    }
    final events = [
      for (final e in (r.data['events'] as List?) ?? const [])
        Map<String, Object?>.from(e as Map),
    ];
    final count = r.data['count']! as int;
    return ToolResult.ok(
      events.isEmpty
          ? (count == 0 ? 'No events found.' : r.text)
          : events.map(eventLine).join('\n'),
      Outcome(OutcomeKind.read, switch (count) {
        0 => 'Nothing on your calendar',
        1 => '1 event',
        _ => '$count events',
      }, detail: summary(a)),
    );
  }
}
