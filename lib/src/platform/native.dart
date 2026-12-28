import 'dart:async';
import 'dart:typed_data';

import '../memory/relatedness.dart';

import 'package:flutter/services.dart';

/// One message as the engines receive it.
class EngineTurn {
  const EngineTurn(
    this.role,
    this.text, [
    this.images = const [],
    this.context = '',
    this.toolCalls = const [],
    this.toolResults = const [],
    this.imageIds = const [],
  ]);

  /// `system`, `user`, `model`, or `tool` (the results of a native model
  /// turn's [toolCalls]).
  final String role;
  final String text;
  final List<Uint8List> images;

  /// Stored chat images (`db.image` ids), shown after [images]. Native code
  /// reads and decrypts one only when the engine encodes this turn, which a
  /// kept conversation does not do for turns it already holds.
  final List<String> imageIds;

  /// Material retrieved for this turn only (recalled snippets), read in
  /// front of [text]. Per-turn material goes here rather than into the
  /// system turn, so the conversation's prefix stays the same from turn to
  /// turn and the engine can keep it (see `keepContext`).
  final String context;

  /// Calls this model turn made, as `{name, arguments}` (native tool
  /// calling only).
  final List<Map<String, Object?>> toolCalls;

  /// Results of the previous turn's calls, as `{name, result, error}`.
  final List<Map<String, Object?>> toolResults;

  Map<String, Object?> toMap() => {
    'role': role,
    'text': text,
    'images': images,
    'imageIds': imageIds,
    'context': context,
    'toolCalls': toolCalls,
    'toolResults': toolResults,
  };
}

/// Typed access to the Kotlin side (`MainActivity`). Everything that needs
/// the phone — models, downloads, speech, TTS, media — goes through here.
class NativeBridge {
  NativeBridge({MethodChannel? channel, Stream<Object?>? events})
    : _channel = channel ?? const MethodChannel('aithra/native'),
      _events =
          (events ??
                  const EventChannel('aithra/events').receiveBroadcastStream())
              .map((e) => Map<String, Object?>.from(e! as Map))
              .asBroadcastStream();

  final MethodChannel _channel;
  final Stream<Map<String, Object?>> _events;

  Stream<Map<String, Object?>> eventsOf(String type) =>
      _events.where((e) => e['type'] == type);

  Future<T> _call<T>(String method, [Map<String, Object?>? args]) async =>
      (await _channel.invokeMethod<T>(method, args)) as T;

  Future<Map<String, Object?>> _map(
    String method, [
    Map<String, Object?>? args,
  ]) async => Map<String, Object?>.from(
    (await _channel.invokeMethod<Map<Object?, Object?>>(method, args))!,
  );

  // -- Engine ---------------------------------------------------------------

  Future<Map<String, Object?>> load({
    required String runtime,
    required String path,
    required String backend,
    required int? threads,
    required bool vision,
    required int? maxTokens,
    required int contextSize,
  }) => _map('engine.load', {
    'runtime': runtime,
    'path': path,
    'backend': backend,
    'threads': threads,
    'vision': vision,
    'maxTokens': maxTokens,
    'contextSize': contextSize,
  });

  /// A [background] generation is cancelled by any foreground one, from
  /// this engine or the other (the app and the Ask sheet share the model).
  Future<Map<String, Object?>> generate({
    required int requestId,
    required List<EngineTurn> turns,
    required int? maxTokens,
    required double temperature,
    required int topK,
    required double topP,
    required bool ignoreEos,
    bool keepContext = false,
    bool background = false,
    bool thinking = false,
    bool holdOpening = false,
    String? tools,
  }) => _map('engine.generate', {
    'requestId': requestId,
    'turns': [for (final t in turns) t.toMap()],
    'maxTokens': maxTokens,
    'temperature': temperature,
    'topK': topK,
    'topP': topP,
    'thinking': thinking,
    'tools': tools,
    'ignoreEos': ignoreEos,
    'keepContext': keepContext,
    'holdOpening': holdOpening,
    'background': background,
  });

  /// The model's greedy answer to the user turn made of [pieces], for the
  /// app's own use: any reply cancels it, at the latest when the piece being
  /// read is done.
  Future<Map<String, Object?>> measure({
    required int requestId,
    required List<String> pieces,
    required int maxTokens,
    required bool ignoreEos,
  }) => _map('engine.generate', {
    'requestId': requestId,
    'turns': [EngineTurn('user', pieces.join()).toMap()],
    // A prompt that is one piece is read like a chat's, with its speeds.
    'pieces': pieces.length > 1 ? pieces : const <String>[],
    'maxTokens': maxTokens,
    'temperature': 0.0,
    'topK': 1,
    'topP': 1.0,
    'thinking': false,
    'tools': null,
    'ignoreEos': ignoreEos,
    'keepContext': false,
    'holdOpening': false,
    'background': true,
  });

