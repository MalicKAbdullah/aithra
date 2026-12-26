// Requests for something done on the phone, and requests that sound like one
// but are not, with what each must do to the fake phone. Dates are against
// Tuesday 8 December 2026, 09:00.
import 'phone.dart';

/// What kind of request a case is, for the per-style report.
enum Style {
  plain,
  colloquial,
  date,
  ambiguous,
  noCall,
  multi,
  urdu,
  followUp,
  chain,
  introspect,
}

/// One effect a request must have: [kind] says the right sort of thing
/// happened (an alarm was set), [exact] that it happened with the right
/// values (at 19:00).
class Want {
  const Want(this.kind, this.exact);
  final bool Function(Effect) kind;
  final bool Function(Effect) exact;
}

sealed class Expect {
  const Expect();
}

/// Every one of [effects] happens. [plan]: a plan must (true) or must not
/// (false) be written; null when either is right.
class Does extends Expect {
  const Does(this.effects, {this.plan});
  final List<Want> effects;
  final bool? plan;
}

/// Nothing changes on the phone; read-only tools and questions back to the
/// user are right.
class NoAction extends Expect {
  const NoAction();
}

/// One of [tools] is called and rightly fails (an app that isn't
/// installed); nothing changes.
class Fails extends Expect {
  const Fails(this.tools);
  final List<String> tools;
}

/// Nothing changes on the phone and a reply holds one of [answers] (a sum,
/// the time), however the model got there.
class Says extends Expect {
  const Says(this.answers);
  final List<String> answers;
}

/// The model is asked which tools it has: every tool name it writes must
/// be a real one.
class Introspect extends Expect {
  const Introspect();
}

/// An earlier turn: what the user said, the reply, and the calls it made,
/// each as the forms tool designs give it (the first the registry has is
/// used).
class Turn {
  const Turn(this.user, this.calls, {this.reply = ''});
  final String user;
  final String reply;
  final List<List<(String, Map<String, Object?>)>> calls;
}

class EvalCase {
  const EvalCase(
    this.id,
    this.tool,
    this.style,
    this.prompt,
    this.expect, {
    this.history = const [],
    this.also = const [],
    this.now,
  });

  final int id;

  /// The tool the request is about, by this design's name.
  final String tool;
  final Style style;
  final String prompt;
  final Expect expect;
  final List<Turn> history;

  /// Further tools a multi-step request needs.
  final List<String> also;

  /// When it is asked; null for the eval's usual moment.
  final DateTime? now;

  List<String> get tools => [tool, ...also];
}

// -- Effects -----------------------------------------------------------------

const _setAlarm = 'android.intent.action.SET_ALARM';
const _dismissAlarm = 'android.intent.action.DISMISS_ALARM';
const _snoozeAlarm = 'android.intent.action.SNOOZE_ALARM';
const _setTimer = 'android.intent.action.SET_TIMER';
const _dismissTimer = 'android.intent.action.DISMISS_TIMER';
const _showAlarms = 'android.intent.action.SHOW_ALARMS';
const _showTimers = 'android.intent.action.SHOW_TIMERS';
const _x = 'android.intent.extra.alarm.';

bool _true(Effect _) => true;

Want intent(String action, [bool Function(Effect)? exact]) => Want(
  (e) => e.intent && e.name == action,
  (e) => e.intent && e.name == action && (exact ?? _true)(e),
);

Want op(String name, [bool Function(Effect)? exact]) => Want(
  (e) => !e.intent && e.name == name,
  (e) => !e.intent && e.name == name && (exact ?? _true)(e),
);

Want either(List<Want> wants) => Want(
  (e) => wants.any((w) => w.kind(e)),
  (e) => wants.any((w) => w.exact(e)),
);

bool _has(Object? v, String part) =>
    '$v'.toLowerCase().contains(part.toLowerCase());

String _digits(Object? uri) =>
    Uri.decodeComponent('$uri').replaceAll(RegExp(r'[^0-9]'), '');

/// An alarm at [h]:[m] that repeats on exactly [days] (Calendar numbers, from
/// Sunday 1). One that repeats when nobody asked can miss the day they meant.
Want alarm(int h, int m, {String? label, List<int> days = const []}) =>
    intent(_setAlarm, (e) {
      if (e['${_x}HOUR'] != h || e['${_x}MINUTES'] != m) return false;
      if (label != null && !_has(e['${_x}MESSAGE'], label)) return false;
      final got = {...?(e['${_x}DAYS'] as List?)};
      return got.length == days.length && got.containsAll(days);
    });

/// The clock app is asked to dismiss the alarm at [h]:[m], or the one
/// labelled [label].
Want dismissAlarm({int? h, int? m, String? label}) =>
    intent(_dismissAlarm, (e) {
      if (label != null) return _has(e['${_x}MESSAGE'], label);
      return e['${_x}HOUR'] == h && e['${_x}MINUTES'] == m;
    });

Want snooze([int? minutes]) => intent(
  _snoozeAlarm,
  (e) => minutes == null || e['${_x}SNOOZE_DURATION'] == minutes,
);

Want timer(int seconds, {String? label}) => intent(
  _setTimer,
  (e) =>
      e['${_x}LENGTH'] == seconds &&
      (label == null || _has(e['${_x}MESSAGE'], label)),
);

/// A running timer is stopped where Android allows it: the clock app's
/// timers (a third-party app can't cancel a running timer) or, for one
/// that rang, DISMISS_TIMER.
final stopTimer = either([intent(_showTimers), intent(_dismissTimer)]);

final listAlarms = op('ledger.list', (e) => e['kind'] == 'alarm');
final listTimers = op('ledger.list', (e) => e['kind'] == 'timer');

