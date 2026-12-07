import 'dart:convert';

import 'package:aithra/src/tools/builtin/calendar_tools.dart';
import 'package:aithra/src/tools/builtin/clock_tools.dart';
import 'package:aithra/src/tools/builtin/info_tools.dart';
import 'package:aithra/src/tools/builtin_providers.dart';
import 'package:aithra/src/tools/external_provider.dart';
import 'package:aithra/src/tools/tool.dart';
import 'package:aithra/src/tools/tool_history.dart';
import 'package:aithra/src/tools/schema.dart';
import 'package:aithra/src/tools/tool_protocol.dart';
import 'package:aithra/src/tools/tool_registry.dart';
import 'package:aithra/src/tools/tool_run.dart';
import 'package:flutter_test/flutter_test.dart';

class FakeEnv implements ToolEnv {
  final List<Map<String, Object?>> intents = [];
  final List<(String, Map<String, Object?>)> devices = [];
  final List<String> permissions = [];
  bool grant = true;
  final List<(String, String, Map<String, Object?>)> providerCalls = [];

  @override
  Future<ToolResult> startIntent(Map<String, Object?> intent) async {
    intents.add(intent);
    return const ToolResult.ok('opened');
  }

  @override
  Future<ToolResult> device(String op, Map<String, Object?> args) async {
    devices.add((op, args));
    return const ToolResult.ok('Europe/Berlin');
  }

  @override
  Future<ToolResult> callProvider(
    String package,
    String tool,
    Map<String, Object?> arguments,
  ) async {
    providerCalls.add((package, tool, arguments));
    return const ToolResult.ok('from provider');
  }

  @override
  Future<bool> permission(String permission) async {
    permissions.add(permission);
    return grant;
  }

  @override
  DateTime now() => DateTime(2026, 3, 14, 9, 30);
}

ToolRegistry registry() => ToolRegistry.of(
  builtInProviders(appLabels: ['Maps', 'Notes']),
  enabled: (_, _) => true,
);