  /// Exact tokens each turn adds to a prompt and the prompt's remaining
  /// overhead, from the loaded model's tokenizer; both null when its
  /// runtime has none.
  /// Has the engine process a new chat's opening ahead of its first reply
  /// (LlmEngine.prepareOpening).
  Future<void> prepareOpening({
    required String system,
    required double temperature,
    required int topK,
    required double topP,
    required String? tools,
  }) => _channel.invokeMethod<void>('engine.prepareOpening', {
    'system': system,
    'temperature': temperature,
    'topK': topK,
    'topP': topP,
    'tools': tools,
  });

  Future<({List<int>? counts, int? overhead})> countTokens(
    List<EngineTurn> turns,
  ) async {
    final m = await _map('engine.countTokens', {
      'turns': [
        for (final t in turns) {'role': t.role, 'text': t.text},
      ],
    });
    final counts = m['counts'] as List?;
    return (
      counts: counts == null ? null : [for (final c in counts) c as int],
      overhead: m['overhead'] as int?,
    );
  }

  /// Cancels generation [requestId], queued or running.
  Future<void> cancel(int requestId) =>
      _channel.invokeMethod('engine.cancel', {'requestId': requestId});

  /// Whether an Aithra activity is on screen; `visibility` events follow
  /// every change.
  Future<bool> appVisible() => _call<bool>('app.visible');

  /// Whether a reply is in progress in any Flutter engine; `replying`
  /// events follow every change.
  Future<bool> appReplying() => _call<bool>('app.replying');

  /// Reply [id], which the user waits for, has begun: while they are away
  /// from Aithra, a notification keeps it running (its Stop sends a
  /// `reply` event of kind `stop`).
  Future<void> replyBegin(int id) =>
      _channel.invokeMethod('reply.begin', {'id': id});

  /// Reply [id] has ended. With [readyTitle], it delivered something the
  /// user has not seen, announced unless its screen (the app, or this Ask
  /// sheet) is showing: tapping it opens [convId], or the Ask sheet without
  /// one.
  Future<void> replyEnd(int id, {String? convId, String? readyTitle}) =>
      _channel.invokeMethod('reply.end', {
        'id': id,
        'convId': convId,
        'title': readyTitle,
      });

  Future<void> unload() => _channel.invokeMethod('engine.unload');

  // -- Digital assistant (see AssistService.kt) ------------------------------

  /// Whether Aithra holds Android's assistant role.
  Future<bool> assistIsDefault() => _call<bool>('assist.isDefault');

  /// Opens the system's default digital assistant picker.
  Future<void> assistOpenSettings() =>
      _channel.invokeMethod('assist.openSettings');

  /// What the system has given the assist sheet so far: the `screenText`
  /// of the app below it, and its `screenshot` (JPEG bytes) if the user
  /// allows screenshots for assistants. What arrives later comes as
  /// [assistUpdates]; listen to those before asking for this.
  Future<({String? screenText, Uint8List? screenshot})> assistContext() async {
    final m = await _map('assist.context', const {});
    return (
      screenText: m['screenText'] as String?,
      screenshot: m['screenshot'] as Uint8List?,
    );
  }

  /// Screen context that reaches the open assist sheet after it opened:
  /// each event carries `screenText` or `screenshot` (null when the system
  /// had none to give).
  Stream<Map<String, Object?>> get assistUpdates => eventsOf('assist');

  // -- Tools (see lib/src/tools and ToolIntents.kt, DeviceOps.kt) ----------

  /// Starts the activity [spec] describes: `launched` is `ok` (with the
  /// `handler` app, `{package, label}`, unless Android asked the user to
  /// choose), `none` (no app takes it) or `refused` (with `message`).
  Future<Map<String, Object?>> toolIntent(Map<String, Object?> spec) =>
      _map('tool.intent', {'spec': spec});

  /// The app that would take [spec], `{package, label}`, or null when none
  /// would or Android would ask the user to choose.
  Future<Map<String, Object?>?> toolResolve(Map<String, Object?> spec) async =>
      _optMap(
        await _channel.invokeMethod<Object?>('tool.resolve', {'spec': spec}),
      );

  /// An installed app's launcher icon as PNG, or null when it has none.
  Future<Uint8List?> toolIcon(String package) =>
      _channel.invokeMethod<Uint8List>('tool.icon', {'package': package});

  /// Whether [permission] is granted, without asking.
  Future<bool> toolGranted(String permission) =>
      _call<bool>('tool.granted', {'permission': permission});

  /// Runs device operation [op]; `{ok, text, data, problem?}`.
  Future<Map<String, Object?>> toolDevice(
    String op,
    Map<String, Object?> args,
  ) => _map('tool.device', {'op': op, 'args': args});

