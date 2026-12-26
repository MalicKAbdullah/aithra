import '../../schema.dart';
import '../../tool.dart';
import 'calendar.dart';

class DeleteEvent extends Tool {
  const DeleteEvent();

  @override
  String get name => 'delete_event';
  @override
  String get description => 'Delete or cancel a calendar event.';
  @override
  String get title => 'Delete an event';
  @override
  String verb(Map<String, Object?> a) => 'Delete';
  @override
  String get blurb => 'Remove an event from your calendar.';
  @override
  ToolRisk get risk => ToolRisk.confirm;
  @override
  String? get permission => writeCalendar;
  @override
  Map<String, Object?> get inputSchema =>
      objectSchema(whichEvent, required: ['which']);

  @override
  Future<Resolution> resolve(ToolEnv env, Map<String, Object?> args) =>
      settleEvent(env, args);

  @override
  String summary(Map<String, Object?> a) => [
    '${a['which']}',
    if (a['which_date'] case final String d) cardDay(localDate(d)!),
  ].join(' · ');

  @override
  Future<ToolResult> run(
    ToolEnv env,
    Map<String, Object?> a,
    RunContext context,
  ) async {
    final id = a['id']! as int;
    final r = await env.device('calendar.delete', {'eventId': id});
    if (!r.ok) {
      return r.problem == 'missing'
          ? ToolResult.failed(
              'The event "${a['which']}" is no longer in the calendar.',
              const Failure('That event isn’t in your calendar'),
            )
          : ToolResult.failed(
              r.text,
              const Failure('Couldn’t delete the event.', retry: true),
            );
    }
    final removed = Map<String, Object?>.from(r.data['removed']! as Map);
    // `removed` holds the row under the provider's column names, as
    // calendar.restore takes it back.
    final begin = removed['dtstart']! as int;
    final shown = {
      'id': id,
      'title': removed['title'],
      'begin': begin,
      // A repeating event has a DURATION instead of an end.
      'end': (removed['dtend'] as int?) ?? begin,
      'location': removed['eventLocation'],
    };
    return ToolResult.ok(
      'Deleted: ${eventLine(shown)}.',
      Outcome(
        OutcomeKind.completed,
        'Event deleted',
        detail: eventCard(shown),
        // Undo adds the same event back, under a new id.
        undo: DeviceUndo('calendar.restore', {'values': removed}),
      ),
    );
  }
}
