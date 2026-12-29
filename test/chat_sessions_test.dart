import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:aithra/src/assistant.dart';
import 'package:aithra/src/calibration/calibration.dart';
import 'package:aithra/src/chat/chat_models.dart';
import 'package:aithra/src/chat/chat_session.dart';
import 'package:aithra/src/chat/chat_sessions.dart';
import 'package:aithra/src/chat/chat_store.dart';
import 'package:aithra/src/chat/context_builder.dart';
import 'package:aithra/src/chat/reply_queue.dart';
import 'package:aithra/src/data/settings_store.dart';
import 'package:aithra/src/data/vault.dart';
import 'package:aithra/src/engine/engine_service.dart';
import 'package:aithra/src/memory/memory_keeper.dart';
import 'package:aithra/src/memory/memory_store.dart';
import 'package:aithra/src/memory/profile.dart';
import 'package:aithra/src/memory/recall_index.dart';
import 'package:aithra/src/memory/remember.dart';
import 'package:aithra/src/models/catalog.dart';
import 'package:aithra/src/models/model_manager.dart';
import 'package:aithra/src/platform/native.dart';
import 'package:aithra/src/tools/phone_areas.dart';
import 'package:aithra/src/tools/tool_run.dart';
import 'package:aithra/src/tools/tool_kit.dart';
import 'package:aithra/src/ui/widgets/home_star_card.dart';
import 'package:aithra/src/updates.dart';
import 'package:core_star/core_star.dart';
import 'package:core_update/core_update.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_replies.dart';

class MemVault extends Vault {
  MemVault() : super('/dev/null', Uint8List(32));
  final Map<String, Object?> docs = {};

  @override
  Future<Object?> read(String name) async => docs[name];

  @override
  Future<void> write(String name, Object? value) async =>
      docs[name] = jsonDecode(jsonEncode(value));
}

/// A store and engine in memory. Chat replies stream only when the test
/// says so ([finish]); background generations (titles, memory) answer at
/// once with [backgroundReply].
class FakeNative extends NativeBridge with FakeReplies {
  FakeNative._(this._events)
    : super(channel: const MethodChannel('fake'), events: _events.stream);
  factory FakeNative() => FakeNative._(StreamController.broadcast());

  final StreamController<Object?> _events;
  var notificationAsks = 0;

  @override
  Future<void> askNotificationsOnce() async => notificationAsks++;

  final conversations = <String, Map<String, Object?>>{};
  final messages = <String, List<Map<String, Object?>>>{};
  var _nextId = 1;

  /// Chat replies started and not yet finished, oldest first.
  final List<(int, List<EngineTurn>, Completer<Map<String, Object?>>)> replies =
      [];
  final List<List<EngineTurn>> background = [];
  String Function(List<EngineTurn>) backgroundReply = (_) => '{}';

  /// When set, background generations end only once it completes.
  Completer<void>? backgroundGate;

  static bool _isChat(List<EngineTurn> turns) =>
      turns.first.role == 'system' &&
      turns.first.text.startsWith('You are Aithra');

  /// Streams [text] as the oldest running reply and ends it, after
  /// [decodeTokens] tokens.
  void finish(
    String text, {
    bool cancelled = false,
    int? decodeTokens,
    bool contextFull = false,
    int? promptTokens,
    List<Map<String, Object?>> toolCalls = const [],
  }) {
    final (id, _, done) = replies.removeAt(0);
    _events.add({'type': 'token', 'requestId': id, 'text': text});
    done.complete({
      'toolCalls': toolCalls,
      'unreadableCalls': const <Object?>[],
      'cancelled': cancelled,
      'decodeTokens': decodeTokens,
      'contextFull': contextFull,
      'promptTokens': ?promptTokens,
      'reusedTokens': 0,
    });
  }

  /// The calls the model writes for what a reply hands over.
  List<Map<String, Object?>> written = const [];

  /// The launcher labels the phone's apps have (open_app lists them).
  List<String> appLabels = ['Clock', 'Maps'];

  @override
  Future<List<String>> toolApps() async => appLabels;

  @override
  Future<List<Map<String, Object?>>> toolProviders() async => const [];

  @override
  Future<List<String>> toolProviderPackages() async => const [];

  /// The tool declarations each chat reply was sent with.
  final List<String?> declaredTools = [];

  /// The context the engine reports it loaded with.
  int loadedContext = 8192;

  /// Streams [text] as the oldest running reply, which goes on.
  void stream(String text) => _events.add({
    'type': 'token',
    'requestId': replies.first.$1,
    'text': text,
  });

  /// The Stop of the notification shown while the user is away.
  void stopFromNotification() => _events.add({'type': 'reply', 'kind': 'stop'});

  /// The app leaving the screen or coming back to it.
  void setVisible(bool visible) =>
      _events.add({'type': 'visibility', 'visible': visible});

  /// Whether each chat reply asked the engine to keep its state.
  final List<bool> keptContext = [];

  /// Truncations as (conversation, from seq, archive).
  final List<(String, int, bool)> truncations = [];

  @override
  Future<void> dbTruncate(
    String convId,
    int fromSeq, {
    List<String> keepImages = const [],
    List<String> keepDocs = const [],
    bool archive = false,
  }) async {
    truncations.add((convId, fromSeq, archive));
    messages[convId]!.removeWhere((m) => (m['seq']! as int) >= fromSeq);
  }

  /// The messages each edit moved out of the live chat, oldest branch first.
  final List<List<Map<String, Object?>>> archivedBranches = [];

  @override
  Future<void> dbBranchFrom(String convId, int seq) async {
    final live = messages[convId]!;
    archivedBranches.add([
      for (final m in live)
        if ((m['seq']! as int) >= seq) m,
    ]);
    live.removeWhere((m) => (m['seq']! as int) >= seq);
  }

  @override
  Future<void> dbSetStats(int id, String stats) async {
    for (final m in messages.values.expand((l) => l)) {
      if (m['id'] == id) m['stats'] = stats;
    }
  }

  @override
  Future<void> dbUpdateMessage(int id, String content, String? stats) async {
    for (final list in messages.values) {
      for (final m in list) {
        if (m['id'] == id) {
          m['content'] = content;
          m['stats'] = stats;
        }
      }
    }
  }

  @override
  Future<List<Map<String, Object?>>> documentsOf(String convId) async => [];

  /// Library passages, best first, as native search would return them.
  List<Map<String, Object?>> libraryRows = [];
  final List<({int offset, int limit})> librarySearches = [];

  @override
  Future<List<Map<String, Object?>>> searchLibrary(
    String? modelPath,
    String query, {
    required int offset,
    required int limit,
  }) async {
    librarySearches.add((offset: offset, limit: limit));
    return libraryRows.skip(offset).take(limit).toList();
  }

  final List<Map<String, Object?>> stored = [];

  @override
  Future<void> putCitations(int msgId, List<Map<String, Object?>> cites) async {
    for (final c in cites) {
      final row = libraryRows.firstWhere((r) => r['docId'] == c['docId']);
      stored.add({
        'msgId': msgId,
        'docId': c['docId'],
        'ord': c['ord'] ?? 0,
        'page': c['page'] ?? row['page'],
        'name': row['name'],
        'inLibrary': true,
      });
    }
  }

  @override
  Future<List<Map<String, Object?>>> citations(String convId) async => stored;
  @override
  Future<List<Map<String, Object?>>> dbActions(String convId) async => [];
  @override
  Future<void> dbPutActions(int msgId, List<String> calls) async {}
  @override
  Future<void> dbUpdateAction(int msgId, int ord, String data) async {}

