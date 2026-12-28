// The phone the eval's tools act on: a fixed world (contacts, events, alarms)
// that answers `tool.*` channel calls as a real one would, and records them.
// It imports nothing from the app, so the same phone serves every version.
import 'dart:convert';

/// The usual moment of a request, Tuesday 8 December 2026, 09:00: with a fixed
/// one its dates can be checked.
final DateTime evalMorning = DateTime(2026, 12, 8, 9);

/// The moment of the request being asked now.
DateTime evalNow = evalMorning;

/// Milliseconds of a local time on the eval's calendar.
int at(int month, int day, int hour, [int minute = 0]) =>
    DateTime(2026, month, day, hour, minute).millisecondsSinceEpoch;

/// The apps the fake phone has installed.
const evalApps = [
  'Calculator',
  'Calendar',
  'Camera',
  'Chrome',
  'Clock',
  'Contacts',
  'Gmail',
  'Google Keep',
  'Maps',
  'Messages',
  'Phone',
  'Photos',
  'Settings',
  'Spotify',
  'YouTube',
];

/// What a tool did to the fake phone: an activity started ([intent]) or a
/// device operation run.
class Effect {
  const Effect(this.intent, this.name, this.data);

  final bool intent;

  /// The intent's action, or the operation's name.
  final String name;

  /// An intent's extras with `uri` and `type`; an operation's arguments.
  final Map<String, Object?> data;

  Object? operator [](String key) => data[key];

  Map<String, Object?> toJson() => {
    'kind': intent ? 'intent' : 'op',
    'name': name,
    'data': data,
  };
}

class _Contact {
  const _Contact(this.id, this.name, this.phones, this.emails);
  final int id;
  final String name;
  final List<String> phones;
  final List<String> emails;

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'phones': [
      for (final p in phones) {'number': p, 'label': 'Mobile'},
    ],
    'emails': [
      for (final e in emails) {'address': e, 'label': 'Home'},
    ],
  };
}

const _contacts = [
  _Contact(1, 'Mom', ['+1 555 0100'], ['mom@example.com']),
  _Contact(2, 'Sam Lee', ['+1 555 0142'], []),
  _Contact(3, 'Sam Patel', ['+1 555 0199'], ['sam.patel@example.com']),
  _Contact(4, 'Alex Kim', ['+1 555 0177'], ['alex.kim@example.com']),
];

/// A phone that answers every call as a real one would and does nothing.
/// Its world: four contacts (two named Sam), four calendar events, two
/// alarms and a timer Aithra set, and two reminders.
class FakePhone {
  final List<Effect> effects = [];

  final Map<int, Map<String, Object?>> _events = {
    11: {
      'id': 11,
      'title': 'Standup',
      'begin': at(12, 8, 9, 30),
      'end': at(12, 8, 10),
      'calendar': 'Work',
    },
    12: {
      'id': 12,
      'title': 'Lunch with Ana',
      'begin': at(12, 8, 13),
      'end': at(12, 8, 14),
      'calendar': 'Home',
    },
    13: {
      'id': 13,
      'title': 'Standup',
      'begin': at(12, 9, 9, 30),
      'end': at(12, 9, 10),
      'calendar': 'Work',
    },
    14: {
      'id': 14,
      'title': 'Dentist',
      'begin': at(12, 11, 15),
      'end': at(12, 11, 16),
      'location': 'Main St Clinic',
      'calendar': 'Home',
    },
  };
  int _nextEvent = 101;

  /// When the clock app says the next alarm rings; null for none.
  int? nextAlarm;

  /// Leaves the one alarm Aithra set for 6:45 tomorrow.
  void keepOneAlarm() {
    _ledger['alarm'] = [
      {'id': 'a9', 'time': '06:45', 'rings': '2026-12-09'},
    ];
    nextAlarm = at(12, 9, 6, 45);
  }

  final Map<String, List<Map<String, Object?>>> _ledger = {
    'alarm': [
      {
        'id': 'a1',
        'time': '07:00',
        'label': 'gym',
        'days': ['mon', 'tue', 'wed', 'thu', 'fri'],
      },
      {'id': 'a2', 'time': '06:30'},
    ],
    'timer': [
      {'id': 't1', 'label': 'pasta', 'seconds': 480, 'ends': at(12, 8, 9, 6)},
    ],
  };
  final List<Map<String, Object?>> _reminders = [
    {'id': 'r1', 'text': 'Pay rent', 'at': at(12, 11, 9)},
    {'id': 'r2', 'text': 'Water the plants', 'at': at(12, 8, 18)},
  ];
  int _nextId = 1;

