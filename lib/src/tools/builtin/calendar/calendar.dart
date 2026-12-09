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

/// An event as the model reads it, with the id it changes it by:
/// "id 14: Fri 11 Dec · 15:00–16:00 Dentist (Main St Clinic)".
String eventLine(Map<String, Object?> e) => [
  'id ${e['id']}: ${spanText(e['begin']! as int, e['end']! as int)} '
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
