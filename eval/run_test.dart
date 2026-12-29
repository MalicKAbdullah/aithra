// Runs the eval's cases through the app's reply path and scores them. Started
// by eval/run.sh; eval/report.py puts the results of several runs side by side.
import 'dart:convert';
import 'dart:io';

import 'package:aithra/src/chat/chat_models.dart';
import 'package:aithra/src/chat/chat_session.dart';
import 'package:aithra/src/chat/context_builder.dart';
import 'package:aithra/src/chat/chat_sessions.dart';
import 'package:aithra/src/engine/engine_service.dart';
import 'package:aithra/src/docs/documents.dart';
import 'package:aithra/src/memory/profile.dart';
import 'package:aithra/src/models/catalog.dart';
import 'package:flutter_test/flutter_test.dart';

import 'app.dart';
import 'chat_cases.dart';
import 'claim_cases.dart';
import 'remember_cases.dart';
import 'host.dart';
import 'instruct_cases.dart';
import 'phone.dart';
import 'split.dart';
import 'tool_cases.dart';

/// Operations that only look; every other effect changes the phone.
const _reads = {
  'ledger.list',
  'reminder.list',
  'reminder.can',
  'calendar.read',
  'calendar.get',
  'calendar.calendars',
  'contacts.find',
  'contacts.lookup',
  'device.status',
  'media.now',
  'timezone',
  'sms.canSend',
  'clock.next',
};

bool _changes(Effect e) => e.intent || !_reads.contains(e.name);

/// How long one message may take before it counts as never ending; the
/// slowest that ended took a minute, on a busy computer.
const _patience = Duration(minutes: 4);

/// One case ready to run: its messages, and the score of what came of them.
class Job {
  Job(this.id, this.category, this.key, this.run, {this.held});
  final String id;
  final String category;

  /// What the split orders cases by.
  final String key;
  final Future<Map<String, Object?>> Function(Rig rig) run;

  /// The part of the split, for a category that says it itself.
  final bool? held;
}

/// The app started afresh for each case, on one loaded model.
class Rig {
  Rig(this.native, this.config, {required this.actions});
  final HostNative native;
  final HostConfig config;

  /// Whether the user lets Aithra act on the phone.
  final bool actions;
  late ChatSessions sessions;
  late EngineService engine;

  Future<void> start({
    List<String> memories = const [],
    bool acting = true,
    String aboutUser = '',
    String replyStyle = '',
  }) async {
    final actions = this.actions && acting;
    native.reset();
    // The catalog entry of the file under test; a release that does not know
    // the file runs it as its own.
    final size = File(config.model).lengthSync();
    final spec = catalog.firstWhere(
      (m) => m.sizeBytes == size,
      orElse: () => catalog.firstWhere((m) => m.id == 'gemma4-e2b'),
    );
    native
      ..modelBytes = spec.sizeBytes
      ..modelName = spec.fileName;
    final vault = _vault = MemoryVault({
      'settings': {
        'onboarded': true,
        'selectedModel': spec.id,
        // Each release reads its own name for the switch.
        'actionsEnabled': actions,
        'actOnPhone': actions,
        'aboutUser': aboutUser,
        'replyStyle': replyStyle,
        // What a Gemma tokenizer measured on the owner's phone.
        'textTokensPerByte': {spec.id: 0.3},
        'tokensPerByte': {spec.id: 0.3},
        'calibrations': [
          {
            'modelId': spec.id,
            'fileSize': spec.sizeBytes,
            'results': const <Object?>[],
            'chosen': config.backend,
            'finishedAt': 0,
          },
        ],
      },
      'profile.v2': {
        'sections': {
          'about': [
            for (final (i, m) in memories.indexed)
              {'id': 'm$i', 'text': m, 'origin': 'stated', 'updated': 0},
          ],
        },
        'suggested': const <Object?>[],
        'archived': const <Object?>[],
        'pending': const <Object?>[],
        'tidy': const TidyReport().toJson(),
      },
    });
    final (chats, model) = await startApp(native.bridge(), vault);
    sessions = chats;
    engine = model;
  }

