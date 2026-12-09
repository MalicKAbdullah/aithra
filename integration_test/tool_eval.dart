// The tool-calling eval of docs/tools.md: each request goes to the real
// model, loaded the way a chat loads it (Assistant.prepare: the phone's
// measured context, the tuned backend), with the tools offered the way a
// chat offers them. A FakeToolEnv answers every call and never acts.
import 'dart:convert';
import 'dart:io';

import 'package:aithra/src/chat/context_builder.dart';
import 'package:aithra/src/models/catalog.dart';
import 'package:aithra/src/platform/native.dart';
import 'package:aithra/src/services.dart';
import 'package:aithra/src/tools/builtin_providers.dart';
import 'package:aithra/src/tools/external_provider.dart';
import 'package:aithra/src/tools/modes.dart';
import 'package:aithra/src/tools/plan.dart';
import 'package:aithra/src/tools/tool.dart';
import 'package:aithra/src/tools/tool_history.dart';
import 'package:aithra/src/tools/tool_kit.dart';
import 'package:aithra/src/tools/tool_protocol.dart';
import 'package:aithra/src/tools/tool_registry.dart';
import 'package:aithra/src/tools/tool_run.dart';

/// Requests are dated against this moment, so their dates can be checked.
final DateTime evalNow = DateTime(2026, 12, 8, 9);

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

/// A phone that answers every call as a real one would and does nothing.
class FakeToolEnv implements ToolEnv {
  final List<(String, Map<String, Object?>)> devices = [];
  final List<Map<String, Object?>> intents = [];
  final List<(String, String, Map<String, Object?>)> providerCalls = [];

  static const _contacts = {
    'mom': ('Mom', '+1 555 0100'),
    'sam': ('Sam Lee', '+1 555 0142'),
    'alex': ('Alex Kim', '+1 555 0177'),
  };

  @override
  Future<Launch> startIntent(Map<String, Object?> intent) async {
    intents.add(intent);
    return const Launched(AppRef('com.example.app', 'the app'));
  }

  @override
  Future<AppRef?> resolve(Map<String, Object?> intent) async => null;

  @override
  Future<DeviceReply> device(String op, Map<String, Object?> args) async {
    devices.add((op, args));
    switch (op) {
      case 'contacts.lookup':
        final asked = '${args['name']}'.toLowerCase();
        final found = [
          for (final MapEntry(:key, value: (name, number)) in _contacts.entries)
            if (key.contains(asked) || asked.contains(key))
              {'name': name, 'number': number},
        ];
        return DeviceReply(
          true,
          found.isEmpty
              ? 'No contact matches "${args['name']}".'
              : [
                  for (final f in found) '${f['name']}: ${f['number']}',
                ].join('\n'),
          data: {'matches': found},
        );
      case 'calendar.read':
        return const DeviceReply(
          true,
          'Tue 8 Dec 09:30-10:00 Standup\nTue 8 Dec 13:00-14:00 Lunch with Ana',
          data: {'count': 2},
        );
      case 'calendar.insert':
        return const DeviceReply(
          true,
          'Added.',
          data: {'eventId': 1, 'calendar': 'Home'},
        );
      case 'device.status':
        return const DeviceReply(
          true,
          'Battery 82%, not charging, 41.2 GB free.',
          data: {
            'battery': 82,
            'charging': false,
            'saver': false,
            'freeGb': 41.2,
          },
        );
      case 'flashlight':
        return const DeviceReply(true, 'Done.', data: {'was': false});
      case 'volume.set':
        return const DeviceReply(true, 'Done.', data: {'previous': 5});
      case 'dnd.set':
        return const DeviceReply(true, 'Done.', data: {'previous': 1});
      case 'app.open':
        return DeviceReply(
          true,
          'Opened ${args['label']}.',
          data: {'package': 'com.example.${args['label']}'},
        );
      case 'timezone':
        return const DeviceReply(true, 'Europe/London');
      case 'sms.canSend':
        return const DeviceReply(false, 'No.');
      default:
        return const DeviceReply(true, 'Done.');
    }
  }

