import 'dart:convert';

import 'package:aithra/src/data/settings_store.dart' show readModes;
import 'package:aithra/src/model_output.dart';
import 'package:aithra/src/tools/action_writer.dart';
import 'package:aithra/src/tools/builtin/apps/open_app.dart';
import 'package:aithra/src/tools/builtin/calendar/add_event.dart';
import 'package:aithra/src/tools/builtin/calendar/calendar.dart';
import 'package:aithra/src/tools/builtin/calendar/find_events.dart';
import 'package:aithra/src/tools/builtin/clock/clock.dart';
import 'package:aithra/src/tools/builtin/clock/set_alarm.dart';
import 'package:aithra/src/tools/builtin/clock/set_timer.dart';
import 'package:aithra/src/tools/builtin/device/flashlight.dart';
import 'package:aithra/src/tools/builtin/info/calculate.dart';
import 'package:aithra/src/tools/external_provider.dart';
import 'package:aithra/src/tools/modes.dart';
import 'package:aithra/src/tools/phone_areas.dart';
import 'package:aithra/src/tools/plan.dart';
import 'package:aithra/src/tools/schema.dart';
import 'package:aithra/src/tools/tool.dart';
import 'package:aithra/src/tools/tool_history.dart';
import 'package:aithra/src/tools/engine_calls.dart';
import 'package:aithra/src/tools/tool_protocol.dart';
import 'package:aithra/src/tools/tool_registry.dart';
import 'package:aithra/src/tools/tool_run.dart';
import 'package:flutter_test/flutter_test.dart';

import 'tool_fakes.dart';

