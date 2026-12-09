import '../../tool.dart';
import 'calendar.dart';

/// Adds an event straight to the user's calendar when Aithra may write to
/// it, so the card can confirm it, open it and undo it; otherwise opens the
/// calendar app's new-event screen, where the user saves it.
class AddEvent extends Tool {
  const AddEvent();

  @override
  String get name => 'add_event';
  @override
  String get description => 'Add an event to the calendar.';
  @override
  String get title => 'Add an event';
  @override
  String verb(Map<String, Object?> a) => 'Add event';
  @override
  String get blurb => 'Add an event to your calendar.';
  @override
  ToolRisk get risk => ToolRisk.confirm;
  @override
  Map<String, Object?> get inputSchema => objectSchema(
    {
      'title': stringProp('Event title.'),
      'start': dateTimeProp('Start.'),
      'end': dateTimeProp('End.'),
      'location': stringProp('Where.'),
      'notes': stringProp('Details.'),
      'calendar': stringProp('Calendar name, if the user names one.'),
    },
    required: ['title', 'start'],
  );

  int _ms(Object? v) => localTime(v).millisecondsSinceEpoch;

  Map<String, Object?> _event(Map<String, Object?> a) => {
    'title': a['title'],
    'begin': _ms(a['start']),
    // A calendar event needs an end; with none stated it is a moment, not
    // a length Aithra would have to invent.
    'end': a['end'] == null ? _ms(a['start']) : _ms(a['end']),
    'location': ?a['location'],
  };

  @override
  String summary(Map<String, Object?> a) => [
    eventCard(_event(a)),
    if (a['calendar'] case final String cal) cal,
  ].join(' · ');

  @override
  Future<Resolution> resolve(ToolEnv env, Map<String, Object?> args) async {
    if (args['end'] != null &&
        localTime(args['end']).isBefore(localTime(args['start']))) {
      return const Unresolved('The end is before the start.');
    }
    return Resolved(args);
  }

  @override
  Future<ToolResult> run(
    ToolEnv env,
    Map<String, Object?> a,
    RunContext context,
  ) async {
    final event = _event(a);
    if (await env.permission(writeCalendar)) {
      int? calendarId;
      if (a['calendar'] case final String asked) {
        final cals = await env.device('calendar.calendars', {});
        final all = [
          for (final c in cals.data['calendars']! as List)
            Map<String, Object?>.from(c as Map),
        ];
        final key = asked.trim().toLowerCase();
        final match = all.where(
          (c) =>
              '${c['name']}'.toLowerCase() == key ||
              '${c['account']}'.toLowerCase() == key,
        );
        if (match.isEmpty) {
          return ToolResult.failed(
            'No calendar is named "$asked". Calendars on this phone: '
            '${all.map((c) => c['name']).join(', ')}. Ask the user which.',
            Failure('No calendar named $asked'),
          );
        }
        calendarId = match.first['id']! as int;
      }
      final r = await env.device('calendar.insert', {
        ...event,
        'notes': ?a['notes'],
        'reminder': false,
        'calendarId': ?calendarId,
      });
      if (r.ok) {
        final id = r.data['eventId']! as int;
        final open = openEvent(id);
        final app = await env.resolve(open);
        return ToolResult.ok(
          'Event "${a['title']}" added to the calendar "${r.data['calendar']}" '
          '(id $id).',
          Outcome(
            OutcomeKind.completed,
            'Event added',
            detail: eventCard(event),
            handler: app,
            view: app == null ? null : ViewSpec(open, app),
            undo: DeviceUndo('calendar.delete', {'eventId': id}),
          ),
        );
      }
      // No calendar on the phone takes new events: the calendar app's own
      // screen can still create one, in an account the user picks there.
      if (r.problem != 'no_calendar') {
        return ToolResult.failed(
          r.text,
          const Failure('Couldn’t add the event.', retry: true),
        );
      }
    }
    return launchResult(
      await env.startIntent({
        'action': 'android.intent.action.INSERT',
        'uri': eventsUri,
        'extras': {
          'title': a['title'],
          'beginTime': event['begin'],
          'endTime': event['end'],
          'eventLocation': ?a['location'],
          'description': ?a['notes'],
        },
      }),
      outcome: (app) => Outcome(
        OutcomeKind.awaitingUser,
        'Opened${inApp(app)}',
        detail: '${a['title']} · Save it there',
        handler: app,
      ),
      model: (app) =>
          'The new event is open in ${app?.label ?? 'the calendar app'}; the '
          'user saves it there. It is not saved yet.',
    );
  }
}