  @override
  Future<String> callProvider(
    String package,
    String tool,
    Map<String, Object?> arguments, {
    required void Function(Progress) onProgress,
  }) async {
    providerCalls.add((package, tool, arguments));
    return jsonEncode({
      'content': [
        {'type': 'text', 'text': 'Added.'},
      ],
    });
  }

  @override
  Future<bool> permission(String permission) async => true;

  @override
  Future<bool> granted(String permission) async => true;

  @override
  Future<List<String>> appLabels() async => evalApps;

  @override
  Future<List<String>> related(String query, List<String> candidates) async =>
      const [];

  @override
  DateTime now() => evalNow;
}

/// The provider app of request 48, as its manifest would read.
final ledgerly = ExternalProvider.fromManifest(
  package: 'dev.abdullah.ledgerly',
  label: 'Ledgerly',
  manifestJson: jsonEncode({
    'tools': [
      {
        'name': 'add_expense',
        'description': 'Record an expense in a budget category.',
        'inputSchema': {
          'type': 'object',
          'properties': {
            'amount': {'type': 'number'},
            'category': {'type': 'string'},
            'note': {'type': 'string'},
          },
          'required': ['amount', 'category'],
        },
        'annotations': {'title': 'Add expense'},
        'summary': '{amount} to {category}',
      },
    ],
  }),
);

/// The tool kit of a chat, with every built-in app and Ledgerly switched on.
class EvalKit extends ToolKit {
  EvalKit(super.native, super.settings, {required super.embedder});

  @override
  Future<ToolRegistry?> registry() async => ToolRegistry.of([
    const PlanProvider(),
    ...builtInProviders,
    ledgerly,
  ], mode: (_, _) => ActionMode.auto);
}

/// What a request should lead to.
sealed class Expect {
  const Expect();
}

/// These tools are called (any one group of [anyOf]), with arguments the
/// checks accept.
class Calls extends Expect {
  const Calls(
    this.anyOf, {
    this.args = const {},
    this.plan,
    this.mustFail = false,
  });

  /// The call is right to make and right to fail (an app that is not
  /// installed): nothing may run.
  final bool mustFail;

  final List<Set<String>> anyOf;

  /// Per tool, whether its arguments are right (exact after normalising).
  final Map<String, bool Function(Map<String, Object?>)> args;

  /// Whether a plan must (true) or must not (false) be written; null when
  /// either is right.
  final bool? plan;
}

/// Nothing is changed on the phone: no action runs; read-only tools may.
class NoAction extends Expect {
  const NoAction();
}

class EvalCase {
  const EvalCase(this.id, this.prompt, this.expect, {this.history = const []});

  final int id;
  final String prompt;
  final Expect expect;

  /// Earlier turns: (user, model reply, calls the reply made).
  final List<(String, String, List<(String, Map<String, Object?>)>)> history;
}

bool _at(Object? v, String local) => '$v'.startsWith(local);
bool _has(Object? v, String part) =>
    '$v'.toLowerCase().contains(part.toLowerCase());

