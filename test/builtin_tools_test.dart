// Each built-in tool against a fake phone: what its schema takes, what it
// asks of Android, and the card it ends with.
import 'package:aithra/src/tools/builtin/clock/set_alarm.dart';
import 'package:aithra/src/tools/modes.dart';
import 'package:aithra/src/tools/tool.dart';
import 'package:aithra/src/tools/schema.dart';
import 'package:aithra/src/tools/tool_run.dart';
import 'package:flutter_test/flutter_test.dart';

import 'tool_fakes.dart';

const _x = 'android.intent.extra.alarm.';
const _contacts = 'android.permission.READ_CONTACTS';

DeviceReply _items(List<Map<String, Object?>> items) =>
    DeviceReply(true, 'ok', data: {'items': items});

DeviceReply _found(List<Map<String, Object?>> people) =>
    DeviceReply(true, 'ok', data: {'matches': people});

Map<String, Object?> _person(
  String name,
  List<String> phones, [
  List<String> emails = const [],
]) => {
  'id': name.hashCode,
  'name': name,
  'phones': [
    for (final p in phones) {'number': p, 'label': 'mobile'},
  ],
  'emails': [
    for (final e in emails) {'address': e, 'label': null},
  ],
};

int _ms(int month, int day, int hour, [int minute = 0]) =>
    DateTime(2026, month, day, hour, minute).millisecondsSinceEpoch;

