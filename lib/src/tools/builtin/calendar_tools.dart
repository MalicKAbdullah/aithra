import '../tool.dart';

const _insert = 'android.intent.action.INSERT';
const _events = 'content://com.android.calendar/events';

int _millis(Object? v) => localTime(v).millisecondsSinceEpoch;

class CreateCalendarEvent extends Tool {
  const CreateCalendarEvent();

  @override
  String get name => 'create_calendar_event';
  @override
  String get description =>
      "Add an event to the user's calendar. Opens the calendar app with the "
      'event filled in; the user saves it there.';
  @override
  String get title => 'Add to calendar';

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
      '"${a['title']}" on ${dayAndTime(localTime(a['start']))}'
      '${a['location'] == null ? '' : ' at ${a['location']}'}';

  @override
  Future<ToolResult> run(ToolEnv env, Map<String, Object?> a) =>
      env.startIntent({
        'action': _insert,
        'uri': _events,
        'extras': {
          'title': a['title'],
          'beginTime': _millis(a['start']),
          if (a['end'] != null) 'endTime': _millis(a['end']),
          'eventLocation': ?a['location'],
          'description': ?a['notes'],
        },
      });
}

class SetReminder extends Tool {
  const SetReminder();

  @override
  String get name => 'set_reminder';
  @override
  String get description =>
      'Remind the user of something at a time: a calendar event with a '
      'notification. Opens the calendar app; the user saves it there.';
  @override
  String get title => 'Set a reminder';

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
      '"${a['title']}" at ${dayAndTime(localTime(a['time']))}';

  @override
  Future<ToolResult> run(ToolEnv env, Map<String, Object?> a) =>
      env.startIntent({
        'action': _insert,
        'uri': _events,
        'extras': {
          'title': a['title'],
          'beginTime': _millis(a['time']),
          'hasAlarm': 1,
        },
      });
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
  String get blurb => "See what's on your calendar.";
  @override
  ToolRisk get risk => ToolRisk.readOnly;
  @override
  String? get permission => 'android.permission.READ_CALENDAR';
  @override
  Map<String, Object?> get inputSchema => objectSchema(
    {'days': intProp('Days ahead; 1 is the rest of today.', min: 1)},
    required: ['days'],
  );

  @override
  String summary(Map<String, Object?> a) => 'Next ${a['days']} day(s)';

  @override
  Future<ToolResult> run(ToolEnv env, Map<String, Object?> a) {
    final now = env.now();
    final end = DateTime(now.year, now.month, now.day + (a['days']! as int));
    return env.device('calendar.read', {
      'from': now.millisecondsSinceEpoch,
      'to': end.millisecondsSinceEpoch,
    });
  }
}

class CalendarProvider extends ToolProvider {
  const CalendarProvider();

  @override
  String get id => 'calendar';
  @override
  String get title => 'Calendar';
  @override
  String get description =>
      'Add events and reminders, and read upcoming events.';
  @override
  bool get builtIn => true;
  @override
  List<Tool> get tools => const [
    CreateCalendarEvent(),
    SetReminder(),
    ReadCalendar(),
  ];
}