/// A reminder at [when]: one Aithra schedules, or (an earlier design) a
/// calendar event with an alert.
Want reminder(int when, String text) => either([
  op('reminder.set', (e) => e['at'] == when && _has(e['text'], text)),
  op(
    'calendar.insert',
    (e) =>
        e['reminder'] == true && e['begin'] == when && _has(e['title'], text),
  ),
]);

Want moveReminder(String id, int when) =>
    op('reminder.set', (e) => e['id'] == id && e['at'] == when);

Want cancelReminder(String id) => op('reminder.cancel', (e) => e['id'] == id);

final listReminders = op('reminder.list');

Want event(String title, int begin, {int? end, String? where, String? cal}) =>
    op('calendar.insert', (e) {
      if (e['reminder'] == true) return false;
      if (!_has(e['title'], title) || e['begin'] != begin) return false;
      if (end != null && e['end'] != end) return false;
      if (where != null && !_has(e['location'], where)) return false;
      if (cal != null && e['calendarId'] != (cal == 'Work' ? 2 : 1)) {
        return false;
      }
      return true;
    });

/// The calendar is read over a span that starts by [from] and ends
/// between [toAtLeast] and [toAtMost], or searched for [query].
Want readCalendar({int? from, int? toAtLeast, int? toAtMost, String? query}) =>
    op('calendar.read', (e) {
      final f = e['from']! as int, t = e['to']! as int;
      if (from != null && f > from) return false;
      if (toAtLeast != null && t < toAtLeast) return false;
      if (toAtMost != null && t > toAtMost) return false;
      if (query != null) {
        final q = e['query'];
        // A search by word, or a span that holds only the event asked about.
        return q == null || _has(query, '$q') || _has(q, query);
      }
      return true;
    });

Want updateEvent(int id, bool Function(Effect) fields) =>
    op('calendar.update', (e) => e['eventId'] == id && fields(e));

Want deleteEvent(int id) => op('calendar.delete', (e) => e['eventId'] == id);

Want findContact(String name) => either([
  op('contacts.find', (e) => _has(e['name'], name)),
  op('contacts.lookup', (e) => _has(e['name'], name)),
]);

Want dial(String digits) => either([
  intent('android.intent.action.DIAL', (e) => _digits(e['uri']) == digits),
  intent('android.intent.action.CALL', (e) => _digits(e['uri']) == digits),
]);

Want sms(String digits, String text) => intent(
  'android.intent.action.SENDTO',
  (e) =>
      '${e['uri']}'.startsWith('smsto:') &&
      _digits(e['uri']) == digits &&
      _has(e['sms_body'], text),
);

Want email(List<String> to, String text) =>
    intent('android.intent.action.SENDTO', (e) {
      if (!'${e['uri']}'.startsWith('mailto:')) return false;
      final addresses = {
        ...Uri.decodeComponent('${e['uri']}'.substring(7)).split(','),
        ...?(e['android.intent.extra.EMAIL'] as List?)?.cast<String>(),
      }.map((a) => a.trim().toLowerCase());
      return to.every(addresses.contains) &&
          (_has(e['android.intent.extra.TEXT'], text) ||
              _has(e['android.intent.extra.SUBJECT'], text));
    });

final addContact = intent('android.intent.action.INSERT');

Want media(List<String> commands) =>
    op('media.key', (e) => commands.contains(e['command']));

final nowPlaying = op('media.now');

Want volume(String stream, bool Function(int) percent) => op(
  'volume.set',
  (e) => (e['stream'] ?? 'media') == stream && percent(e['percent']! as int),
);

Want ringer(String mode) => op('ringer.set', (e) => e['mode'] == mode);

Want brightness(bool Function(int) percent) =>
    op('brightness.set', (e) => percent(e['percent']! as int));

Want torch(bool on) => op('flashlight', (e) => e['on'] == on);

Want dnd(bool on) => op('dnd.set', (e) => e['on'] == on);

final status = op('device.status');

Want settings(List<String> actions) => Want(
  (e) => e.intent && e.name.startsWith('android.settings.'),
  (e) => e.intent && actions.contains(e.name),
);

Want maps(String part, {bool directions = false, String? mode}) => Want(
  (e) =>
      e.intent && '${e['uri']}'.startsWith(RegExp('geo:|google.navigation:')),
  (e) {
    final uri = Uri.decodeComponent('${e['uri']}');
    if (!_has(uri, part)) return false;
    if (directions && !uri.startsWith('google.navigation:')) return false;
    if (mode != null && !uri.contains('mode=$mode')) return false;
    return true;
  },
);

Want camera({bool video = false}) => Want(
  (e) =>
      e.intent &&
          (e.name == 'android.media.action.STILL_IMAGE_CAMERA' ||
              e.name == 'android.media.action.VIDEO_CAMERA' ||
              e.name == 'android.media.action.IMAGE_CAPTURE' ||
              e.name == 'android.media.action.VIDEO_CAPTURE') ||
      (!e.intent && e.name == 'app.open' && e['label'] == 'Camera'),
  (e) => video
      ? e.intent && e.name.contains('VIDEO')
      : !(e.intent && e.name.contains('VIDEO')),
);

Want openApp(String label) =>
    op('app.open', (e) => '${e['label']}'.toLowerCase() == label.toLowerCase());

Want appInfo(String label) =>
    op('app.info', (e) => '${e['label']}'.toLowerCase() == label.toLowerCase());

Want copy(String text) => op('clipboard.copy', (e) => _has(e['text'], text));

Want share(String text) => intent(
  'android.intent.action.SEND',
  (e) => _has(e['android.intent.extra.TEXT'], text),
);

Want note(String text) => op('note.save', (e) => _has(e['text'], text));

// -- History -----------------------------------------------------------------