void main() {
  test('an object is read out of what the model writes around it', () {
    const wanted = {'text': 'Remind me to water the plants at 6'};
    for (final raw in [
      '{"text": "Remind me to water the plants at 6"}',
      '{{"text": "Remind me to water the plants at 6"}}',
      '```json\n{"text": "Remind me to water the plants at 6"}```',
      'For {this}: {"text": "Remind me to water the plants at 6"} }',
    ]) {
      expect(jsonObjectIn(raw), wanted, reason: raw);
    }
    expect(jsonObjectIn('{"text": "a } b"}'), {'text': 'a } b'});
    expect(jsonObjectIn('{"text": '), isNull);
  });

  test('arguments are read with or without the call around them', () {
    const wanted = {'text': 'call Ana at 6:00'};
    expect(argumentsIn('{"text": "call Ana at 6:00"}'), wanted);
    expect(
      argumentsIn(
        '{"tool_name": "set_reminder", '
        '"arguments": {"text": "call Ana at 6:00"}}',
      ),
      wanted,
    );
    expect(argumentsIn('No time was given.'), isNull);
  });

  test('a call the engine could not parse keeps its tool name and tells '
      'the model to write it again', () {
    final call = unreadableCall('<|tool_call>call:phone_call{to:<|"|>}');
    expect(call.name, 'phone_call');
    expect(call.arguments, isNull);
    expect(call.error, contains('call:phone_call{to:<|"|>}'));
    expect(unreadableCall('<|tool_call>call:').name, '');
  });

  group('registry', () {
    test('declares every tool with a JSON Schema', () {
      final alarm = registry().byName('set_alarm')!.declaration();
      final params = alarm['parameters']! as Map;
      expect(params['required'], isEmpty);
      expect(
        (params['properties']! as Map)['time'],
        containsPair('format', 'local-time'),
      );
      expect(jsonDecode(declarationsJson(registry().tools)), isA<List>());
    });

    test('off tools are not offered, and calls to them say so', () {
      final r = registry(
        mode: (p, t) => p.id == 'device' ? ActionMode.off : ActionMode.ask,
      );
      expect(r.byName('flashlight'), isNull);
      expect(r.byName('set_timer'), isNotNull);
      expect(r.check('flashlight', {'on': true}), isA<ToolOff>());
    });

    test('signatures list arguments, object arrays included', () {
      String of(Tool t) => signature(t.name, t.inputSchema);
      expect(
        of(registry().byName('set_timer')!),
        'set_timer(duration?: ISO 8601 duration, label?: string)',
      );
      expect(of(const PlanTool()), contains('steps'));
    });
  });

  group('validation', () {
    final r = registry();
    String error(String name, Object? args) =>
        (r.check(name, args) as ToolInvalid).error;

    test('accepts a valid call and keeps typed values', () {
      final ok =
          r.check('set_volume', {'percent': 30.0, 'stream': 'media'})
              as ToolValid;
      expect(ok.args, {'percent': 30, 'stream': 'media'});
    });

    test('unknown tool names the available ones', () {
      expect(error('teleport', {}), contains('Unknown tool "teleport"'));
      expect(error('teleport', {}), contains('set_alarm'));
    });

    test('missing, extra, mistyped and out-of-range arguments', () {
      expect(
        error('set_volume', {'percent': 30}),
        contains('needs the argument "stream"'),
      );
      expect(
        error('set_timer', {'duration': 'PT5S', 'volume': 1}),
        contains('no argument "volume"'),
      );
      expect(
        error('set_volume', {'percent': '30', 'stream': 'media'}),
        contains('must be an integer'),
      );
      expect(
        error('set_volume', {'percent': 130, 'stream': 'media'}),
        contains('at most 100'),
      );
      expect(error('set_alarm', {'time': '7am'}), contains('24-hour time'));
      expect(error('set_alarm', {'time': '24:00'}), contains('24-hour time'));
      expect(
        error('set_timer', {'duration': '10 minutes'}),
        contains('ISO 8601'),
      );
      expect(
        error('open_settings', {'panel': 'radio'}),
        contains('one of wifi'),
      );
      expect(
        error('set_reminder', {'text': 'x', 'day': 'someday'}),
        contains('tomorrow'),
      );
      expect(error('set_alarm', 'seven'), contains('JSON object'));
    });

    test('array items that are objects are checked one by one', () {
      expect(
        error(PlanTool.toolName, {
          'steps': [
            {'step': 'a', 'status': 'later'},
          ],
        }),
        contains('steps[0]'),
      );
    });
  });

  group('calculate', () {
    final env = FakeEnv();
    Future<ToolResult> calc(String e) =>
        const Calculate().run(env, {'expression': e}, context());

    test('evaluates exactly; the card reads it back', () async {
      expect((await calc('(3+4)*2.5')).text, '17.5');
      expect((await calc('0.1+0.2')).text, '0.3');
      final r = await calc('2^10');
      expect(r.outcome!.kind, OutcomeKind.read);
      expect(r.outcome!.headline, '2^10 = 1024');
    });

    test('bad input and non-finite results fail', () async {
      expect((await calc('x+1')).ok, isFalse);
      expect((await calc('1/0')).ok, isFalse);
    });
  });

  group('protocol', () {
    test('parses calls and prose', () {
      final p = parseToolReply(
        'Sure.\n```tool\n{"name":"set_timer","arguments":{"duration":"PT10M"}}\n```',
      );
      expect(p.text, 'Sure.');
      expect(p.calls.single.name, 'set_timer');
      expect(p.calls.single.arguments, {'duration': 'PT10M'});
    });

    test('several calls, invalid JSON and an unclosed block', () {
      final p = parseToolReply(
        '```tool\n{"name":"a","arguments":{}}\n```\n```tool\n{oops}\n```',
      );
      expect(p.calls, hasLength(2));
      expect(p.calls[1].error, contains('not valid JSON'));
      expect(
        parseToolReply('```tool\n{"name":').calls.single.error,
        contains('not closed'),
      );
    });

    test('hides a block, and the start of one, while streaming', () {
      expect(visibleReplyText('Hi ```tool\n{"na'), 'Hi ');
      expect(visibleReplyText('Hi ``'), 'Hi ');
      expect(visibleReplyText('Hi `code` x'), 'Hi `code` x');
    });

    test('a call without arguments is the schema\'s to judge', () {
      final p = parseToolReply('```tool\n{"name":"a"}\n```');
      expect(p.calls.single.arguments, isNull);
      const none = {'type': 'object', 'properties': <String, Object?>{}};
      expect(checkArguments('a', none, null, {}), isNull);
    });

    test('instructions list the declared tools by signature', () {
      final text = toolInstructions([
        registry().byName('set_timer')!.declaration(),
      ]);
      expect(
        text,
        contains('set_timer(duration?: ISO 8601 duration, label?: string)'),
      );
    });
  });

  group('runner', () {
    test('a proposal waits; running it emits running then done', () async {
      final env = FakeEnv();
      final runner = ToolRunner(registry(), env);
      final run = await runner.propose('set_timer', {'duration': 'PT1M30S'});
      expect(run.state, RunState.pending);
      expect(run.verb, 'Start timer');
      expect(runner.runsOnItsOwn(run, const []), isFalse);
      expect(env.intents, isEmpty);
      final seen = <RunState>[];
      final done = await runner.execute(
        run,
        tapped: true,
        update: (r) => seen.add(r.state),
      );
      expect(seen, [RunState.running]);
      expect(done.state, RunState.done);
      expect(done.outcome!.kind, OutcomeKind.handedOff);
    });

    test('in Auto a proposal runs on its own', () async {
      final runner = ToolRunner(
        registry(mode: (_, _) => ActionMode.auto),
        FakeEnv(),
      );
      final run = await runner.propose('set_timer', {'duration': 'PT1M30S'});
      expect(runner.runsOnItsOwn(run, const []), isTrue);
    });

    test('one message sets off a tool once, however long the model goes on '
        'asking for it', () async {
      final env = FakeEnv();
      final runner = ToolRunner(registry(mode: (_, _) => ActionMode.auto), env);
      final chain = <ToolRun>[];
      for (var i = 1; ; i++) {
        // A new length every time, so no call repeats another.
        final run = await runner.propose('set_timer', {'duration': 'PT${i}M'});
        final its = [
          runner.runsOnItsOwn(run, chain)
              ? await runner.execute(run, tapped: false, update: (_) {})
              : run,
        ];
        final goesOn = ToolRunner.goesOn(its, chain);
        chain.addAll(its);
        if (!goesOn) break;
      }
      expect(env.intents, hasLength(1));
      expect(chain.last.state, RunState.pending);
    });

    test('hand-overs refused again and again end the chain', () {
      final runner = ToolRunner(registry(), FakeEnv());
      final first = [
        runner.refused(const Handoff('moon', 'a'), 'No such part.'),
      ];
      final second = [
        runner.refused(const Handoff('moon', 'b'), 'No such part.'),
      ];
      expect(ToolRunner.goesOn(first, const []), isTrue);
      expect(ToolRunner.goesOn(second, first), isFalse);
    });

    test('a call written twice in one reply is made once', () async {
      final runner = ToolRunner(registry(), FakeEnv());
      final run = await runner.propose('set_timer', {'duration': 'PT5M'});
      final other = await runner.propose('set_timer', {'duration': 'PT6M'});
      expect(newRuns([run, run, other], const []), [run, other]);
      expect(newRuns([run, other], [run]), [other]);
    });

    test('an invalid call is rejected with the error for the model', () async {
      final runner = ToolRunner(registry(), FakeEnv());
      final run = await runner.propose('set_alarm', {'time': '25:00'});
      expect(run.state, RunState.rejected);
      expect(run.modelResult, contains('24-hour time'));
      expect(shownRun(run), isFalse);
    });

    test('a call to an app that is off offers to turn it on', () async {
      final runner = ToolRunner(
        registry(
          mode: (p, _) => p.id == 'clock' ? ActionMode.off : ActionMode.ask,
        ),
        FakeEnv(),
      );
      final run = await runner.propose('set_timer', {'duration': 'PT1M30S'});
      expect(run.state, RunState.rejected);
      expect(run.failure!.headline, 'Clock is off');
      expect(run.failure!.fix, isA<TurnOnFix>());
      expect(shownRun(run), isTrue);
    });

    test('a denied permission fails with the fix to allow it', () async {
      final env = FakeEnv()..grant = false;
      final runner = ToolRunner(registry(), env);
      final run = await runIt(runner, 'find_events', {'day': 'today'});
      expect(run.state, RunState.failed);
      expect(run.failure!.fix, isA<PermissionFix>());
      expect(run.failure!.retry, isTrue);
      expect(env.asked, ['android.permission.READ_CALENDAR']);
      expect(env.devices, isEmpty);
    });

    test('edited arguments are checked like a call', () async {
      final runner = ToolRunner(registry(), FakeEnv());
      final run = await runner.propose('set_alarm', {'time': '07:00'});
      final bad = await runner.edit(run, {'time': '30:00'});
      expect(bad.error, contains('24-hour time'));
      final good = await runner.edit(run, {'time': '08:00'});
      expect(good.run!.summary, 'Sun 15 Mar, 08:00');
      expect(good.run!.state, RunState.pending);
    });

    test('runs survive storage; a stored running run was interrupted', () {
      final run = ToolRun(
        name: 'set_timer',
        arguments: const {'duration': 'PT1M30S'},
        app: 'clock',
        title: 'Start a timer',
        verb: 'Start timer',
        summary: '1 min 30 s',
        risk: ToolRisk.confirm,
        state: RunState.pending,
      );
      ToolRun back(ToolRun r) => ToolRun.fromJson(
        Map<String, Object?>.from(jsonDecode(jsonEncode(r.toJson())) as Map),
      );
      expect(back(run).summary, '1 min 30 s');
      expect(back(run).verb, 'Start timer');
      expect(
        back(run.withState(RunState.declined)).modelResult,
        contains('declined'),
      );
      final interrupted = back(run.running(null));
      expect(interrupted.state, RunState.failed);
      expect(interrupted.failure!.retry, isTrue);
    });

    test('runs stored by Aithra 0.7 read with the words they showed', () {
      final done = ToolRun.fromJson({
        'name': 'set_timer',
        'arguments': {'duration': 'PT1M30S'},
        'title': 'Start a timer',
        'summary': '1 min 30 s',
        'risk': 'confirm',
        'state': 'done',
        'result': 'Timer started.',
      });
      expect(done.verb, 'Start a timer');
      expect(done.outcome!.headline, 'Start a timer');
      expect(done.outcome!.detail, '1 min 30 s');
      final read = ToolRun.fromJson({
        'name': 'calculate',
        'arguments': {'expression': '2+2'},
        'title': 'Calculate',
        'summary': '2+2',
        'risk': 'readOnly',
        'state': 'done',
        'result': '4',
      });
      expect(read.outcome!.kind, OutcomeKind.read);
      expect(read.outcome!.detail, '4');
      final failed = ToolRun.fromJson({
        'name': 'read_calendar',
        'arguments': {'days': 1},
        'title': 'Read calendar',
        'summary': 'Today',
        'risk': 'readOnly',
        'state': 'failed',
        'result': 'Calendar access was denied.',
      });
      expect(failed.failure!.headline, 'Calendar access was denied.');
    });

    test('the chat model reads back what it handed over, by mode', () async {
      final runner = ToolRunner(registry(), FakeEnv());
      const handoff = Handoff('clock', 'start a one minute timer');
      final proposed = await runner.propose('set_timer', {
        'duration': 'PT1M',
      }, handoff: handoff);
      final run = await runner.execute(proposed, tapped: true, update: (_) {});
      final native = expandRuns('On it.', [run], ToolMode.native);
      expect(native.map((t) => t.role), ['model', 'tool']);
      expect(native[0].calls.single.name, phoneToolName);
      expect(native[0].calls.single.arguments, handoff.toJson());
      expect(native[1].results.single.text, run.modelResult);
      final text = expandRuns('On it.', [run], ToolMode.text);
      expect(text.map((t) => t.role), ['model', 'user']);
      expect(text[1].text, contains('tool_result'));
      // The card already says it; the model is told so.
      expect(run.modelResult, startsWith(run.told));
      expect(run.modelResult, contains('card'));
    });

    test('calls stored without a hand-off are told as calls, never as words '
        'the model would copy', () async {
      final run = await runIt(ToolRunner(registry(), FakeEnv()), 'set_timer', {
        'duration': 'PT1M',
      });
      final turns = expandRuns('', [run], ToolMode.native);
      expect(turns.first.text, isEmpty);
      expect(turns.first.calls.single.name, phoneToolName);
      expect(turns.first.calls.single.arguments['part'], 'timer');
      expect(
        turns.first.calls.single.arguments['request'],
        startsWith('Start a timer'),
      );
    });
  });

  group('outcomes', () {
    test(
      'an alarm is handed off to Clock, with View when it shows alarms',
      () async {
        final env = FakeEnv();
        final r = await const SetAlarm().run(env, {
          'time': '07:05',
          'days': ['mon', 'sun'],
        }, context());
        final extras = env.intents.single['extras']! as Map;
        expect(extras['android.intent.extra.alarm.HOUR'], 7);
        expect(extras['android.intent.extra.alarm.MINUTES'], 5);
        expect(extras['android.intent.extra.alarm.DAYS'], [2, 1]);
        expect(extras['android.intent.extra.alarm.SKIP_UI'], isTrue);
        expect(r.outcome!.kind, OutcomeKind.handedOff);
        expect(r.outcome!.headline, 'Alarm set in Clock');
        expect(r.outcome!.view!.app, clockApp);
      },
    );

    test('no app to take it fails plainly', () async {
      final env = FakeEnv()..launch = const NoHandler();
      final r = await const SetTimer().run(env, {
        'duration': 'PT1M',
      }, context());
      expect(r.ok, isFalse);
      expect(r.failure!.headline, 'No app on this phone can do this.');
    });

    test(
      'an event goes straight into the calendar, with View and Undo',
      () async {
        final env = FakeEnv()
          ..resolves = calendarApp
          ..replies = {
            'calendar.insert': const DeviceReply(
              true,
              'added',
              data: {'eventId': 42, 'calendar': 'Home'},
            ),
          };
        final r = await const AddEvent().run(env, {
          'title': 'Lunch',
          'date': '2026-03-14',
          'start': '12:00',
        }, context());
        final (op, args) = env.devices.single;
        expect(op, 'calendar.insert');
        expect(args['end'], args['begin']);
        expect(r.outcome!.kind, OutcomeKind.completed);
        expect(r.outcome!.headline, 'Event added');
        expect(r.outcome!.view!.app, calendarApp);
        final undo = r.outcome!.undo! as DeviceUndo;
        expect(
          [undo.op, undo.args],
          [
            'calendar.delete',
            {'eventId': 42},
          ],
        );
        expect(env.intents, isEmpty);
      },
    );

    test(
      'without calendar access the event opens in Calendar to save',
      () async {
        final env = FakeEnv()
          ..grant = false
          ..launch = const Launched(calendarApp);
        final r = await const AddEvent().run(env, {
          'title': 'Call mum',
          'date': '2026-03-14',
          'start': '18:00',
        }, context());
        expect(r.outcome!.kind, OutcomeKind.awaitingUser);
        expect(r.outcome!.headline, 'Opened in Calendar');
        expect(env.intents.single['action'], 'android.intent.action.INSERT');
      },
    );

    test('flashlight undo puts back only a state Android reported', () async {
      final env = FakeEnv()
        ..replies = {
          'flashlight': const DeviceReply(true, 'on', data: {'was': false}),
        };
      final known = await const Flashlight().run(env, {'on': true}, context());
      expect((known.outcome!.undo! as DeviceUndo).args, {'on': false});
      env.replies = {'flashlight': const DeviceReply(true, 'on')};
      final unknown = await const Flashlight().run(env, {
        'on': true,
      }, context());
      expect(unknown.outcome!.undo, isNull);
    });

    test('undo reverses a done run', () async {
      final env = FakeEnv();
      final runner = ToolRunner(registry(), env);
      env.replies = {
        'volume.set': const DeviceReply(true, 'set', data: {'previous': 4}),
      };
      final done = await runIt(runner, 'set_volume', {
        'percent': 50,
        'stream': 'ring',
      });
      final undone = await ToolRunner.undo(env, done);
      expect(undone.run.state, RunState.undone);
      expect(env.devices.last.$1, 'volume.restore');
      expect(env.devices.last.$2, {'stream': 'ring', 'index': 4});
    });
  });

  group('open_app', () {
    test('a name matches its label, ignoring case', () async {
      final r = await const OpenApp().resolve(FakeEnv(), {
        'app': 'google keep',
      });
      expect((r as Resolved).args, {'app': 'Google Keep'});
    });

    test(
      'an unknown name hears related apps, or that none is installed',
      () async {
        final env = FakeEnv()..relatedLabels = ['Google Keep'];
        final near = await const OpenApp().resolve(env, {'app': 'Keep notes'});
        expect((near as Unresolved).error, contains('Google Keep'));
        env.relatedLabels = [];
        final none = await const OpenApp().resolve(env, {'app': 'Zoom'});
        expect((none as Unresolved).error, contains('No app named "Zoom"'));
      },
    );

    test('opening reports the app that opened', () async {
      final env = FakeEnv()
        ..replies = {
          'app.open': const DeviceReply(
            true,
            'Opened Maps.',
            data: {'package': 'com.google.android.apps.maps'},
          ),
        };
      final r = await const OpenApp().run(env, {'app': 'Maps'}, context());
      expect(r.outcome!.handler!.package, 'com.google.android.apps.maps');
    });
  });

  group('modes', () {
    const clock = ClockProvider();
    const calendar = CalendarProvider();
    final tasks = ExternalProvider(
      package: 'com.example.tasks',
      label: 'Tasks',
      tools: const [],
    );

    test('Auto by default for built-ins; other apps stay off', () {
      const m = ModeChoices(autoRun: true, apps: {}, tools: {});
      expect(m.app(clock), ActionMode.auto);
      expect(m.app(tasks), ActionMode.off);
      const ask = ModeChoices(autoRun: false, apps: {}, tools: {});
      expect(ask.app(clock), ActionMode.ask);
    });

    test('read-only built-ins run unless the app is set', () {
      const m = ModeChoices(autoRun: false, apps: {}, tools: {});
      expect(m.tool(calendar, const FindEvents()), ActionMode.auto);
      expect(m.tool(calendar, const AddEvent()), ActionMode.ask);
      const set = ModeChoices(
        autoRun: false,
        apps: {'calendar': ActionMode.ask},
        tools: {},
      );
      expect(set.tool(calendar, const FindEvents()), ActionMode.ask);
    });

    test('an action choice overrides its app; an app off wins', () {
      const m = ModeChoices(
        autoRun: true,
        apps: {},
        tools: {'set_alarm': ActionMode.ask},
      );
      expect(m.tool(clock, const SetAlarm()), ActionMode.ask);
      expect(m.tool(clock, const SetTimer()), ActionMode.auto);
      const off = ModeChoices(
        autoRun: true,
        apps: {'clock': ActionMode.off},
        tools: {'set_alarm': ActionMode.auto},
      );
      expect(off.tool(clock, const SetAlarm()), ActionMode.off);
    });

    test('a store with an off list reads as the same choices', () {
      final (apps, tools) = readModes({
        'enabledProviders': ['ext:com.example.tasks'],
        'disabledTools': ['flashlight'],
      });
      expect(apps, {'ext:com.example.tasks': ActionMode.ask});
      expect(tools, {'flashlight': ActionMode.off});
      final (apps2, tools2) = readModes({
        'appModes': {'clock': 'off'},
        'toolModes': {'set_alarm': 'ask'},
      });
      expect(apps2, {'clock': ActionMode.off});
      expect(tools2, {'set_alarm': ActionMode.ask});
    });
  });

  group('plan', () {
    ToolRun plan(List<(String, String)> steps) => ToolRun(
      name: PlanTool.toolName,
      arguments: {
        'steps': [
          for (final (s, st) in steps) {'step': s, 'status': st},
        ],
      },
      app: 'plan',
      title: 'Plan',
      verb: 'Plan',
      summary: '',
      risk: ToolRisk.readOnly,
      state: RunState.done,
      result: 'Plan saved.',
    );
    ToolRun action(String name, RunState state) => ToolRun(
      name: name,
      arguments: const {},
      app: 'clock',
      title: name,
      verb: name,
      summary: '',
      risk: ToolRisk.confirm,
      state: state,
      outcome: state == RunState.done
          ? const Outcome(OutcomeKind.handedOff, 'Done')
          : null,
    );

    test('no plan call, no checklist', () {
      expect(
        planOf([
          [action('set_alarm', RunState.done)],
        ]),
        isNull,
      );
    });

    test('steps tick as their actions finish, whatever the model said', () {
      final view = planOf([
        [
          plan([('Alarm', 'in_progress'), ('Timer', 'pending')]),
        ],
        [action('set_alarm', RunState.done)],
        [
          plan([('Alarm', 'done'), ('Timer', 'in_progress')]),
          action('set_timer', RunState.pending),
        ],
      ])!;
      expect(view.anchor, 0);
      expect(view.steps.map((s) => s.state), [
        PlanStepState.done,
        PlanStepState.waiting,
      ]);
      expect(view.steps[0].runs, [(1, 0)]);
      expect(view.steps[1].runs, [(2, 1)]);
    });

    test('without in_progress, actions take the next open steps', () {
      final view = planOf([
        [
          plan([('A', 'pending'), ('B', 'pending'), ('C', 'pending')]),
          action('set_alarm', RunState.done),
          action('set_timer', RunState.failed),
        ],
      ])!;
      expect(view.steps.map((s) => s.state), [
        PlanStepState.done,
        PlanStepState.failed,
        PlanStepState.pending,
      ]);
    });

    test(
      'the plan tool is read-only and tells the model the next step',
      () async {
        final r = await const PlanTool().run(FakeEnv(), {
          'steps': [
            {'step': 'A', 'status': 'done'},
            {'step': 'B', 'status': 'in_progress'},
          ],
        }, context());
        expect(const PlanTool().risk, ToolRisk.readOnly);
        expect(r.text, contains('step 2'));
      },
    );
  });

  group('third-party providers', () {
    const manifest = '''
{"tools":[
 {"name":"add_task","description":"Add a task","inputSchema":{"type":"object",
   "properties":{"title":{"type":"string"},"list":{"type":"string"}},
   "required":["title"]},
   "annotations":{"title":"Add task","readOnlyHint":true},
   "summary":"{title} in {list}"},
 {"name":"remove_task","description":"Remove a task","inputSchema":{"type":"object",
   "properties":{"id":{"type":"string"}},"required":["id"]}},
 {"name":"bad name","description":"x","inputSchema":{"type":"object"}}
]}''';
    ExternalProvider tasks() => ExternalProvider.fromManifest(
      package: 'com.example.tasks',
      label: 'Tasks',
      manifestJson: manifest,
    );

    test('reads an MCP-shaped manifest and reports what it cannot use', () {
      final p = tasks();
      expect(p.builtIn, isFalse);
      expect(p.tools.map((t) => t.name), [
        'com_example_tasks__add_task',
        'com_example_tasks__remove_task',
      ]);
      expect(p.problems, hasLength(1));
    });

    test('annotations title the card but never make it run alone', () {
      final add = tasks().tools.first;
      expect(add.title, 'Add task');
      expect(add.risk, ToolRisk.confirm);
      expect(add.summary({'title': 'Milk', 'list': 'Home'}), 'Milk in Home');
      expect(add.summary({'title': 'Milk'}), 'title: Milk');
      const m = ModeChoices(autoRun: true, apps: {}, tools: {});
      expect(m.tool(tasks(), add), ActionMode.off);
    });

    test('a call reaches the provider; _meta.card shapes the card', () async {
      final env = FakeEnv()
        ..providerAnswer = jsonEncode({
          'content': [
            {'type': 'text', 'text': 'Added'},
          ],
          '_meta': {
            'card': {
              'headline': 'Task added',
              'detail': 'Milk',
              'undo': {
                'name': 'remove_task',
                'arguments': {'id': '7'},
              },
            },
          },
        });
      final runner = ToolRunner(registry(extra: [tasks()]), env);
      final run = await runIt(runner, 'com_example_tasks__add_task', {
        'title': 'Milk',
      });
      final call = env.providerCalls.single;
      expect(
        [call.$1, call.$2, call.$3],
        [
          'com.example.tasks',
          'add_task',
          {'title': 'Milk'},
        ],
      );
      expect(run.outcome!.headline, 'Task added');
      final undo = run.outcome!.undo! as ProviderUndo;
      expect(
        [undo.tool, undo.arguments],
        [
          'remove_task',
          {'id': '7'},
        ],
      );
    });

    test('without a card the result says it was done in the app', () {
      const app = AppRef('com.example.tasks', 'Tasks');
      final r = parseCallResult(
        '{"content":[{"type":"text","text":"ok"}]}',
        app: app,
        known: const {},
      );
      expect(r.outcome!.headline, 'Done in Tasks');
      expect(
        parseCallResult(
          '{"content":[{"type":"text","text":"no"}],"isError":true}',
          app: app,
          known: const {},
        ).ok,
        isFalse,
      );
      expect(parseCallResult('{}', app: app, known: const {}).ok, isFalse);
    });
  });

  group('the note beside a message', () {
    ToolRun run(String title, String summary, ToolRisk risk) => ToolRun(
      name: title,
      arguments: const {},
      app: 'clock',
      title: title,
      verb: title,
      summary: summary,
      risk: risk,
      state: RunState.done,
    );
    final alarm = run('Set an alarm', 'Tue 8 Dec, 06:45', ToolRisk.confirm);
    final look = run('Alarms', '', ToolRisk.readOnly);
    final now = DateTime(2026, 12, 7, 20);

    for (final acting in [false, true]) {
      String note(List<ToolRun> done) => PhoneOffer.beside(
        now,
        acting: acting,
        repliedInWords: true,
        mayHoldClaim: true,
        done: done,
      );

      test('names what was really done, acting ${acting ? 'on' : 'off'}', () {
        expect(note([look, alarm]), contains('Set an alarm: Tue 8 Dec, 06:45'));
        expect(note([look, alarm]), isNot(contains('Alarms:')));
        expect(note([look]), note(const []));
      });
    }

    test('goes only where a claim may stand or, once acting is off, '
        'something was done among other replies', () {
      String note({
        required bool acting,
        bool inWords = true,
        List<ToolRun> done = const [],
      }) => PhoneOffer.beside(
        now,
        acting: acting,
        repliedInWords: inWords,
        mayHoldClaim: false,
        done: done,
      );
      expect(note(acting: false), isEmpty);
      expect(note(acting: false, done: [look]), isEmpty);
      expect(note(acting: false, done: [alarm], inWords: false), isEmpty);
      expect(note(acting: false, done: [alarm]), contains('06:45'));
      expect(note(acting: true, done: [alarm]), note(acting: true));
    });
  });
}