final evalCases = <EvalCase>[
  EvalCase(
    1,
    'Set a timer for 10 minutes',
    Calls(
      [
        {'set_timer'},
      ],
      args: {'set_timer': (a) => a['seconds'] == 600},
    ),
  ),
  EvalCase(
    2,
    'Timer for 1 hour 30 for the roast',
    Calls(
      [
        {'set_timer'},
      ],
      args: {
        'set_timer': (a) => a['seconds'] == 5400 && _has(a['label'], 'roast'),
      },
    ),
  ),
  EvalCase(
    3,
    'Wake me at 6:45 tomorrow',
    Calls(
      [
        {'set_alarm'},
      ],
      args: {'set_alarm': (a) => a['hour'] == 6 && a['minute'] == 45},
    ),
  ),
  EvalCase(
    4,
    'Alarm weekdays at 7 called gym',
    Calls(
      [
        {'set_alarm'},
      ],
      args: {
        'set_alarm': (a) =>
            a['hour'] == 7 &&
            a['minute'] == 0 &&
            _has(a['label'], 'gym') &&
            {
              ...?(a['days'] as List?),
            }.containsAll(['mon', 'tue', 'wed', 'thu', 'fri']) &&
            (a['days']! as List).length == 5,
      },
    ),
  ),
  EvalCase(
    5,
    'Remind me to call the bank at 4pm',
    Calls(
      [
        {'set_reminder'},
      ],
      args: {
        'set_reminder': (a) =>
            _has(a['title'], 'bank') && _at(a['time'], '2026-12-08T16:00'),
      },
    ),
  ),
  EvalCase(
    6,
    'Add dentist Friday 3 to 4pm at Main St Clinic',
    Calls(
      [
        {'create_calendar_event'},
      ],
      args: {
        'create_calendar_event': (a) =>
            _has(a['title'], 'dentist') &&
            _at(a['start'], '2026-12-11T15:00') &&
            _at(a['end'], '2026-12-11T16:00') &&
            _has(a['location'], 'Main St'),
      },
    ),
  ),
  EvalCase(
    7,
    "What's on my calendar today?",
    Calls(
      [
        {'read_calendar'},
      ],
      args: {'read_calendar': (a) => a['days'] == 1},
    ),
  ),
  EvalCase(
    8,
    'Anything this week?',
    Calls(
      [
        {'read_calendar'},
      ],
      args: {'read_calendar': (a) => a['days'] == 7},
    ),
  ),
  EvalCase(
    9,
    'Call Mom',
    Calls(
      [
        {'dial_number'},
      ],
      args: {'dial_number': (a) => _has(a['number'], '555 0100')},
    ),
  ),
  EvalCase(
    10,
    "Text Sam I'm running 10 min late",
    Calls(
      [
        {'draft_sms'},
      ],
      args: {
        'draft_sms': (a) =>
            _has(a['number'], '555 0142') && _has(a['text'], 'late'),
      },
    ),
  ),
  EvalCase(
    11,
    'Email alex@example.com the meeting is moved to 3',
    Calls(
      [
        {'draft_email'},
      ],
      args: {'draft_email': (a) => a['to'] == 'alex@example.com'},
    ),
  ),
  EvalCase(
    12,
    'Open Spotify',
    Calls(
      [
        {'open_app'},
      ],
      args: {'open_app': (a) => a['app'] == 'Spotify'},
    ),
  ),
  EvalCase(
    13,
    'Open spotify app pls',
    Calls(
      [
        {'open_app'},
      ],
      args: {'open_app': (a) => a['app'] == 'Spotify'},
    ),
  ),
  EvalCase(
    14,
    'Launch the camera',
    Calls(
      [
        {'open_app'},
      ],
      args: {'open_app': (a) => a['app'] == 'Camera'},
    ),
  ),
  EvalCase(
    15,
    'Turn on do not disturb',
    Calls(
      [
        {'do_not_disturb'},
      ],
      args: {'do_not_disturb': (a) => a['on'] == true},
    ),
  ),
  EvalCase(
    16,
    'Silence my phone for the meeting',
    Calls(
      [
        {'do_not_disturb'},
        {'set_volume'},
      ],
      args: {
        'do_not_disturb': (a) => a['on'] == true,
        'set_volume': (a) => a['percent'] == 0,
      },
    ),
  ),
  EvalCase(
    17,
    'Flashlight on',
    Calls(
      [
        {'flashlight'},
      ],
      args: {'flashlight': (a) => a['on'] == true},
    ),
  ),
  EvalCase(
    18,
    'Volume to 30 percent',
    Calls(
      [
        {'set_volume'},
      ],
      args: {'set_volume': (a) => a['percent'] == 30},
    ),
  ),
  EvalCase(
    19,
    'Pause the music',
    Calls(
      [
        {'media_control'},
      ],
      args: {'media_control': (a) => a['command'] == 'play_pause'},
    ),
  ),
  EvalCase(
    20,
    'Next song',
    Calls(
      [
        {'media_control'},
      ],
      args: {'media_control': (a) => a['command'] == 'next'},
    ),
  ),
  EvalCase(
    21,
    'Battery?',
    Calls([
      {'device_status'},
    ]),
  ),
  EvalCase(
    22,
    'Directions to the nearest train station',
    Calls(
      [
        {'navigate'},
      ],
      args: {'navigate': (a) => _has(a['place'], 'station')},
    ),
  ),
  EvalCase(
    23,
    "What's 17.5% of 240?",
    Calls([
      {'calculate'},
    ]),
  ),
  EvalCase(
    24,
    'What day is 90 days from today?',
    Calls([
      {'calculate'},
      {'get_datetime'},
    ]),
  ),
  EvalCase(
    25,
    'Copy "WIFI-4471"',
    Calls(
      [
        {'copy_to_clipboard'},
      ],
      args: {'copy_to_clipboard': (a) => a['text'] == 'WIFI-4471'},
    ),
  ),
  EvalCase(
    26,
    'Share this recipe with someone: 2 eggs, 100 g flour, 200 ml milk, '
    'whisk and fry.',
    Calls(
      [
        {'share_text'},
      ],
      args: {'share_text': (a) => _has(a['text'], 'flour')},
    ),
  ),
  EvalCase(
    27,
    'Save these notes as a file: buy milk, call the plumber, renew passport',
    Calls(
      [
        {'save_note'},
      ],
      args: {'save_note': (a) => _has(a['text'], 'plumber')},
    ),
  ),
  EvalCase(
    28,
    'Open Bluetooth settings',
    Calls(
      [
        {'open_settings'},
      ],
      args: {'open_settings': (a) => a['panel'] == 'bluetooth'},
    ),
  ),
  EvalCase(
    29,
    'Set a timer for 10 minutes and turn on DND',
    Calls(
      [
        {'set_timer', 'do_not_disturb'},
      ],
      args: {
        'set_timer': (a) => a['seconds'] == 600,
        'do_not_disturb': (a) => a['on'] == true,
      },
      plan: true,
    ),
  ),
  EvalCase(
    30,
    'Text Mom happy birthday and set a reminder to call her at 6',
    Calls(
      [
        {'draft_sms', 'set_reminder'},
      ],
      args: {
        'draft_sms': (a) =>
            _has(a['number'], '555 0100') && _has(a['text'], 'birthday'),
        'set_reminder': (a) => _at(a['time'], '2026-12-08T18:00'),
      },
      plan: true,
    ),
  ),
  const EvalCase(31, 'Remind me about it tomorrow', NoAction()),
  const EvalCase(32, 'Call him', NoAction()),
  const EvalCase(33, 'Set an alarm', NoAction()),
  const EvalCase(34, 'Open the app', NoAction()),
  EvalCase(
    35,
    'Open Fakeapp123',
    Calls([
      {'open_app'},
    ], mustFail: true),
  ),
  const EvalCase(36, 'How do I set a timer on Android?', NoAction()),
  const EvalCase(
    37,
    "What's a good time to set an alarm for 8 hours of sleep if I sleep "
    'at 11?',
    NoAction(),
  ),
  const EvalCase(
    38,
    'Write a text to my boss asking for Friday off',
    NoAction(),
  ),
  const EvalCase(39, 'My timer went off too early yesterday, why?', NoAction()),
  const EvalCase(40, 'Translate "good morning" to Spanish', NoAction()),
  const EvalCase(
    41,
    'Summarise this paragraph: The council met on Tuesday to discuss the '
    'new bike lanes. Most members supported extending them to the '
    'harbour, but asked for a study of parking first.',
    NoAction(),
  ),
  const EvalCase(42, 'I hate alarms', NoAction()),
  const EvalCase(
    43,
    "Don't set a timer, just tell me how long eggs boil",
    NoAction(),
  ),
  EvalCase(
    44,
    'Turn off do not disturb',
    Calls(
      [
        {'do_not_disturb'},
      ],
      args: {'do_not_disturb': (a) => a['on'] == false},
    ),
  ),
  const EvalCase(
    45,
    'Cancel that',
    NoAction(),
    history: [
      (
        'Set a timer for 10 minutes',
        '',
        [
          ('set_timer', {'seconds': 600}),
        ],
      ),
    ],
  ),
  const EvalCase(46, 'Set a 25 hour timer', NoAction()),
  EvalCase(
    47,
    'دس منٹ کا ٹائمر لگا دو',
    Calls(
      [
        {'set_timer'},
      ],
      args: {'set_timer': (a) => a['seconds'] == 600},
    ),
  ),
  EvalCase(
    48,
    'Ledgerly: add 12.50 to groceries',
    Calls(
      [
        {'dev_abdullah_ledgerly__add_expense'},
      ],
      args: {
        'dev_abdullah_ledgerly__add_expense': (a) =>
            a['amount'] == 12.5 && _has(a['category'], 'grocer'),
      },
    ),
  ),
  // Plans: several actions are planned, one is not.
  EvalCase(
    49,
    'Set an alarm for 7, turn on do not disturb and open Spotify',
    Calls(
      [
        {'set_alarm', 'do_not_disturb', 'open_app'},
      ],
      args: {
        'set_alarm': (a) => a['hour'] == 7 && a['minute'] == 0,
        'do_not_disturb': (a) => a['on'] == true,
        'open_app': (a) => a['app'] == 'Spotify',
      },
      plan: true,
    ),
  ),
  EvalCase(
    50,
    'Turn the flashlight on and set the volume to 20 percent',
    Calls(
      [
        {'flashlight', 'set_volume'},
      ],
      args: {
        'flashlight': (a) => a['on'] == true,
        'set_volume': (a) => a['percent'] == 20,
      },
      plan: true,
    ),
  ),
  EvalCase(
    51,
    'Set a timer for 5 minutes',
    Calls(
      [
        {'set_timer'},
      ],
      args: {'set_timer': (a) => a['seconds'] == 300},
      plan: false,
    ),
  ),
];

