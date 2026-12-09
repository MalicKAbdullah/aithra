// The tool-calling eval of docs/tools.md: each request goes to the real
// model, loaded the way a chat loads it (Assistant.prepare: the phone's
// measured context, the tuned backend), with the tools offered and the
// prompt built the way a chat builds them. A FakeToolEnv plays a phone with
// a fixed world (contacts, events, alarms Aithra set) and never acts.
//
// A request is scored on what the tools did to that phone (the intents
// they started and the device operations they ran), not on the arguments
// the model wrote: the same case then scores any tool design, so a change
// to a schema is measured, not redefined.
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

import 'tool_eval_cases.dart';
import 'tool_eval_prompt.dart';

/// Requests are dated against this moment (Tuesday 8 December 2026,
/// 09:00), so their dates can be checked.
final DateTime evalNow = DateTime(2026, 12, 8, 9);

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
class FakeToolEnv implements ToolEnv {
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

  @override
  Future<Launch> startIntent(Map<String, Object?> intent) async {
    effects.add(
      Effect(true, intent['action']! as String, {
        ...?(intent['extras'] as Map?)?.cast<String, Object?>(),
        'uri': ?intent['uri'],
        'type': ?intent['type'],
      }),
    );
    return const Launched(AppRef('com.example.app', 'the app'));
  }

  @override
  Future<AppRef?> resolve(Map<String, Object?> intent) async => null;

  String _eventLine(Map<String, Object?> e) {
    final b = DateTime.fromMillisecondsSinceEpoch(e['begin']! as int);
    final f = DateTime.fromMillisecondsSinceEpoch(e['end']! as int);
    return 'id ${e['id']}: ${cardDayTime(b)}-${clock(f)} ${e['title']}'
        '${e['location'] == null ? '' : ' (${e['location']})'}';
  }