  /// Labels of the apps with a launcher icon.
  Future<List<String>> toolApps() async => [
    for (final l in await _call<List<Object?>>('tool.apps')) l! as String,
  ];

  /// Asks for [permission] unless already decided; whether it is granted.
  Future<bool> toolPermission(String permission) =>
      _call<bool>('tool.permission', {'permission': permission});

  /// Installed apps that offer tools: `package`, `label`, `icon` (PNG).
  Future<List<Map<String, Object?>>> toolProviders() =>
      _rows('tool.providers', const {});

  /// The installed provider apps as `package|updated`, sorted: changes when
  /// one is installed, removed or updated.
  Future<List<String>> toolProviderPackages() async => [
    for (final l in await _call<List<Object?>>('tool.providerPackages'))
      l! as String,
  ]..sort();

  /// Ends the provider calls still waiting for an answer.
  Future<void> toolProviderCancel() =>
      _channel.invokeMethod('tool.providerCancel');

  /// A provider's tool manifest (MCP `tools/list` shape) as JSON.
  Future<String> toolProviderTools(String package) =>
      _call<String>('tool.providerTools', {'package': package});

  /// Calls [tool] of a provider with JSON [arguments]; the JSON result.
  /// Its progress arrives as `toolProgress` events tagged [callId].
  Future<String> toolProviderCall(
    String package,
    String tool,
    String arguments, {
    required int callId,
  }) => _call<String>('tool.providerCall', {
    'package': package,
    'tool': tool,
    'arguments': arguments,
    'callId': callId,
  });

  // -- Encrypted chat store (Android SQLite, see ChatDb.kt) ----------------

  Future<void> dbOpen(Uint8List key) =>
      _channel.invokeMethod('db.open', {'key': key});

  Future<List<Map<String, Object?>>> _rows(
    String method,
    Map<String, Object?> args,
  ) async => [
    for (final e in await _call<List<Object?>>(method, args))
      Map<String, Object?>.from(e! as Map),
  ];

  Future<List<Map<String, Object?>>> dbConversations(int offset, int limit) =>
      _rows('db.conversations', {'offset': offset, 'limit': limit});

  Future<Map<String, Object?>?> dbConversation(String id) async {
    final m = await _channel.invokeMethod<Map<Object?, Object?>>(
      'db.conversation',
      {'id': id},
    );
    return m == null ? null : Map<String, Object?>.from(m);
  }

  /// A [private] conversation is never embedded, so it is not recalled in
  /// other chats.
  Future<void> dbCreateConversation(
    String id,
    String title,
    int now, {
    bool private = false,
    bool direct = false,
    bool searchLibrary = false,
  }) => _channel.invokeMethod('db.createConversation', {
    'id': id,
    'title': title,
    'now': now,
    'private': private,
    'direct': direct,
    'searchLibrary': searchLibrary,
  });

  /// Stores [calls] (JSON of each `ToolRun`) as the tool calls of message
  /// [msgId], replacing any.
  Future<void> dbPutActions(int msgId, List<String> calls) =>
      _channel.invokeMethod('db.putActions', {'msgId': msgId, 'calls': calls});

  Future<void> dbUpdateAction(int msgId, int ord, String data) =>
      _channel.invokeMethod('db.updateAction', {
        'msgId': msgId,
        'ord': ord,
        'data': data,
      });

  /// Every tool call of [convId]: `msgId`, `ord`, `data` (JSON).
  Future<List<Map<String, Object?>>> dbActions(String convId) =>
      _rows('db.actions', {'convId': convId});

  /// Every tool call stored, newest first: `data` (JSON), `created` (ms)
  /// and `convId`.
  Future<List<Map<String, Object?>>> dbRecentActions() =>
      _rows('db.recentActions', const {});

  Future<void> dbUpdateConversation(String id, Map<String, Object?> fields) =>
      _channel.invokeMethod('db.updateConversation', {
        'id': id,
        'fields': fields,
      });

  Future<void> dbDeleteConversation(String id) =>
      _channel.invokeMethod('db.deleteConversation', {'id': id});

  Future<List<Map<String, Object?>>> dbMessages(
    String convId,
    int beforeSeq,
    int limit,
  ) => _rows('db.messages', {
    'convId': convId,
    'beforeSeq': beforeSeq,
    'limit': limit,
  });

  Future<List<Map<String, Object?>>> dbMessageRange(
    String convId,
    int fromSeq,
    int toSeq,
  ) => _rows('db.messageRange', {
    'convId': convId,
    'fromSeq': fromSeq,
    'toSeq': toSeq,
  });

  /// Appends a message; returns its `id`, `seq`, `version` and
  /// `versionCount` (a regenerated reply follows its earlier versions).
  Future<Map<String, Object?>> dbAddMessage({
    required String convId,
    required String role,
    required String content,
    required List<String> images,
    required String? stats,
    required int now,
  }) => _map('db.addMessage', {
    'convId': convId,
    'role': role,
    'content': content,
    'images': images,
    'stats': stats,
    'now': now,
  });