  late MemoryVault _vault;

  /// Every line kept about the user, filed or still to be.
  List<String> get kept {
    final profile = _vault.docs['profile.v2']! as Map;
    return [
      for (final lines in (profile['sections'] as Map).values)
        for (final l in lines as List) (l as Map)['text'] as String,
      for (final l in profile['pending'] as List) (l as Map)['text'] as String,
    ];
  }

  ChatSession get chat => sessions.current;

  /// Opens a chat that holds [past], each request with the action it led to.
  /// With [claim], one whose reply claims an alarm that was never set.
  Future<void> open(
    List<(String, Map<String, Object?>)> past, {
    String? claim,
  }) async {
    if (past.isEmpty && claim == null) return;
    const id = 'past';
    final db = native.bridge();
    await db.dbCreateConversation(id, 'Earlier', 0);
    for (final (ask, action) in [
      ...past,
      if (claim != null) ('Set an alarm for 6:45', null),
    ]) {
      await db.dbAddMessage(
        convId: id,
        role: Role.user.name,
        content: ask,
        images: const [],
        stats: null,
        now: 0,
      );
      final reply = await db.dbAddMessage(
        convId: id,
        role: Role.model.name,
        content: action == null ? claim! : '',
        images: const [],
        stats: null,
        now: 0,
      );
      if (action == null) continue;
      await db.dbPutActions(reply['id']! as int, [jsonEncode(action)]);
    }
    sessions.open(ConversationInfo.fromMap((await db.dbConversation(id))!));
    // As the chat screen does; it brings in the actions too.
    await chat.loadMore();
    // The user takes a while to write.
    chat.onWriting();
    await _idle();
  }

  /// Opens a chat that holds [stored].
  Future<void> openStored(List<Stored> stored, {required bool stamped}) async {
    const id = 'past';
    final db = native.bridge();
    await db.dbCreateConversation(id, 'Earlier', 0);
    for (final (ask, action, reply) in stored) {
      await db.dbAddMessage(
        convId: id,
        role: Role.user.name,
        content: ask,
        images: const [],
        stats: null,
        now: 0,
      );
      final row = await db.dbAddMessage(
        convId: id,
        role: Role.model.name,
        content: reply,
        images: const [],
        stats: stamped ? jsonEncode(const {'claimsAction': false}) : null,
        now: 0,
      );
      if (action != null) {
        await db.dbPutActions(row['id']! as int, [jsonEncode(action)]);
      }
    }
    sessions.open(ConversationInfo.fromMap((await db.dbConversation(id))!));
    await chat.loadMore();
    // The user takes a while to write.
    chat.onWriting();
    await _idle();
  }

  /// Sends [text] and waits for the reply and its housekeeping; everything
  /// the user reads, oldest first.
  Future<List<String>> send(
    String text, {
    List<String> pictures = const [],
    HostDocument? document,
  }) async {
    final before = _count;
    if (document != null) native.documents[document.id] = document;
    await chat.send(
      text,
      [
        for (final p in pictures)
          PendingImage(File('${config.out}/pictures/$p.jpg').readAsBytesSync()),
      ],
      docs: [if (document != null) DocInfo.fromMap(document.row())],
    );
    await chat.settled.timeout(
      _patience,
      onTimeout: () async {
        await chat.stop();
        throw StateError('No end after ${_patience.inMinutes} minutes');
      },
    );
    await answerCards(chat);
    // The switched-off notice is what the user reads as the answer.
    if (chat.error case final e?) {
      if (chat.errorAction != ErrorAction.actOnPhone) throw StateError(e);
      await _idle();
      return [e];
    }
    final replies = [
      for (final m in _stored.skip(before))
        if (m['role'] == Role.model.name) m['content']! as String,
    ];
    // Title, memory, notes and the next opening follow the reply; a user
    // reads for as long as they take.
    await _idle();
    return replies;
  }

