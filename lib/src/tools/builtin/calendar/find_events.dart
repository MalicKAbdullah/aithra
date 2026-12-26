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
    ...dayProps('The day, or the first of several.'),
    ...dayProps('The last day, when they ask about several.', 'last_'),
    'query': stringProp('Words in the event, like dentist.'),
  });

  @override
  String summary(Map<String, Object?> a) => [
    if (a['query'] case final String q) '“$q”',
    if (a['date'] case final String f) cardDay(localDate(f)!),
    if (a['last_date'] case final String t when t != a['date'])
      'to ${cardDay(localDate(t)!)}',
  ].join(' · ');

  @override
  Future<Resolution> resolve(ToolEnv env, Map<String, Object?> args) async {
    final now = env.now();
    final last = dayIn(args, now, 'last_');
    var first = dayIn(args, now);
    // "Monday to Sunday", said on a Tuesday, began yesterday.
    if (args['day'] case final String word
        when first != null &&
            last != null &&
            last.isBefore(first) &&
            !const ['today', 'tomorrow'].contains(word)) {
      first = DateTime(first.year, first.month, first.day - 7);
    }
    if (args['query'] == null && first == null && last == null) {
      return const Unresolved('Give the days or a query.');
    }
    if (first != null && last != null && last.isBefore(first)) {
      return const Unresolved('The last day is before the first.');
    }
    return Resolved(withDay(withDay(args, first), last, 'last_'));
  }

  @override
  Future<ToolResult> run(
    ToolEnv env,
    Map<String, Object?> a,
    RunContext context,
  ) async {
    final now = env.now();
    final from = a['date'] == null ? now : localDate(a['date']! as String)!;
    // The last day is included: the span ends at the next midnight. A
    // single day given alone is that day; a query alone
    // searches everything ahead.
    final last = switch ((a['last_date'], a['date'], a['query'])) {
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