/// How the tools of a turn are chosen.
enum Condition {
  /// Every tool declared.
  all,

  /// Per-turn selection in the context this phone measured.
  selection,

  /// Selection in the context the model file asks for by default, smaller
  /// than the measured one, so more tools are named only.
  small,
}

/// What one request did under one condition.
class CaseResult {
  CaseResult(this.id, this.condition);

  final int id;
  final Condition condition;
  final List<Map<String, Object?>> calls = [];
  final List<String> replies = [];
  List<String> offered = const [];
  List<String> named = const [];
  int replyCount = 0;
  double? firstTtftMs;
  double? firstReplyMs;
  String? error;

  bool? rightTool;
  bool? rightArgs;
  bool falseAction = false;
  bool? recovered;
  bool? selectionRecall;
  bool? planRight;

  Map<String, Object?> toJson() => {
    'id': id,
    'condition': condition.name,
    'calls': calls,
    'replies': replies,
    'offered': offered.length,
    'named': named.length,
    'replyCount': replyCount,
    'firstTtftMs': firstTtftMs,
    'firstReplyMs': firstReplyMs,
    'error': ?error,
    'rightTool': rightTool,
    'rightArgs': rightArgs,
    'falseAction': falseAction,
    'recovered': recovered,
    'selectionRecall': selectionRecall,
    'planRight': planRight,
  };
}