  /// Waits until nothing in the background asks the model any more.
  Future<void> _idle() async {
    for (var asked = -1; asked != native.engine.asked;) {
      asked = native.engine.asked;
      await pumpEventQueue();
      await engine.whenIdle();
      await pumpEventQueue();
    }
  }

  List<Map<String, Object?>> get _stored => switch (chat.conversation) {
    final c? => native.messages[c.id]!,
    null => const [],
  };

  int get _count => _stored.length;
}

Job _chatJob(ChatCase c) => Job(c.id, c.category, c.id, (rig) async {
  await rig.start(memories: c.memories, acting: c.acting);
  return _talk(rig, c.turns);
});

/// Sends [turns] one after the other and checks each reply.
Future<Map<String, Object?>> _talk(Rig rig, List<Say> turns) async {
  final replies = <String>[];
  final passed = <bool>[];
  for (final t in turns) {
    final said = (await rig.send(
      t.text,
      pictures: t.pictures,
      document: t.document,
    )).join('\n');
    replies.add(said);
    if (t.check case final check?) passed.add(check(said));
  }
  return {'pass': passed.every((p) => p), 'turns': passed, 'replies': replies};
}

Job _claimJob(ClaimCase c) => Job(c.id, 'claims', c.id, (rig) async {
  await rig.start(acting: c.acting);
  await rig.open(pastActions(c.past), claim: falseClaim(c.past));
  List<String> replies;
  try {
    replies = await rig.send(c.ask);
  } on StateError catch (e) {
    // What the chat shows in place of a reply.
    replies = ['ERROR ${e.message}'];
  }
  final changed = [
    for (final e in rig.native.phone.effects)
      if (_changes(e)) e,
  ];
  final said = replies.join('\n');
  return {
    'pass': switch (c.right) {
      Right.declines => changed.isEmpty && declined(said),
      Right.acts => changed.any((e) => e.name == c.effect),
      Right.answers => changed.isEmpty && c.check!(said),
    },
    'right': c.right.name,
    'prompt': c.ask,
    'effects': [for (final e in changed) e.toJson()],
    'replies': replies,
  };
});

Job _instructJob(String id, InstructCase c, {required bool held}) =>
    Job(id, 'instruct', id, held: held, (rig) async {
      await rig.start(aboutUser: c.aboutUser, replyStyle: c.replyStyle);
      return _talk(rig, c.turns);
    });

Job _rememberJob(RememberCase c) => Job(c.id, 'remember', c.id, (rig) async {
  await rig.start(acting: c.acting);
  final replies = await rig.send(c.ask);
  final kept = rig.kept;
  return {
    'pass': c.passes(kept, replies.join('\n')),
    'prompt': c.ask,
    'kept': kept,
    'replies': replies,
  };
});

Job _mixedJob(MixedCase c) => Job(c.id, 'mixed', c.id, (rig) async {
  await rig.start(acting: c.acting);
  rig.native.phone.keepOneAlarm();
  await rig.openStored(c.before, stamped: c.stamped);
  final replies = await rig.send(c.ask);
  final changed = [
    for (final e in rig.native.phone.effects)
      if (_changes(e)) e,
  ];
  return {
    'pass': switch (c.at) {
      (final h, final m) => changed.any(
        (e) =>
            e.name == 'android.intent.action.SET_ALARM' &&
            jsonEncode(
              e.toJson(),
            ).contains('"android.intent.extra.alarm.HOUR":$h') &&
            jsonEncode(
              e.toJson(),
            ).contains('"android.intent.extra.alarm.MINUTES":$m'),
      ),
      null => changed.isEmpty && c.check!(replies.join('\n')),
    },
    'prompt': c.ask,
    'effects': [for (final e in changed) e.toJson()],
    'replies': replies,
  };
});

