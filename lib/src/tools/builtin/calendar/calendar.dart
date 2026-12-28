import '../../schema.dart';
import '../../tool.dart';
import 'add_event.dart';
import 'delete_event.dart';
import 'find_events.dart';
import 'update_event.dart';

/// The user's calendars, through the Calendar Provider
/// (developer.android.com/identity/providers/calendar-provider): events
/// are read, added, changed and deleted by id, so cards can open the exact
/// event and undo.
class CalendarProvider extends ToolProvider {
  const CalendarProvider();

  @override
  String get id => 'calendar';
  @override
  String get title => 'Calendar';
  @override
  String get description => 'Events';
  @override
  bool get builtIn => true;
  @override
  List<Tool> get tools => const [
    AddEvent(),
    UpdateEvent(),
    DeleteEvent(),
    FindEvents(),
  ];
  @override
  Map<String, Object?> get handlerIntent => const {
    'action': 'android.intent.action.MAIN',
    'categories': ['android.intent.category.APP_CALENDAR'],
  };
  @override
  List<String> get permissions => const [readCalendar, writeCalendar];
}

const writeCalendar = 'android.permission.WRITE_CALENDAR';
const readCalendar = 'android.permission.READ_CALENDAR';
const eventsUri = 'content://com.android.calendar/events';

/// When an event with settled arguments [a] (date, start, and end,
/// length or last_date) begins and ends; null when it has no start.
/// An end earlier in the day than the start is on the next day. With no end
/// it is a moment, not a length Aithra would have to invent.
(DateTime, DateTime)? eventSpan(Map<String, Object?> a) {
  if (a['start'] == null) return null;
  final begin = momentOf(a['date'], a['start']);
  if (a['length'] != null) return (begin, begin.add(lengthOf(a['length'])));
  if (a['end'] == null) {
    return a['last_date'] == null
        ? (begin, begin)
        : (begin, momentOf(a['last_date'], a['start']));
  }
  if (a['last_date'] case final String last) {
    return (begin, momentOf(last, a['end']));
  }
  final end = momentOf(a['date'], a['end']);
  return (
    begin,
    end.isBefore(begin)
        ? DateTime(end.year, end.month, end.day + 1, end.hour, end.minute)
        : end,
  );
}

/// The intent that opens event [id] in the calendar app.
Map<String, Object?> openEvent(Object id) => {
  'action': 'android.intent.action.VIEW',
  'uri': '$eventsUri/$id',
};

/// "Fri 12 Dec · 15:00–16:00", from epoch milliseconds.
String spanText(int begin, int end) {
  final b = DateTime.fromMillisecondsSinceEpoch(begin);
  final e = DateTime.fromMillisecondsSinceEpoch(end);
  if (end == begin) return cardDayTime(b);
  final sameDay = b.year == e.year && b.month == e.month && b.day == e.day;
  return sameDay
      ? '${cardDayTime(b)}–${clock(e)}'
      : '${cardDayTime(b)} – ${cardDayTime(e)}';
}

/// An event as the model reads it:
/// "Fri 11 Dec · 15:00–16:00 Dentist (Main St Clinic)".
String eventLine(Map<String, Object?> e) => [
  '${spanText(e['begin']! as int, e['end']! as int)} '
      '${e['title']}',
  if (e['location'] case final String where when where.isNotEmpty) '($where)',
  if (e['recurring'] == true) '(repeats)',
].join(' ');

/// "Dentist · Fri 12 Dec · 15:00–16:00 · Main St Clinic".
String eventCard(Map<String, Object?> e) => [
  '${e['title']}',
  spanText(e['begin']! as int, e['end']! as int),
  if (e['location'] case final String where when where.isNotEmpty) where,
].join(' · ');

/// Which event a call means.
final Map<String, Map<String, Object?>> whichEvent = {
  'which': stringProp('The event as it is now: words of its title.'),
  ...dayProps('The day it is on now.', 'which_'),
  'id': {'type': 'integer', settledKey: true},
};

/// Settles `which` to one event of today or later, with its title and id in
/// the arguments.
Future<Resolution> settleEvent(ToolEnv env, Map<String, Object?> args) async {
  if (!await env.permission(readCalendar)) {
    return const Unresolved(
      'Aithra may not read the calendar, so it cannot find the event. Tell '
      'the user.',
    );
  }
  final now = env.now();
  final which = args['which']! as String;
  final day = dayIn(args, now, 'which_');
  final today = dayOf('today', now);

  Future<List<Map<String, Object?>>> read(
    DateTime from, {
    DateTime? to,
    String? query,
  }) async {
    final r = await env.device('calendar.read', {
      'from': from.millisecondsSinceEpoch,
      'to': ?to?.millisecondsSinceEpoch,
      'query': ?query,
    });
    // Every occurrence of a repeating event has the event's id.
    final byId = <Object?, Map<String, Object?>>{};
    for (final e in (r.data['events'] as List?) ?? const []) {
      byId.putIfAbsent((e as Map)['id'], () => Map<String, Object?>.from(e));
    }
    return [...byId.values];
  }

  ({List<Map<String, Object?>> items, bool sure}) named(
    List<Map<String, Object?>> events,
  ) => namedBy(which, events, (e) => '${e['title']}');

  final found = day == null
      ? named(await read(today, query: which)).items
      : const <Map<String, Object?>>[];
  // The calendar's own search finds a title that holds the words, not one
  // the words hold ("dentist appointment"), so the days the model is told
  // of are looked through, and shown to it when nothing matches.
  final near = found.isEmpty
      ? await read(
          day ?? today,
          to: day == null
              ? DateTime(today.year, today.month, today.day + 8)
              : DateTime(day.year, day.month, day.day + 1),
        )
      : const <Map<String, Object?>>[];
  final match = found.isEmpty ? named(near) : (items: found, sure: true);
  final picked = match.items.where((e) => e['id'] == args['id']);
  final matches = picked.isEmpty ? match.items : [picked.first];

  Map<String, Object?> settled(Map<String, Object?> e) => {
    ...withDay(
      args,
      DateTime.fromMillisecondsSinceEpoch(e['begin']! as int),
      'which_',
    ),
    'which': e['title'],
    'id': e['id'],
  };
  return switch (matches) {
    [] => Unresolved(
      'No event is called "$which"'
      '${day == null ? '' : ' on ${cardDay(day)}'}. '
      '${near.isEmpty ? 'There are no events ${day == null ? 'in the next days' : 'that day'}.' : 'Call again with the title of the one the user means: ${near.map(eventLine).join('; ')}.'}',
      card: 'No event is called “$which”',
    ),
    [final one] when match.sure || picked.isNotEmpty => Resolved(settled(one)),
    _ => Ambiguous(which, [
      for (final e in matches)
        Choice(
          '${e['title']}',
          settled(e),
          detail: spanText(e['begin']! as int, e['end']! as int),
        ),
    ], 'The card asks the user which event "$which" is.'),
  };
}