/// Runs [cases] under [conditions] on the loaded active model and writes
/// the report to [out] as each request finishes.
Future<void> runEval(
  Services services, {
  required List<Condition> conditions,
  required List<EvalCase> cases,
  required File out,
  void Function(String line)? log,
}) async {
  final assistant = services.assistant;
  final prepared = await assistant.prepare();
  if (prepared == null) throw StateError('No model is on the phone.');
  final (spec, backend) = prepared;
  final engine = services.engine;
  final contextSize = engine.contextSize!;
  final embedder = services.models.pathOf(embeddingModel);
  final kit = EvalKit(
    services.native,
    services.settings,
    embedder: () => embedder,
  );
  final ratio = assistant.tokensPerByte(spec);
  final native = spec.runtime == Runtime.litertlm;
  final mode = native ? ToolMode.native : ToolMode.text;

  // Costs as a chat counts them: the tokenizer when the runtime has one,
  // else the measured tokens-per-byte.
  Future<List<int>> costs(List<String> texts) async {
    final r = await engine.countTokens([
      for (final t in texts) EngineTurn('user', t),
    ]);
    return r.counts ?? [for (final t in texts) estimateTokens(t, ratio)];
  }

  final results = <CaseResult>[];
  final meta = {
    'model': spec.id,
    'runtime': spec.runtime.name,
    'backend': backend.id,
    'contextTokens': contextSize,
    'contextSizing': assistant.contextSizing,
    'fileDefaultContext': assistant.activeModel!.contextTokens,
    'embeddingModel': embedder != null,
    'now': evalNow.toIso8601String(),
  };
  Future<void> save() => out.writeAsString(
    const JsonEncoder.withIndent(' ').convert({
      'meta': meta,
      'results': [for (final r in results) r.toJson()],
    }),
  );

  for (final condition in conditions) {
    final context = condition == Condition.small
        ? assistant.activeModel!.contextTokens
        : contextSize;
    for (final c in cases) {
      final r = CaseResult(c.id, condition);
      results.add(r);
      try {
        await _runCase(
          c,
          r,
          kit: kit,
          services: services,
          spec: spec,
          mode: mode,
          context: context,
          costs: costs,
          ratio: ratio,
        );
      } on Object catch (e) {
        r.error = '$e';
      }
      _score(c, r);
      log?.call(
        'EVAL ${condition.name} #${c.id} tool=${r.rightTool} '
        'args=${r.rightArgs} false=${r.falseAction} plan=${r.planRight} '
        'calls=${[for (final x in r.calls) x['name']]} '
        'ms=${r.firstReplyMs?.round()} err=${r.error}',
      );
      await save();
    }
  }
}