  Future<void> dbUpdateMessage(int id, String content, String? stats) =>
      _channel.invokeMethod('db.updateMessage', {
        'id': id,
        'content': content,
        'stats': stats,
      });

  /// Replaces what is kept about how message [id] was written; its text and
  /// what is derived from it stay.
  Future<void> dbSetStats(int id, String stats) =>
      _channel.invokeMethod('db.setStats', {'id': id, 'stats': stats});

  /// Caches token counts (message id → count) made by [model]'s tokenizer.
  Future<void> dbSetTokens(Map<int, int> counts, String model) =>
      _channel.invokeMethod('db.setTokens', {
        'counts': {for (final e in counts.entries) '${e.key}': e.value},
        'model': model,
      });

  /// Deletes messages from [fromSeq] on, and their images and documents
  /// except [keepImages] and [keepDocs]. With [archive] (regenerate) the
  /// reply at [fromSeq] is kept as an earlier version of the one that
  /// replaces it.
  Future<void> dbTruncate(
    String convId,
    int fromSeq, {
    List<String> keepImages = const [],
    List<String> keepDocs = const [],
    bool archive = false,
  }) => _channel.invokeMethod('db.truncate', {
    'convId': convId,
    'fromSeq': fromSeq,
    'keepImages': keepImages,
    'keepDocs': keepDocs,
    'archive': archive,
  });

  /// Every version of the message at [seq], oldest first: `ord`,
  /// `content`, `stats`, `created` and `current` (the one on show).
  Future<List<Map<String, Object?>>> dbMessageVersions(
    String convId,
    int seq,
  ) => _rows('db.messageVersions', {'convId': convId, 'seq': seq});

  /// Shows version [ord] of the message at [seq] in place of the current
  /// one, which stays among its versions.
  Future<void> dbSelectVersion(String convId, int seq, int ord) =>
      _channel.invokeMethod('db.selectVersion', {
        'convId': convId,
        'seq': seq,
        'ord': ord,
      });

  /// Moves the user message at [seq] and everything after it into an
  /// archived branch, so it can be rewritten without losing them; the
  /// branch comes back through [dbSelectVersion] on that message.
  Future<void> dbBranchFrom(String convId, int seq) =>
      _channel.invokeMethod('db.branchFrom', {'convId': convId, 'seq': seq});

  Future<void> dbPutImage(String id, Uint8List jpeg) =>
      _channel.invokeMethod('db.putImage', {'id': id, 'jpeg': jpeg});

  Future<Uint8List?> dbImage(String id, {required bool thumb}) =>
      _channel.invokeMethod<Uint8List>('db.image', {'id': id, 'thumb': thumb});

  Future<List<Map<String, Object?>>> dbSearch(String query, int limit) =>
      _rows('db.search', {'query': query, 'limit': limit});

  /// Chats with a message where every word of [query] starts a word,
  /// ignoring case, newest first: conversation rows with the `seq` of the
  /// newest such message and a `snippet` of it around the match.
  Future<List<Map<String, Object?>>> dbSearchText(String query, int limit) =>
      _rows('db.searchText', {'query': query, 'limit': limit});

  /// Seqs of [convId]'s messages matching [query] as [dbSearchText] does,
  /// newest first.
  Future<List<int>> dbFindInChat(String convId, String query) async => [
    for (final s in await _call<List<Object?>>('db.findInChat', {
      'convId': convId,
      'query': query,
    }))
      s! as int,
  ];

  /// Past messages from other chats closest in meaning to [query], using
  /// the embedding model at [modelPath].
  Future<List<Map<String, Object?>>> dbRecall(
    String modelPath,
    String query,
    String? excludeConv,
  ) => _rows('db.recall', {
    'modelPath': modelPath,
    'query': query,
    'excludeConv': excludeConv,
  });

  /// Messages closest in meaning to [query], one per conversation.
  Future<List<Map<String, Object?>>> dbSearchMessages(
    String modelPath,
    String query,
  ) => _rows('db.searchMessages', {'modelPath': modelPath, 'query': query});

  /// What the embedding model at [modelPath] scores for unrelated texts in
  /// this phone's messages, or null while there are too few messages to
  /// tell (see [Calibration]).
  Future<Calibration?> relatedness(String modelPath) async {
    final m = _optMap(
      await _channel.invokeMethod<Object?>('db.relatedness', {
        'modelPath': modelPath,
      }),
    );
    return m == null ? null : Calibration.fromMap(m);
  }

  /// Loads the embedding model at [modelPath] and keeps it past its idle
  /// release until [unholdEmbedder]; Android reclaiming memory still frees
  /// it.
  Future<void> holdEmbedder(String modelPath) =>
      _channel.invokeMethod('embed.hold', {'modelPath': modelPath});

