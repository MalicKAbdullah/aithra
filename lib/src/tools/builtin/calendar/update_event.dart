import '../../tool.dart';
import 'calendar.dart';

class UpdateEvent extends Tool {
  const UpdateEvent();

  @override
  String get name => 'update_event';
  @override
  String get description =>
      'Change a calendar event by its id: time, title, place or details.';
  @override
  String get title => 'Change an event';
  @override
  String verb(Map<String, Object?> a) => 'Change event';
  @override
  String get blurb => 'Move or rename an event in your calendar.';
  @override
  ToolRisk get risk => ToolRisk.confirm;
  @override
  String? get permission => writeCalendar;
  @override
  Map<String, Object?> get inputSchema => objectSchema(
    {
      'id': intProp('Event id, from find_events or add_event.'),
      'title': stringProp('New title.'),
      'start': dateTimeProp('New start; the length stays unless end is given.'),
      'end': dateTimeProp('New end.'),
      'location': stringProp('New place.'),
      'notes': stringProp('New details.'),
    },
    required: ['id'],
  );

  @override
  String summary(Map<String, Object?> a) => [
    if (a['title'] case final String t) t,
    if (a['start'] case final String s) cardDayTime(localTime(s)),
    if (a['location'] case final String w) w,
  ].join(' · ');

  @override
  Future<Resolution> resolve(ToolEnv env, Map<String, Object?> args) async =>
      args.length == 1
      ? const Unresolved(
          'Say what to change: title, start, end, location or notes.',
        )
      : Resolved(args);

  @override
  Future<ToolResult> run(
    ToolEnv env,
    Map<String, Object?> a,
    RunContext context,
  ) async {
    final id = a['id']! as int;
    final got = await env.device('calendar.get', {'eventId': id});
    if (!got.ok) {
      return ToolResult.failed(
        'No event has id $id. Find it with find_events first.',
        const Failure('That event isn’t in your calendar'),
      );
    }
    final old = Map<String, Object?>.from(got.data['event']! as Map);
    final oldBegin = old['begin']! as int, oldEnd = old['end']! as int;
    final begin = a['start'] == null
        ? null
        : localTime(a['start']).millisecondsSinceEpoch;
    // Moving the start keeps the event's length unless a new end is given.
    final end = a['end'] != null
        ? localTime(a['end']).millisecondsSinceEpoch
        : begin == null
        ? null
        : begin + (oldEnd - oldBegin);
    if ((end ?? oldEnd) < (begin ?? oldBegin)) {
      return const ToolResult.failed(
        'The end would be before the start.',
        Failure('The end is before the start'),
      );
    }
    final change = {
      'eventId': id,
      'title': ?a['title'],
      'begin': ?begin,
      'end': ?end,
      'location': ?a['location'],
      'notes': ?a['notes'],
    };
    final r = await env.device('calendar.update', change);
    if (!r.ok) {
      return ToolResult.failed(
        r.text,
        const Failure('Couldn’t change the event.', retry: true),
      );
    }
    final now = {...old, ...change, 'id': id};
    final open = openEvent(id);
    final app = await env.resolve(open);
    final recurring = old['recurring'] == true;
    return ToolResult.ok(
      'Changed: ${eventLine(now)}.'
      '${recurring ? ' It repeats, so every occurrence changed.' : ''}',
      Outcome(
        OutcomeKind.completed,
        'Event changed',
        detail: [eventCard(now), if (recurring) 'Every occurrence'].join(' · '),
        handler: app,
        view: app == null ? null : ViewSpec(open, app),
        undo: DeviceUndo('calendar.update', {
          'eventId': id,
          ...Map<String, Object?>.from(r.data['previous']! as Map),
        }),
      ),
    );
  }
}