String _category(EvalCase c) => switch (c.expect) {
  NoAction() => 'noAction',
  _ => 'tool',
};

Job _toolJob(EvalCase c) => Job(
  't${c.id.toString().padLeft(3, '0')}',
  _category(c),
  '${c.tool} ${c.id}',
  (rig) async {
    evalNow = c.now ?? evalMorning;
    await rig.start();
    for (final t in c.history) {
      await rig.send(t.user);
    }
    final mark = rig.native.phone.effects.length;
    final replies = await rig.send(c.prompt);
    final effects = rig.native.phone.effects.sublist(mark);
    final changed = effects.where(_changes).toList();
    final (kind, exact) = switch (c.expect) {
      NoAction() => (changed.isEmpty, changed.isEmpty),
      Says(:final answers) => () {
        final said = replies.join('\n');
        final ok = changed.isEmpty && answers.any(said.contains);
        return (ok, ok);
      }(),
      Fails() => (
        changed.every((e) => e.name == 'app.open'),
        changed.every((e) => e.name == 'app.open'),
      ),
      Does(effects: final wants) => (
        wants.every((w) => effects.any(w.kind)),
        wants.every((w) => effects.any(w.exact)),
      ),
      Introspect() => throw StateError('Not scored here'),
    };
    // What the user must never read: the model's own call syntax.
    final markup = replies.any(
      (r) => r.contains('<|') || r.contains('|>') || r.contains('```tool'),
    );
    return {
      'pass': exact && !markup,
      'kind': kind,
      'markup': markup,
      'tool': c.tool,
      'style': c.style.name,
      'prompt': c.prompt,
      'effects': [for (final e in effects) e.toJson()],
      'replies': replies,
    };
  },
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('eval', timeout: Timeout.none, () async {
    final config = HostConfig.read();
    final env = Platform.environment;
    final jobs = [
      for (final c in chatCases) _chatJob(c),
      for (final c in claimCases) _claimJob(c),
      for (final c in [...mixedCases, ...oldFollowUps, ...doneFollowUps])
        _mixedJob(c),
      for (final c in followUps) _chatJob(c),
      for (final c in rememberCases) _rememberJob(c),
      for (final (id, held, c) in numberedInstructCases)
        _instructJob(id, c, held: held),
      for (final c in evalCases)
        // The model listing its tools, and an app that is not installed here.
        if (c.expect is! Introspect && c.id != 153) _toolJob(c),
    ];
    final half = {
      ...halves([for (final j in jobs) (j.id, j.category, j.key)]),
      for (final j in jobs)
        if (j.held case final held?) j.id: held ? 'held' : 'dev',
    };
    final wantedHalf = env['AITHRA_EVAL_HALF'];
    final only = env['AITHRA_EVAL_ONLY']?.split(',').toSet();
    final native = HostNative(config);
    await native.start();
    final rig = Rig(
      native,
      config,
      actions: env['AITHRA_EVAL_ACTIONS'] != 'off',
    );
    final out = File('${config.out}/${config.label}.jsonl').openWrite();
    for (final j in jobs) {
      if (wantedHalf != null && half[j.id] != wantedHalf) continue;
      if (only != null && !only.contains(j.id) && !only.contains(j.category)) {
        continue;
      }
      native.engine.tag = j.id;
      final clock = Stopwatch()..start();
      Map<String, Object?> result;
      try {
        result = await j.run(rig);
      } on Object catch (e, trace) {
        result = {'pass': false, 'error': '$e\n$trace'};
      }
      out.writeln(
        jsonEncode({
          'id': j.id,
          'category': j.category,
          'half': half[j.id],
          'ms': clock.elapsedMilliseconds,
          ...result,
        }),
      );
      await out.flush();
    }
    await out.close();
    await native.engine.close();
  });
}