  /// Lets the embedding model's idle release free it again.
  Future<void> unholdEmbedder() => _channel.invokeMethod('embed.unhold');

  /// Unit vectors for [texts] from the embedding model at [modelPath],
  /// embedded as search queries or as documents to be found. The latest
  /// single query's vector is kept natively, so looking the same question
  /// up again does not embed it again.
  Future<List<Float32List>> embed(
    String modelPath,
    List<String> texts, {
    required bool query,
  }) async => [
    for (final v in (await _channel.invokeMethod<List<Object?>>('embed.texts', {
      'modelPath': modelPath,
      'texts': texts,
      'query': query,
    }))!)
      v! as Float32List,
  ];

  Future<({int indexed, int total})> dbVectorStatus() async {
    final m = await _map('db.vectorStatus');
    return (indexed: m['indexed']! as int, total: m['total']! as int);
  }

  /// Embeds up to [limit] unindexed messages; returns how many (0 when done).
  Future<int> dbIndexVectors(String modelPath, int limit) async =>
      (await _channel.invokeMethod<int>('db.indexVectors', {
        'modelPath': modelPath,
        'limit': limit,
      }))!;

  Future<Map<String, Object?>> dbSelfTest(int messages) =>
      _map('db.selfTest', {'messages': messages});

  // -- Documents (DocumentStore.kt) ---------------------------------------

  static Map<String, Object?>? _optMap(Object? m) =>
      m == null ? null : Map<String, Object?>.from(m as Map);

  /// Lets the user pick a file and stores its text as an unattached
  /// document; null when the picker was dismissed. Progress arrives as
  /// `document` events.
  Future<Map<String, Object?>?> pickDocument() async =>
      _optMap(await _channel.invokeMethod<Object?>('doc.pick'));

  /// Reads the file at [uri] into an unattached document.
  Future<Map<String, Object?>> importDocumentUri(String uri) =>
      _map('doc.importUri', {'uri': uri});

  /// Reads a file a share copied in ([path], deleted once read) into an
  /// unattached document.
  Future<Map<String, Object?>> importSharedFile({
    required String path,
    required String name,
    required String? mime,
  }) => _map('doc.importShared', {'path': path, 'name': name, 'mime': mime});

  /// Stores [text] as an unattached document named [name].
  Future<Map<String, Object?>> importTextDocument(String name, String text) =>
      _map('doc.importText', {'name': name, 'text': text});

  Future<Map<String, Object?>?> document(String id) async =>
      _optMap(await _channel.invokeMethod<Object?>('doc.get', {'id': id}));

  Future<List<Map<String, Object?>>> documentsOf(String convId) =>
      _rows('doc.ofConversation', {'convId': convId});

  Future<void> attachDocuments(String convId, int msgId, List<String> ids) =>
      _channel.invokeMethod('doc.attach', {
        'convId': convId,
        'msgId': msgId,
        'ids': ids,
      });

  Future<void> deleteDocument(String id) =>
      _channel.invokeMethod('doc.delete', {'id': id});

  /// Pages that have text, in order: `page` and `text`.
  Future<List<Map<String, Object?>>> documentPages(String id) =>
      _rows('doc.pages', {'id': id});

  /// Scanned pages still to be read: `page` and the `image` id.
  Future<List<Map<String, Object?>>> unreadPages(String id) =>
      _rows('doc.unreadPages', {'id': id});

  Future<void> setPageText(String id, int page, String text) => _channel
      .invokeMethod('doc.setPageText', {'id': id, 'page': page, 'text': text});

  Future<void> setDocumentSummary(
    String id, {
    String? parts,
    String? summary,
  }) => _channel.invokeMethod('doc.setSummary', {
    'id': id,
    'parts': parts,
    'summary': summary,
  });

  Future<List<Map<String, Object?>>> pendingSummaries() =>
      _rows('doc.pendingSummaries', const {});

  /// The passages of [ids] in reading order.
  Future<List<Map<String, Object?>>> passagesInOrder(List<String> ids) =>
      _rows('doc.passagesInOrder', {'ids': ids});

  Future<Map<String, Object?>?> passage(String docId, int ord) async => _optMap(
    await _channel.invokeMethod<Object?>('doc.passage', {
      'docId': docId,
      'ord': ord,
    }),
  );

  /// Embeds up to [limit] passages of document [id] that have no vector
  /// yet: how many it embedded (0 once all are done), and how many of the
  /// document's [total] passages have one now.
  Future<({int embedded, int indexed, int total})> indexDocument(
    String modelPath,
    String id,
    int limit,
  ) async {
    final m = await _map('doc.index', {
      'modelPath': modelPath,
      'id': id,
      'limit': limit,
    });
    return (
      embedded: m['embedded']! as int,
      indexed: m['indexed']! as int,
      total: m['total']! as int,
    );
  }