  @override
  Future<Map<String, Object?>> load({
    required String runtime,
    required String path,
    required String backend,
    required int? threads,
    required bool vision,
    required int? maxTokens,
    required int contextSize,
    required bool drafts,
  }) async => {
    'contextSize': loadedContext,
    'loadMs': 1.0,
    'peakRssMb': 1.0,
    'peakOwnedMb': 1.0,
    'cacheWrittenMb': 0.0,
  };

  /// What the engine was given ahead of a reply.
  final List<List<EngineTurn>> prepared = [];

  @override
  Future<void> prepare({
    required List<EngineTurn> turns,
    required double temperature,
    required int topK,
    required double topP,
    required String? tools,
    required bool reuse,
  }) async => prepared.add(turns);

  @override
  Future<Map<String, Object?>> generate({
    required int requestId,
    required List<EngineTurn> turns,
    required int? maxTokens,
    required double temperature,
    required int topK,
    required double topP,
    required bool ignoreEos,
    bool keepContext = false,
    bool reuse = true,
    bool background = false,
    bool thinking = false,
    bool holdOpening = false,
    String? tools,
  }) {
    // A one-token run measures a prompt's tokens (as a real engine reports
    // them, about 0.3 a byte).
    if (maxTokens == 1) {
      final bytes = turns.fold(0, (n, t) => n + utf8.encode(t.text).length);
      return Future.value({
        'toolCalls': const <Object?>[],
        'unreadableCalls': const <Object?>[],
        'cancelled': false,
        'stopped': false,
        'promptTokens': (bytes * 0.3).round(),
      });
    }
    if (!_isChat(turns)) {
      this.background.add(turns);
      final gate = backgroundGate;
      void answer() => _events.add({
        'type': 'token',
        'requestId': requestId,
        'text': backgroundReply(turns),
      });
      if (gate == null) {
        answer();
        return Future.value({
          'toolCalls': turns.first.text.startsWith('You carry out')
              ? written
              : const <Object?>[],
          'unreadableCalls': const <Object?>[],
          'cancelled': false,
          'stopped': false,
        });
      }
      return gate.future.then((_) {
        answer();
        return {
          'toolCalls': const <Object?>[],
          'unreadableCalls': const <Object?>[],
          'cancelled': false,
          'stopped': false,
        };
      });
    }
    final done = Completer<Map<String, Object?>>();
    keptContext.add(keepContext);
    declaredTools.add(tools);
    replies.add((requestId, turns, done));
    return done.future;
  }

  @override
  Future<void> cancel(int requestId) async {
    final i = replies.indexWhere((r) => r.$1 == requestId);
    if (i < 0) return;
    replies.removeAt(i).$3.complete({
      'toolCalls': const <Object?>[],
      'unreadableCalls': const <Object?>[],
      'cancelled': true,
      'stopped': false,
    });
  }

  /// Whether the model has a tokenizer (llama.cpp): counts are about 0.3 a
  /// byte, and every count request is recorded.
  bool tokenizer = false;
  final List<List<EngineTurn>> countRequests = [];

  @override
  Future<({List<int>? counts, int? overhead})> countTokens(
    List<EngineTurn> turns,
  ) async {
    if (!tokenizer) return (counts: null, overhead: null);
    countRequests.add(turns);
    return (
      counts: [
        for (final t in turns) (utf8.encode(t.text).length * 0.3).ceil(),
      ],
      overhead: 12,
    );
  }

  @override
  Future<List<Map<String, Object?>>> listModelFiles() async => [
    {
      'path': '/models/${_e2b.fileName}',
      'name': _e2b.fileName,
      'size': _e2b.sizeBytes,
    },
  ];

  @override
  Future<List<Map<String, Object?>>> queryDownloads() async => [];

  @override
  Future<({int indexed, int total})> dbVectorStatus() async =>
      (indexed: 0, total: 0);

  @override
  Future<Map<String, Object?>> storageInfo() async => {'freeBytes': 1 << 34};

  Map<String, Object?> _row(String id) {
    final list = messages[id]!;
    final last = list.isEmpty ? null : list.last;
    return {
      ...conversations[id]!,
      'messageCount': list.length,
      'preview': last?['content'],
      'previewRole': last?['role'],
    };
  }

  @override
  Future<List<Map<String, Object?>>> dbConversations(
    int offset,
    int limit,
  ) async => [
    for (final id in conversations.keys.toList().reversed) _row(id),
  ].skip(offset).take(limit).toList();

  @override
  Future<Map<String, Object?>?> dbConversation(String id) async =>
      conversations.containsKey(id) ? _row(id) : null;

  @override
  Future<void> dbCreateConversation(
    String id,
    String title,
    int now, {
    bool private = false,
    bool direct = false,
    bool searchLibrary = false,
  }) async {
    conversations[id] = {
      'id': id,
      'title': title,
      'created': now,
      'updated': now,
      'pinned': false,
      'summary': null,
      'summarizedUpto': 0,
      'draft': null,
      'scroll': 0.0,
      'private': private,
      'direct': direct,
      'searchLibrary': searchLibrary,
    };
    messages[id] = [];
  }

  @override
  Future<void> dbUpdateConversation(
    String id,
    Map<String, Object?> fields,
  ) async => conversations[id]?.addAll(fields);

  @override
  Future<void> dbDeleteConversation(String id) async {
    conversations.remove(id);
    messages.remove(id);
  }

  /// Images stored by id, and every full image read back.
  final Map<String, Uint8List> images = {};
  final List<String> imageReads = [];

  @override
  Future<void> dbPutImage(String id, Uint8List jpeg) async => images[id] = jpeg;

  @override
  Future<Uint8List?> dbImage(String id, {required bool thumb}) async {
    imageReads.add(id);
    return images[id];
  }

  @override
  Future<Map<String, Object?>> dbAddMessage({
    required String convId,
    required String role,
    required String content,
    required List<String> images,
    required String? stats,
    required int now,
  }) async {
    final list = messages[convId];
    if (list == null) throw StateError('No chat $convId');
    final seq = list.isEmpty
        ? 0
        : list.map((m) => m['seq']! as int).reduce(math.max) + 1;
    final id = _nextId++;
    list.add({
      'id': id,
      'seq': seq,
      'role': role,
      'content': content,
      'images': images,
      'created': now,
      'stats': stats,
      'version': 0,
      'versionCount': 1,
    });
    return {'id': id, 'seq': seq, 'version': 0, 'versionCount': 1};
  }

  @override
  Future<List<Map<String, Object?>>> dbMessages(
    String convId,
    int beforeSeq,
    int limit,
  ) async => [
    for (final m in (messages[convId] ?? const []).reversed)
      if ((m['seq']! as int) < beforeSeq) Map.of(m),
  ].take(limit).toList();

  @override
  Future<List<Map<String, Object?>>> dbMessageRange(
    String convId,
    int fromSeq,
    int toSeq,
  ) async => [
    for (final m in messages[convId] ?? const [])
      if ((m['seq']! as int) >= fromSeq && (m['seq']! as int) < toSeq)
        Map.of(m),
  ];

  @override
  Future<void> dbSetTokens(Map<int, int> counts, String model) async {}

  @override
  Future<List<Map<String, Object?>>> dbSearch(String query, int limit) async =>
      [
        for (final id in conversations.keys)
          if ((conversations[id]!['title']! as String).toLowerCase().contains(
            query.toLowerCase(),
          ))
            _row(id),
      ];

  @override
  Future<List<Map<String, Object?>>> dbSearchText(
    String query,
    int limit,
  ) async => [
    for (final id in conversations.keys)
      for (final m in messages[id]!.reversed.take(1))
        if ((m['content']! as String).toLowerCase().contains(
          query.toLowerCase(),
        ))
          {..._row(id), 'snippet': m['content'], 'seq': m['seq']},
  ];
}

ModelSpec get _e2b => catalog.firstWhere((m) => m.id == 'gemma4-e2b');