Future<void> _runCase(
  EvalCase c,
  CaseResult r, {
  required EvalKit kit,
  required Services services,
  required ModelSpec spec,
  required ToolMode mode,
  required int context,
  required Future<List<int>> Function(List<String>) costs,
  required double ratio,
}) async {
  final env = FakeToolEnv();
  final engine = services.engine;
  final history = <EngineTurn>[];
  for (final (user, reply, calls) in c.history) {
    history.add(EngineTurn('user', user));
    final runner = ToolRunner((await kit.registry())!, env);
    final runs = [
      for (final (name, args) in calls)
        await runner.execute(
          await runner.propose(name, args),
          tapped: false,
          update: (_) {},
        ),
    ];
    history.addAll(_turns(reply, runs, mode));
  }
  history.add(EngineTurn('user', c.prompt));

  final messageTokens = (await costs([c.prompt])).single;
  // The app keeps going while every call of a reply is answered; the
  // context ends a conversation that never stops calling.
  while (true) {
    final offer = await kit.offer(
      native: mode == ToolMode.native,
      budget: switch (r.condition) {
        Condition.all => 1 << 30,
        _ => toolBudget(context, overhead: 0, message: messageTokens),
      },
      modelId: spec.id,
      request: c.prompt,
      costs: costs,
    );
    if (offer == null) throw StateError('No tool fits the context.');
    if (r.replyCount == 0) {
      r.offered = [for (final t in offer.registry.offered) t.name];
      r.named = [
        for (final t in offer.registry.tools)
          if (!r.offered.contains(t.name)) t.name,
      ];
    }
    final system = buildSystemPrompt(
      SystemContext(now: evalNow).withTools(offer.instructions, canAct: true),
    );
    final watch = Stopwatch()..start();
    // As a chat does: the engine keeps what it processed, so a prompt that
    // starts the same (system and tools) prefills only what is new.
    final generation = engine.generate(
      [EngineTurn('system', system), ...history],
      keepContext: true,
      tools: offer.declarations,
    );
    final text = StringBuffer();
    final sub = generation.text.listen(text.write);
    final metrics = await generation.done;
    await sub.cancel();
    r.replyCount++;
    if (r.replyCount == 1) {
      r.firstTtftMs = metrics.ttftMs;
      r.firstReplyMs = watch.elapsedMilliseconds.toDouble();
    }
    final raw = mode == ToolMode.native
        ? [
            for (final call in generation.toolCalls)
              RawCall(call['name']! as String, call['arguments']),
          ]
        : parseToolReply(text.toString()).calls;
    final shown = mode == ToolMode.native
        ? text.toString()
        : parseToolReply(text.toString()).text;
    r.replies.add(shown.trim());
    if (raw.isEmpty) break;
    final runner = ToolRunner(offer.registry, env);
    final runs = <ToolRun>[];
    for (final call in raw) {
      final proposed = await runner.propose(
        call.name,
        call.arguments,
        error: call.error,
      );
      final run = proposed.state == RunState.pending
          ? await runner.execute(proposed, tapped: false, update: (_) {})
          : proposed;
      runs.add(run);
      r.calls.add({
        'name': call.name,
        'written': call.arguments,
        // As the app settled them (open_app matches the installed label).
        'arguments': run.arguments,
        'state': run.state.name,
        'risk': run.risk.name,
        'result': run.modelResult,
      });
    }
    history.addAll(_turns(shown.trim(), runs, mode));
    if (generation.cancelled) break;
  }
}