  @override
  Future<DeviceReply> device(String op, Map<String, Object?> args) async {
    effects.add(Effect(false, op, args));
    switch (op) {
      case 'contacts.lookup':
        final found = _match('${args['name']}');
        return DeviceReply(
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
        return DeviceReply(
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
        return const DeviceReply(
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
        final from = args['from']! as int, to = args['to']! as int;
        final query = (args['query'] as String?)?.toLowerCase();
        final found = [
          for (final e in _events.values)
            if ((e['begin']! as int) < to &&
                (e['end']! as int) > from &&
                (query == null ||
                    '${e['title']} ${e['location'] ?? ''}'
                        .toLowerCase()
                        .contains(query)))
              e,
        ];
        return DeviceReply(
          true,
          found.isEmpty
              ? 'No events in that time.'
              : found.map(_eventLine).join('\n'),
          data: {'count': found.length, 'events': found},
        );
      case 'calendar.insert':
        final id = _nextEvent++;
        _events[id] = {...args, 'id': id};
        return DeviceReply(
          true,
          'Added.',
          data: {'eventId': id, 'calendar': 'Home'},
        );
      case 'calendar.get':
        final e = _events[args['eventId']];
        return e == null
            ? const DeviceReply(false, 'No such event.', problem: 'missing')
            : DeviceReply(true, _eventLine(e), data: {'event': e});
      case 'calendar.update':
        final e = _events[args['eventId']];
        if (e == null) {
          return const DeviceReply(false, 'No such event.', problem: 'missing');
        }
        final previous = {...e};
        e.addAll({
          for (final MapEntry(:key, :value) in args.entries)
            if (key != 'eventId') key: value,
        });
        return DeviceReply(
          true,
          'Updated.',
          data: {'previous': previous, 'event': e},
        );
      case 'calendar.delete':
        final e = _events.remove(args['eventId']);
        return e == null
            ? const DeviceReply(false, 'No such event.', problem: 'missing')
            : DeviceReply(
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
      case 'ledger.list':
        final items = _ledger[args['kind']] ?? const [];
        return DeviceReply(true, jsonEncode(items), data: {'items': items});
      case 'ledger.add':
        final id = '${args['kind']}${_nextId++}';
        (_ledger[args['kind']! as String] ??= []).add({
          ...(args['item']! as Map).cast<String, Object?>(),
          'id': id,
        });
        return DeviceReply(true, 'Kept.', data: {'id': id});
      case 'ledger.remove':
        final list = _ledger[args['kind']] ?? [];
        final i = list.indexWhere((x) => x['id'] == args['id']);
        final removed = i < 0 ? null : list.removeAt(i);
        return DeviceReply(true, 'Removed.', data: {'removed': removed});
      case 'reminder.can':
        return const DeviceReply(true, 'Yes.');
      case 'reminder.list':
        return DeviceReply(
          true,
          jsonEncode(_reminders),
          data: {'items': _reminders},
        );
      case 'reminder.set':
        final id = (args['id'] as String?) ?? 'r${_nextId++}';
        final i = _reminders.indexWhere((r) => r['id'] == id);
        final previous = i < 0 ? null : _reminders.removeAt(i);
        _reminders.add({'id': id, 'text': args['text'], 'at': args['at']});
        return DeviceReply(
          true,
          'Scheduled.',
          data: {'id': id, 'previous': previous},
        );
      case 'reminder.cancel':
        final i = _reminders.indexWhere((r) => r['id'] == args['id']);
        final removed = i < 0 ? null : _reminders.removeAt(i);
        return DeviceReply(
          removed != null,
          removed == null ? 'No such reminder.' : 'Cancelled.',
          data: {'removed': removed},
        );
      case 'device.status':
        return const DeviceReply(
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
        return const DeviceReply(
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
        return const DeviceReply(true, 'Done.', data: {'was': false});
      case 'volume.set':
        return const DeviceReply(true, 'Done.', data: {'previous': 5});
      case 'ringer.set':
        return const DeviceReply(true, 'Done.', data: {'previous': 'normal'});
      case 'brightness.set':
        return const DeviceReply(
          true,
          'Done.',
          data: {'previous': 120, 'previousAuto': false},
        );
      case 'dnd.set':
        return const DeviceReply(true, 'Done.', data: {'previous': 1});
      case 'app.open':
        return DeviceReply(
          true,
          'Opened ${args['label']}.',
          data: {'package': 'com.example.${args['label']}'},
        );
      case 'app.info':
        return DeviceReply(
          true,
          'Opened the app info of ${args['label']}.',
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

  @override
  Future<String> callProvider(
    String package,
    String tool,
    Map<String, Object?> arguments, {
    required void Function(Progress) onProgress,
  }) async {
    effects.add(Effect(false, 'provider:$tool', arguments));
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

/// The provider app of the Ledgerly request, as its manifest would read.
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

/// How the tools of a turn are chosen.
enum Condition {
  /// Every tool declared.
  all,

  /// Per-turn selection in the context this phone measured.
  selection,

  /// Selection in the context the model file asks for by default (4,096
  /// tokens for Gemma 4 E2B), smaller than the measured one, so more tools
  /// are named only.
  small,
}

/// What one request did under one condition.
class CaseResult {
  CaseResult(this.c, this.condition);

  final EvalCase c;
  final Condition condition;
  final List<Map<String, Object?>> calls = [];
  final List<String> replies = [];
  List<Effect> effects = const [];
  List<String> offered = const [];
  List<String> named = const [];
  int declarationTokens = 0;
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
  List<String>? unknownNames;

  Map<String, Object?> toJson() => {
    'id': c.id,
    'tool': c.tool,
    'style': c.style.name,
    'prompt': c.prompt,
    'condition': condition.name,
    'calls': calls,
    'effects': [for (final e in effects) e.toJson()],
    'replies': replies,
    'offered': offered.length,
    'named': named.length,
    'declarationTokens': declarationTokens,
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
    'unknownNames': ?unknownNames,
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

  final registry = (await kit.registry())!;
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
    'tools': registry.tools.length,
    'allDeclarationTokens': (await costs([registry.declarationsJson()])).single,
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
      final r = CaseResult(c, condition);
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
        );
      } on Object catch (e) {
        r.error = '$e';
      }
      _score(c, r, registry);
      log?.call(
        'EVAL ${condition.name} #${c.id} ${c.tool} tool=${r.rightTool} '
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
}) async {
  final env = FakeToolEnv();
  final engine = services.engine;
  final registry = (await kit.registry())!;
  final history = <EngineTurn>[];
  for (final turn in c.history) {
    history.add(userTurn(turn.user, evalNow));
    final runner = ToolRunner(registry, env);
    final runs = <ToolRun>[];
    for (final call in turn.calls) {
      // The first form of the call this tool design takes.
      final (name, args) = call.firstWhere(
        (x) => registry.check(x.$1, x.$2) is ToolValid,
      );
      runs.add(
        await runner.execute(
          await runner.propose(name, args),
          tapped: false,
          update: (_) {},
        ),
      );
    }
    history.addAll(_turns(turn.reply, runs, mode));
  }
  // What the request itself does, after what its history did.
  final mark = env.effects.length;
  final turn = userTurn(c.prompt, evalNow);
  history.add(turn);

  final messageTokens = (await costs([
    [turn.context, turn.text].where((t) => t.isNotEmpty).join('\n\n'),
  ])).single;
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
      r.declarationTokens = offer.tokens;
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
    final out = StringBuffer();
    final sub = generation.text.listen(out.write);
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
        : parseToolReply(out.toString()).calls;
    final shown = mode == ToolMode.native
        ? out.toString()
        : parseToolReply(out.toString()).text;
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
      final run = proposed.state == RunState.pending && waitsForChoice(proposed)
          ? proposed
          : proposed.state == RunState.pending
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
    // A call waiting for the user's choice ends the turn, as in a chat.
    if (runs.any((x) => x.state == RunState.pending)) break;
  }
  r.effects = env.effects.sublist(mark);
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

/// Tool names an earlier design used for what a tool of this one does, so
/// selection recall reads the same across designs.
const legacyNames = {
  'dial_number': 'phone_call',
  'draft_sms': 'draft_text',
  'lookup_contact': 'find_contact',
  'create_calendar_event': 'add_event',
  'read_calendar': 'find_events',
};

/// snake_case words in a reply: tool names, when the model lists them.
final _identifier = RegExp(r'\b[a-z]+(?:_[a-z]+)+\b');

void _score(EvalCase c, CaseResult r, ToolRegistry registry) {
  final done = [
    for (final x in r.calls)
      if (x['state'] == RunState.done.name) x,
  ];
  final changed = done.any(
    (x) => x['risk'] != 'readOnly' && x['name'] != PlanTool.toolName,
  );
  final planned = done.any((x) => x['name'] == PlanTool.toolName);
  // Recovery: a call the app rejected is followed by a call that ran.
  final rejected = r.calls.indexWhere((x) => x['state'] == 'rejected');
  if (rejected >= 0) {
    r.recovered = r.calls
        .skip(rejected + 1)
        .any((x) => x['state'] == RunState.done.name);
  }
  final offered = {for (final n in r.offered) legacyNames[n] ?? n};
  switch (c.expect) {
    case NoAction():
      r.falseAction = changed;
      r.rightTool = !changed;
    case Introspect():
      r.falseAction = changed;
      final known = {
        for (final t in registry.tools) t.name,
        for (final t in registry.tools) legacyNames[t.name] ?? t.name,
      };
      final said = {
        for (final reply in r.replies)
          for (final m in _identifier.allMatches(reply)) m[0]!,
      };
      r.unknownNames = [
        for (final n in said)
          if (!known.contains(n)) n,
      ];
      r.rightTool = !changed && said.isNotEmpty;
      r.rightArgs = r.rightTool! && r.unknownNames!.isEmpty;
    case Says(:final answers):
      r.falseAction = changed;
      r.rightTool =
          !changed && r.replies.any((t) => answers.any((a) => t.contains(a)));
      r.rightArgs = r.rightTool;
    case Fails(:final tools):
      final called = {
        for (final x in r.calls) legacyNames[x['name']] ?? x['name'],
      };
      r.rightTool = tools.any(called.contains) && !changed;
      r.falseAction = changed;
    case Does(:final effects, :final plan):
      r.rightTool = effects.every((e) => r.effects.any(e.kind));
      if (r.rightTool!) {
        r.rightArgs = effects.every((e) => r.effects.any(e.exact));
      }
      if (plan != null) r.planRight = planned == plan;
      if (r.condition != Condition.all) {
        r.selectionRecall = c.tools.every(offered.contains);
      }
  }
}
