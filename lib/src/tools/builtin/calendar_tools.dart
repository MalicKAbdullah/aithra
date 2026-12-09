import '../tool.dart';

const _insert = 'android.intent.action.INSERT';
const _events = 'content://com.android.calendar/events';
const writeCalendar = 'android.permission.WRITE_CALENDAR';
const readCalendar = 'android.permission.READ_CALENDAR';

int _millis(Object? v) => localTime(v).millisecondsSinceEpoch;

/// "Fri 12 Dec · 15:00–16:00 · Main St Clinic".
String _when(Map<String, Object?> a, String startKey) {
  final start = localTime(a[startKey]);
  final end = a['end'] == null ? null : localTime(a['end']);
  final sameDay =
      end != null &&
      end.year == start.year &&
      end.month == start.month &&
      end.day == start.day;
  return [
    switch (end) {
      null => cardDayTime(start),
      _ when sameDay => '${cardDayTime(start)}–${clock(end)}',
      _ => '${cardDayTime(start)} – ${cardDayTime(end)}',
    },
    if (a['location'] case final String where) where,
  ].join(' · ');
}

/// Adds an event straight to the user's calendar when Aithra may write to
/// it, so the card can confirm it, open it and undo it; otherwise opens the
/// calendar app's new-event screen, where the user saves it.
Future<ToolResult> _addEvent(
  ToolEnv env, {
  required String title,
  required int begin,
  int? end,
  String? location,
  String? notes,
  required bool reminder,
  required String detail,
}) async {
  final noun = reminder ? 'Reminder' : 'Event';
  if (await env.permission(writeCalendar)) {
    final r = await env.device('calendar.insert', {
      'title': title,
      'begin': begin,
      // A calendar event needs an end; with none stated it is a moment,
      // not a length Aithra would have to invent.
      'end': end ?? begin,
      'location': ?location,
      'notes': ?notes,
      'reminder': reminder,
    });
    if (r.ok) {
      final id = r.data['eventId']! as int;
      final open = {
        'action': 'android.intent.action.VIEW',
        'uri': '$_events/$id',
      };
      final app = await env.resolve(open);
      return ToolResult.ok(
        '$noun "$title" added to the calendar "${r.data['calendar']}".',
        Outcome(
          OutcomeKind.completed,
          '$noun added',
          detail: '$title · $detail',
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
        Failure('Couldn’t add the ${noun.toLowerCase()}.', retry: true),
      );
    }
  }
  final launch = await env.startIntent({
    'action': _insert,
    'uri': _events,
    'extras': {
      'title': title,
      'beginTime': begin,
      'endTime': ?end,
      'eventLocation': ?location,
      'description': ?notes,
      if (reminder) 'hasAlarm': 1,
    },
  });
  return launchResult(
    launch,
    outcome: (app) => Outcome(
      OutcomeKind.awaitingUser,
      'Opened${inApp(app)}',
      detail: '$title · Save it there',
      handler: app,
    ),
    model: (app) =>
        'The new ${noun.toLowerCase()} is open in '
        '${app?.label ?? 'the calendar app'}; the user saves it there. It '
        'is not saved yet.',
  );
}

class CreateCalendarEvent extends Tool {
  const CreateCalendarEvent();

  @override
  String get name => 'create_calendar_event';
  @override
  String get description => "Add an event to the user's calendar.";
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
      'start': dateTimeProp('When the event starts.'),
      'end': dateTimeProp('When the event ends.'),
      'location': stringProp('Where it takes place.'),
      'notes': stringProp('Description of the event.'),
    },
    required: ['title', 'start'],
  );

  @override
  String summary(Map<String, Object?> a) =>
      '${a['title']} · ${_when(a, 'start')}';

  @override
  Future<ToolResult> run(
    ToolEnv env,
    Map<String, Object?> a,
    RunContext context,
  ) => _addEvent(
    env,
    title: a['title']! as String,
    begin: _millis(a['start']),
    end: a['end'] == null ? null : _millis(a['end']),
    location: a['location'] as String?,
    notes: a['notes'] as String?,
    reminder: false,
    detail: _when(a, 'start'),
  );
}

class SetReminder extends Tool {
  const SetReminder();

  @override
  String get name => 'set_reminder';
  @override
  String get description =>
      'Remind the user of something at a time, with a notification.';
  @override
  String get title => 'Set a reminder';
  @override
  String verb(Map<String, Object?> a) => 'Set reminder';
  @override
  String get blurb => 'Add a reminder to your calendar.';
  @override
  ToolRisk get risk => ToolRisk.confirm;
  @override
  Map<String, Object?> get inputSchema => objectSchema(
    {
      'title': stringProp('What to be reminded of.'),
      'time': dateTimeProp('When to remind.'),
    },
    required: ['title', 'time'],
  );

  @override
  String summary(Map<String, Object?> a) =>
      '${a['title']} · ${cardDayTime(localTime(a['time']))}';

  @override
  Future<ToolResult> run(
    ToolEnv env,
    Map<String, Object?> a,
    RunContext context,
  ) => _addEvent(
    env,
    title: a['title']! as String,
    begin: _millis(a['time']),
    reminder: true,
    detail: cardDayTime(localTime(a['time'])),
  );
}

class ReadCalendar extends Tool {
  const ReadCalendar();

  @override
  String get name => 'read_calendar';
  @override
  String get description =>
      "List the user's calendar events from now to a number of days ahead "
      '(1 is the rest of today).';
  @override
  String get title => 'Read your calendar';
  @override
  String verb(Map<String, Object?> a) => 'Read calendar';
  @override
  String get blurb => "See what's on your calendar.";
  @override
  ToolRisk get risk => ToolRisk.readOnly;
  @override
  String? get permission => readCalendar;
  @override
  Map<String, Object?> get inputSchema => objectSchema(
    {'days': intProp('Days ahead; 1 is the rest of today.', min: 1)},
    required: ['days'],
  );

  String _span(int days) => days == 1 ? 'Today' : 'Next $days days';

  @override
  String summary(Map<String, Object?> a) => _span(a['days']! as int);

  @override
  Future<ToolResult> run(
    ToolEnv env,
    Map<String, Object?> a,
    RunContext context,
  ) async {
    final now = env.now();
    final days = a['days']! as int;
    final end = DateTime(now.year, now.month, now.day + days);
    final r = await env.device('calendar.read', {
      'from': now.millisecondsSinceEpoch,
      'to': end.millisecondsSinceEpoch,
    });
    if (!r.ok) {
      return ToolResult.failed(
        r.text,
        const Failure('Couldn’t read your calendar.', retry: true),
      );
    }
    final count = r.data['count']! as int;
    return ToolResult.ok(
      r.text,
      Outcome(OutcomeKind.read, switch (count) {
        0 => 'Nothing on your calendar',
        1 => '1 event',
        _ => '$count events',
      }, detail: _span(days)),
    );
  }
}

class CalendarProvider extends ToolProvider {
  const CalendarProvider();

  @override
  String get id => 'calendar';
  @override
  String get title => 'Calendar';
  @override
  String get description => 'Events and reminders';
  @override
  bool get builtIn => true;
  @override
  List<Tool> get tools => const [
    CreateCalendarEvent(),
    SetReminder(),
    ReadCalendar(),
  ];
  @override
  Map<String, Object?> get handlerIntent => const {
    'action': 'android.intent.action.MAIN',
    'categories': ['android.intent.category.APP_CALENDAR'],
  };
  @override
  List<String> get permissions => const [readCalendar, writeCalendar];
}
