/// How the model is told the date and time. The app gives it the calendar
/// it needs to name a day; the arithmetic stays in code.
library;

String _two(int v) => v.toString().padLeft(2, '0');

const _weekdays = [
  'Monday',
  'Tuesday',
  'Wednesday',
  'Thursday',
  'Friday',
  'Saturday',
  'Sunday',
];

String _isoDay(DateTime d) => '${d.year}-${_two(d.month)}-${_two(d.day)}';

/// The day, for the system message.
String todayLine(DateTime now) =>
    'Today is ${_weekdays[now.weekday - 1]} ${_isoDay(now)}.';

/// The moment a message was sent. It goes with the message and not in the
/// system message, whose processed state the engine keeps from turn to turn.
String clockNote(DateTime now) =>
    '(Now: ${_weekdays[now.weekday - 1]} ${_isoDay(now)} '
    '${_two(now.hour)}:${_two(now.minute)}.)';