  /// Documents sent in chats with scanned pages still to read or, with
  /// [withPassages], passages still to embed.
  Future<List<Map<String, Object?>>> unpreparedDocuments({
    required bool withPassages,
  }) => _rows('doc.unprepared', {'withPassages': withPassages});

  /// The passages of [ids] that match [query], best first, by meaning (with
  /// the embedding model at [modelPath]) and by its exact words; ranked per
  /// document with [perDocument].
  Future<List<Map<String, Object?>>> searchDocuments(
    String? modelPath,
    List<String> ids,
    String query, {
    bool perDocument = false,
  }) => _rows('doc.search', {
    'modelPath': modelPath,
    'ids': ids,
    'query': query,
    'perDocument': perDocument,
  });

  /// Indexes the passages of one document stored before the exact-term
  /// index existed; how many it did (0 once all are in).
  Future<int> backfillPassageTerms() async =>
      (await _channel.invokeMethod<int>('doc.backfillTerms'))!;

  Future<void> putCitations(int msgId, List<Map<String, Object?>> cites) =>
      _channel.invokeMethod('doc.putCitations', {
        'msgId': msgId,
        'cites': cites,
      });

  /// Every citation in [convId]: `msgId`, `docId`, `ord`, `page`, `name`,
  /// `inLibrary`.
  Future<List<Map<String, Object?>>> citations(String convId) =>
      _rows('doc.citations', {'convId': convId});

  // -- Library (LibraryStore.kt) -------------------------------------------

  /// Asks the user for a folder (Android's folder picker) and adds it to
  /// the library; its id, or null when the picker was dismissed.
  Future<String?> pickLibraryFolder() =>
      _channel.invokeMethod<String>('library.pickFolder');

  /// The folders with their file counts: `id`, `name`, `scanned`, `error`,
  /// `files`, `indexed`, `pending`, `failed`, `skipped`, `unembedded`.
  Future<List<Map<String, Object?>>> libraryFolders() =>
      _rows('library.folders', const {});

  /// One page of a folder's files (`name`, `state`, `error`, `size`,
  /// `modified`), those in [state] when given.
  Future<List<Map<String, Object?>>> libraryFiles(
    String folderId, {
    String? state,
    required int offset,
    required int limit,
  }) => _rows('library.files', {
    'folderId': folderId,
    'state': state,
    'offset': offset,
    'limit': limit,
  });

  /// Lists the folder and marks new and changed files pending (and, with
  /// [retryFailed], failed ones too); removes files that are gone.
  Future<({int added, int changed, int removed})> scanLibraryFolder(
    String folderId, {
    required bool retryFailed,
  }) async {
    final m = await _map('library.scan', {
      'folderId': folderId,
      'retryFailed': retryFailed,
    });
    return (
      added: m['added']! as int,
      changed: m['changed']! as int,
      removed: m['removed']! as int,
    );
  }

  /// Removes the folder and everything indexed from it.
  Future<void> removeLibraryFolder(String folderId) =>
      _channel.invokeMethod('library.remove', {'folderId': folderId});

  /// Reads and stores the next pending file: its `name` and its `document`
  /// (null when the file failed, was skipped or changed meanwhile); null
  /// when no file is pending.
  Future<Map<String, Object?>?> indexNextLibraryFile() async =>
      _optMap(await _channel.invokeMethod<Object?>('library.indexNext'));

  /// The next library document after [cursor] that still needs its scans
  /// read or, with [withPassages], its passages embedded: `cursor` and
  /// `document`; null at the end.
  Future<Map<String, Object?>?> nextUnpreparedLibraryDocument(
    int cursor, {
    required bool withPassages,
  }) async => _optMap(
    await _channel.invokeMethod<Object?>('library.unprepared', {
      'cursor': cursor,
      'withPassages': withPassages,
    }),
  );

  /// Library passages from position [offset] of the ranking for [query]
  /// (by meaning with the embedding model at [modelPath], and by exact
  /// words), each with its document's `name` and `paged`.
  Future<List<Map<String, Object?>>> searchLibrary(
    String? modelPath,
    String query, {
    required int offset,
    required int limit,
  }) => _rows('library.search', {
    'modelPath': modelPath,
    'query': query,
    'offset': offset,
    'limit': limit,
  });

  /// Opens a library document's file in the app that handles its type, at
  /// [page] when that app honours one.
  Future<void> openLibraryFile(String docId, {int page = 0}) =>
      _channel.invokeMethod('library.open', {'docId': docId, 'page': page});

  // -- Inbox, notifications, languages --------------------------------------

  /// What another app shared, or a chat to open, once; null when nothing
  /// waits. An `inbox` event says something new arrived.
  Future<Map<String, Object?>?> takeInbox() async =>
      _optMap(await _channel.invokeMethod<Object?>('inbox.take'));