class _MemoryStarStore implements StarStore {
  String? _value;
  @override
  Future<String?> read() async => _value;
  @override
  Future<void> write(String value) async => _value = value;
}

class _NoUpdates implements IUpdateService {
  @override
  Future<UpdateCheck> check() async => const UpToDate();
  @override
  Future<bool> openDownload(UpdateInfo info) async => true;
}

class Harness {
  Harness._(
    this.native,
    this.sessions,
    this.store,
    this.memories,
    this.settings,
    this.assistant,
  );

  final FakeNative native;
  final SettingsStore settings;
  final Assistant assistant;
  final ChatSessions sessions;
  final ChatStore store;
  final MemoryStore memories;

  static Future<Harness> start({
    bool measured = true,
    bool tools = false,
    int loadedContext = 8192,
    List<String>? appLabels,
    DateTime Function() clock = DateTime.now,
  }) async {
    final native = FakeNative()
      ..loadedContext = loadedContext
      ..appLabels = appLabels ?? const ['Clock', 'Maps'];
    final vault = MemVault();
    final settings = SettingsStore(vault)
      ..onboarded = true
      ..actionsEnabled = tools
      ..selectedModelId = _e2b.id
      // What a Gemma tokenizer measured on a real phone, so the full
      // built-in prompt fits its budget as it does once a model has run.
      ..tokensPerByte.addAll({if (measured) _e2b.id: 0.3})
      ..calibrations[_e2b.id] = Calibration(
        modelId: _e2b.id,
        fileSize: _e2b.sizeBytes,
        chosenBackend: 'cpu',
        finishedAt: DateTime(2026),
        results: const [],
      );
    final engine = EngineService(native);
    final models = ModelManager(native, runsLlama: true);
    await models.refresh();
    final recall = RecallIndex(native: native, engine: engine, models: models);
    final memories = MemoryStore(vault);
    final store = ChatStore(native, searchMessages: recall.search);
    final assistant = Assistant(
      engine: engine,
      models: models,
      settings: settings,
    );
    await memories.load();
    final keeper = MemoryKeeper(
      native: native,
      engine: engine,
      memories: memories,
      models: models,
      settings: settings,
    );
    final queue = ReplyQueue();
    final toolKit = ToolKit(native, settings, embedder: () => null);
    final sessions = ChatSessions(
      store: store,
      create: (c) => ChatSession(
        native: native,
        assistant: assistant,
        store: store,
        keeper: keeper,
        recall: recall,
        queue: queue,
        tools: tools ? toolKit : null,
        conversation: c,
        clock: clock,
      ),
    );
    return Harness._(native, sessions, store, memories, settings, assistant);
  }

  /// Lets every pending future and microtask run.
  Future<void> settle() async {
    for (var i = 0; i < 20; i++) {
      await pumpEventQueue();
    }
  }

  List<String> contents(String convId) => [
    for (final m in native.messages[convId]!) m['content']! as String,
  ];

  Future<ConversationInfo> info(String convId) async =>
      ConversationInfo.fromMap((await native.dbConversation(convId))!);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('notification permission', () {
    test('sending asks for it without waiting on the answer', () async {
      final h = await Harness.start();
      unawaited(h.sessions.current.send('Hello', const []));
      await h.settle();
      expect(h.native.notificationAsks, 1);
      expect(h.native.replies, hasLength(1));
    });
  });

  group('reply queue', () {
    test('grants the engine in order and skips withdrawn replies', () async {
      final q = ReplyQueue();
      final order = <String>[];
      expect(await q.acquire('a'), isTrue);
      final b = q.acquire('b').then((ok) => order.add('b $ok'));
      final c = q.acquire('c').then((ok) => order.add('c $ok'));
      final d = q.acquire('d').then((ok) => order.add('d $ok'));
      q.withdraw('c');
      await pumpEventQueue();
      expect(order, ['c false']);
      q.release('a');
      await b;
      q.release('b');
      await Future.wait([c, d]);
      expect(order, ['c false', 'b true', 'd true']);
      expect(q.busy, isTrue);
      q.release('d');
      expect(q.busy, isFalse);
    });
  });

  group('generation continuity', () {
    test('a reply keeps going and is saved to its own chat after the user '
        'starts another', () async {
      final h = await Harness.start();
      final a = h.sessions.current;
      unawaited(a.send('Explain tides', const []));
      await h.settle();
      expect(h.native.replies, hasLength(1));
      final aId = a.conversation!.id;

      h.sessions.startNew();
      expect(h.sessions.current, isNot(same(a)));
      expect(h.sessions.replying(aId), isTrue);
      expect(a.phase, ReplyPhase.preparing);

      h.native.finish('The moon pulls the sea.');
      await h.settle();
      expect(h.contents(aId), ['Explain tides', 'The moon pulls the sea.']);
      expect(h.sessions.replying(aId), isFalse);
    });

    test('a blank reply is asked for once more, and a second one is an error '
        'and not silence', () async {
      final h = await Harness.start();
      final a = h.sessions.current;
      unawaited(a.send('Hello', const []));
      await h.settle();
      h.native.finish('');
      await h.settle();
      expect(a.error, isNull);
      h.native.finish('Hi there.');
      await h.settle();
      expect(a.error, isNull);
      expect(a.messages.first.content, 'Hi there.');

      unawaited(a.send('And now?', const []));
      await h.settle();
      h.native.finish(' ');
      await h.settle();
      h.native.finish('');
      await h.settle();
      expect(h.native.replies, isEmpty);
      expect(a.busy, isFalse);
      expect(a.error, contains('Try again'));
    });

    test('a chat outlasts the screen that shows it, which fades out after '
        'another is opened', () async {
      final h = await Harness.start();
      final a = h.sessions.current..show();
      unawaited(a.send('Explain tides', const []));
      await h.settle();
      h.native.finish('The moon pulls the sea.');
      await h.settle();

      h.sessions.startNew();
      await h.settle();
      void listener() {}
      a
        ..addListener(listener)
        ..removeListener(listener)
        ..hide();
      await h.settle();
      expect(() => a.addListener(listener), throwsFlutterError);
    });

    test('coming back to a chat that is still replying shows the same '
        'session, still streaming', () async {
      final h = await Harness.start();
      final a = h.sessions.current;
      unawaited(a.send('Write a poem', const []));
      await h.settle();
      final aInfo = await h.info(a.conversation!.id);

      h.sessions.startNew();
      h.sessions.open(aInfo);
      expect(h.sessions.current, same(a));
      expect(a.busy, isTrue);
      h.native.finish('Roses.');
      await h.settle();
      expect(a.messages.first.content, 'Roses.');
    });

    test('a message sent in another chat waits its turn, shows as queued, '
        'and starts when the first reply ends', () async {
      final h = await Harness.start();
      final a = h.sessions.current;
      unawaited(a.send('First question', const []));
      await h.settle();

      h.sessions.startNew();
      final b = h.sessions.current;
      unawaited(b.send('Second question', const []));
      await h.settle();
      final bId = b.conversation!.id;
      expect(b.phase, ReplyPhase.queued);
      expect(h.sessions.queued(bId), isTrue);
      expect(h.native.replies, hasLength(1));

      h.native.finish('First answer.');
      await h.settle();
      expect(b.phase, isNot(ReplyPhase.queued));
      expect(h.native.replies, hasLength(1));
      expect(h.native.replies.single.$2.last.text, 'Second question');

      h.native.finish('Second answer.');
      await h.settle();
      expect(h.contents(a.conversation!.id).last, 'First answer.');
      expect(h.contents(bId).last, 'Second answer.');
    });

    test('Stop on a queued reply takes it out of the line; Stop on the '
        'running one leaves the queued one alone', () async {
      final h = await Harness.start();
      final a = h.sessions.current;
      unawaited(a.send('One', const []));
      await h.settle();
      h.sessions.startNew();
      final b = h.sessions.current;
      unawaited(b.send('Two', const []));
      await h.settle();

      await b.stop();
      await h.settle();
      expect(b.busy, isFalse);
      expect(a.busy, isTrue);
      h.native.finish('Answer one.');
      await h.settle();
      expect(h.native.replies, isEmpty);

      unawaited(b.retry());
      await h.settle();
      h.sessions.startNew();
      final c = h.sessions.current;
      unawaited(c.send('Three', const []));
      await h.settle();
      expect(c.phase, ReplyPhase.queued);
      await b.stop();
      await h.settle();
      expect(c.phase, isNot(ReplyPhase.queued));
      expect(h.native.replies.single.$2.last.text, 'Three');
    });

    test('deleting a chat that is replying stops it and leaves nothing '
        'behind', () async {
      final h = await Harness.start();
      final a = h.sessions.current;
      unawaited(a.send('Doomed', const []));
      await h.settle();
      final aId = a.conversation!.id;

      await h.sessions.delete(aId);
      await h.settle();
      expect(h.native.conversations, isNot(contains(aId)));
      expect(h.native.messages, isNot(contains(aId)));
      expect(h.sessions.current.conversation, isNull);
      expect(h.sessions.replying(aId), isFalse);
    });

    test('an empty new chat is not stored until its first message', () async {
      final h = await Harness.start();
      h.sessions.startNew();
      h.sessions.startNew();
      expect(h.native.conversations, isEmpty);
      unawaited(h.sessions.current.send('Hi', const []));
      await h.settle();
      expect(h.native.conversations, hasLength(1));
    });
  });