void main() {
  group('registry', () {
    test('declares every tool with a JSON Schema', () {
      final decl = registry().declarations();
      final alarm = decl.firstWhere((d) => d['name'] == 'set_alarm');
      final params = alarm['parameters']! as Map;
      expect(params['required'], ['hour', 'minute']);
      expect(
        (params['properties']! as Map)['hour'],
        containsPair('maximum', 23),
      );
      expect(jsonDecode(registry().declarationsJson()), isA<List>());
    });

    test('open_app offers exactly the phone\'s apps and none without any', () {
      final app = registry().byName('open_app')!;
      expect(((app.inputSchema['properties']! as Map)['app']! as Map)['enum'], [
        'Maps',
        'Notes',
      ]);
      final none = ToolRegistry.of(
        builtInProviders(appLabels: []),
        enabled: (_, _) => true,
      );
      expect(none.byName('open_app'), isNull);
    });

    test('switched-off tools are not offered', () {
      final r = ToolRegistry.of(
        builtInProviders(appLabels: []),
        enabled: (_, t) => t.name != 'flashlight',
      );
      expect(r.byName('flashlight'), isNull);
      expect(r.byName('set_timer'), isNotNull);
    });

    test('signatures list arguments', () {
      final r = registry();
      expect(
        r.signature(r.byName('set_timer')!),
        'set_timer(seconds: integer, label?: string)',
      );
    });
  });

  group('validation', () {
    final r = registry();
    String error(String name, Object? args) =>
        (r.check(name, args) as ToolInvalid).error;

    test('accepts a valid call and keeps typed values', () {
      final ok = r.check('set_alarm', {'hour': 7.0, 'minute': 30}) as ToolValid;
      expect(ok.args, {'hour': 7, 'minute': 30});
    });

    test('unknown tool names the available ones', () {
      expect(error('teleport', {}), contains('Unknown tool "teleport"'));
      expect(error('teleport', {}), contains('set_alarm'));
    });

    test('missing, extra, mistyped and out-of-range arguments', () {
      expect(
        error('set_alarm', {'hour': 7}),
        contains('needs the argument "minute"'),
      );
      expect(
        error('set_timer', {'seconds': 5, 'volume': 1}),
        contains('no argument "volume"'),
      );
      expect(
        error('set_alarm', {'hour': '7', 'minute': 0}),
        contains('must be an integer'),
      );
      expect(
        error('set_alarm', {'hour': 24, 'minute': 0}),
        contains('at most 23'),
      );
      expect(error('open_settings', {'panel': 'nfc'}), contains('one of wifi'));
      expect(
        error('set_reminder', {'title': 'x', 'time': 'tomorrow'}),
        contains('local time'),
      );
      expect(
        error('set_reminder', {'title': 'x', 'time': '2026-03-14T09:30:00Z'}),
        contains('local time'),
      );
      expect(error('set_alarm', 'seven'), contains('JSON object'));
    });
  });

  group('calculate', () {
    final env = FakeEnv();
    Future<ToolResult> calc(String e) =>
        const Calculate().run(env, {'expression': e});

    test('evaluates exactly and formats', () async {
      expect((await calc('(3+4)*2.5')).text, '17.5');
      expect((await calc('2^10')).text, '1024');
      expect((await calc('0.1+0.2')).text, '0.3');
    });

    test(
      'x is not defined; bad input and non-finite results are errors',
      () async {
        expect((await calc('x+1')).ok, isFalse);
        expect((await calc('2+')).ok, isFalse);
        expect((await calc('1/0')).ok, isFalse);
      },
    );
  });

  group('protocol', () {
    test('parses calls and prose', () {
      final p = parseToolReply(
        'Sure.\n```tool\n{"name":"set_timer","arguments":{"seconds":600}}\n```',
      );
      expect(p.text, 'Sure.');
      expect(p.calls.single.name, 'set_timer');
      expect(p.calls.single.arguments, {'seconds': 600});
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

    test('a tool_result block is not a tool call', () {
      const echoed = 'Done.\n```tool_result\n{"name":"a","result":"ok"}\n```';
      final p = parseToolReply(echoed);
      expect(p.calls, isEmpty);
      expect(p.text, echoed);
      expect(visibleReplyText('$echoed\nok'), '$echoed\nok');
      expect(visibleReplyText('Hi ```tool_re'), 'Hi ```tool_re');
      final mixed = parseToolReply(
        '```tool_result\n{}\n```\n```tool\n{"name":"a","arguments":{}}\n```',
      );
      expect(mixed.calls.single.name, 'a');
    });

    test('a call without arguments is the schema\'s to judge', () {
      final p = parseToolReply('```tool\n{"name":"a"}\n```');
      expect(p.calls.single.arguments, isNull);
      const none = {'type': 'object', 'properties': <String, Object?>{}};
      final out = <String, Object?>{};
      expect(checkArguments('a', none, null, out), isNull);
      const needs = {
        'type': 'object',
        'properties': {
          'text': {'type': 'string'},
        },
        'required': ['text'],
      };
      expect(checkArguments('a', needs, null, out), contains('JSON object'));
    });

    test('instructions list tools from the registry', () {
      final text = toolInstructions(registry());
      expect(text, contains('set_timer(seconds: integer, label?: string)'));
      expect(text, contains('Maps|Notes'));
    });
  });

  group('confirmation gate and round trip', () {
    test('read-only runs at once, actions wait for the tap', () async {
      final env = FakeEnv();
      final runner = ToolRunner(registry(), env);
      final calc = await runner.begin('calculate', {'expression': '2+2'});
      expect(calc.state, RunState.done);
      expect(calc.result, '4');

      final timer = await runner.begin('set_timer', {'seconds': 90});
      expect(timer.state, RunState.pending);
      expect(env.intents, isEmpty);

      final done = await runner.confirm(timer);
      expect(done.state, RunState.done);
      expect(env.intents.single['action'], 'android.intent.action.SET_TIMER');
    });

    test('an invalid call is rejected with the error for the model', () async {
      final runner = ToolRunner(registry(), FakeEnv());
      final run = await runner.begin('set_alarm', {'hour': 99, 'minute': 0});
      expect(run.state, RunState.rejected);
      expect(run.modelResult, contains('at most 23'));
      expect(run.isError, isTrue);
    });

    test('a denied permission fails the run with an explanation', () async {
      final env = FakeEnv()..grant = false;
      final runner = ToolRunner(registry(), env);
      final run = await runner.begin('read_calendar', {'days': 1});
      expect(run.state, RunState.failed);
      expect(env.permissions, ['android.permission.READ_CALENDAR']);
      expect(env.devices, isEmpty);
    });

    test('runs survive storage and read back to the model', () async {
      final runner = ToolRunner(registry(), FakeEnv());
      final pending = await runner.begin('set_timer', {'seconds': 90});
      final restored = ToolRun.fromJson(
        Map<String, Object?>.from(
          jsonDecode(jsonEncode(pending.toJson())) as Map,
        ),
      );
      expect(restored.summary, '1 min 30 s');
      expect(
        restored.withState(RunState.declined).modelResult,
        contains('declined'),
      );
    });

    test('history turns per mode', () async {
      final runner = ToolRunner(registry(), FakeEnv());
      final run = (await runner.confirm(
        await runner.begin('set_timer', {'seconds': 60}),
      ));
      final text = expandRuns('On it.', [run], ToolMode.text);
      expect(text.map((t) => t.role), ['model', 'user']);
      expect(text[0].text, contains('```tool'));
      expect(text[1].text, contains('tool_result'));

      final native = expandRuns('On it.', [run], ToolMode.native);
      expect(native.map((t) => t.role), ['model', 'tool']);
      expect(native[0].calls.single.name, 'set_timer');

      final off = expandRuns('On it.', [run], ToolMode.off);
      expect(off.single.role, 'model');
      expect(off.single.text, contains('Start a timer'));
    });
  });

  group('built-in intents', () {
    test('alarm', () async {
      final env = FakeEnv();
      await const SetAlarm().run(env, {
        'hour': 7,
        'minute': 5,
        'label': 'Gym',
        'days': ['mon', 'sun'],
      });
      expect(env.intents.single, {
        'action': 'android.intent.action.SET_ALARM',
        'extras': {
          'android.intent.extra.alarm.HOUR': 7,
          'android.intent.extra.alarm.MINUTES': 5,
          'android.intent.extra.alarm.MESSAGE': 'Gym',
          'android.intent.extra.alarm.DAYS': [2, 1],
          'android.intent.extra.alarm.SKIP_UI': false,
        },
      });
    });

    test('calendar event and reminder', () async {
      final env = FakeEnv();
      await const CreateCalendarEvent().run(env, {
        'title': 'Lunch',
        'start': '2026-03-14T12:00',
      });
      await const SetReminder().run(env, {
        'title': 'Call mum',
        'time': '2026-03-14T18:00',
      });
      final event = env.intents[0]['extras']! as Map;
      expect(
        event['beginTime'],
        DateTime(2026, 3, 14, 12).millisecondsSinceEpoch,
      );
      expect(event.containsKey('endTime'), isFalse);
      expect((env.intents[1]['extras']! as Map)['hasAlarm'], 1);
    });
  });

  group('third-party providers', () {
    const manifest = '''
{"tools":[
 {"name":"add_task","description":"Add a task","inputSchema":{"type":"object",
   "properties":{"title":{"type":"string"},"tags":{"type":"array","items":{"type":"string"}}},
   "required":["title"]}},
 {"name":"bad name","description":"x","inputSchema":{"type":"object"}},
 {"name":"nested","description":"x","inputSchema":{"type":"object","properties":{"o":{"type":"object"}}}}
]}''';

    test('reads an MCP-shaped manifest and reports what it cannot use', () {
      final p = ExternalProvider.fromManifest(
        package: 'com.example.tasks',
        label: 'Tasks',
        manifestJson: manifest,
      );
      expect(p.builtIn, isFalse);
      expect(p.tools.map((t) => t.name), ['com_example_tasks__add_task']);
      expect(p.problems, hasLength(2));
    });

    test(
      'provider tools validate, always confirm and call the provider',
      () async {
        final p = ExternalProvider.fromManifest(
          package: 'com.example.tasks',
          label: 'Tasks',
          manifestJson: manifest,
        );
        final env = FakeEnv();
        final runner = ToolRunner(ToolRegistry(p.tools), env);
        final bad = await runner.begin('com_example_tasks__add_task', {});
        expect(bad.state, RunState.rejected);
        final run = await runner.begin('com_example_tasks__add_task', {
          'title': 'Milk',
        });
        expect(run.state, RunState.pending);
        await runner.confirm(run);
        final call = env.providerCalls.single;
        expect([call.$1, call.$2], ['com.example.tasks', 'add_task']);
        expect(call.$3, {'title': 'Milk'});
      },
    );

    test('call results follow tools/call', () {
      expect(
        parseCallResult(
          '{"content":[{"type":"text","text":"ok"}],"isError":false}',
        ).text,
        'ok',
      );
      expect(
        parseCallResult(
          '{"content":[{"type":"text","text":"no"}],"isError":true}',
        ).ok,
        isFalse,
      );
      expect(parseCallResult('{}').ok, isFalse);
    });
  });
}