  Future<Map<String, Object?>> intent(Map<String, Object?> intent) async {
    effects.add(
      Effect(true, intent['action']! as String, {
        ...?(intent['extras'] as Map?)?.cast<String, Object?>(),
        'uri': ?intent['uri'],
        'type': ?intent['type'],
      }),
    );
    return const {
      'launched': 'ok',
      'handler': {'package': 'com.example.app', 'label': 'the app'},
    };
  }

  String _eventLine(Map<String, Object?> e) {
    final b = DateTime.fromMillisecondsSinceEpoch(e['begin']! as int);
    final f = DateTime.fromMillisecondsSinceEpoch(e['end']! as int);
    return 'id ${e['id']}: ${_moment(b)}-${_clock(f)} ${e['title']}'
        '${e['location'] == null ? '' : ' (${e['location']})'}';
  }

  Future<Map<String, Object?>> device(
    String op,
    Map<String, Object?> args,
  ) async {
    effects.add(Effect(false, op, args));
    switch (op) {
      case 'contacts.lookup':
        final found = _match('${args['name']}');
        return _reply(
          true,
          found.isEmpty
              ? 'No contact matches "${args['name']}".'
              : [
                  for (final c in found)
                    for (final p in c.phones) '${c.name}: $p',
                ].join('\n'),
          data: {
            'matches': [
              for (final c in found)
                for (final p in c.phones) {'name': c.name, 'number': p},
            ],
          },
        );
      case 'contacts.find':
        final found = _match('${args['name']}');
        return _reply(
          true,
          found.isEmpty
              ? 'No contact matches "${args['name']}".'
              : [
                  for (final c in found)
                    '${c.name}: ${[...c.phones, ...c.emails].join(', ')}',
                ].join('\n'),
          data: {
            'matches': [for (final c in found) c.toJson()],
          },
        );
      case 'calendar.calendars':
        return _reply(
          true,
          'Home, Work',
          data: {
            'calendars': [
              {'id': 1, 'name': 'Home', 'account': 'me@example.com'},
              {'id': 2, 'name': 'Work', 'account': 'me@work.example'},
            ],
          },
        );
      case 'calendar.read':
        final from = args['from']! as int, to = args['to'] as int?;
        final query = (args['query'] as String?)?.toLowerCase();
        final found = [
          for (final e in _events.values)
            if ((to == null || (e['begin']! as int) < to) &&
                (e['end']! as int) > from &&
                (query == null ||
                    '${e['title']} ${e['location'] ?? ''}'
                        .toLowerCase()
                        .contains(query)))
              e,
        ];
        return _reply(
          true,
          found.isEmpty
              ? 'No events in that time.'
              : found.map(_eventLine).join('\n'),
          data: {'count': found.length, 'events': found},
        );
      case 'calendar.insert':
        final id = _nextEvent++;
        _events[id] = {...args, 'id': id};
        return _reply(
          true,
          'Added.',
          data: {'eventId': id, 'calendar': 'Home'},
        );
      case 'calendar.get':
        final e = _events[args['eventId']];
        return e == null
            ? _reply(false, 'No such event.', problem: 'missing')
            : _reply(true, _eventLine(e), data: {'event': e});
      case 'calendar.update':
        final e = _events[args['eventId']];
        if (e == null) {
          return _reply(false, 'No such event.', problem: 'missing');
        }
        final previous = {...e};
        e.addAll({
          for (final MapEntry(:key, :value) in args.entries)
            if (key != 'eventId') key: value,
        });
        return _reply(
          true,
          'Updated.',
          data: {'previous': previous, 'event': e},
        );
      case 'calendar.delete':
        final e = _events.remove(args['eventId']);
        return e == null
            ? _reply(false, 'No such event.', problem: 'missing')
            : _reply(
                true,
                'Removed.',
                data: {
                  'removed': {
                    'title': e['title'],
                    'dtstart': e['begin'],
                    'dtend': e['end'],
                    'eventLocation': e['location'],
                  },
                },
              );
      case 'clock.next':
        return _reply(true, 'Read.', data: {'at': nextAlarm});
      case 'ledger.list':
        final items = _ledger[args['kind']] ?? const [];
        return _reply(true, jsonEncode(items), data: {'items': items});
      case 'ledger.add':
        final id = '${args['kind']}${_nextId++}';
        (_ledger[args['kind']! as String] ??= []).add({
          ...(args['item']! as Map).cast<String, Object?>(),
          'id': id,
        });
        return _reply(true, 'Kept.', data: {'id': id});
      case 'ledger.remove':
        final list = _ledger[args['kind']] ?? [];
        final i = list.indexWhere((x) => x['id'] == args['id']);
        final removed = i < 0 ? null : list.removeAt(i);
        return _reply(true, 'Removed.', data: {'removed': removed});
      case 'reminder.can':
        return _reply(true, 'Yes.');
      case 'reminder.list':
        return _reply(
          true,
          jsonEncode(_reminders),
          data: {'items': _reminders},
        );
      case 'reminder.set':
        final id = (args['id'] as String?) ?? 'r${_nextId++}';
        final i = _reminders.indexWhere((r) => r['id'] == id);
        final previous = i < 0 ? null : _reminders.removeAt(i);
        _reminders.add({'id': id, 'text': args['text'], 'at': args['at']});
        return _reply(
          true,
          'Scheduled.',
          data: {'id': id, 'previous': previous},
        );
      case 'reminder.cancel':
        final i = _reminders.indexWhere((r) => r['id'] == args['id']);
        final removed = i < 0 ? null : _reminders.removeAt(i);
        return _reply(
          removed != null,
          removed == null ? 'No such reminder.' : 'Cancelled.',
          data: {'removed': removed},
        );
      case 'device.status':
        return _reply(
          true,
          'Battery 82%, not charging, power saver off; 41.2 GB of storage '
          'free of 128 GB.',
          data: {
            'battery': 82,
            'charging': false,
            'saver': false,
            'freeGb': 41.2,
            'totalGb': 128.0,
          },
        );
      case 'media.now':
        return _reply(
          true,
          'Spotify is playing "Clocks" by Coldplay, 1:12 of 5:07.',
          data: {
            'app': 'Spotify',
            'title': 'Clocks',
            'artist': 'Coldplay',
            'playing': true,
          },
        );
      case 'flashlight':
        return _reply(true, 'Done.', data: {'was': false});
      case 'volume.set':
        return _reply(true, 'Done.', data: {'previous': 5});
      case 'ringer.set':
        return _reply(true, 'Done.', data: {'previous': 'normal'});
      case 'brightness.set':
        return _reply(
          true,
          'Done.',
          data: {'previous': 120, 'previousAuto': false},
        );
      case 'dnd.set':
        return _reply(true, 'Done.', data: {'previous': 1});
      case 'app.open':
        return _reply(
          true,
          'Opened ${args['label']}.',
          data: {'package': 'com.example.${args['label']}'},
        );
      case 'app.info':
        return _reply(
          true,
          'Opened the app info of ${args['label']}.',
          data: {'package': 'com.example.${args['label']}'},
        );
      case 'timezone':
        return _reply(true, 'Europe/London');
      case 'sms.canSend':
        return _reply(false, 'No.');
      default:
        return _reply(true, 'Done.');
    }
  }

  /// Contacts whose name contains [asked] or a word of it starts one of
  /// theirs, as the contacts provider's name filter matches.
  List<_Contact> _match(String asked) {
    final a = asked.toLowerCase().trim();
    return [
      for (final c in _contacts)
        if (c.name.toLowerCase().contains(a) ||
            a.contains(c.name.toLowerCase()))
          c,
    ];
  }
}

Map<String, Object?> _reply(
  bool ok,
  String text, {
  Map<String, Object?> data = const {},
  String? problem,
}) => {'ok': ok, 'text': text, 'data': data, 'problem': problem};

String _two(int v) => v.toString().padLeft(2, '0');

String _clock(DateTime t) => '${_two(t.hour)}:${_two(t.minute)}';

String _moment(DateTime t) =>
    '${t.year}-${_two(t.month)}-${_two(t.day)} ${_clock(t)}';