  /// Language tags and English names, the user's own languages first.
  Future<List<({String tag, String name})>> languages() async => [
    for (final m in await _rows('locale.languages', const {}))
      (tag: m['tag']! as String, name: m['name']! as String),
  ];

  // -- Ask sheet (AskActivity) ----------------------------------------------

  /// The selected text and whether the calling app accepts a replacement.
  Future<({String text, bool readOnly})> askRequest() async {
    final m = await _map('ask.request');
    return (text: m['text']! as String, readOnly: m['readOnly']! as bool);
  }

  /// Returns [text] to the calling app in place of the selection.
  Future<void> askReplace(String text) =>
      _channel.invokeMethod('ask.replace', {'text': text});

  Future<void> askClose() => _channel.invokeMethod('ask.close');

  /// Opens the app, at chat [id] when given, and closes the sheet.
  Future<void> askOpenChat([String? id]) =>
      _channel.invokeMethod('ask.openChat', {'id': id});

  // -- Device & files -------------------------------------------------------

  Future<Map<String, Object?>> deviceInfo() => _map('device.info');

  /// `budgetBytes`: what this process can hold before the low-memory
  /// killer acts on it, with the `availBytes`, `ownedBytes` and
  /// `thresholdBytes` it is made of (see ProcessMemory.kt).
  Future<Map<String, Object?>> memoryBudget() => _map('memory.budget');