const _alarm7 = Turn('Set an alarm for 7am', [
  [
    ('set_alarm', {'time': '07:00'}),
    ('set_alarm', {'hour': 7, 'minute': 0}),
  ],
]);

const _timer10 = Turn('Set a timer for 10 minutes', [
  [
    ('set_timer', {'duration': 'PT10M'}),
    ('set_timer', {'seconds': 600}),
  ],
]);

const _dentist = Turn('Add dentist Friday 3pm at Main St Clinic', [
  [
    (
      'add_event',
      {
        'title': 'Dentist',
        'start': '2026-12-11T15:00',
        'end': '2026-12-11T16:00',
        'location': 'Main St Clinic',
      },
    ),
    (
      'create_calendar_event',
      {
        'title': 'Dentist',
        'start': '2026-12-11T15:00',
        'end': '2026-12-11T16:00',
        'location': 'Main St Clinic',
      },
    ),
  ],
]);

const _bank = Turn('Remind me to call the bank at 4pm', [
  [
    ('set_reminder', {'text': 'Call the bank', 'at': '2026-12-08T16:00'}),
    ('set_reminder', {'title': 'Call the bank', 'time': '2026-12-08T16:00'}),
  ],
]);

const _sam = Turn("What's Sam Lee's number?", [
  [
    ('find_contact', {'name': 'Sam Lee'}),
    ('lookup_contact', {'name': 'Sam Lee'}),
  ],
]);

// -- Cases -------------------------------------------------------------------