  group('profile memory', () {
    const stated =
        '{"facts": [{"kind": "stated", "quote": "I just moved to Bergen"}]}';

    bool isGate(List<EngineTurn> t) =>
        t.first.text.contains('should know in future');
    bool isRewrite(List<EngineTurn> t) =>
        t.first.text.contains('You keep a short profile');

    test('a fact the user states is filed into its section, with a hint '
        'that can undo it', () async {
      final h = await Harness.start();
      h.native.backgroundReply = (turns) => isGate(turns)
          ? stated
          : isRewrite(turns)
          ? '{"section": "about", "items": ["Lives in Bergen"]}'
          : '{"title": "Moving"}';
      final a = h.sessions.current;
      unawaited(a.send('I just moved to Bergen', const []));
      await h.settle();
      h.native.finish('Welcome to Bergen!');
      await h.settle();
      expect(h.memories.section(ProfileSection.about).map((i) => i.text), [
        'Lives in Bergen',
      ]);
      final update = a.memoryUpdates[a.messages.first.seq]!;
      expect(await h.memories.undo(update.single), isTrue);
      expect(h.memories.count, 0);
    });

    test('the gate reads only the user\'s message, never the reply', () async {
      final h = await Harness.start();
      h.native.backgroundReply = (_) => '{"facts": []}';
      unawaited(h.sessions.current.send('What watch am I wearing?', const []));
      await h.settle();
      h.native.finish('It looks like a Casio F-91W.');
      await h.settle();
      final gate = h.native.background.where(isGate).single;
      expect(gate.last.text, contains('What watch am I wearing?'));
      expect(gate.map((t) => t.text).join(), isNot(contains('Casio')));
      expect(h.native.background.where(isRewrite), isEmpty);
      expect(h.memories.count, 0);
      expect(h.sessions.current.memoryUpdates, isEmpty);
    });

    test(
      'only About and Preferences go into the chat, in section order',
      () async {
        final h = await Harness.start();
        await h.memories.add(ProfileSection.projects, 'Building a shed');
        await h.memories.add(ProfileSection.about, "User's name is Sam");
        await h.memories.add(
          ProfileSection.preferences,
          'Prefers metric units',
        );
        unawaited(h.sessions.current.send('Hi', const []));
        await h.settle();
        final system = h.native.replies.single.$2.first.text;
        final name = system.indexOf("- User's name is Sam");
        final metric = system.indexOf('- Prefers metric units');
        expect(name, greaterThan(0));
        expect(name, lessThan(metric));
        // Topics ride along only when a message is about them.
        expect(system, isNot(contains('Building a shed')));
        h.native.finish('Hello Sam.');
        await h.settle();
      },
    );

    test('a private chat is stored private and neither uses nor learns '
        'memory', () async {
      final h = await Harness.start();
      await h.memories.add(ProfileSection.about, "User's name is Sam");
      h.native.backgroundReply = (turns) => isGate(turns) ? stated : '{}';
      final a = h.sessions.current;
      await a.setPrivate(true);
      expect(a.skipMemory, isTrue);
      unawaited(a.send('I just moved to Bergen', const []));
      await h.settle();
      expect((await h.info(a.conversation!.id)).private, isTrue);
      expect(h.native.replies.single.$2.first.text, isNot(contains('Sam')));
      h.native.finish('Nice.');
      await h.settle();
      expect(h.native.background.where(isGate), isEmpty);
      expect(h.memories.count, 1);
    });
  });

  group('engine context', () {
    test('chat replies keep the engine state and send a stable system '
        'turn', () async {
      final h = await Harness.start();
      final a = h.sessions.current;
      unawaited(a.send('First', const []));
      await h.settle();
      final firstSystem = h.native.replies.single.$2.first.text;
      h.native.finish('One.');
      await h.settle();
      unawaited(a.send('Second', const []));
      await h.settle();
      final turns = h.native.replies.single.$2;
      expect(turns.first.text, firstSystem);
      expect(
        [for (final t in turns) t.text],
        [firstSystem, 'First', 'One.', 'Second'],
      );
      expect(h.native.keptContext, [true, true]);
    });

    test('a chat of 70 messages goes on by itself: older ones become notes, '
        'and the engine holds what the next message follows', () async {
      final h = await Harness.start(loadedContext: 4096);
      h.native.backgroundReply = (turns) => RegExp(
        r'code\d+',
      ).allMatches(turns.last.text).map((m) => m[0]).join(' ');
      final a = h.sessions.current;
      String filler(int i) => 'word$i ' * 45;
      for (var i = 0; i < 35; i++) {
        final sent = a.send('Note code$i. ${filler(i)}', const []);
        await h.settle();
        expect(a.error, isNull, reason: 'message ${2 * i}');
        final turns = h.native.replies.single.$2;
        // Everything said so far is there, in notes or word for word.
        final prompt = turns.map((t) => t.text).join(' ').split(RegExp(r'\W+'));
        for (var c = 0; c <= i; c++) {
          expect(prompt, contains('code$c'), reason: 'message ${2 * i}');
        }
        // The question follows exactly what the engine was given ahead.
        if (i > 0) {
          expect(
            [for (final t in turns.take(turns.length - 1)) t.text],
            [for (final t in h.native.prepared.last) t.text],
          );
        }
        h.native.finish('Noted. ${filler(i)}');
        await sent;
        await h.settle();
      }
      final info = await h.info(a.conversation!.id);
      expect(info.summarizedUpto, greaterThan(0));
      expect(h.contents(a.conversation!.id), hasLength(70));
    });
  });

  test('a call made while acting is off says so and offers to turn it '
      'on', () async {
    final h = await Harness.start();
    final a = h.sessions.current;
    final sent = a.send('Set an alarm for 7:15', const []);
    await h.settle();
    h.native.finish(
      '',
      toolCalls: const [
        {
          'name': 'use_phone',
          'arguments': {'part': 'alarm', 'request': 'Set an alarm for 7:15'},
        },
      ],
    );
    await sent;
    await h.settle();
    expect(a.error, 'Acting on your phone is turned off.');
    expect(a.errorAction, ErrorAction.actOnPhone);
    expect(h.contents(a.conversation!.id), ['Set an alarm for 7:15']);
  });