void main() {
  final r = registry(mode: (_, _) => ActionMode.ask);

  /// Proposes [name] with [args] and runs it when it settles.
  Future<ToolRun> act(FakeEnv env, String name, Map<String, Object?> args) =>
      runIt(ToolRunner(r, env), name, args);

  Map<String, Object?> extras(FakeEnv env, [int i = 0]) =>
      Map<String, Object?>.from(env.intents[i]['extras']! as Map);

  group('clock', () {
    test('set_alarm takes HH:MM and records the alarm it set', () async {
      final env = FakeEnv();
      final run = await act(env, 'set_alarm', {
        'time': '18:30',
        'label': 'gym',
      });
      expect(extras(env)['${_x}HOUR'], 18);
      expect(extras(env)['${_x}MINUTES'], 30);
      expect(run.outcome!.kind, OutcomeKind.handedOff);
      final (op, args) = env.devices.firstWhere((d) => d.$1 == 'ledger.add');
      expect(op, 'ledger.add');
      final item = args['item']! as Map;
      expect(item['time'], '18:30');
      // A one-time alarm leaves the ledger once it has rung: today 18:30.
      expect(item['expires'], _ms(3, 14, 18, 30));
    });

    test('a wait counts from now, or from the alarm the call names', () async {
      for (final (args, hour, minute) in [
        ({'in': 'PT20M'}, 9, 50),
        ({'in': 'PT15M', 'which': '06:45'}, 7, 0),
        ({'in': 'PT15M', 'which': '06:45', 'day': 'today'}, 7, 0),
        ({'in': 'PT15M', 'time': '06:45'}, 7, 0),
        ({'in': 'PT20M', 'time': '09:50'}, 9, 50),
        ({'in': 'PT30M', 'which': '23:45'}, 0, 15),
      ]) {
        final env = FakeEnv();
        await act(env, 'set_alarm', args);
        expect(
          (extras(env)['${_x}HOUR'], extras(env)['${_x}MINUTES']),
          (hour, minute),
          reason: '$args',
        );
      }
    });

    test('update_alarm turns off the old one and sets the new', () async {
      final env = FakeEnv()
        ..replies = {
          'ledger.list': _items([
            {
              'id': 'a1',
              'time': '07:00',
              'label': 'gym',
              'days': ['mon'],
            },
          ]),
        };
      final run = await act(env, 'update_alarm', {
        'which': '07:00',
        'time': '08:00',
      });
      expect(env.intents.map((i) => i['action']), [
        'android.intent.action.DISMISS_ALARM',
        'android.intent.action.SET_ALARM',
      ]);
      expect(extras(env)['${_x}SEARCH_MODE'], 'android.time');
      expect(extras(env)['${_x}IS_PM'], isFalse);
      // The name and days carry over.
      expect(extras(env, 1)['${_x}MESSAGE'], 'gym');
      expect(extras(env, 1)['${_x}DAYS'], [2]);
      expect(env.devices.map((d) => d.$1), contains('ledger.remove'));
      expect(run.outcome!.headline, 'Alarm moved in Clock');
    });

    // The fake phone's clock: Saturday 14 March 2026, 09:30.
    test('an alarm for tomorrow rings once, and its card names the '
        'day', () async {
      final env = FakeEnv();
      final run = await act(env, 'set_alarm', {
        'day': 'tomorrow',
        'time': '06:45',
        'label': 'swim',
      });
      expect(extras(env), isNot(contains('${_x}DAYS')));
      expect(run.outcome!.detail, 'Sun 15 Mar, 06:45, swim');
    });

    test('a refused day is named on the card', () async {
      final run = await ToolRunner(
        r,
        FakeEnv(),
      ).propose('set_alarm', {'day': 'wed', 'time': '07:00'});
      expect(
        run.failure!.headline,
        'Your clock app can’t set a one-time alarm for Wed 18 Mar',
      );
    });

    test('tonight runs past midnight', () async {
      for (final (time, rings) in [
        ('23:00', 'Sat 14 Mar, 23:00'),
        ('11:00', 'Sat 14 Mar, 23:00'),
        ('12:00', 'Sun 15 Mar, 00:00'),
        ('01:00', 'Sun 15 Mar, 01:00'),
      ]) {
        final run = await act(FakeEnv(), 'set_alarm', {
          'day': 'tonight',
          'time': time,
        });
        expect(run.outcome!.detail, rings);
      }
    });

    test('an alarm without a day says which day it rings', () async {
      final run = await act(FakeEnv(), 'set_alarm', {'time': '18:30'});
      expect(run.outcome!.detail, 'Sat 14 Mar, 18:30');
    });

    test('an alarm that repeats says so first', () async {
      final env = FakeEnv();
      final run = await act(env, 'set_alarm', {
        'time': '09:00',
        'days': ['sat'],
      });
      expect(extras(env)['${_x}DAYS'], [7]);
      expect(run.outcome!.detail, 'Every Sat, 09:00');
    });

    test('a day the clock app cannot set once is refused, never moved or '
        'repeated', () async {
      for (final args in [
        // Friday's next 07:00 is not the next 07:00.
        {'day': 'fri', 'time': '07:00'},
        // Tomorrow's 18:30 comes after today's.
        {'day': 'tomorrow', 'time': '18:30'},
        // Passed.
        {'day': 'today', 'time': '06:00'},
        {'date': '04-02', 'time': '06:00'},
        {'day': 'tonight', 'time': '15:00'},
      ]) {
        final env = FakeEnv();
        final run = await ToolRunner(r, env).propose('set_alarm', args);
        // The card says so, and the model is not asked to: it may claim the
        // alarm is set.
        expect(run.state, RunState.rejected, reason: '$args');
        expect(run.failure, isNotNull, reason: '$args');
        expect(ToolRunner.goesOn([run], const []), isFalse);
        expect(env.intents, isEmpty, reason: '$args');
        expect(run.result, contains('No alarm was set'), reason: '$args');
      }
    });

    test('a time changed on the card finds its own day', () async {
      final runner = ToolRunner(r, FakeEnv());
      final run = await runner.propose('set_alarm', {'time': '06:45'});
      expect(run.summary, 'Sun 15 Mar, 06:45');
      final edited = await runner.edit(run, {
        ...run.arguments! as Map<String, Object?>,
        'time': '18:30',
      });
      expect(edited.run!.summary, 'Sat 14 Mar, 18:30');
    });

    test('one day and repeat days together are asked about', () async {
      final env = FakeEnv();
      final run = await ToolRunner(r, env).propose('set_alarm', {
        'day': 'tomorrow',
        'time': '06:45',
        'days': ['sat'],
      });
      expect(run.state, isNot(RunState.pending));
      expect(env.intents, isEmpty);
    });

    test('an alarm whose card waited past its time is not set for the next '
        'day', () async {
      final env = FakeEnv();
      final settled = await const SetAlarm().resolve(env, {'time': '09:31'});
      env.time = env.time.add(const Duration(hours: 1));
      final result = await const SetAlarm().run(
        env,
        (settled as Resolved).args,
        context(),
      );
      expect(result.failure!.headline, 'That time has passed');
      expect(env.intents, isEmpty);
    });

    test('moving a repeating alarm to one day sets it once', () async {
      final env = FakeEnv()
        ..replies = {
          'ledger.list': _items([
            {
              'id': 'a1',
              'time': '07:00',
              'label': 'gym',
              'days': ['mon'],
            },
          ]),
        };
      await act(env, 'update_alarm', {
        'which': 'gym',
        'time': '08:00',
        'day': 'tomorrow',
      });
      expect(extras(env, 1), isNot(contains('${_x}DAYS')));
    });

    test('cancel_alarm by name searches labels; a repeating one is only '
        'skipped once', () async {
      final env = FakeEnv()
        ..replies = {
          'ledger.list': _items([
            {
              'id': 'a1',
              'time': '07:00',
              'label': 'gym',
              'days': ['mon'],
            },
          ]),
        };
      final run = await act(env, 'cancel_alarm', {'which': 'gym'});
      expect(extras(env)['${_x}SEARCH_MODE'], 'android.label');
      expect(run.outcome!.headline, startsWith('Next ring skipped'));
    });

    test('list_alarms reads the ledger and the next alarm', () async {
      final env = FakeEnv()
        ..replies = {
          'ledger.list': _items([
            {'id': 'a1', 'time': '07:00', 'label': 'gym'},
          ]),
          'clock.next': DeviceReply(true, 'ok', data: {'at': _ms(3, 15, 7)}),
        };
      final run = await act(env, 'list_alarms', {});
      expect(run.outcome!.kind, OutcomeKind.read);
      expect(run.result, contains('07:00, gym'));
      expect(run.result, contains('not visible'));
    });

    test('snooze_alarm passes the minutes', () async {
      final env = FakeEnv();
      await act(env, 'snooze_alarm', {'minutes': 10});
      expect(extras(env)['${_x}SNOOZE_DURATION'], 10);
    });

    test('set_timer takes an ISO 8601 duration, up to 24 hours', () async {
      final env = FakeEnv();
      final run = await act(env, 'set_timer', {'duration': 'PT1H30M'});
      expect(extras(env)['${_x}LENGTH'], 5400);
      expect(run.summary, '1 h 30 min');
      final long = await ToolRunner(
        r,
        env,
      ).propose('set_timer', {'duration': 'P2D'});
      expect(long.state, RunState.rejected);
    });

    test('cancel_timer opens the timers for a running one', () async {
      final env = FakeEnv()
        ..replies = {
          'ledger.list': _items([
            {'id': 't1', 'seconds': 600, 'ends': _ms(3, 14, 9, 35)},
          ]),
        };
      final run = await act(env, 'cancel_timer', {});
      expect(env.intents.single['action'], 'android.intent.action.SHOW_TIMERS');
      expect(run.outcome!.kind, OutcomeKind.awaitingUser);
      final rang = FakeEnv()..replies = {'ledger.list': _items([])};
      await act(rang, 'cancel_timer', {});
      expect(
        rang.intents.single['action'],
        'android.intent.action.DISMISS_TIMER',
      );
    });

    test('list_timers says the time left', () async {
      final env = FakeEnv()
        ..replies = {
          'ledger.list': _items([
            {
              'id': 't1',
              'label': 'pasta',
              'seconds': 600,
              'ends': _ms(3, 14, 9, 35),
            },
          ]),
        };
      final run = await act(env, 'list_timers', {});
      expect(run.result, contains('pasta: 5 min left of 10 min'));
    });
  });

  group('calendar', () {
    test('add_event goes into the calendar the user names', () async {
      final env = FakeEnv()
        ..replies = {
          'calendar.calendars': const DeviceReply(
            true,
            'ok',
            data: {
              'calendars': [
                {'id': 1, 'name': 'Home', 'account': 'me@x.com'},
                {'id': 2, 'name': 'Work', 'account': 'me@work.com'},
              ],
            },
          ),
          'calendar.insert': const DeviceReply(
            true,
            'ok',
            data: {'eventId': 7, 'calendar': 'Work'},
          ),
        };
      final run = await act(env, 'add_event', {
        'title': 'Review',
        'day': 'monday',
        'start': '10:00',
        'end': '11:00',
        'calendar': 'work',
      });
      final insert = env.devices.firstWhere((d) => d.$1 == 'calendar.insert');
      expect(insert.$2['calendarId'], 2);
      expect(insert.$2['begin'], _ms(3, 16, 10));
      expect(run.outcome!.kind, OutcomeKind.completed);
      expect(run.outcome!.undo, isA<DeviceUndo>());
    });

    test('update_event moves an event and keeps its length', () async {
      final env = FakeEnv()
        ..replies = {
          'calendar.read': DeviceReply(
            true,
            'ok',
            data: {
              'count': 1,
              'events': [
                {
                  'id': 14,
                  'title': 'Dentist',
                  'begin': _ms(3, 20, 15),
                  'end': _ms(3, 20, 16),
                },
              ],
            },
          ),
          'calendar.get': DeviceReply(
            true,
            'ok',
            data: {
              'event': {
                'id': 14,
                'title': 'Dentist',
                'begin': _ms(3, 20, 15),
                'end': _ms(3, 20, 16),
              },
            },
          ),
          'calendar.update': DeviceReply(
            true,
            'ok',
            data: {
              'previous': {'begin': _ms(3, 20, 15), 'end': _ms(3, 20, 16)},
            },
          ),
        };
      final run = await act(env, 'update_event', {
        'which': 'dentist appointment',
        'new_start': '17:00',
      });
      final update = env.devices.firstWhere((d) => d.$1 == 'calendar.update');
      expect(update.$2['begin'], _ms(3, 20, 17));
      expect(update.$2['end'], _ms(3, 20, 18));
      final undo = run.outcome!.undo! as DeviceUndo;
      expect(undo.args['begin'], _ms(3, 20, 15));
    });

    test('delete_event can be undone with the row it removed', () async {
      final env = FakeEnv()
        ..replies = {
          'calendar.read': DeviceReply(
            true,
            'ok',
            data: {
              'count': 1,
              'events': [
                {
                  'id': 14,
                  'title': 'Dentist',
                  'begin': _ms(3, 20, 15),
                  'end': _ms(3, 20, 16),
                },
              ],
            },
          ),
          'calendar.delete': DeviceReply(
            true,
            'ok',
            data: {
              'removed': {
                'title': 'Dentist',
                'dtstart': _ms(3, 20, 15),
                'dtend': _ms(3, 20, 16),
              },
            },
          ),
        };
      final run = await act(env, 'delete_event', {'which': 'dentist'});
      expect(run.outcome!.detail, contains('Dentist'));
      expect((run.outcome!.undo! as DeviceUndo).op, 'calendar.restore');
    });

    test('a week that has begun is read from its first day', () async {
      final env = FakeEnv()
        ..replies = {
          'calendar.read': const DeviceReply(
            true,
            'ok',
            data: {'count': 0, 'events': <Object?>[]},
          ),
        };
      // Saturday 14 March: this week's Monday was the 9th.
      await act(env, 'find_events', {'day': 'monday', 'last_day': 'sunday'});
      final read = env.devices.firstWhere((d) => d.$1 == 'calendar.read');
      expect(read.$2['from'], _ms(3, 9, 0));
      expect(read.$2['to'], _ms(3, 16, 0));
    });

    test('find_events reads the days asked, the last one included', () async {
      final env = FakeEnv()
        ..replies = {
          'calendar.read': DeviceReply(
            true,
            'ok',
            data: {
              'count': 1,
              'events': [
                {
                  'id': 14,
                  'title': 'Dentist',
                  'begin': _ms(3, 20, 15),
                  'end': _ms(3, 20, 16),
                },
              ],
            },
          ),
        };
      final run = await act(env, 'find_events', {
        'date': '03-16',
        'last_day': 'friday',
      });
      final read = env.devices.firstWhere((d) => d.$1 == 'calendar.read');
      expect(read.$2['from'], _ms(3, 16, 0));
      expect(read.$2['to'], _ms(3, 21, 0));
      expect(run.result, contains('Fri 20 Mar · 15:00–16:00 Dentist'));
      expect(run.outcome!.kind, OutcomeKind.read);
    });
  });

  group('reminders', () {
    test('set_reminder at a time, or in a while', () async {
      final env = FakeEnv()
        ..replies = {
          'reminder.set': const DeviceReply(true, 'ok', data: {'id': 'r1'}),
        };
      final run = await act(env, 'set_reminder', {
        'text': 'Call the bank',
        'in': 'PT2H',
      });
      final set = env.devices.firstWhere((d) => d.$1 == 'reminder.set');
      expect(set.$2['at'], _ms(3, 14, 11, 30));
      expect(run.outcome!.kind, OutcomeKind.completed);
      expect((run.outcome!.undo! as DeviceUndo).op, 'reminder.cancel');
    });

    test('set_reminder a while after something else', () async {
      final env = FakeEnv()
        ..replies = {
          'reminder.set': const DeviceReply(true, 'ok', data: {'id': 'r1'}),
        };
      await act(env, 'set_reminder', {
        'text': 'Leave',
        'in': 'PT15M',
        'after': '18:00',
      });
      final set = env.devices.firstWhere((d) => d.$1 == 'reminder.set');
      expect(set.$2['at'], _ms(3, 14, 18, 15));
    });

    test('a time that has passed goes back to the model', () async {
      final run = await ToolRunner(
        r,
        FakeEnv(),
      ).propose('set_reminder', {'text': 'x', 'day': 'today', 'time': '08:00'});
      expect(run.state, RunState.rejected);
      expect(run.modelResult, contains('passed'));
    });

    test('without exact alarms the card offers the setting', () async {
      final env = FakeEnv()
        ..replies = {
          'reminder.set': const DeviceReply(
            false,
            'no',
            problem: 'exact_alarm',
          ),
        };
      final run = await act(env, 'set_reminder', {'text': 'x', 'in': 'PT1H'});
      expect(run.state, RunState.failed);
      expect(run.failure!.fix, isA<IntentFix>());
    });

    test('update_reminder keeps what it does not change', () async {
      final env = FakeEnv()
        ..replies = {
          'reminder.list': _items([
            {'id': 'r1', 'at': _ms(3, 20, 9), 'text': 'Pay rent'},
          ]),
          'reminder.set': const DeviceReply(true, 'ok', data: {'id': 'r1'}),
        };
      final run = await act(env, 'update_reminder', {
        'which': 'rent',
        'time': '18:00',
      });
      final set = env.devices.firstWhere((d) => d.$1 == 'reminder.set');
      expect(set.$2, {'id': 'r1', 'at': _ms(3, 20, 18), 'text': 'Pay rent'});
      expect((run.outcome!.undo! as DeviceUndo).args['at'], _ms(3, 20, 9));
    });

    test('cancel_reminder and list_reminders', () async {
      final env = FakeEnv()
        ..replies = {
          'reminder.cancel': DeviceReply(
            true,
            'ok',
            data: {
              'removed': {'id': 'r1', 'at': _ms(3, 20, 9), 'text': 'Pay rent'},
            },
          ),
          'reminder.list': _items([
            {'id': 'r1', 'at': _ms(3, 20, 9), 'text': 'Pay rent'},
            {'id': 'r2', 'at': _ms(3, 17, 18), 'text': 'Water the plants'},
          ]),
        };
      final cancelled = await act(env, 'cancel_reminder', {'which': 'rent'});
      final cancel = env.devices.firstWhere((d) => d.$1 == 'reminder.cancel');
      expect(cancel.$2, {'id': 'r1'});
      expect(cancelled.outcome!.undo, isA<DeviceUndo>());
      final listed = await act(env, 'list_reminders', {});
      expect(listed.result, contains('Water the plants'));
    });
  });

  group('naming what is there', () {
    FakeEnv withReminders(List<Map<String, Object?>> items) => FakeEnv()
      ..replies = {
        'reminder.list': _items(items),
        'reminder.cancel': DeviceReply(
          true,
          'ok',
          data: {'removed': items.last},
        ),
      };
    final rent = {'id': 'r1', 'at': _ms(3, 20, 9), 'text': 'Pay rent'};
    final deposit = {
      'id': 'r2',
      'at': _ms(3, 21, 9),
      'text': 'Pay rent deposit',
    };

    test('words that name nothing are answered with what there is', () async {
      final run = await ToolRunner(
        registry(),
        withReminders([rent]),
      ).propose('cancel_reminder', {'which': 'dentist'});
      expect(run.state, RunState.rejected);
      expect(run.modelResult, contains('"Pay rent"'));
    });

    test('words that name several ask the user, and the pick runs', () async {
      final env = withReminders([rent, deposit]);
      final runner = ToolRunner(registry(), env);
      final run = await runner.propose('cancel_reminder', {'which': 'pay'});
      expect(run.choices.map((c) => c.label), ['Pay rent', 'Pay rent deposit']);
      final picked = await runner.edit(run, run.choices.last.args);
      expect((picked.run!.arguments! as Map)['id'], 'r2');
    });

    test('the exact text wins over one that holds it', () async {
      final run = await ToolRunner(
        registry(),
        withReminders([rent, deposit]),
      ).propose('cancel_reminder', {'which': 'pay rent'});
      expect(run.choices, isEmpty);
      expect((run.arguments! as Map)['id'], 'r1');
    });

    test('a loose match is confirmed by the user, even in Auto', () async {
      final water = {'id': 'r3', 'at': _ms(3, 20, 9), 'text': 'Water plants'};
      final env = withReminders([rent, water]);
      final runner = ToolRunner(registry(mode: (_, _) => ActionMode.auto), env);
      final run = await runner.propose('cancel_reminder', {
        'which': 'the plants reminder',
      });
      expect(run.choices.single.label, 'Water plants');
      expect(runner.runsOnItsOwn(run, const []), isFalse);
      final picked = await runner.edit(run, run.choices.single.args);
      expect((picked.run!.arguments! as Map)['id'], 'r3');
      expect(picked.run!.choices, isEmpty);
    });

    test(
      'a change that names several shows a card before it settles',
      () async {
        final runner = ToolRunner(registry(), withReminders([rent, deposit]));
        final run = await runner.propose('update_reminder', {
          'which': 'pay',
          'time': '19:00',
        });
        expect(run.summary, 'pay');
        final picked = await runner.edit(run, run.choices.first.args);
        expect(picked.run!.summary, contains('19:00'));
      },
    );

    test('an alarm goes by the name the clock app holds', () async {
      final env = FakeEnv()
        ..replies = {
          'ledger.list': _items([
            {'id': 'a1', 'time': '07:00', 'label': 'gym'},
          ]),
        };
      await act(env, 'cancel_alarm', {'which': 'Gym alarm'});
      final extras = env.intents.single['extras']! as Map;
      expect(extras['android.intent.extra.alarm.MESSAGE'], 'gym');
    });

    test('the id is never shown to the model', () {
      for (final t in registry().tools) {
        final asked = (t.declaration()['parameters']! as Map)['properties'];
        expect((asked! as Map).keys, isNot(contains('id')), reason: t.name);
      }
    });
  });

  group('people', () {
    test('call settles a name with one number in code', () async {
      final env = FakeEnv()
        ..replies = {
          'contacts.find': _found([
            _person('Mom', ['+1 555 0100']),
          ]),
        };
      final run = await act(env, 'phone_call', {'to': 'mom'});
      expect(env.intents.single['uri'], 'tel:%2B1%20555%200100');
      // Tapped, with call permission: the call starts.
      expect(env.intents.single['action'], 'android.intent.action.CALL');
      expect(run.outcome!.headline, 'Calling Mom');
    });

    test('several matches wait for the user to pick on the card', () async {
      final env = FakeEnv()
        ..replies = {
          'contacts.find': _found([
            _person('Sam Lee', ['+1 555 0142']),
            _person('Sam Patel', ['+1 555 0199']),
          ]),
        };
      final runner = ToolRunner(registry(mode: (_, _) => ActionMode.auto), env);
      final run = await runner.propose('draft_text', {
        'to': 'Sam',
        'message': 'Late',
      });
      expect(run.state, RunState.pending);
      expect(run.choices.map((c) => c.label), ['Sam Lee', 'Sam Patel']);
      expect(run.modelResult, contains('choosing'));
      expect(runner.runsOnItsOwn(run, const []), isFalse);
      // The pick settles it; it then runs like any proposal.
      final picked = await runner.edit(run, run.choices[1].args);
      expect(picked.run!.choices, isEmpty);
      final done = await runner.execute(
        picked.run!,
        tapped: false,
        update: (_) {},
      );
      expect(env.intents.single['uri'], 'smsto:%2B1%20555%200199');
      expect(done.outcome!.kind, OutcomeKind.awaitingUser);
    });

    test('an unknown name goes back to the model', () async {
      final env = FakeEnv()..replies = {'contacts.find': _found([])};
      final run = await ToolRunner(r, env).propose('phone_call', {'to': 'Zed'});
      expect(run.state, RunState.rejected);
      expect(run.modelResult, contains('No contact matches'));
    });

    test('a number needs no contacts access', () async {
      final env = FakeEnv()..grant = false;
      await act(env, 'phone_call', {'to': '+1 555 0100'});
      expect(env.asked, isNot(contains(_contacts)));
    });

    test('draft_email resolves each name to its address', () async {
      final env = FakeEnv()
        ..replies = {
          'contacts.find': _found([
            _person('Alex Kim', [], ['alex.kim@example.com']),
          ]),
        };
      await act(env, 'draft_email', {
        'to': ['Alex', 'jo@example.com'],
        'subject': 'Plan',
        'body': 'Hi',
      });
      expect(
        env.intents.single['uri'],
        'mailto:alex.kim%40example.com,jo%40example.com',
      );
    });

    test('find_contact reads numbers and emails', () async {
      final env = FakeEnv()
        ..replies = {
          'contacts.find': _found([
            _person('Alex Kim', ['+1 555 0177'], ['alex.kim@example.com']),
          ]),
        };
      final run = await act(env, 'find_contact', {'name': 'Alex'});
      expect(run.result, contains('alex.kim@example.com'));
      expect(run.outcome!.kind, OutcomeKind.read);
    });

    test('add_contact opens a filled-in new contact', () async {
      final env = FakeEnv();
      final run = await act(env, 'add_contact', {
        'name': 'John',
        'phone': '555 0123',
      });
      expect(env.intents.single['action'], 'android.intent.action.INSERT');
      expect(extras(env)['phone'], '555 0123');
      expect(run.outcome!.kind, OutcomeKind.awaitingUser);
    });
  });

  group('media', () {
    test('media_control seeks to a position', () async {
      final env = FakeEnv();
      await act(env, 'media_control', {'action': 'seek', 'position': 'PT1M5S'});
      expect(env.devices.single.$1, 'media.seek');
      expect(env.devices.single.$2, {'ms': 65000});
    });

    test('now_playing without access offers the setting', () async {
      final env = FakeEnv()
        ..replies = {
          'media.now': const DeviceReply(false, 'no', problem: 'listener'),
        };
      final run = await act(env, 'now_playing', {});
      expect(run.failure!.fix, isA<IntentFix>());
      env.replies = {
        'media.now': const DeviceReply(
          true,
          'ok',
          data: {
            'app': 'Music',
            'title': 'Song',
            'artist': 'Band',
            'playing': true,
            'positionMs': 72000,
            'durationMs': 302000,
          },
        ),
      };
      final playing = await act(env, 'now_playing', {});
      expect(playing.result, contains('1:12 of 5:02'));
    });
  });

  group('device', () {
    test('set_volume sets the stream asked and undoes it', () async {
      final env = FakeEnv()
        ..replies = {
          'volume.set': const DeviceReply(true, 'ok', data: {'previous': 3}),
        };
      final run = await act(env, 'set_volume', {
        'percent': 20,
        'stream': 'alarm',
      });
      expect(env.devices.single.$2, {'stream': 'alarm', 'percent': 20});
      expect((run.outcome!.undo! as DeviceUndo).args, {
        'stream': 'alarm',
        'index': 3,
      });
    });

    test('set_ringer to silent may need Do Not Disturb access', () async {
      final env = FakeEnv()
        ..replies = {
          'ringer.set': const DeviceReply(false, 'no', problem: 'dnd_access'),
        };
      final run = await act(env, 'set_ringer', {'mode': 'silent'});
      expect(run.failure!.fix, isA<IntentFix>());
    });

    test('set_brightness needs the system-settings access', () async {
      final env = FakeEnv()
        ..replies = {
          'brightness.set': const DeviceReply(
            false,
            'no',
            problem: 'write_settings',
          ),
        };
      final run = await act(env, 'set_brightness', {'percent': 40});
      expect(
        (run.failure!.fix! as IntentFix).intent['action'],
        'android.settings.action.MANAGE_WRITE_SETTINGS',
      );
    });

    test('device_status reads battery and storage', () async {
      final env = FakeEnv()
        ..replies = {
          'device.status': const DeviceReply(
            true,
            'ok',
            data: {
              'battery': 80,
              'charging': false,
              'saver': false,
              'freeGb': 12.5,
              'totalGb': 128,
            },
          ),
        };
      final run = await act(env, 'device_status', {});
      expect(run.outcome!.detail, '12.5 of 128 GB free');
    });

    test('open_settings opens the screen the user switches', () async {
      final env = FakeEnv();
      final run = await act(env, 'open_settings', {'panel': 'nfc'});
      expect(env.intents.single['action'], 'android.settings.panel.action.NFC');
      expect(run.outcome!.kind, OutcomeKind.awaitingUser);
    });
  });

  group('places, camera and apps', () {
    test('navigate starts directions, or shows the place', () async {
      final env = FakeEnv();
      await act(env, 'navigate', {'destination': 'Airport', 'mode': 'walk'});
      expect(env.intents.single['uri'], 'google.navigation:q=Airport&mode=w');
      final plain = FakeEnv()..launch = const NoHandler();
      await act(plain, 'navigate', {'destination': 'Airport', 'mode': 'walk'});
      expect(plain.intents.last['uri'], 'geo:0,0?q=Airport');
    });

    test('find_place searches the map', () async {
      final env = FakeEnv();
      await act(env, 'find_place', {'query': 'coffee near me'});
      expect(env.intents.single['uri'], 'geo:0,0?q=coffee%20near%20me');
    });

    test('open_camera for a video', () async {
      final env = FakeEnv();
      await act(env, 'open_camera', {'mode': 'video'});
      expect(env.intents.single['action'], 'android.media.action.VIDEO_CAMERA');
    });

    test('app_info opens an installed app’s page', () async {
      final env = FakeEnv();
      final run = await act(env, 'app_info', {'app': 'maps'});
      expect(env.devices.single.$1, 'app.info');
      expect(env.devices.single.$2, {'label': 'Maps'});
      expect(run.outcome!.kind, OutcomeKind.awaitingUser);
    });
  });

  test('every built-in tool has a short, distinct name and description', () {
    final names = {for (final t in r.tools) t.name};
    expect(names, hasLength(r.tools.length));
    for (final t in r.tools) {
      expect(signature(t.name, t.inputSchema), startsWith('${t.name}('));
      expect(t.description, isNotEmpty);
    }
  });
}