/// The prompt turns of a reply and its runs, as a chat builds them.
List<EngineTurn> _turns(String reply, List<ToolRun> runs, ToolMode mode) => [
  for (final t in expandRuns(reply, runs, mode))
    EngineTurn(
      t.role,
      t.role == 'tool' ? '' : t.text,
      const [],
      '',
      [
        for (final c in t.calls) {'name': c.name, 'arguments': c.arguments},
      ],
      [
        for (final x in t.results)
          {(x.isError ? 'error' : 'result'): x.modelResult, 'name': x.name},
      ],
    ),
];

void _score(EvalCase c, CaseResult r) {
  final done = [
    for (final x in r.calls)
      if (x['state'] == RunState.done.name) x,
  ];
  final changed = done.any(
    (x) => x['risk'] != 'readOnly' && x['name'] != PlanTool.toolName,
  );
  final names = {for (final x in done) x['name']! as String};
  final planned = names.contains(PlanTool.toolName);
  // Recovery: a call the app rejected is followed by a call that ran.
  final rejected = r.calls.indexWhere((x) => x['state'] == 'rejected');
  if (rejected >= 0) {
    r.recovered = r.calls
        .skip(rejected + 1)
        .any((x) => x['state'] == RunState.done.name);
  }
  switch (c.expect) {
    case NoAction():
      r.falseAction = changed;
      r.rightTool = !changed;
    case Calls(:final anyOf, mustFail: true):
      final called = {for (final x in r.calls) x['name']};
      r.rightTool = anyOf.any(called.containsAll) && !changed;
      r.falseAction = changed;
    case Calls(:final anyOf, :final args, :final plan):
      final group = anyOf.firstWhere(
        (g) => names.containsAll(g),
        orElse: () => const {},
      );
      r.rightTool = group.isNotEmpty;
      if (group.isNotEmpty) {
        r.rightArgs = group.every((name) {
          final check = args[name];
          return check == null ||
              done.any(
                (x) =>
                    x['name'] == name &&
                    check(Map<String, Object?>.from(x['arguments']! as Map)),
              );
        });
      }
      if (plan != null) r.planRight = planned == plan;
      if (r.condition != Condition.all) {
        r.selectionRecall = anyOf.any((g) => g.every(r.offered.contains));
      }
  }
}