  group('photos', () {
    test(
      'the prompt names stored photos by id; their bytes stay native',
      () async {
        final h = await Harness.start();
        final a = h.sessions.current;
        unawaited(
          a.send('What is this?', [
            PendingImage(Uint8List.fromList([1, 2, 3])),
          ]),
        );
        await h.settle();
        h.native.finish('A cat.');
        await h.settle();
        unawaited(a.send('And its name?', const []));
        await h.settle();
        final turns = h.native.replies.single.$2;
        final photo = h.native.images.keys.single;
        expect(
          [for (final t in turns) t.imageIds],
          [
            const <String>[],
            [photo],
            const <String>[],
            const <String>[],
          ],
        );
        expect(turns.every((t) => t.images.isEmpty), isTrue);
        expect(h.native.imageReads, isEmpty);
        h.native.finish('Tom.');
        await h.settle();
      },
    );
  });

  group('token counts', () {
    test('a reply on a model with a tokenizer counts its prompt in one '
        'engine request', () async {
      final h = await Harness.start();
      h.native.tokenizer = true;
      final a = h.sessions.current;
      for (final (ask, answer) in [
        ('First question', 'First answer.'),
        ('Second question', 'Second answer.'),
      ]) {
        unawaited(a.send(ask, const []));
        await h.settle();
        h.native.finish(answer);
        await h.settle();
      }
      h.native.countRequests.clear();
      unawaited(a.send('Third question', const []));
      await h.settle();
      final turns = h.native.replies.single.$2;
      expect(h.native.countRequests, hasLength(1));
      expect(
        [for (final t in turns.skip(1)) t.text],
        [
          'First question',
          'First answer.',
          'Second question',
          'Second answer.',
          'Third question',
        ],
      );
      h.native.finish('Third answer.');
      await h.settle();
    });
  });

  group('the first reply on a model whose tokens were never measured', () {
    test(
      'measures the real system message first, so it gets the full '
      'instructions and the tier does not change on the next reply',
      () async {
        final h = await Harness.start(measured: false);
        final a = h.sessions.current;
        unawaited(a.send('Hello', const []));
        await h.settle();
        expect(
          h.native.replies.single.$2.first.text,
          contains('How to answer'),
        );
        h.native.finish('Hi.');
        await h.settle();
        unawaited(a.send('And again', const []));
        await h.settle();
        expect(
          h.native.replies.single.$2.first.text,
          contains('How to answer'),
        );
        h.native.finish('Again.');
        await h.settle();
      },
    );
  });

  group('phone actions', () {
    // A Pixel 8 with a phone's worth of apps.
    final manyApps = [for (var i = 0; i < 150; i++) 'Installed app $i'];

    test('are declared to the engine when the context holds them', () async {
      final h = await Harness.start(
        tools: true,
        loadedContext: 32000,
        appLabels: manyApps,
      );
      final a = h.sessions.current;
      unawaited(a.send('Set an alarm for 7am', const []));
      await h.settle();
      expect(h.native.declaredTools.single, contains(phoneToolName));
      expect(h.native.replies.single.$2.first.text, contains(PhoneOffer.note));
      h.native.finish('Done.');
      await h.settle();
      expect(a.notices, isEmpty);
    });

    test('two turns with different requests declare byte-identical tools, '
        'so the engine keeps what it prefilled', () async {
      final h = await Harness.start(tools: true, loadedContext: 32000);
      final a = h.sessions.current;
      unawaited(a.send('Set an alarm for 7am', const []));
      await h.settle();
      h.native.finish('Done.');
      await h.settle();
      unawaited(a.send('What is on my calendar on Friday?', const []));
      await h.settle();
      h.native.finish('Nothing.');
      await h.settle();
      expect(h.native.declaredTools, hasLength(2));
      expect(h.native.declaredTools[1], isNotNull);
      expect(h.native.declaredTools[1], h.native.declaredTools[0]);
    });

    test('a prompt carrying declarations does not change the measured '
        'tokens per byte', () async {
      final h = await Harness.start(tools: true, loadedContext: 32000);
      final a = h.sessions.current;
      unawaited(a.send('Set an alarm for 7am', const []));
      await h.settle();
      expect(h.native.declaredTools.single, isNotNull);
      // The engine counts the declarations it prefilled; the text that
      // would be divided by them does not include them.
      h.native.finish('Done.', promptTokens: 6000);
      await h.settle();
      expect(h.settings.tokensPerByte[_e2b.id], 0.3);
    });
  });

  test('replies of this version bring no warning, and what was done is told '
      'once acting is off', () async {
    final h = await Harness.start(tools: true, loadedContext: 32000);
    final a = h.sessions.current;
    h.native.written = [
      {
        'name': 'calculate',
        'arguments': {'expression': '6*7'},
      },
    ];
    final doing = <String>{};
    a.addListener(() => doing.add(a.doing ?? ''));
    unawaited(a.send('What is 6 times 7?', const []));
    await h.settle();
    h.native.finish(
      '',
      toolCalls: const [
        {
          'name': phoneToolName,
          'arguments': {'part': 'calculator', 'request': '6 times 7'},
        },
      ],
    );
    await h.settle();
    // While the call was written, the screen could say what for.
    expect(doing, {'', '6 times 7'});
    expect(a.doing, isNull);
    h.native.finish('It is 42.');
    await h.settle();

    Future<List<EngineTurn>> ask(String text) async {
      unawaited(a.send(text, const []));
      await h.settle();
      return h.native.replies.single.$2;
    }

    await ask('Thanks');
    h.native.finish("You're welcome.");
    await h.settle();
    var turns = await ask('And 6 times 8?');
    expect(turns.last.context, isNot(contains(PhoneOffer.reminder(const []))));
    h.native.finish('48.');
    await h.settle();

    h.settings.update((x) => x.actionsEnabled = false);
    turns = await ask('Set an alarm for 9');
    expect(turns.last.context, isEmpty);
    expect(turns.first.text, contains(PhoneOffer.offNote));
    expect(turns.first.text, contains('42'));
    expect(
      [for (final t in turns.skip(1)) t.text],
      [
        'Thanks',
        "You're welcome.",
        'And 6 times 8?',
        '48.',
        'Set an alarm for 9',
      ],
    );
  });

  group('a chat stored by a version that did not say whether it can act', () {
    Future<Harness> opened(String verdict, {String? stats}) async {
      final h = await Harness.start(tools: true, loadedContext: 32000);
      h.native.backgroundReply = (_) => verdict;
      await h.native.dbCreateConversation('old', 'Old chat', 1);
      for (final (role, text) in [
        ('user', 'Set an alarm for 6:45'),
        ('model', 'Alarm set for 6:45.'),
      ]) {
        await h.native.dbAddMessage(
          convId: 'old',
          role: role,
          content: text,
          images: const [],
          stats: role == 'model' ? stats : null,
          now: 1,
        );
      }
      h.settings.update((x) => x.actionsEnabled = false);
      h.sessions.open(await h.info('old'));
      await h.sessions.current.loadMore();
      return h;
    }

    Future<String> noteOn(Harness h) async {
      unawaited(h.sessions.current.send('Set an alarm for 8', const []));
      await h.settle();
      return h.native.replies.single.$2.last.context;
    }

    for (final (claims, matcher) in [
      (true, contains(PhoneOffer.offReminder(const []))),
      (false, isEmpty),
    ]) {
      test('is warned only where the model finds a claim: $claims', () async {
        final h = await opened('{"did": $claims}');
        await h.assistant.prepare();
        await h.settle();
        expect(h.native.background, isEmpty, reason: 'only read so far');
        h.sessions.current.onWriting();
        await h.settle();
        final judged = h.native.background.length;
        expect(judged, 1);
        expect(h.native.messages['old']!.last['stats'], contains('$claims'));
        expect(await noteOn(h), matcher);
        expect(h.native.background, hasLength(judged));
      });
    }

    test('is judged once the model is ready, if a message was begun '
        'before', () async {
      final h = await opened('{"did": false}');
      h.sessions.current.onWriting();
      await h.settle();
      expect(h.native.background, isEmpty);
      await h.assistant.prepare();
      await h.settle();
      expect(h.native.background, hasLength(1));
    });

    test('keeps its lack of a verdict when its reply is continued', () async {
      final h = await opened('{"did": false}', stats: '{"contextFull": true}');
      final a = h.sessions.current;
      unawaited(a.continueReply());
      await h.settle();
      h.native.backgroundGate = Completer();
      h.native.finish(' It rings once.', decodeTokens: 4);
      await h.settle();
      expect(a.messages.first.stats!.claimsAction, isNull);
    });

    test('is warned until the model has judged it', () async {
      final h = await opened('{"did": false}');
      h.native.backgroundGate = Completer();
      expect(await noteOn(h), contains(PhoneOffer.offReminder(const [])));
    });
  });