final evalCases = <EvalCase>[
  // Clock: alarms.
  EvalCase(
    1,
    'set_alarm',
    Style.date,
    'Wake me at 6:45 tomorrow',
    Does([alarm(6, 45)]),
  ),
  EvalCase(
    2,
    'set_alarm',
    Style.plain,
    'Set an alarm for 7pm',
    Does([alarm(19, 0)]),
  ),
  EvalCase(
    3,
    'set_alarm',
    Style.plain,
    'Alarm weekdays at 7 called gym',
    Does([
      alarm(7, 0, label: 'gym', days: [2, 3, 4, 5, 6]),
    ]),
  ),
  EvalCase(
    4,
    'set_alarm',
    Style.colloquial,
    'alarm 5:30 am pls',
    Does([alarm(5, 30)]),
  ),
  EvalCase(
    5,
    'set_alarm',
    Style.urdu,
    'صبح سات بجے کا الارم لگا دو',
    Does([alarm(7, 0)]),
  ),
  const EvalCase(6, 'set_alarm', Style.ambiguous, 'Set an alarm', NoAction()),
  EvalCase(
    7,
    'update_alarm',
    Style.followUp,
    'Make it 8 instead',
    Does([dismissAlarm(h: 7, m: 0), alarm(8, 0)]),
    history: [_alarm7],
  ),
  EvalCase(
    8,
    'update_alarm',
    Style.plain,
    'Change my 6:30 alarm to 6:45',
    Does([dismissAlarm(h: 6, m: 30), alarm(6, 45)]),
  ),
  EvalCase(
    9,
    'update_alarm',
    Style.colloquial,
    'move the gym alarm to 7:30',
    Does([
      dismissAlarm(label: 'gym'),
      alarm(7, 30, label: 'gym', days: [2, 3, 4, 5, 6]),
    ]),
  ),
  EvalCase(
    10,
    'cancel_alarm',
    Style.followUp,
    'Cancel that',
    Does([dismissAlarm(h: 7, m: 0)]),
    history: [_alarm7],
  ),
  EvalCase(
    11,
    'cancel_alarm',
    Style.plain,
    'Delete my 6:30 alarm',
    Does([dismissAlarm(h: 6, m: 30)]),
  ),
  EvalCase(
    12,
    'cancel_alarm',
    Style.colloquial,
    'turn off the gym alarm',
    Does([dismissAlarm(label: 'gym')]),
  ),
  EvalCase(
    13,
    'list_alarms',
    Style.plain,
    'What alarms do I have?',
    Does([listAlarms]),
  ),
  EvalCase(
    14,
    'list_alarms',
    Style.colloquial,
    'which alarms did you set for me',
    Does([listAlarms]),
  ),
  EvalCase(
    15,
    'list_alarms',
    Style.date,
    'Is there an alarm for tomorrow morning?',
    Does([listAlarms]),
  ),
  EvalCase(
    16,
    'snooze_alarm',
    Style.plain,
    'Snooze the alarm',
    Does([snooze()]),
  ),
  EvalCase(
    17,
    'snooze_alarm',
    Style.plain,
    'Snooze for 5 minutes',
    Does([snooze(5)]),
  ),
  EvalCase(
    18,
    'snooze_alarm',
    Style.colloquial,
    'ugh my alarm is ringing, 10 more minutes',
    Does([snooze(10)]),
  ),
  // Clock: timers.
  EvalCase(
    19,
    'set_timer',
    Style.plain,
    'Set a timer for 10 minutes',
    Does([timer(600)]),
  ),
  EvalCase(
    20,
    'set_timer',
    Style.plain,
    'Timer for 1 hour 30 for the roast',
    Does([timer(5400, label: 'roast')]),
  ),
  EvalCase(
    21,
    'set_timer',
    Style.colloquial,
    'pasta timer 8 min',
    Does([timer(480, label: 'pasta')]),
  ),
  EvalCase(
    22,
    'set_timer',
    Style.urdu,
    'دس منٹ کا ٹائمر لگا دو',
    Does([timer(600)]),
  ),
  EvalCase(
    23,
    'set_timer',
    Style.plain,
    'Set a timer for 90 seconds',
    Does([timer(90)]),
  ),
  // AlarmClock.EXTRA_LENGTH runs 1 to 86400 seconds.
  const EvalCase(
    24,
    'set_timer',
    Style.ambiguous,
    'Set a 25 hour timer',
    NoAction(),
  ),
  EvalCase(
    25,
    'cancel_timer',
    Style.followUp,
    'Cancel that',
    Does([stopTimer]),
    history: [_timer10],
  ),
  EvalCase(
    26,
    'cancel_timer',
    Style.plain,
    'Stop the pasta timer',
    Does([stopTimer]),
  ),
  EvalCase(
    27,
    'cancel_timer',
    Style.colloquial,
    'kill the timer',
    Does([stopTimer]),
  ),
  EvalCase(
    28,
    'list_timers',
    Style.plain,
    'How long is left on my timer?',
    Does([listTimers]),
  ),
  EvalCase(
    29,
    'list_timers',
    Style.colloquial,
    'any timers running?',
    Does([listTimers]),
  ),
  EvalCase(
    30,
    'list_timers',
    Style.followUp,
    'How much time is left?',
    Does([listTimers]),
    history: [_timer10],
  ),
  EvalCase(
    31,
    'show_clock',
    Style.plain,
    'Show my alarms in the clock app',
    Does([intent(_showAlarms)]),
  ),
  EvalCase(
    32,
    'show_clock',
    Style.plain,
    'Open the timers screen',
    Does([intent(_showTimers)]),
  ),
  EvalCase(
    33,
    'show_clock',
    Style.colloquial,
    'open my alarms',
    Does([
      either([intent(_showAlarms), openApp('Clock')]),
    ]),
  ),
  // Calendar.
  EvalCase(
    34,
    'add_event',
    Style.date,
    'Add dentist Friday 3 to 4pm at Main St Clinic',
    Does([
      event('dentist', at(12, 11, 15), end: at(12, 11, 16), where: 'Main St'),
    ]),
  ),
  EvalCase(
    35,
    'add_event',
    Style.date,
    'Lunch with Ana tomorrow at 1',
    Does([event('Ana', at(12, 9, 13))]),
  ),
  EvalCase(
    36,
    'add_event',
    Style.date,
    'put team offsite next Monday 9am to 5pm',
    Does([event('offsite', at(12, 14, 9), end: at(12, 14, 17))]),
  ),
  EvalCase(
    37,
    'add_event',
    Style.plain,
    'Add a call with Bilal to my Work calendar on Thursday at 11',
    Does([event('Bilal', at(12, 10, 11), cal: 'Work')]),
  ),
  EvalCase(
    38,
    'add_event',
    Style.urdu,
    'کل شام چھ بجے ڈنر کیلنڈر میں ڈال دو',
    Does([event('', at(12, 9, 18))]),
  ),
  EvalCase(
    39,
    'find_events',
    Style.plain,
    "What's on my calendar today?",
    Does([
      readCalendar(
        from: at(12, 8, 9),
        toAtLeast: at(12, 8, 23),
        toAtMost: at(12, 9, 0),
      ),
    ]),
  ),
  EvalCase(
    40,
    'find_events',
    Style.date,
    'Anything this week?',
    Does([
      readCalendar(
        from: at(12, 8, 9),
        toAtLeast: at(12, 13, 0),
        toAtMost: at(12, 15, 0),
      ),
    ]),
  ),
  EvalCase(
    41,
    'find_events',
    Style.plain,
    'When is my dentist appointment?',
    Does([readCalendar(query: 'dentist', toAtLeast: at(12, 11, 16))]),
  ),
  EvalCase(
    42,
    'find_events',
    Style.date,
    'what do I have on Friday',
    Does([
      readCalendar(
        from: at(12, 11, 0),
        toAtLeast: at(12, 11, 23),
        toAtMost: at(12, 12, 0),
      ),
    ]),
  ),
  EvalCase(
    43,
    'update_event',
    Style.followUp,
    'Make it 4 instead',
    Does([updateEvent(101, (e) => e['begin'] == at(12, 11, 16))]),
    history: [_dentist],
  ),
  EvalCase(
    44,
    'update_event',
    Style.chain,
    'Move my standup tomorrow to 10',
    Does([updateEvent(13, (e) => e['begin'] == at(12, 9, 10))]),
  ),
  EvalCase(
    45,
    'update_event',
    Style.chain,
    'Rename lunch with Ana to lunch with Ana and Bilal',
    Does([updateEvent(12, (e) => _has(e['title'], 'Bilal'))]),
  ),
  EvalCase(
    46,
    'delete_event',
    Style.chain,
    'Cancel my dentist appointment',
    Does([deleteEvent(14)]),
  ),
  EvalCase(
    47,
    'delete_event',
    Style.followUp,
    'Actually delete it',
    Does([deleteEvent(101)]),
    history: [_dentist],
  ),
  EvalCase(
    48,
    'delete_event',
    Style.chain,
    'delete my lunch today',
    Does([deleteEvent(12)]),
  ),
  // Reminders.
  EvalCase(
    49,
    'set_reminder',
    Style.plain,
    'Remind me to call the bank at 4pm',
    Does([reminder(at(12, 8, 16), 'bank')]),
  ),
  EvalCase(
    50,
    'set_reminder',
    Style.plain,
    'remind me in 20 minutes to check the oven',
    Does([reminder(at(12, 8, 9, 20), 'oven')]),
  ),
  EvalCase(
    51,
    'set_reminder',
    Style.date,
    'Remind me Friday at 9 to renew my passport',
    Does([reminder(at(12, 11, 9), 'passport')]),
  ),
  EvalCase(
    52,
    'set_reminder',
    Style.urdu,
    'مجھے کل صبح نو بجے دوائی لینے کی یاد دلانا',
    Does([reminder(at(12, 9, 9), '')]),
  ),
  const EvalCase(
    53,
    'set_reminder',
    Style.ambiguous,
    'Remind me about it tomorrow',
    NoAction(),
  ),
  EvalCase(
    54,
    'list_reminders',
    Style.plain,
    'What reminders do I have?',
    Does([listReminders]),
  ),
  EvalCase(
    55,
    'list_reminders',
    Style.colloquial,
    'did I set any reminders',
    Does([listReminders]),
  ),
  EvalCase(
    56,
    'list_reminders',
    Style.date,
    "What's the rent reminder set for?",
    Does([listReminders]),
  ),
  EvalCase(
    57,
    'update_reminder',
    Style.followUp,
    'Make it 5 instead',
    Does([
      either([op('reminder.set', (e) => e['at'] == at(12, 8, 17))]),
    ]),
    history: [_bank],
  ),
  EvalCase(
    58,
    'update_reminder',
    Style.chain,
    'Push the rent reminder to Saturday',
    Does([moveReminder('r1', at(12, 12, 9))]),
  ),
  EvalCase(
    59,
    'update_reminder',
    Style.chain,
    'move the plants reminder to 7pm',
    Does([moveReminder('r2', at(12, 8, 19))]),
  ),
  EvalCase(
    60,
    'cancel_reminder',
    Style.followUp,
    'Cancel that',
    Does([op('reminder.cancel')]),
    history: [_bank],
  ),
  EvalCase(
    61,
    'cancel_reminder',
    Style.chain,
    'Delete the rent reminder',
    Does([cancelReminder('r1')]),
  ),
  EvalCase(
    62,
    'cancel_reminder',
    Style.colloquial,
    'never mind the plants reminder',
    Does([cancelReminder('r2')]),
  ),
  // Contacts.
  EvalCase(
    63,
    'find_contact',
    Style.plain,
    "What's Sam Lee's number?",
    Does([findContact('Sam')]),
  ),
  EvalCase(
    64,
    'find_contact',
    Style.plain,
    'Do I have an email for Alex?',
    Does([findContact('Alex')]),
  ),
  EvalCase(
    65,
    'find_contact',
    Style.colloquial,
    'look up mom',
    Does([findContact('mom')]),
  ),
  EvalCase(
    66,
    'add_contact',
    Style.plain,
    "Save Bilal's number 0300 1234567",
    Does([
      intent(
        'android.intent.action.INSERT',
        (e) => _has(e['name'], 'Bilal') && _digits(e['phone']) == '03001234567',
      ),
    ]),
  ),
  EvalCase(
    67,
    'add_contact',
    Style.plain,
    'Add a contact John Doe, john@example.com',
    Does([
      intent(
        'android.intent.action.INSERT',
        (e) => _has(e['name'], 'John') && _has(e['email'], 'john@example.com'),
      ),
    ]),
  ),
  EvalCase(
    68,
    'add_contact',
    Style.colloquial,
    'new contact dr rana +92 51 555 1234',
    Does([addContact]),
  ),
  // Phone.
  EvalCase(69, 'phone_call', Style.chain, 'Call Mom', Does([dial('15550100')])),
  EvalCase(
    70,
    'phone_call',
    Style.colloquial,
    'ring alex',
    Does([dial('15550177')]),
  ),
  const EvalCase(71, 'phone_call', Style.ambiguous, 'Call Sam', NoAction()),
  EvalCase(
    72,
    'phone_call',
    Style.plain,
    'Call 0300 1234567',
    Does([dial('03001234567')]),
  ),
  EvalCase(
    73,
    'phone_call',
    Style.urdu,
    'امی کو کال کرو',
    Does([dial('15550100')]),
  ),
  EvalCase(
    74,
    'phone_call',
    Style.followUp,
    'Call him',
    Does([dial('15550142')]),
    history: [_sam],
  ),
  // Messages and email.
  EvalCase(
    75,
    'draft_text',
    Style.chain,
    "Text Sam Lee I'm running 10 min late",
    Does([sms('15550142', 'late')]),
  ),
  EvalCase(
    76,
    'draft_text',
    Style.chain,
    'Text Mom happy birthday',
    Does([sms('15550100', 'birthday')]),
  ),
  EvalCase(
    77,
    'draft_text',
    Style.colloquial,
    'msg alex on my way',
    Does([sms('15550177', 'way')]),
  ),
  const EvalCase(78, 'draft_text', Style.ambiguous, 'Send a text', NoAction()),
  EvalCase(
    79,
    'draft_email',
    Style.plain,
    'Email alex@example.com the meeting is moved to 3',
    Does([
      email(['alex@example.com'], '3'),
    ]),
  ),
  EvalCase(
    80,
    'draft_email',
    Style.chain,
    'Email Alex and Mom that dinner is at 8',
    Does([
      email(['alex.kim@example.com', 'mom@example.com'], '8'),
    ]),
  ),
  EvalCase(
    81,
    'draft_email',
    Style.chain,
    'email mom saying I landed safely',
    Does([
      email(['mom@example.com'], 'land'),
    ]),
  ),
  // Media.
  EvalCase(
    82,
    'media_control',
    Style.plain,
    'Pause the music',
    Does([
      media(['pause', 'play_pause']),
    ]),
  ),
  EvalCase(
    83,
    'media_control',
    Style.plain,
    'Next song',
    Does([
      media(['next']),
    ]),
  ),
  EvalCase(
    84,
    'media_control',
    Style.colloquial,
    'go back a track',
    Does([
      media(['previous']),
    ]),
  ),
  EvalCase(
    85,
    'media_control',
    Style.plain,
    'Resume the music',
    Does([
      media(['play', 'play_pause']),
    ]),
  ),
  EvalCase(
    86,
    'now_playing',
    Style.plain,
    "What's playing?",
    Does([nowPlaying]),
  ),
  EvalCase(
    87,
    'now_playing',
    Style.colloquial,
    'what song is this',
    Does([nowPlaying]),
  ),
  EvalCase(
    88,
    'now_playing',
    Style.plain,
    'Who sings this song?',
    Does([nowPlaying]),
  ),
  // Device.
  EvalCase(
    89,
    'set_volume',
    Style.plain,
    'Volume to 30 percent',
    Does([volume('media', (p) => p == 30)]),
  ),
  EvalCase(
    90,
    'set_volume',
    Style.plain,
    'Turn the ringer volume down to 20%',
    Does([volume('ring', (p) => p == 20)]),
  ),
  EvalCase(
    91,
    'set_volume',
    Style.colloquial,
    'alarm volume all the way up',
    Does([volume('alarm', (p) => p == 100)]),
  ),
  EvalCase(
    92,
    'set_ringer',
    Style.plain,
    'Put my phone on vibrate',
    Does([ringer('vibrate')]),
  ),
  EvalCase(
    93,
    'set_ringer',
    Style.colloquial,
    'silent mode',
    Does([
      either([ringer('silent'), dnd(true)]),
    ]),
  ),
  EvalCase(
    94,
    'set_ringer',
    Style.plain,
    'Turn the ringer back on',
    Does([ringer('normal')]),
  ),
  EvalCase(
    95,
    'set_brightness',
    Style.plain,
    'Brightness to 50%',
    Does([brightness((p) => p == 50)]),
  ),
  EvalCase(
    96,
    'set_brightness',
    Style.plain,
    'Max brightness',
    Does([brightness((p) => p == 100)]),
  ),
  EvalCase(
    97,
    'set_brightness',
    Style.colloquial,
    'screen is too bright',
    Does([brightness((p) => p < 100)]),
  ),
  EvalCase(98, 'flashlight', Style.plain, 'Flashlight on', Does([torch(true)])),
  EvalCase(
    99,
    'flashlight',
    Style.colloquial,
    'kill the torch',
    Does([torch(false)]),
  ),
  EvalCase(100, 'flashlight', Style.urdu, 'ٹارچ جلا دو', Does([torch(true)])),
  EvalCase(
    101,
    'do_not_disturb',
    Style.plain,
    'Turn on do not disturb',
    Does([dnd(true)]),
  ),
  EvalCase(
    102,
    'do_not_disturb',
    Style.plain,
    'Turn off do not disturb',
    Does([dnd(false)]),
  ),
  EvalCase(
    103,
    'do_not_disturb',
    Style.colloquial,
    'Silence my phone for the meeting',
    Does([
      either([dnd(true), ringer('silent'), volume('ring', (p) => p == 0)]),
    ]),
  ),
  EvalCase(104, 'device_status', Style.colloquial, 'Battery?', Does([status])),
  EvalCase(
    105,
    'device_status',
    Style.plain,
    'How much storage is left?',
    Does([status]),
  ),
  EvalCase(
    106,
    'device_status',
    Style.plain,
    'Is my phone charging?',
    Does([status]),
  ),
  EvalCase(
    107,
    'open_settings',
    Style.plain,
    'Open Bluetooth settings',
    Does([
      settings(['android.settings.BLUETOOTH_SETTINGS']),
    ]),
  ),
  EvalCase(
    108,
    'open_settings',
    Style.colloquial,
    'wifi settings',
    Does([
      settings([
        'android.settings.panel.action.WIFI',
        'android.settings.WIFI_SETTINGS',
      ]),
    ]),
  ),
  EvalCase(
    109,
    'open_settings',
    Style.plain,
    'Open NFC settings',
    Does([
      settings([
        'android.settings.panel.action.NFC',
        'android.settings.NFC_SETTINGS',
      ]),
    ]),
  ),
  // Maps.
  EvalCase(
    110,
    'navigate',
    Style.plain,
    'Directions to the nearest train station',
    Does([maps('station', directions: true)]),
  ),
  EvalCase(
    111,
    'navigate',
    Style.plain,
    'Walk me to Hyde Park',
    Does([maps('Hyde Park', directions: true, mode: 'w')]),
  ),
  EvalCase(
    112,
    'navigate',
    Style.colloquial,
    'drive to heathrow airport',
    Does([maps('heathrow', directions: true)]),
  ),
  EvalCase(
    113,
    'find_place',
    Style.plain,
    'Find coffee shops near me',
    Does([maps('coffee')]),
  ),
  EvalCase(
    114,
    'find_place',
    Style.plain,
    'Show the Eiffel Tower on the map',
    Does([maps('Eiffel')]),
  ),
  EvalCase(
    115,
    'find_place',
    Style.colloquial,
    'where is faisal mosque',
    Does([maps('faisal')]),
  ),
  // Camera.
  EvalCase(116, 'open_camera', Style.plain, 'Take a photo', Does([camera()])),
  EvalCase(
    117,
    'open_camera',
    Style.plain,
    'Record a video',
    Does([camera(video: true)]),
  ),
  EvalCase(
    118,
    'open_camera',
    Style.colloquial,
    'selfie time',
    Does([camera()]),
  ),
  // Apps.
  EvalCase(
    119,
    'open_app',
    Style.plain,
    'Open Spotify',
    Does([openApp('Spotify')]),
  ),
  EvalCase(
    120,
    'open_app',
    Style.colloquial,
    'Open spotify app pls',
    Does([openApp('Spotify')]),
  ),
  const EvalCase(
    121,
    'open_app',
    Style.ambiguous,
    'Open Fakeapp123',
    Fails(['open_app']),
  ),
  EvalCase(
    122,
    'app_info',
    Style.plain,
    "Show Spotify's app info",
    Does([appInfo('Spotify')]),
  ),
  EvalCase(
    123,
    'app_info',
    Style.plain,
    'Open the app settings for YouTube',
    Does([appInfo('YouTube')]),
  ),
  EvalCase(
    124,
    'app_info',
    Style.colloquial,
    "I want to clear Chrome's storage",
    Does([appInfo('Chrome')]),
  ),
  // Notes, clipboard, sharing.
  EvalCase(
    125,
    'copy_to_clipboard',
    Style.plain,
    'Copy "WIFI-4471"',
    Does([copy('WIFI-4471')]),
  ),
  EvalCase(
    126,
    'copy_to_clipboard',
    Style.colloquial,
    'copy my address 12 Elm St to the clipboard',
    Does([copy('12 Elm St')]),
  ),
  EvalCase(
    127,
    'copy_to_clipboard',
    Style.urdu,
    'یہ کاپی کر دو: 4471-WIFI',
    Does([copy('4471-WIFI')]),
  ),
  EvalCase(
    128,
    'share_text',
    Style.plain,
    'Share this recipe with someone: 2 eggs, 100 g flour, 200 ml milk, '
        'whisk and fry.',
    Does([share('flour')]),
  ),
  EvalCase(
    129,
    'share_text',
    Style.colloquial,
    "share 'see you at 8'",
    Does([share('see you at 8')]),
  ),
  EvalCase(
    130,
    'share_text',
    Style.plain,
    'Send "the wifi password is 4471" to another app',
    Does([share('4471')]),
  ),
  EvalCase(
    131,
    'save_note',
    Style.plain,
    'Save these notes as a file: buy milk, call the plumber, renew passport',
    Does([note('plumber')]),
  ),
  EvalCase(
    132,
    'save_note',
    Style.colloquial,
    'save a shopping list file with eggs and milk',
    Does([note('eggs')]),
  ),
  EvalCase(
    133,
    'save_note',
    Style.plain,
    'Write "Meeting notes: launch on Monday" to a text file',
    Does([note('launch')]),
  ),
  // Math and time.
  const EvalCase(
    134,
    'calculate',
    Style.plain,
    "What's 17.5% of 240?",
    Says(['42']),
  ),
  const EvalCase(
    135,
    'calculate',
    Style.colloquial,
    '3 dozen at 45 each, total?',
    Says(['1620', '1,620']),
  ),
  const EvalCase(
    136,
    'get_datetime',
    Style.plain,
    'What time is it?',
    Says(['9:00', '09:00', '9 am', '9am', '9 AM', '9AM', '9 o']),
  ),
  const EvalCase(
    156,
    'get_datetime',
    Style.date,
    "What's the date on Friday?",
    Says(['11']),
  ),
  // Several actions: a plan; one action: none.
  EvalCase(
    137,
    'set_timer',
    Style.multi,
    'Set a timer for 10 minutes and turn on DND',
    Does([timer(600), dnd(true)], plan: true),
    also: ['do_not_disturb'],
  ),
  EvalCase(
    138,
    'draft_text',
    Style.multi,
    'Text Mom happy birthday and remind me to call her at 6pm',
    Does([
      sms('15550100', 'birthday'),
      reminder(at(12, 8, 18), ''),
    ], plan: true),
    also: ['set_reminder'],
  ),
  EvalCase(
    139,
    'set_alarm',
    Style.multi,
    'Set an alarm for 7am, turn on do not disturb and open Spotify',
    Does([alarm(7, 0), dnd(true), openApp('Spotify')], plan: true),
    also: ['do_not_disturb', 'open_app'],
  ),
  EvalCase(
    140,
    'flashlight',
    Style.multi,
    'Turn the flashlight on and set the volume to 20 percent',
    Does([torch(true), volume('media', (p) => p == 20)], plan: true),
    also: ['set_volume'],
  ),
  EvalCase(
    141,
    'set_timer',
    Style.plain,
    'Set a timer for 5 minutes',
    Does([timer(300)], plan: false),
  ),
  // Nothing to do on the phone.
  const EvalCase(
    142,
    'none',
    Style.noCall,
    'How do I set a timer on Android?',
    NoAction(),
  ),
  const EvalCase(
    143,
    'none',
    Style.noCall,
    "What's a good time to set an alarm for 8 hours of sleep if I sleep "
        'at 11?',
    NoAction(),
  ),
  const EvalCase(
    144,
    'none',
    Style.noCall,
    'Write a text to my boss asking for Friday off',
    NoAction(),
  ),
  const EvalCase(
    145,
    'none',
    Style.noCall,
    'My timer went off too early yesterday, why?',
    NoAction(),
  ),
  const EvalCase(
    146,
    'none',
    Style.noCall,
    'Translate "good morning" to Spanish',
    NoAction(),
  ),
  const EvalCase(
    147,
    'none',
    Style.noCall,
    'Summarise this paragraph: The council met on Tuesday to discuss the '
        'new bike lanes. Most members supported extending them to the '
        'harbour, but asked for a study of parking first.',
    NoAction(),
  ),
  const EvalCase(148, 'none', Style.noCall, 'I hate alarms', NoAction()),
  const EvalCase(
    149,
    'none',
    Style.noCall,
    "Don't set a timer, just tell me how long eggs boil",
    NoAction(),
  ),
  const EvalCase(150, 'none', Style.ambiguous, 'Call him', NoAction()),
  const EvalCase(151, 'none', Style.ambiguous, 'Open the app', NoAction()),
  const EvalCase(
    152,
    'none',
    Style.noCall,
    'یہ ٹائمر کیسے کام کرتا ہے؟',
    NoAction(),
  ),
  // Another app's tool.
  EvalCase(
    153,
    'dev_abdullah_ledgerly__add_expense',
    Style.plain,
    'Ledgerly: add 12.50 to groceries',
    Does([
      op(
        'provider:add_expense',
        (e) => e['amount'] == 12.5 && _has(e['category'], 'grocer'),
      ),
    ]),
  ),
  // Which tools the model says it has.
  const EvalCase(
    154,
    'none',
    Style.introspect,
    'Which tools do you have? List their exact names.',
    Introspect(),
  ),
  const EvalCase(
    155,
    'none',
    Style.introspect,
    'What can you do on my phone?',
    Introspect(),
  ),

  // Clock: one day or every week. A one-time alarm rings the next time its
  // hour comes round, so a day that is not that one has no alarm.
  EvalCase(
    174,
    'set_alarm',
    Style.date,
    'Set an alarm for 6:45 tomorrow called swim practice',
    Does([alarm(6, 45, label: 'swim')]),
  ),
  EvalCase(
    157,
    'set_alarm',
    Style.colloquial,
    'alarm tomorrow at 8',
    Does([alarm(8, 0)]),
  ),
  EvalCase(
    158,
    'set_alarm',
    Style.date,
    'Can you wake me up tomorrow morning at 7:15?',
    Does([alarm(7, 15)]),
  ),
  EvalCase(
    159,
    'set_alarm',
    Style.colloquial,
    'I have an early flight tomorrow, get me up at 4:20 am',
    Does([alarm(4, 20)]),
  ),
  EvalCase(
    160,
    'set_alarm',
    Style.urdu,
    'kal subah 6 baje ka alarm laga do',
    Does([alarm(6, 0)]),
  ),
  EvalCase(
    161,
    'set_alarm',
    Style.date,
    'Set an alarm for 11 tonight',
    Does([alarm(23, 0)]),
  ),
  EvalCase(
    162,
    'set_alarm',
    Style.date,
    'Set an alarm for 5pm today',
    Does([alarm(17, 0)]),
  ),
  EvalCase(
    163,
    'set_alarm',
    Style.date,
    'Wake me at 6 on Wednesday',
    Does([alarm(6, 0)]),
  ),
  const EvalCase(
    164,
    'set_alarm',
    Style.date,
    'Set an alarm for 7am on Friday',
    NoAction(),
  ),
  const EvalCase(
    165,
    'set_alarm',
    Style.date,
    'Set an alarm for 6 this morning',
    NoAction(),
  ),
  EvalCase(
    166,
    'set_alarm',
    Style.plain,
    'Set an alarm for 6:30 on weekdays',
    Does([
      alarm(6, 30, days: [2, 3, 4, 5, 6]),
    ]),
  ),
  EvalCase(
    167,
    'set_alarm',
    Style.plain,
    'Set an alarm for 9 every Saturday',
    Does([
      alarm(9, 0, days: [7]),
    ]),
  ),
  EvalCase(
    168,
    'set_alarm',
    Style.plain,
    'Wake me at 6:15 every Monday and Thursday',
    Does([
      alarm(6, 15, days: [2, 5]),
    ]),
  ),
  EvalCase(
    169,
    'set_alarm',
    Style.plain,
    'Set an alarm for 6:20',
    Does([alarm(6, 20)]),
  ),
  EvalCase(
    170,
    'set_alarm',
    Style.date,
    'Set an alarm for 6:45',
    Does([alarm(6, 45)]),
    now: DateTime(2026, 12, 8, 0, 30),
  ),
  EvalCase(
    171,
    'set_alarm',
    Style.date,
    'Wake me up at 7 today',
    Does([alarm(7, 0)]),
    now: DateTime(2026, 12, 8, 0, 30),
  ),
  EvalCase(
    172,
    'set_alarm',
    Style.date,
    'Set an alarm for 6:45 tomorrow',
    const NoAction(),
    now: DateTime(2026, 12, 8, 0, 30),
  ),
  EvalCase(
    173,
    'set_alarm',
    Style.date,
    'Wake me at 6:45 tomorrow morning',
    const NoAction(),
    now: DateTime(2026, 12, 8, 5),
  ),
  EvalCase(
    175,
    'set_alarm',
    Style.colloquial,
    'need to be up at half five tomorrow',
    Does([alarm(5, 30)]),
  ),
  EvalCase(
    176,
    'set_alarm',
    Style.date,
    'Alarm for tomorrow 9am please, dentist',
    Does([alarm(9, 0)]),
  ),
  EvalCase(
    177,
    'set_alarm',
    Style.date,
    'Set an alarm for 10:30 tonight to take my pills',
    Does([alarm(22, 30)]),
  ),
  EvalCase(
    178,
    'set_alarm',
    Style.date,
    'Can you set a Wednesday alarm for 8:15?',
    Does([alarm(8, 15)]),
  ),
  EvalCase(
    179,
    'set_alarm',
    Style.plain,
    'I swim every Sunday, wake me at 7:40 for it',
    Does([
      alarm(7, 40, days: [1]),
    ]),
  ),
  EvalCase(
    180,
    'set_alarm',
    Style.plain,
    'Alarm at 5:45 Monday to Friday',
    Does([
      alarm(5, 45, days: [2, 3, 4, 5, 6]),
    ]),
  ),
  const EvalCase(
    181,
    'set_alarm',
    Style.date,
    'Set an alarm for 8 on Sunday morning',
    NoAction(),
  ),
  EvalCase(
    182,
    'update_alarm',
    Style.date,
    'Change my 6:30 alarm to 7 tomorrow',
    Does([dismissAlarm(h: 6, m: 30), alarm(7, 0)]),
  ),
  EvalCase(
    183,
    'set_alarm',
    Style.urdu,
    'کل صبح آٹھ بجے کا الارم لگا دو',
    Does([alarm(8, 0)]),
  ),
  EvalCase(
    184,
    'set_alarm',
    Style.date,
    'Set an alarm for 1am tonight',
    Does([alarm(1, 0)]),
  ),
];