  /// When the app was last killed for low memory while in use; null when
  /// it never was.
  Future<DateTime?> lastLowMemoryKill() async {
    final ms = await _call<int?>('memory.lastLowMemoryKill');
    return ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms);
  }

  /// Whether the run of the app that was at work at [since] was closed in an
  /// ordinary way, not by a crash, a low-memory kill in use, or an end
  /// Android has no record of.
  Future<bool> closedCleanly(DateTime since) => _call<bool>(
    'process.closedCleanly',
    {'since': since.millisecondsSinceEpoch},
  );

  /// Models folder and free space on shared storage.
  Future<Map<String, Object?>> storageInfo() => _map('storage.info');

  /// Internal app storage for the encrypted settings and memories.
  Future<String> dataDir() => _call<String>('storage.dataDir');

  /// Whether encrypted chats, settings or memories exist on the phone.
  Future<bool> hasData() => _call<bool>('storage.hasData');

  /// Deletes every encrypted chat, setting and memory; models stay.
  Future<void> eraseData() => _channel.invokeMethod('storage.erase');

  /// Whether the CPU has the instructions llama.cpp is built for; without
  /// them GGUF models and cross-chat memory cannot run.
  Future<bool> runsLlama() => _call<bool>('device.runsLlama');

  // -- Crash report ---------------------------------------------------------

  /// What went wrong since the report was last cleared, or null.
  Future<String?> crashRead() => _channel.invokeMethod<String>('crash.read');

  Future<void> crashRecord(String title, String detail) =>
      _channel.invokeMethod('crash.record', {'title': title, 'detail': detail});

  Future<void> crashClear() => _channel.invokeMethod('crash.clear');

  Future<List<Map<String, Object?>>> listModelFiles() async => [
    for (final e in await _call<List<Object?>>('file.list'))
      Map<String, Object?>.from(e! as Map),
  ];

  Future<void> deleteFile(String path) =>
      _channel.invokeMethod('file.delete', {'path': path});

  /// Asks for the notification permission unless it is granted or was
  /// asked before; replies and downloads notify only once it is granted.
  Future<void> askNotificationsOnce() =>
      _channel.invokeMethod('notifications.askOnce');

  /// Starts (or returns the running) download of [fileName]; it resumes
  /// after connection drops and is checked against [sha256].
  Future<int> startDownload({
    required String url,
    required String fileName,
    required String title,
    required int size,
    required String sha256,
  }) => _call<int>('download.start', {
    'url': url,
    'fileName': fileName,
    'title': title,
    'size': size,
    'sha256': sha256,
  });

  Future<List<Map<String, Object?>>> queryDownloads() async => [
    for (final e in await _call<List<Object?>>('download.query'))
      Map<String, Object?>.from(e! as Map),
  ];

  Future<void> removeDownload(int id) =>
      _channel.invokeMethod('download.remove', {'id': id});

  /// Lets the user pick a model file and reports what it is without copying
  /// it: `name`, `size`, `free`, `runtime`, `gguf` (what its header says)
  /// and `error` when it cannot be imported. Null when the picker was
  /// dismissed.
  Future<Map<String, Object?>?> pickModelFile() async =>
      _optMap(await _channel.invokeMethod<Object?>('import.model'));

  /// Copies the picked file into the models folder; returns the new path.
  Future<String> importPickedModel() async =>
      (await _channel.invokeMethod<String>('import.confirm'))!;

  // -- Media ----------------------------------------------------------------

  /// System photo picker; returns a downsized JPEG or null when dismissed.
  Future<Uint8List?> pickImage() =>
      _channel.invokeMethod<Uint8List>('media.pickImage');

  /// System camera app; returns a downsized JPEG or null when dismissed.
  Future<Uint8List?> capturePhoto() =>
      _channel.invokeMethod<Uint8List>('media.capture');

  Future<void> shareText(String text) =>
      _channel.invokeMethod('share.text', {'text': text});

  /// Puts [text] on the clipboard, with [html] for apps that paste
  /// formatting.
  Future<void> copy(String text, {String? html}) =>
      _channel.invokeMethod('clipboard.copy', {'text': text, 'html': html});

  Future<void> shareImage(Uint8List png, String name) =>
      _channel.invokeMethod('share.image', {'png': png, 'name': name});

  /// Saves [png] to the phone's Pictures/Aithra folder.
  Future<void> saveImage(Uint8List png, String name) =>
      _channel.invokeMethod('media.saveImage', {'png': png, 'name': name});

  /// Opens [url] in the app that handles it; false when none does.
  Future<bool> openUrl(String url) => _call<bool>('url.open', {'url': url});

  /// Writes [text] to a Markdown file for sharing; returns its path.
  Future<String> exportMarkdown(String name, String text) =>
      _call<String>('export.markdown', {'name': name, 'text': text});

  /// Draws a chat as an A4 PDF for sharing; returns its path. Each entry
  /// is `role`, `created` (epoch ms) and `blocks` of `kind` and `text`
  /// (see chat_export.dart).
  Future<String> exportPdf(
    String name,
    String title,
    List<Map<String, Object?>> entries,
  ) => _call<String>('export.pdf', {
    'name': name,
    'title': title,
    'entries': entries,
  });

  /// Offers the file at [path] to other apps through the share sheet.
  Future<void> shareFile(String path, String mime) =>
      _channel.invokeMethod('share.file', {'path': path, 'mime': mime});

  // -- Speech ---------------------------------------------------------------

  /// `granted`, `denied`, or `blocked` when only Settings can grant it.
  Future<String> requestMicrophone() => _call<String>('permission.microphone');

  /// Aithra's page in system Settings, where permissions are granted.
  Future<void> openAppSettings() =>
      _channel.invokeMethod('permission.openSettings');

  Future<Map<String, Object?>> speechStatus() => _map('speech.status');

  Future<void> startListening({required bool continuous}) =>
      _channel.invokeMethod('speech.start', {'continuous': continuous});

  Future<void> stopListening() => _channel.invokeMethod('speech.stop');

  /// Listens while a reply is read aloud, through the platform's echo
  /// canceller, and sends a `bargein` event when the user starts talking.
  /// False where the device cannot (no echo canceller or on-device
  /// recognizer); the tap to interrupt remains.
  Future<bool> startBargeIn({String? language}) async => (await _channel
      .invokeMethod<bool>('bargein.start', {'language': language}))!;

  Future<void> stopBargeIn() => _channel.invokeMethod('bargein.stop');

  Future<void> cancelListening() => _channel.invokeMethod('speech.cancel');

  Future<bool> downloadSpeechModel() => _call<bool>('speech.downloadModel');

  Future<void> openVoiceSettings() =>
      _channel.invokeMethod('speech.openSettings');

  /// Queues [text] for TextToSpeech. [language] is a BCP 47 tag (null: the
  /// phone's language); [voice] a name from [ttsVoices], used when it
  /// speaks that language.
  Future<void> speak(
    String text,
    String id, {
    String? language,
    String? voice,
    double rate = 1,
  }) => _channel.invokeMethod('tts.speak', {
    'text': text,
    'id': id,
    'language': language,
    'voice': voice,
    'rate': rate,
  });

  /// Installed voices that work offline: `name`, `language` (BCP 47),
  /// `label` (the language's display name) and `quality`
  /// (`Voice.QUALITY_*`).
  Future<List<Map<String, Object?>>> ttsVoices() async => [
    for (final v
        in await _channel.invokeListMethod<Object?>('tts.voices') ?? const [])
      Map<String, Object?>.from(v! as Map),
  ];

  /// The launcher shortcut or Quick Settings tile action waiting to be
  /// handled (`newChat`, `voiceMode`, `askPhoto`, `voiceNote`), once.
  Future<String?> takeQuickAction() =>
      _channel.invokeMethod<String>('quickAction.take');

  /// The language [text] is written in (BCP 47), from Android's on-device
  /// TextClassifier; null when it cannot tell.
  Future<String?> detectLanguage(String text) =>
      _channel.invokeMethod<String>('tts.detectLanguage', {'text': text});

  Future<void> stopSpeaking() => _channel.invokeMethod('tts.stop');
}