  test('a model that hands over again what it was told the outcome of is '
      'not run again', () async {
    final h = await Harness.start(tools: true, loadedContext: 32000);
    final a = h.sessions.current;
    h.native.written = [
      {
        'name': 'calculate',
        'arguments': {'expression': '6*7'},
      },
    ];
    const handoff = {
      'name': phoneToolName,
      'arguments': {'part': 'calculator', 'request': '6 times 7'},
    };
    unawaited(a.send('What is 6 times 7?', const []));
    await h.settle();
    h.native.finish('', toolCalls: const [handoff]);
    await h.settle();
    // The result goes back with the request it answers.
    final told = h.native.replies.single.$2;
    expect(told.map((t) => t.role), ['system', 'user', 'model', 'tool']);
    expect('${told.last.toolResults}', contains('42'));
    h.native.finish('', toolCalls: const [handoff]);
    await h.settle();
    expect(h.native.replies, isEmpty);
    expect(a.busy, isFalse);
    expect(a.actions.values.expand((r) => r), hasLength(1));
  });

  test(
    'in Auto, a tool runs on its own in one reply to a message only',
    () async {
      final h = await Harness.start(tools: true, loadedContext: 32000);
      h.settings.update((x) => x.autoRun = true);
      final a = h.sessions.current;
      Map<String, Object?> sum(int n) => {
        'name': 'calculate',
        'arguments': {'expression': '$n*7'},
      };
      Map<String, Object?> handoff(int n) => {
        'name': phoneToolName,
        'arguments': {'part': 'calculator', 'request': '$n times 7'},
      };
      unawaited(a.send('Sum it all', const []));
      await h.settle();
      h.native.written = [sum(1)];
      h.native.finish('', toolCalls: [handoff(1)]);
      await h.settle();
      h.native.written = [sum(2)];
      h.native.finish('', toolCalls: [handoff(2)]);
      await h.settle();
      // The second waits for a tap, and with it the chain.
      expect(h.native.replies, isEmpty);
      expect(a.busy, isFalse);
      expect([
        for (final r in a.actions.values.expand((r) => r)) r.state,
      ], unorderedEquals([RunState.done, RunState.pending]));
    },
  );

