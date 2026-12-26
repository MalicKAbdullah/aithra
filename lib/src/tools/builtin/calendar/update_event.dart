import '../../schema.dart';
import '../../tool.dart';
import 'calendar.dart';

class UpdateEvent extends Tool {
  const UpdateEvent();

  @override
  String get name => 'update_event';
  @override
  String get description => 'Move or change a calendar event.';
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
      ...whichEvent,
      'new_title': stringProp('New title, only to rename it.'),
      ...dayProps('New day; the time stays unless new_start is given.', 'new_'),
      'new_start': timeProp(
        'New start; the length stays unless new_end is given.',
      ),
      'new_end': timeProp('New end.'),
      'new_location': stringProp('New place.'),
      'new_notes': stringProp('New details.'),
    },
    required: ['which'],
  );

  @override
  String summary(Map<String, Object?> a) => [
    '${a['which']}',
    if (a['new_title'] case final String t) '→ $t',
    if (a['new_date'] case final String d) cardDay(localDate(d)!),
    if (a['new_start'] case final String s) s,
    if (a['new_end'] case final String e) 'until $e',
    if (a['new_location'] case final String w) w,
  ].join(' · ');

  @override
  Future<Resolution> resolve(ToolEnv env, Map<String, Object?> args) async =>
      args.keys.any((k) => k.startsWith('new_'))
      ? settleEvent(env, withDay(args, dayIn(args, env.now(), 'new_'), 'new_'))
      : const Unresolved(
          'Say what to change: the title, day, start, end, place or notes.',
        );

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
        'The event "${a['which']}" is no longer in the calendar.',
        const Failure('That event isn’t in your calendar'),
      );
    }
    final old = Map<String, Object?>.from(got.data['event']! as Map);
    final oldBegin = old['begin']! as int, oldEnd = old['end']! as int;
    final was = DateTime.fromMillisecondsSinceEpoch(oldBegin);
    final day = a['new_date'] ?? isoDay(was);
    final begin = a['new_date'] == null && a['new_start'] == null
        ? null
        : momentOf(day, a['new_start'] ?? clock(was)).millisecondsSinceEpoch;
    // Moving the start keeps the event's length unless a new end is given.
    final end = a['new_end'] != null
        ? momentOf(day, a['new_end']).millisecondsSinceEpoch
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
      'title': ?a['new_title'],
      'begin': ?begin,
      'end': ?end,
      'location': ?a['new_location'],
      'notes': ?a['new_notes'],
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