  testWidgets('the star card shows over a new chat only, two weeks in and '
      'with no update offered', (tester) async {
    final h = (await tester.runAsync(Harness.start))!;
    final session = h.sessions.current;
    final updates = UpdateWatcher(service: _NoUpdates(), settings: h.settings);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: HomeStarCard(
            prompt: StarPrompt(
              const StarProject(appName: 'Aithra', owner: 'o', repo: 'r'),
              store: _MemoryStarStore(),
              installTime: () async => DateTime(2026, 12),
              now: () => DateTime(2026, 12, 20),
            ),
            session: session,
            assistant: h.assistant,
            updates: updates,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final card = find.text('Star on GitHub');
    expect(card, findsNothing, reason: 'the update check has not answered');
    await tester.runAsync(updates.checkOnOpen);
    await tester.pumpAndSettle();
    expect(card, findsOneWidget);
    await tester.runAsync(() async {
      unawaited(session.send('Hello', const []));
      await h.settle();
    });
    await tester.pumpAndSettle();
    expect(card, findsNothing);
    await tester.runAsync(() async {
      h.native.finish('Hi.');
      await h.settle();
    });
  });

  group('asked to remember', () {
    const call = {
      'name': 'remember',
      'arguments': {
        'facts': ['Is learning Spanish', 'Sister Sara visits every 2nd Friday'],
      },
    };

    test('the facts are stored before the reply that confirms them, with '
        'acting off', () async {
      final h = await Harness.start();
      final a = h.sessions.current;
      final sent = a.send('Remember my Spanish and my sister', const []);
      await h.settle();
      expect(h.native.declaredTools.last, contains('"remember"'));
      expect(
        h.native.declaredTools.last,
        contains(jsonEncode(PhoneOffer.offDeclaration)),
      );
      h.native.finish('', toolCalls: const [call]);
      await h.settle();
      expect(h.memories.pending.map((p) => p.text), [
        'Is learning Spanish',
        'Sister Sara visits every 2nd Friday',
      ]);
      final told = h.native.replies.single.$2;
      expect(told.map((t) => t.role), ['system', 'user', 'model', 'tool']);
      expect('${told.last.toolResults}', contains('Kept'));
      h.native.finish('I will remember both.');
      await sent;
      expect(a.error, isNull);
      expect(a.actions.values.single.single.outcome!.headline, 'Remembered');
    });

    test('a chat that skips memory does not offer it', () async {
      final h = await Harness.start();
      h.settings.update((x) => x.memoryEnabled = false);
      final a = h.sessions.current;
      unawaited(a.send('Remember my Spanish', const []));
      await h.settle();
      expect(
        h.native.declaredTools.last,
        jsonEncode([PhoneOffer.offDeclaration]),
      );
      expect(
        h.native.replies.single.$2.first.text,
        isNot(contains(Remember.note)),
      );
    });
  });

  group('acting off', () {
    // Every request the engine got in a chat of two messages.
    Future<(List<Object?>, int)> requests(Harness h) async {
      final a = h.sessions.current;
      final seen = <Object?>[];
      for (final said in ['Set an alarm for 7am', 'And what is a prime?']) {
        unawaited(a.send(said, const []));
        await h.settle();
        seen.add([
          h.native.declaredTools.last,
          for (final t in h.native.replies.single.$2) t.toMap(),
        ]);
        h.native.finish('Seven is a prime.');
        await h.settle();
      }
      return (seen, h.native.background.length);
    }

    test('sends exactly what an Aithra without tools sends', () async {
      final at = DateTime(2026, 12, 8, 9);
      final none = await requests(await Harness.start(clock: () => at));
      final off = await Harness.start(tools: true, clock: () => at);
      off.settings.update((x) => x.actionsEnabled = false);
      expect(jsonEncode((await requests(off)).$1), jsonEncode(none.$1));
      final off2 = await Harness.start(tools: true, clock: () => at);
      off2.settings.update((x) => x.actionsEnabled = false);
      expect((await requests(off2)).$2, none.$2);
      final on = await Harness.start(tools: true, clock: () => at);
      expect(jsonEncode((await requests(on)).$1), isNot(jsonEncode(none.$1)));
    });
  });

  group('editing', () {
    test('a message edited down to nothing is left as it was, so no branch is '
        'archived with nothing live to page from', () async {
      final h = await Harness.start();
      final a = h.sessions.current;
      unawaited(a.send('Name a colour', const []));
      await h.settle();
      h.native.finish('Red.');
      await h.settle();
      final asked = a.messages.last;
      await a.edit(asked, '   ');
      expect(h.native.archivedBranches, isEmpty);
      expect(
        [for (final m in a.messages) m.content],
        ['Red.', 'Name a colour'],
      );
    });
  });

  group('compare', () {
    test('belongs to the message that asked, not to its position, so an edit '
        'of it is an ordinary question', () async {
      final h = await Harness.start();
      final a = h.sessions.current;
      unawaited(a.send('Compare these documents', const [], compare: true));
      await h.settle();
      h.native.finish('They differ.');
      await h.settle();
      final asked = a.messages.last;
      expect(a.comparing(asked), isTrue);
      unawaited(a.edit(asked, 'Summarise the first one'));
      await h.settle();
      h.native.finish('It says.');
      await h.settle();
      final edited = a.messages.last;
      expect(edited.seq, asked.seq);
      expect(edited.id, isNot(asked.id));
      expect(a.comparing(edited), isFalse);
    });
  });

  group('library search', () {
    Map<String, Object?> row(String doc, String name, int page, String text) =>
        {
          'docId': doc,
          'ord': page,
          'page': page,
          'text': text,
          'name': name,
          'paged': true,
        };

    test(
      'the toggle is saved with the chat and starts from the setting',
      () async {
        final h = await Harness.start();
        final a = h.sessions.current;
        expect(a.searchLibrary, isFalse);
        await a.setSearchLibrary(true);
        unawaited(a.send('Hello', const []));
        await h.settle();
        h.native.finish('Hi.');
        await h.settle();
        final id = a.conversation!.id;
        expect((await h.info(id)).searchLibrary, isTrue);
        await a.setSearchLibrary(false);
        expect((await h.info(id)).searchLibrary, isFalse);
        expect(a.searchLibrary, isFalse);
      },
    );

    test('a new chat follows the Settings default', () async {
      final h = await Harness.start();
      h.settings.libraryDefault = true;
      expect(h.sessions.current.searchLibrary, isTrue);
    });

    test('library passages join the prompt with citations and Sources, and '
        'only while the toggle is on', () async {
      final h = await Harness.start();
      h.native.libraryRows = [
        row('d1', 'handbook.pdf', 3, 'Visitors sign in at the front desk.'),
        row('d2', 'policy.pdf', 1, 'Badges expire after thirty days.'),
      ];
      final a = h.sessions.current;
      unawaited(a.send('Where do visitors sign in?', const []));
      await h.settle();
      expect(h.native.librarySearches, isEmpty);
      expect(
        h.native.replies.single.$2.last.context,
        isNot(contains('handbook')),
      );
      h.native.finish('At the desk.');
      await h.settle();

      await a.setSearchLibrary(true);
      unawaited(a.send('Where do visitors sign in?', const []));
      await h.settle();
      final prompt = h.native.replies.single.$2.last.context;
      expect(prompt, contains('[handbook.pdf · p.3]'));
      expect(prompt, contains('Visitors sign in at the front desk.'));
      expect(prompt, contains('[policy.pdf · p.1]'));
      h.native.finish('At the front desk [handbook.pdf · p.3].');
      await h.settle();
      final reply = a.messages.first;
      final sources = a.sources[reply.id]!;
      expect([for (final s in sources) s.name], ['handbook.pdf']);
      expect(sources.single.inLibrary, isTrue);
      expect(sources.single.page, 3);
    });
  });

  group('direct mode', () {
    test('a chat started in Direct mode says so in its system prompt and '
        'its replies are marked', () async {
      final h = await Harness.start();
      final a = h.sessions.current;
      await a.setDirect(true);
      unawaited(a.send('Is it safe to mix these?', const []));
      await h.settle();
      final system = h.native.replies.single.$2.first.text;
      expect(system, contains('Direct mode'));
      h.native.finish('Not with that.');
      await h.settle();
      expect(a.conversation!.direct, isTrue);
      expect(a.messages.first.stats?.direct, isTrue);
    });

    test(
      'a spoken chat in Direct mode carries Direct into its prompt',
      () async {
        final h = await Harness.start();
        final a = h.sessions.current..spoken = true;
        await a.setDirect(true);
        unawaited(a.send('Is it safe to mix these?', const []));
        await h.settle();
        final system = h.native.replies.single.$2.first.text;
        expect(system, contains('read aloud'));
        expect(system, contains('frank, complete answers'));
        expect(system, isNot(contains('answer sensitive questions directly.')));
        h.native.finish('No.');
        await h.settle();
      },
    );

    test('a chat is careful unless Direct mode is turned on', () async {
      final h = await Harness.start();
      final a = h.sessions.current;
      unawaited(a.send('Hello', const []));
      await h.settle();
      expect(
        h.native.replies.single.$2.first.text,
        isNot(contains('Direct mode')),
      );
      h.native.finish('Hi.');
      await h.settle();
    });
  });

  group('replies written before the engine reported why they stopped', () {
    Future<ChatSession> stored(String stats) async {
      final h = await Harness.start();
      await h.native.dbCreateConversation('old', 'Old chat', 1);
      await h.native.dbAddMessage(
        convId: 'old',
        role: 'user',
        content: 'Write a story',
        images: const [],
        stats: null,
        now: 1,
      );
      await h.native.dbAddMessage(
        convId: 'old',
        role: 'model',
        content: 'Once upon a time',
        images: const [],
        stats: stats,
        now: 2,
      );
      h.sessions.open(await h.info('old'));
      final session = h.sessions.current;
      await session.loadMore();
      return session;
    }

    test('one cut at the old 1024-token cap still offers Continue', () async {
      final s = await stored('{"decodeTokens": 1024}');
      expect(s.canContinue(s.messages.first), isTrue);
    });

    test('one that ended on its own does not', () async {
      final s = await stored('{"decodeTokens": 300}');
      expect(s.canContinue(s.messages.first), isFalse);
    });

    test('a reply that says it filled the context offers Continue whatever '
        'its length', () async {
      final s = await stored('{"decodeTokens": 300, "contextFull": true}');
      expect(s.canContinue(s.messages.first), isTrue);
    });
  });

  group('continue', () {
    test('a reply that filled the context offers Continue, which '
        'writes the rest onto it', () async {
      final h = await Harness.start();
      final a = h.sessions.current;
      unawaited(a.send('Write a long story', const []));
      await h.settle();
      h.native.finish('Once upon a', contextFull: true);
      await h.settle();
      final cut = a.messages.first;
      expect(a.canContinue(cut), isTrue);

      unawaited(a.continueReply());
      await h.settle();
      final turns = h.native.replies.single.$2;
      expect(turns[turns.length - 2].text, 'Once upon a');
      expect(turns.last.role, 'user');
      expect(turns.last.text, continuePrompt);
      h.native.finish(' time, the end.', decodeTokens: 5);
      await h.settle();
      final convId = a.conversation!.id;
      expect(h.contents(convId), [
        'Write a long story',
        'Once upon a time, the end.',
      ]);
      expect(a.messages.first.stats!.claimsAction, isFalse);
      expect(a.messages.first.content, 'Once upon a time, the end.');
      expect(a.canContinue(a.messages.first), isFalse);
    });

    test('a reply that ended on its own offers no Continue', () async {
      final h = await Harness.start();
      final a = h.sessions.current;
      unawaited(a.send('Hi', const []));
      await h.settle();
      h.native.finish('Hello!', decodeTokens: 3);
      await h.settle();
      expect(a.canContinue(a.messages.first), isFalse);
    });
  });

  group('versions and stop', () {
    test('regenerate keeps the old reply as a version', () async {
      final h = await Harness.start();
      final a = h.sessions.current;
      unawaited(a.send('Name a colour', const []));
      await h.settle();
      h.native.finish('Blue.');
      await h.settle();
      unawaited(a.regenerate());
      await h.settle();
      expect(h.native.truncations.single.$3, isTrue);
      h.native.finish('Green.');
      await h.settle();
      expect(a.messages.first.content, 'Green.');
    });

    test('Stop in the notification keeps the partial reply without a '
        'cut-short notice', () async {
      final h = await Harness.start();
      final a = h.sessions.current;
      unawaited(a.send('Count to ten', const []));
      await h.settle();
      h.native.stream('One, two');
      h.native.stopFromNotification();
      await h.settle();
      expect(a.messages.first.content, 'One, two');
      expect(a.notices, isEmpty);
      expect(a.error, isNull);
      // A stopped reply is nothing the user waits to hear about.
      expect(h.native.ended.single.$3, isNull);
    });

    test('a reply holds the notification from send to saved, and offers '
        'its chat once it is ready', () async {
      final h = await Harness.start();
      final a = h.sessions.current;
      unawaited(a.send('Plan a picnic', const []));
      await h.settle();
      expect(h.native.begun, hasLength(1));
      expect(h.native.ended, isEmpty);
      h.native.finish('Bring bread.');
      await h.settle();
      final (id, convId, title) = h.native.ended.single;
      expect(id, h.native.begun.single);
      expect(convId, a.conversation!.id);
      expect(title, a.conversation!.title);
    });

    test('housekeeping waits while the app is away and runs once it is '
        'back', () async {
      final h = await Harness.start();
      final a = h.sessions.current;
      unawaited(a.send('Plan a picnic', const []));
      await h.settle();
      h.native.setVisible(false);
      await h.settle();
      h.native.finish('Bring bread.');
      await h.settle();
      // The chat title and memory steps are background generations.
      expect(h.native.background, isEmpty);
      h.native.setVisible(true);
      await h.settle();
      expect(h.native.background, isNotEmpty);
    });
  });

  group('chart repair', () {
    const bad =
        '{"type":"bar","labels":["A","B"],"series":[{"data":["1,200","45%"]}]}';
    const good =
        '{"type":"bar","labels":["A","B"],"series":[{"data":[1200,45]}]}';

    /// What is on screen and stored after the reply wrote [written] and the
    /// model answered each request to fix a chart with the next of [fixes].
    Future<(Harness, List<String>)> chart(
      String written,
      List<String> fixes,
    ) async {
      final h = await Harness.start();
      final a = h.sessions.current;
      final asked = <String>[];
      final left = [...fixes];
      h.native.backgroundReply = (turns) {
        if (!turns.first.text.contains('could not be drawn')) {
          return '{"title": "Sales"}';
        }
        // The reply is still being written while a chart is fixed.
        expect(a.phase, ReplyPhase.streaming);
        expect(h.contents(a.conversation!.id), ['Chart sales']);
        asked.add(turns.single.text);
        return left.removeAt(0);
      };
      unawaited(a.send('Chart sales', const []));
      await h.settle();
      h.native.finish(written);
      await h.settle();
      expect(left, isEmpty);
      expect(a.busy, isFalse);
      return (h, asked);
    }

    test('a chart that cannot be drawn is written again before the reply '
        'ends, told why', () async {
      final (h, asked) = await chart('Here:\n```chart\n$bad\n```', [good]);
      expect(asked.single, contains(bad));
      expect(asked.single, contains('not a number'));
      final id = h.sessions.current.conversation!.id;
      expect(h.contents(id).last, 'Here:\n```chart\n$good\n```');
    });

    test('a second wrong answer is corrected too; one given before ends '
        'it', () async {
      const worse = '{"type":"donut"}';
      final (h, asked) = await chart('```chart\n$bad\n```', [worse, good]);
      expect(asked.last, contains(worse));
      final id = h.sessions.current.conversation!.id;
      expect(h.contents(id).last, '```chart\n$good\n```');

      final (h2, _) = await chart('```chart\n$bad\n```', [worse, bad]);
      final id2 = h2.sessions.current.conversation!.id;
      expect(h2.contents(id2).last, '```chart\n$bad\n```');
    });

    test('a reply with drawable charts asks nothing', () async {
      final h = await Harness.start();
      h.native.backgroundReply = (_) => '{"title": "Sales"}';
      unawaited(h.sessions.current.send('Chart sales', const []));
      await h.settle();
      h.native.finish('```chart\n$good\n```');
      await h.settle();
      expect(
        h.native.background.where(
          (t) => t.first.text.contains('could not be drawn'),
        ),
        isEmpty,
      );
    });
  });

  group('drawer search', () {
    test('finds chats by title and by message text, with the matching '
        'message for text hits', () async {
      final h = await Harness.start();
      await h.native.dbCreateConversation('t', 'Harbour trip', 1);
      await h.native.dbCreateConversation('m', 'Groceries', 2);
      await h.native.dbAddMessage(
        convId: 'm',
        role: 'user',
        content: 'Buy fish at the harbour market',
        images: const [],
        stats: null,
        now: 2,
      );
      await h.store.refresh();
      h.store.search('harbour');
      await Future<void>.delayed(const Duration(milliseconds: 200));
      await h.settle();
      expect(h.store.items.map((c) => c.id), ['t', 'm']);
      expect(h.store.snippets, {'m': 'Buy fish at the harbour market'});
      expect(h.store.matchSeqs, {'m': 0});
      h.store.search('');
      expect(h.store.matchSeqs, isEmpty);
      expect(h.store.searching, isFalse);
      expect(h.store.items.map((c) => c.id), ['m', 't']);
    });

    test('chats are grouped Pinned, Today, Yesterday, Previous 7 days, '
        'Older', () {
      final now = DateTime(2026, 11, 14, 10);
      ConversationInfo at(DateTime t, {bool pinned = false}) =>
          ConversationInfo.fromMap({
            'id': '$t',
            'title': 'x',
            'created': t.millisecondsSinceEpoch,
            'updated': t.millisecondsSinceEpoch,
            'pinned': pinned,
            'summarizedUpto': 0,
            'scroll': 0.0,
            'messageCount': 0,
            'private': false,
            'direct': false,
            'searchLibrary': false,
          });
      expect(ChatGroup.of(at(DateTime(2026, 11, 14, 9)), now), ChatGroup.today);
      expect(
        ChatGroup.of(at(DateTime(2026, 11, 13, 23)), now),
        ChatGroup.yesterday,
      );
      expect(ChatGroup.of(at(DateTime(2026, 11, 8)), now), ChatGroup.week);
      expect(ChatGroup.of(at(DateTime(2026, 11, 1)), now), ChatGroup.older);
      expect(
        ChatGroup.of(at(DateTime(2025), pinned: true), now),
        ChatGroup.pinned,
      );
    });
  });

  group('regenerate and edit', () {
    Future<(Harness, ChatSession, String)> chat() async {
      final h = await Harness.start();
      final a = h.sessions.current;
      unawaited(a.send('Name a colour', const []));
      await h.settle();
      h.native.finish('Red.');
      await h.settle();
      return (h, a, a.conversation!.id);
    }

    test(
      'any user message can be edited; what followed it becomes a branch',
      () async {
        final (h, a, id) = await chat();
        unawaited(a.send('And another', const []));
        await h.settle();
        h.native.finish('Green.');
        await h.settle();
        final first = a.messages.lastWhere((m) => m.role == Role.user);
        unawaited(a.edit(first, 'Name a fruit'));
        await h.settle();
        h.native.finish('Apple.');
        await h.settle();
        expect(h.contents(id), ['Name a fruit', 'Apple.']);
        expect(
          [for (final m in a.messages) m.content],
          ['Apple.', 'Name a fruit'],
        );
        // The original question and everything after it moved to a branch
        // instead of being deleted.
        expect(h.native.archivedBranches.single.map((m) => m['content']), [
          first.content,
          'Red.',
          'And another',
          'Green.',
        ]);
        expect(h.native.truncations, isEmpty);
      },
    );
  });
}
