import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import '../assistant.dart';
import '../docs/documents.dart';
import '../engine/engine_service.dart';
import '../engine/run_metrics.dart';
import '../memory/memory_keeper.dart';
import '../memory/profile.dart';
import '../memory/recall_index.dart';
import '../models/catalog.dart';
import '../platform/native.dart';
import '../share/shared_item.dart';
import 'chart_repair.dart';
import '../tools/tool_history.dart';
import '../tools/tool_kit.dart';
import '../tools/tool_protocol.dart';
import '../tools/tool_registry.dart';
import '../tools/tool.dart';
import '../tools/tool_run.dart';
import 'chat_export.dart';
import 'chat_models.dart';
import 'chat_titler.dart';
import 'chat_store.dart';
import 'context_builder.dart';
import 'reply_queue.dart';

/// Reply text that grows while tokens stream in. Chunks are coalesced and
/// published at most once per frame, so only the streaming bubble rebuilds
/// and it rebuilds at the display rate, not the token rate.
class StreamingText extends ValueNotifier<String> {
  StreamingText() : super('');

  final StringBuffer _buffer = StringBuffer();
  bool _scheduled = false;

  void add(String chunk) {
    _buffer.write(chunk);
    if (_scheduled) return;
    _scheduled = true;
    SchedulerBinding.instance.scheduleFrameCallback((_) {
      _scheduled = false;
      value = _buffer.toString();
    });
    SchedulerBinding.instance.ensureVisualUpdate();
  }

  String get full => _buffer.toString();

  /// Empties the text for a new reply.
  void reset() {
    _buffer.clear();
    value = '';
  }
}

enum ReplyPhase {
  idle,

  /// Waiting for another chat's reply to finish with the engine.
  queued,
  preparing,
  streaming,
}

/// Something that did not work for a reply; the reply itself is fine.
class ReplyNotice {
  const ReplyNotice(this.title, this.details, {this.recall = false});

  const ReplyNotice.recall(String message)
    : title = 'Memory across chats unavailable',
      details =
          'Aithra answered without looking at your other chats because '
          'recall failed: $message',
      recall = true;

  final String title;
  final String details;

  /// A recall failure, which the user can retry.
  final bool recall;
}

/// An image attached in the composer, before it is stored.
class PendingImage {
  PendingImage(this.jpeg);
  final Uint8List jpeg;
}

/// One chat: its messages (paged newest first), the reply being generated,
/// and the actions on it (send, stop, regenerate, edit). A session outlives
/// the screen that shows it while its reply runs (see ChatSessions), so all
/// reply state lives here.
class ChatSession extends ChangeNotifier {
  ChatSession({
    required NativeBridge native,
    required Assistant assistant,
    required ChatStore store,
    required MemoryKeeper keeper,
    required RecallIndex recall,
    required ReplyQueue queue,
    ToolKit? tools,
    ConversationInfo? conversation,
  }) : _tools = tools,
       _native = native,
       _assistant = assistant,
       _store = store,
       _keeper = keeper,
       _recallIndex = recall,
       _queue = queue,
       _conversation = conversation;

  static const int pageSize = 30;

  final NativeBridge _native;
  final Assistant _assistant;
  final ChatStore _store;
  final MemoryKeeper _keeper;
  final RecallIndex _recallIndex;
  final ReplyQueue _queue;
  final ToolKit? _tools;

  /// The tools each conversation's last reply declared, so the next reply
  /// declares the same ones while they fit and the engine keeps the
  /// processed prefix (see selectTools).
  final Map<String, Set<String>> _declared = {};
  bool _disposed = false;

  ConversationInfo? _conversation;
  final List<ChatMessage> _messages = [];
  bool _hasMore = true;
  bool _loading = false;
  int _localSeq = -1;

  ReplyPhase phase = ReplyPhase.idle;
  final StreamingText streaming = StreamingText();
  Completer<void>? _replying;

  /// Completes once the reply in progress, if any, has ended and been
  /// saved.
  Future<void> get settled => _replying?.future ?? Future.value();
  Generation? _generation;
  bool _stopRequested = false;
  String? error;

  /// What one tap does about [error], when something can be done.
  ErrorAction? errorAction;

  /// Full text of the most recent reply, including the tail that may not
  /// have been published to [streaming] before the reply ended.
  String lastReply = '';

  /// Problems that affected a reply, keyed by the reply's seq, shown under
  /// it for this session.
  final Map<int, ReplyNotice> notices = {};

  /// Replies (by seq) after which the model updated the user's profile;
  /// each shows a quiet hint that can undo the change.
  final Map<int, MemoryUpdate> memoryUpdates = {};

  /// Leaves memory out of this chat: the profile and other chats are not
  /// used in its prompts, and nothing said in it is learned. A private
  /// chat (see [setPrivate]) skips memory.
  bool get skipMemory => private;

  bool get _remembering => _assistant.settings.memoryEnabled && !skipMemory;

  /// Documents sent with each user message, by message id.
  final Map<int, List<DocInfo>> attachments = {};

  /// The name each document goes by in the source tags of replies, by
  /// document id (see [tagNames]).
  final Map<String, String> tagName = {};

  /// The tool calls each reply made, by message id: its action cards.
  final Map<int, List<ToolRun>> actions = {};

  /// Set by a reply that made calls that all ran, so the model answers
  /// again with their results.
  bool _followUp = false;

  /// The passages each reply was given, by message id: its Sources row.
  final Map<int, List<Source>> sources = {};

  /// What the reply is doing before it streams, when that takes a while
  /// (reading scanned pages); null otherwise.
  final ValueNotifier<String?> activity = ValueNotifier(null);

  /// Something shared from another app, for the composer to take.
  final ValueNotifier<SharedItem?> incoming = ValueNotifier(null);

  /// Replies are spoken (voice mode): the system prompt asks for short,
  /// plain spoken sentences.
  bool spoken = false;

  ConversationInfo? get conversation => _conversation;

  /// Set before the first message for a chat that starts private.
  bool _startPrivate = false;

  /// Direct mode for a chat not yet saved: the Settings default, until the
  /// user changes it for this chat.
  late bool _startDirect = _assistant.settings.directDefault;

  /// Whether this chat answers in Direct mode (see
  /// [ConversationInfo.direct]).
  bool get direct => switch (_conversation) {
    final c? => c.direct,
    null => _startDirect,
  };

  /// Turns Direct mode on or off from the next message; a chat not yet
  /// saved takes it with its first message.
  Future<void> setDirect(bool value) async {
    final conv = _conversation;
    if (conv == null) {
      _startDirect = value;
    } else {
      await _native.dbUpdateConversation(conv.id, {'direct': value});
      _conversation = conv.copyWith(direct: value);
    }
    unawaited(HapticFeedback.selectionClick());
    notifyListeners();
  }

  /// Library search for a chat not yet saved: the Settings default, until
  /// the user changes it for this chat.
  late bool _startLibrary = _assistant.settings.libraryDefault;

  /// Whether replies in this chat also search the library folders (see
  /// [ConversationInfo.searchLibrary]).
  bool get searchLibrary => switch (_conversation) {
    final c? => c.searchLibrary,
    null => _startLibrary,
  };

  /// Turns library search on or off from the next message; a chat not yet
  /// saved takes it with its first message.
  Future<void> setSearchLibrary(bool value) async {
    final conv = _conversation;
    if (conv == null) {
      _startLibrary = value;
    } else {
      await _native.dbUpdateConversation(conv.id, {'searchLibrary': value});
      _conversation = conv.copyWith(searchLibrary: value);
    }
    unawaited(HapticFeedback.selectionClick());
    notifyListeners();
  }

  /// Whether this chat is private (see [ConversationInfo.private]).
  bool get private => switch (_conversation) {
    final c? => c.private,
    null => _startPrivate,
  };

  /// Makes this chat private or not; a chat not yet saved becomes so when
  /// its first message is.
  Future<void> setPrivate(bool value) async {
    final conv = _conversation;
    if (conv == null) {
      _startPrivate = value;
    } else {
      await _native.dbUpdateConversation(conv.id, {'private': value});
      _conversation = conv.copyWith(private: value);
    }
    notifyListeners();
  }

  /// A message the screen should scroll to and highlight (a search hit),
  /// until it takes it with [takeReveal].
  int? _reveal;

  void reveal(int seq) {
    _reveal = seq;
    notifyListeners();
  }

  int? takeReveal() {
    final seq = _reveal;
    _reveal = null;
    return seq;
  }

  /// Loads older pages until the message at [seq] is among [messages].
  Future<void> loadThrough(int seq) async {
    while (hasMore && (_messages.isEmpty || _messages.last.seq > seq)) {
      final before = _messages.length;
      await loadMore();
      if (_messages.length == before) return;
    }
  }

  /// Seqs of this chat's messages matching [query], newest first.
  Future<List<int>> find(String query) async {
    final conv = _conversation;
    if (conv == null || query.trim().isEmpty) return const [];
    return _native.dbFindInChat(conv.id, query);
  }

  /// Whether the find bar shows over this chat.
  final ValueNotifier<bool> finding = ValueNotifier(false);

  /// Writes the whole chat as a PDF or as Markdown and offers it through
  /// the share sheet.
  Future<void> export({required bool pdf}) async {
    final conv = _conversation!;
    final title = (await _native.dbConversation(conv.id))!['title']! as String;
    final all = [
      for (final r in await _native.dbMessageRange(conv.id, 0, 1 << 30))
        ChatMessage.fromMap(r),
    ];
    final path = pdf
        ? await _native.exportPdf(title, title, chatPdfEntries(all))
        : await _native.exportMarkdown(title, chatMarkdown(title, all));
    await _native.shareFile(path, pdf ? 'application/pdf' : 'text/markdown');
  }

  /// Newest first (the list view is reversed).
  List<ChatMessage> get messages => _messages;
  bool get hasMore => _hasMore && _conversation != null;
  bool get busy => phase != ReplyPhase.idle;

  Future<void> loadMore() async {
    final conv = _conversation;
    if (conv == null || _loading || !_hasMore) return;
    _loading = true;
    try {
      final before = _messages.isEmpty ? 1 << 30 : _messages.last.seq;
      final rows = await _native.dbMessages(conv.id, before, pageSize);
      if (_messages.isEmpty) await _loadDocuments(conv.id);
      _messages.addAll(rows.map(ChatMessage.fromMap));
      _hasMore = rows.length == pageSize;
      notifyListeners();
    } finally {
      _loading = false;
    }
  }

  /// The chat's documents and citations, which are few: all at once.
  Future<void> _loadDocuments(String convId) async {
    final docs = await _native.documentsOf(convId);
    tagName
      ..clear()
      ..addAll(tagNames([for (final d in docs) DocInfo.fromMap(d)]));
    final cites = await _native.citations(convId);
    actions.clear();
    for (final a in await _native.dbActions(convId)) {
      (actions[a['msgId']! as int] ??= []).add(
        ToolRun.fromJson(
          Map<String, Object?>.from(jsonDecode(a['data']! as String) as Map),
        ),
      );
    }
    attachments.clear();
    sources.clear();
    for (final d in docs.map(DocInfo.fromMap)) {
      (attachments[d.msgId!] ??= []).add(d);
    }
    for (final c in cites) {
      (sources[c['msgId']! as int] ??= []).add(Source.fromMap(c));
    }
  }

  /// Reads the chat again from the store: a summary finished in the
  /// background added a message.
  Future<void> reload() async {
    if (busy || _conversation == null) return;
    _messages.clear();
    _hasMore = true;
    await loadMore();
  }

  Future<void> saveDraft(String text) async {
    final conv = _conversation;
    if (conv == null) return;
    await _native.dbUpdateConversation(conv.id, {'draft': text});
  }

  Future<void> saveScroll(double offset) async {
    final conv = _conversation;
    if (conv == null) return;
    await _native.dbUpdateConversation(conv.id, {'scroll': offset});
  }

  /// Sends a user message with new [images], [keepImageIds] (images already
  /// stored: an edited message keeps its photos) and [docs]. Without
  /// [reply] the message is only saved (a document summary answers it).
  Future<void> send(
    String text,
    List<PendingImage> images, {
    List<String> keepImageIds = const [],
    List<DocInfo> docs = const [],
    bool reply = true,
    bool compare = false,
  }) async {
    if (busy ||
        (text.trim().isEmpty &&
            images.isEmpty &&
            keepImageIds.isEmpty &&
            docs.isEmpty)) {
      return;
    }
    _assistant.engine.preemptBackground();
    unawaited(HapticFeedback.lightImpact());
    unawaited(_native.askNotificationsOnce());
    await _skipPendingActions();
    error = null;
    errorAction = null;
    final now = DateTime.now();
    // Optimistic: the message shows before anything is written.
    final optimistic = ChatMessage(
      id: -1,
      seq: _localSeq--,
      role: Role.user,
      content: text.trim(),
      imageIds: keepImageIds,
      created: now,
    );
    _messages.insert(0, optimistic);
    phase = _queue.busy ? ReplyPhase.queued : ReplyPhase.preparing;
    streaming.value = '';
    notifyListeners();

    try {
      final convId = await _ensureConversation(
        text.trim().isEmpty && docs.isNotEmpty ? docs.first.name : text,
      );
      final imageIds = [...keepImageIds];
      for (final img in images) {
        final id = '${now.microsecondsSinceEpoch}-${imageIds.length}';
        await _native.dbPutImage(id, img.jpeg);
        imageIds.add(id);
      }
      final saved = await _native.dbAddMessage(
        convId: convId,
        role: 'user',
        content: text.trim(),
        images: imageIds,
        stats: null,
        now: now.millisecondsSinceEpoch,
      );
      _messages[_messages.indexOf(optimistic)] = ChatMessage(
        id: saved['id']! as int,
        seq: saved['seq']! as int,
        role: Role.user,
        content: text.trim(),
        imageIds: imageIds,
        created: now,
        version: saved['version']! as int,
        versionCount: saved['versionCount']! as int,
      );
      if (compare) _compared.add(saved['id']! as int);
      if (docs.isNotEmpty) {
        final msgId = saved['id']! as int;
        await _native.attachDocuments(convId, msgId, [
          for (final d in docs) d.id,
        ]);
        attachments[msgId] = [for (final d in docs) d.sentIn(convId, msgId)];
      }
      if (!reply) phase = ReplyPhase.idle;
      notifyListeners();
      unawaited(_store.upsert(convId));
    } catch (e) {
      // Nothing was saved, so the message leaves the list with the error.
      _messages.remove(optimistic);
      error = e is PlatformException ? (e.message ?? e.code) : '$e';
      phase = ReplyPhase.idle;
      notifyListeners();
      return;
    }
    if (reply) {
      await _reply(
        recallQuery: text.trim().isEmpty && docs.isNotEmpty
            ? docs.first.name
            : text,
      );
    }
  }

  Future<String> _ensureConversation(String firstText) async {
    final existing = _conversation;
    if (existing != null) return existing.id;
    final id = DateTime.now().microsecondsSinceEpoch.toString();
    final now = DateTime.now().millisecondsSinceEpoch;
    await _native.dbCreateConversation(
      id,
      titleFrom(firstText),
      now,
      private: _startPrivate,
      direct: _startDirect,
      searchLibrary: _startLibrary,
    );
    _conversation = ConversationInfo.fromMap(
      (await _native.dbConversation(id))!,
    );
    _hasMore = false;
    return id;
  }

  Future<void> _reply({
    String? recallQuery,
    ChatMessage? continuing,
    bool thinking = false,
  }) async {
    final done = _replying = Completer<void>();
    final hold = _assistant.engine.holdReply(onStop: () => unawaited(stop()));
    var delivered = false;
    try {
      // A reply whose tool calls all ran is answered again with their
      // results; Stop ends the chain.
      do {
        _followUp = false;
        delivered =
            await _replyIn(_conversation!, recallQuery, continuing, thinking) ||
            delivered;
        recallQuery = null;
        continuing = null;
        thinking = false;
      } while (_followUp && !_stopRequested);
    } finally {
      final conv = _conversation!;
      hold.end(
        convId: conv.id,
        readyTitle: delivered && !_stopRequested ? conv.title : null,
      );
      _replying = null;
      done.complete();
    }
  }

  /// Answers the latest message, or with [continuing] (the newest reply,
  /// that filled the context) writes the rest of that reply onto it.
  /// Returns whether a reply was saved.
  Future<bool> _replyIn(
    ConversationInfo conv,
    String? recallQuery,
    ChatMessage? continuing,
    bool thinking,
  ) async {
    phase = _queue.busy ? ReplyPhase.queued : ReplyPhase.preparing;
    lastReply = '';
    _stopRequested = false;
    notifyListeners();
    if (!await _queue.acquire(this)) {
      // Stopped while it waited for another chat's reply.
      phase = ReplyPhase.idle;
      notifyListeners();
      return false;
    }
    if (phase == ReplyPhase.queued) {
      phase = ReplyPhase.preparing;
      notifyListeners();
    }
    final clock = Stopwatch()..start();
    try {
      // The chat is read and its question looked up (recall, memories)
      // while the model loads: neither needs the model, and the lookups
      // start the question's embedding at once.
      final gathering = _gather(conv, recallQuery);
      // A failure of the model wins, as it would had it run first; one of
      // the reads surfaces at the await below.
      unawaited(gathering.then((_) {}, onError: (_) {}));
      final prepared = await _assistant.prepare();
      if (prepared == null) {
        throw const ReplyFailure(
          'No model is ready. Download one in Models.',
          ErrorAction.openModels,
        );
      }
      final (spec, _) = prepared;
      logStage('aithra.reply', 'modelReadyMs=${clock.elapsedMilliseconds}');
      final contextSize = _assistant.engine.contextSize!;
      final (:fresh, :history, :recall, :profile) = await gathering;
      _conversation = fresh;
      final recalled = switch (recall) {
        Recalled(:final messages) => messages,
        RecallOff() || RecallFailed() => const <RecalledMessage>[],
      };
      logStage('aithra.reply', 'gatheredMs=${clock.elapsedMilliseconds}');
      final settings = _assistant.settings;
      final draft = SystemContext(
        now: DateTime.now(),
        aboutUser: settings.aboutUser,
        replyStyle: settings.replyStyle,
        memories: profile.stable,
        summary: fresh.summary,
        spoken: spoken,
        direct: fresh.direct,
      );
      // Everything the prompt is fitted with that is known now is counted
      // in the same request as the history.
      final known = [
        ...tierPrompts(draft),
        ...turnContextCandidates(related: profile.related, recalled: recalled),
        nowNote(draft.now),
      ];
      var counted = await _countTokens(
        spec,
        buildSystemPrompt(draft),
        history,
        known,
      );
      // A runtime without a tokenizer is measured once on the real system
      // message, so the first reply picks its tier from a real count (it
      // would otherwise flip on the second reply, discarding the kept state).
      if (counted.estimated && !_assistant.hasMeasuredRatio(spec)) {
        await _assistant.measureRatio(spec, buildSystemPrompt(draft));
        counted = await _countTokens(
          spec,
          buildSystemPrompt(draft),
          history,
          known,
        );
      }
      // The richest built-in instruction the loaded model's real context
      // can afford, measured rather than assumed from a model name.
      final tier = await chooseTier(
        draft,
        budget: systemBudget(contextSize),
        cost: counted.cost,
      );
      // Tools are offered on every tier: as many declarations as fit the
      // room the conversation leaves, the rest by name (ToolKit.offer).
      final native = spec.runtime == Runtime.litertlm;
      final offer = await _tools?.offer(
        native: native,
        budget: toolBudget(
          contextSize,
          overhead: counted.overhead,
          message: counted.messages[history.last.id]!,
        ),
        modelId: spec.id,
        request: _documentQuestion(history),
        costs: counted.costs,
        keep: _declared[conv.id] ?? const {},
      );
      if (offer != null) {
        _declared[conv.id] = {for (final t in offer.registry.offered) t.name};
      }
      final (toolMode, toolText, toolTokens, toolTextTokens) = switch (offer) {
        null => (ToolMode.off, '', 0, 0),
        final o => (
          native ? ToolMode.native : ToolMode.text,
          o.instructions,
          o.declarationTokens,
          o.instructionTokens,
        ),
      };
      logStage(
        'aithra.reply',
        'context=$contextSize sized=${_assistant.contextSizing} '
            'tier=${tier.name} tools=${toolMode.name}',
      );
      final context = draft
          .withTier(tier)
          .withTools(toolText, canAct: toolMode != ToolMode.off);
      final full = buildSystemPrompt(context);
      final fullTokens = tier == draft.tier && toolMode == ToolMode.off
          ? counted.system
          : await counted.cost(full);
      final system = await fitSystemPrompt(
        context,
        budget: systemBudget(contextSize) + toolTextTokens,
        firstCost: fullTokens,
        cost: counted.cost,
      );
      final systemTokens = identical(system, full)
          ? fullTokens
          : await counted.cost(system);
      // The tool turns of earlier replies are counted in one request.
      await counted.costs([
        for (final m in history) ..._runCostTexts(m, toolMode),
      ]);
      final messages = [
        for (final m in history)
          ...await _promptTurns(m, history, spec, toolMode, counted),
        if (continuing != null)
          PromptMessage(
            seq: continuing.seq + 1,
            isUser: true,
            text: continuePrompt,
            tokens: await counted.cost(continuePrompt),
          ),
      ];
      final latest = messages.last;
      final room =
          contextSize -
          replyHeadroom(contextSize) -
          systemTokens -
          toolTokens -
          counted.overhead;
      final fitted = await fitMessage(latest, room: room, cost: counted.cost);
      // Documents come first in what the newest turn carries, then the
      // profile lines and recalled messages in what they leave.
      // A native tool turn carries no retrieved material (the engine reads
      // only its results), so the work of finding it is skipped.
      final toolFollowUp = latest.results.isNotEmpty;
      final docs = toolFollowUp
          ? const <DocInfo>[]
          : await _documents(conv.id, spec);
      if (_stopRequested) return false;
      final retrieval = Stopwatch()..start();
      final reading = await readDocuments(
        native: _native,
        docs: docs,
        question: _documentQuestion(history),
        compare: _compared.contains(history.lastWhere(_isUser).id),
        budget: min(documentBudget(contextSize), room - fitted.tokens),
        embedderPath: _assistant.models.pathOf(embeddingModel),
        costs: counted.costs,
      );
      if (docs.isNotEmpty) {
        logStage(
          'aithra.docs',
          'retrievalMs=${retrieval.elapsedMilliseconds} '
              'whole=${reading?.whole} searched=${reading?.searched} '
              'passages=${reading?.cited.length} tokens=${reading?.tokens}',
        );
      }
      // The library gets what the attached documents leave of the budget.
      final library = fresh.searchLibrary && !toolFollowUp
          ? await readLibrary(
              native: _native,
              attached: docs,
              question: _documentQuestion(history),
              budget:
                  min(documentBudget(contextSize), room - fitted.tokens) -
                  (reading?.tokens ?? 0),
              embedderPath: _assistant.models.pathOf(embeddingModel),
              costs: counted.costs,
            )
          : null;
      if (_stopRequested) return false;
      final cited = switch ((reading, library)) {
        (final a?, final b?) => a.withLibrary(
          b,
          (await counted.costs(['${a.text}\n\n${b.text}'])).single,
        ),
        (final a?, null) => a,
        (null, final b) => b,
      };
      final docTokens = cited?.tokens ?? 0;
      // The time of day goes with every message: tools take local times
      // and "in 20 minutes" needs the clock.
      final now = nowNote(draft.now);
      final nowTokens = await counted.cost(now);
      final turnContext = await fitTurnContext(
        related: profile.related,
        recalled: recalled,
        room: room - fitted.tokens - docTokens - nowTokens,
        cost: counted.cost,
      );
      final contextText = [
        ?cited?.text,
        turnContext.text,
        now,
      ].where((t) => t.isNotEmpty).join('\n\n');
      final newest = fitted.withText(
        fitted.text,
        fitted.tokens + docTokens + turnContext.tokens + nowTokens,
      );
      messages.last = newest;
      final prompt = continuing == null
          ? messages
          : await fitContinuation(messages, room: room, cost: counted.cost);
      final plan = planPrompt(
        system: system,
        history: prompt,
        contextTokens: contextSize,
        headroomTokens: replyHeadroom(contextSize),
        systemTokens: systemTokens + toolTokens,
        overheadTokens: counted.overhead,
      );
      final turns = <EngineTurn>[EngineTurn('system', plan.system)];
      for (final p in plan.messages) {
        final imageIds = p.imageCount > 0
            ? history.firstWhere((h) => h.seq == p.seq).imageIds
            : const <String>[];
        final isTool = p.results.isNotEmpty;
        turns.add(
          EngineTurn(
            isTool
                ? 'tool'
                : p.isUser
                ? 'user'
                : 'model',
            isTool ? '' : p.text,
            const [],
            identical(p, newest) ? contextText : '',
            [
              for (final c in p.calls)
                {'name': c.name, 'arguments': c.arguments},
            ],
            [
              for (final r in p.results)
                {
                  'name': r.name,
                  (r.isError ? 'error' : 'result'): r.modelResult,
                },
            ],
            imageIds,
          ),
        );
      }

      // Stop pressed while the model loaded or the prompt was assembled.
      if (_stopRequested) return false;
      final generation = _assistant.engine.generate(
        turns,
        keepContext: true,
        thinking: thinking,
        tools: offer?.declarations,
      );
      _generation = generation;
      final thought = StringBuffer();
      final thoughtSub = generation.thoughts.listen(thought.write);
      final promptReadyMs = clock.elapsedMilliseconds;
      // A tool block the model writes is not part of the reply to show.
      final raw = StringBuffer();
      var shown = 0;
      final sub = generation.text.listen((original) {
        var chunk = original;
        if (toolMode == ToolMode.text) {
          raw.write(original);
          final visible = visibleReplyText(raw.toString());
          chunk = visible.substring(shown);
          shown = visible.length;
          if (chunk.isEmpty) return;
        }
        if (phase != ReplyPhase.streaming) {
          phase = ReplyPhase.streaming;
          notifyListeners();
          logStage(
            'aithra.reply',
            'promptReadyMs=$promptReadyMs '
                'firstTokenMs=${clock.elapsedMilliseconds}',
          );
        }
        streaming.add(chunk);
      });
      final metrics = (await generation.done).withRun(
        direct: fresh.direct,
        backend: _assistant.engine.lastLoad?.backend.id,
      );
      await sub.cancel();
      await thoughtSub.cancel();
      logStage(
        'aithra.reply',
        'doneMs=${clock.elapsedMilliseconds} '
            'engineTtftMs=${metrics.ttftMs?.round()} '
            'promptTokens=${metrics.promptTokens} '
            'reusedTokens=${metrics.reusedTokens} '
            'decodeTps=${metrics.decodeTps?.toStringAsFixed(1)}',
      );
      // Only a prompt prefilled in full, every token of it from the text
      // counted here, measures the ratio: images, tool declarations, calls
      // and results are prefilled as tokens but are not in that text, and
      // would inflate it.
      if (counted.estimated &&
          metrics.reusedTokens == 0 &&
          toolMode != ToolMode.native &&
          turns.every(
            (t) =>
                t.images.isEmpty &&
                t.imageIds.isEmpty &&
                t.toolCalls.isEmpty &&
                t.toolResults.isEmpty,
          )) {
        if (metrics.promptTokens case final tokens?) {
          final bytes = turns.fold(
            0,
            (n, t) =>
                n + utf8.encode(t.text).length + utf8.encode(t.context).length,
          );
          unawaited(_assistant.observeTokensPerByte(spec, tokens / bytes));
        }
      }
      final interrupted = generation.cancelled && !_stopRequested;
      final List<RawCall> rawCalls;
      final String shownText;
      if (toolMode == ToolMode.text) {
        final parsed = parseToolReply(raw.toString());
        rawCalls = parsed.calls;
        shownText = parsed.text;
      } else {
        rawCalls = [
          for (final c in generation.toolCalls)
            RawCall(c['name']! as String, c['arguments']),
          for (final c in generation.unreadableCalls) unreadableCall(c),
        ];
        shownText = streaming.full;
      }
      // A continuation keeps its leading space: it joins the stored reply.
      final text = continuing == null
          ? shownText.trim()
          : shownText.trimRight();
      if (text.trim().isEmpty && rawCalls.isEmpty) {
        if (interrupted) {
          error =
              'Android needed memory back before Aithra could answer. '
              'Try again.';
        }
        return false;
      }
      if (continuing != null) {
        final content = continuing.content + text;
        await _native.dbUpdateMessage(
          continuing.id,
          content,
          jsonEncode(metrics.toJson()),
        );
        _messages[_messages.indexWhere(
          (m) => m.id == continuing.id,
        )] = ChatMessage(
          id: continuing.id,
          seq: continuing.seq,
          role: Role.model,
          content: content,
          imageIds: const [],
          created: continuing.created,
          stats: metrics,
          version: continuing.version,
          versionCount: continuing.versionCount,
        );
        unawaited(HapticFeedback.selectionClick());
        unawaited(_store.upsert(conv.id));
        if (!fresh.private) _recallIndex.indexInBackground();
        return true;
      }
      final saved = await _native.dbAddMessage(
        convId: conv.id,
        role: 'model',
        content: text,
        images: const [],
        stats: jsonEncode(metrics.toJson()),
        now: DateTime.now().millisecondsSinceEpoch,
      );
      _messages.insert(
        0,
        ChatMessage(
          id: saved['id']! as int,
          seq: saved['seq']! as int,
          role: Role.model,
          content: text,
          imageIds: const [],
          created: DateTime.now(),
          stats: metrics,
          version: saved['version']! as int,
          versionCount: saved['versionCount']! as int,
        ),
      );
      unawaited(HapticFeedback.selectionClick());
      unawaited(_store.upsert(conv.id));
      if (rawCalls.isNotEmpty) {
        await _beginRuns(saved['id']! as int, offer!.registry, rawCalls);
        _followUp =
            !interrupted &&
            actions[saved['id']! as int]!.every((r) => r.resolved);
      }
      final replySeq = saved['seq']! as int;
      if (thought.isNotEmpty) {
        thoughts[saved['id']! as int] = thought.toString();
      }
      if (recall case RecallFailed(:final message)) {
        notices[replySeq] = ReplyNotice.recall(message);
      }
      if (interrupted) {
        notices[replySeq] = const ReplyNotice(
          'Reply cut short',
          'Android needed memory back while Aithra was answering, so this '
              'reply stopped early. Regenerate it for a full answer.',
        );
      }
      if (!identical(fitted, latest)) {
        notices[replySeq] = ReplyNotice(
          'Your message was shortened',
          "It was too long for ${spec.name}'s memory, so Aithra read its "
              'beginning and end and left out part of the middle.',
        );
      }
      if (cited != null) {
        tagName
          ..clear()
          ..addAll(tagNames(docs))
          ..addAll(cited.names);
        await _recordSources(saved['id']! as int, conv.id, cited, text);
      }
      if (_documentNotice(docs, reading, spec) case final notice?) {
        notices[replySeq] = notice;
      }
      final used = metrics.contextTokens ?? plan.promptTokens;
      if (shouldSummarize(usedTokens: used, contextTokens: contextSize)) {
        _reportFailures(
          replySeq,
          _summarize(cost: counted.cost, contextTokens: contextSize),
        );
      }
      // The reply that follows the tool calls names the chat and updates
      // memory.
      if (rawCalls.isEmpty) {
        final asked = history.lastWhere((m) => m.role == Role.user);
        _reportFailures(
          replySeq,
          _afterReply(
            conv.id,
            replySeq,
            history,
            asked.content,
            text,
            replyId: saved['id']! as int,
          ),
        );
      }
      return true;
    } catch (e) {
      error = e is PlatformException ? (e.message ?? e.code) : '$e';
      errorAction = e is ReplyFailure ? e.action : null;
      return false;
    } finally {
      _queue.release(this);
      _generation = null;
      lastReply = streaming.full;
      phase = ReplyPhase.idle;
      streaming.value = '';
      streaming._buffer.clear();
      notifyListeners();
    }
  }

  static bool _isUser(ChatMessage m) => m.role == Role.user;

  /// The prompt turns of [m]: itself, and for a reply that made tool calls
  /// what came of them.
  Future<List<PromptMessage>> _promptTurns(
    ChatMessage m,
    List<ChatMessage> history,
    ModelSpec spec,
    ToolMode mode,
    ({
      Map<int, int> messages,
      int system,
      int overhead,
      bool estimated,
      Future<int> Function(String text) cost,
      Future<List<int>> Function(List<String> texts) costs,
    })
    counted,
  ) async {
    final runs = m.role == Role.model ? actions[m.id] : null;
    if (runs == null || runs.isEmpty) {
      return [
        PromptMessage(
          seq: m.seq,
          isUser: m.role == Role.user,
          text: m.content,
          imageCount: spec.vision ? _imagesSent(history, m) : 0,
          tokens: counted.messages[m.id]!,
        ),
      ];
    }
    return [
      for (final t in expandRuns(m.content, runs, mode))
        PromptMessage(
          seq: m.seq,
          isUser: t.role != 'model',
          text: t.role == 'tool' ? renderResults(t.results) : t.text,
          tokens: await counted.cost(_runCostText(t)),
          calls: t.calls,
          results: t.results,
        ),
    ];
  }

  /// The texts [_promptTurns] counts for [m]'s tool turns under [mode].
  List<String> _runCostTexts(ChatMessage m, ToolMode mode) {
    final runs = m.role == Role.model ? actions[m.id] : null;
    if (runs == null || runs.isEmpty) return const [];
    return [for (final t in expandRuns(m.content, runs, mode)) _runCostText(t)];
  }

  /// What a tool turn costs: its results, or its text with its calls.
  static String _runCostText(ToolTurn t) => t.role == 'tool'
      ? renderResults(t.results)
      : [
          if (t.text.isNotEmpty) t.text,
          for (final c in t.calls) renderCall(c.name, c.arguments),
        ].join('\n');

  /// The chat as stored now, its unsummarized history, and what memory
  /// brings to the question: messages recalled from other chats (for
  /// [recallQuery]) and the profile lines. Recall starts before the reads,
  /// since it needs only the question.
  Future<
    ({
      ConversationInfo fresh,
      List<ChatMessage> history,
      RecallOutcome recall,
      ({List<String> stable, List<String> related}) profile,
    })
  >
  _gather(ConversationInfo conv, String? recallQuery) async {
    final remembering = _remembering;
    final recalling = remembering && recallQuery != null
        ? _recallIndex.recall(recallQuery, conv.id)
        : Future<RecallOutcome>.value(const RecallOff());
    final fresh = ConversationInfo.fromMap(
      (await _native.dbConversation(conv.id))!,
    );
    final history = [
      for (final r in await _native.dbMessageRange(
        conv.id,
        fresh.summarizedUpto,
        1 << 30,
      ))
        ChatMessage.fromMap(r),
    ];
    final profile = remembering
        ? await _keeper.forPrompt(_documentQuestion(history))
        : (stable: const <String>[], related: const <String>[]);
    return (
      fresh: fresh,
      history: history,
      recall: await recalling,
      profile: profile,
    );
  }

  /// Checks the calls of reply [msgId] and runs those that run on their
  /// own (Auto, read-only), in order; the rest wait on cards. Stored with
  /// the reply.
  Future<void> _beginRuns(
    int msgId,
    ToolRegistry registry,
    List<RawCall> calls,
  ) async {
    final runner = ToolRunner(registry, _tools!.env);
    final runs = <ToolRun>[
      for (final c in calls)
        await runner.propose(c.name, c.arguments, error: c.error),
    ];
    actions[msgId] = runs;
    await _native.dbPutActions(msgId, [
      for (final r in runs) jsonEncode(r.toJson()),
    ]);
    notifyListeners();
    for (final (i, r) in runs.indexed) {
      if (runner.runsOnItsOwn(r)) {
        await _execute(runner, msgId, i, tapped: false);
      }
    }
  }

  /// Runs action [ord] of reply [msgId], showing it running. It is stored
  /// as running first, so an app closed under it reads back as unfinished.
  Future<void> _execute(
    ToolRunner runner,
    int msgId,
    int ord, {
    required bool tapped,
  }) async {
    final runs = actions[msgId]!;
    final done = await runner.execute(
      runs[ord],
      tapped: tapped,
      update: (r) {
        if (runs[ord].state != RunState.running) {
          unawaited(_native.dbUpdateAction(msgId, ord, jsonEncode(r.toJson())));
        }
        runs[ord] = r;
        notifyListeners();
      },
    );
    runs[ord] = done;
    await _native.dbUpdateAction(msgId, ord, jsonEncode(done.toJson()));
    notifyListeners();
  }

  /// A new message from the user answers none of the open cards.
  Future<void> _skipPendingActions() async {
    for (final e in actions.entries) {
      for (final (i, r) in e.value.indexed) {
        if (r.state != RunState.pending) continue;
        e.value[i] = r.withState(RunState.skipped);
        await _native.dbUpdateAction(e.key, i, jsonEncode(e.value[i].toJson()));
      }
    }
  }

  final Set<String> _resolving = {};

  /// The user's tap on action [ord] of reply [m]: its verb ([run]) or
  /// Cancel; Cancel on a running action stops a provider's call. When
  /// every action of the reply is answered, the model finishes its answer
  /// with the results.
  Future<void> resolveAction(
    ChatMessage m,
    int ord, {
    required bool run,
  }) async {
    final runs = actions[m.id];
    if (runs == null) return;
    if (runs[ord].state == RunState.running && !run) {
      await _tools?.cancelCalls();
      return;
    }
    if (runs[ord].state != RunState.pending) return;
    if (!_resolving.add('${m.id}/$ord')) return;
    try {
      if (run) {
        await _runAgain(m, ord);
      } else {
        runs[ord] = runs[ord].withState(RunState.declined);
        await _native.dbUpdateAction(m.id, ord, jsonEncode(runs[ord].toJson()));
        notifyListeners();
      }
    } finally {
      _resolving.remove('${m.id}/$ord');
    }
    if (runs.every((r) => r.resolved) &&
        !busy &&
        _messages.isNotEmpty &&
        identical(_messages.first, m)) {
      await _reply();
    }
  }

  /// Runs action [ord] of [m] on the user's tap: a proposal, or a failed
  /// action tried again.
  Future<void> _runAgain(ChatMessage m, int ord) async {
    final runs = actions[m.id]!;
    final registry = await _tools?.registry();
    if (registry == null) {
      runs[ord] = runs[ord].failedWith(
        'Acting on the phone is switched off.',
        const Failure('Aithra can’t act on your phone right now.'),
      );
      await _native.dbUpdateAction(m.id, ord, jsonEncode(runs[ord].toJson()));
      notifyListeners();
      return;
    }
    await _execute(ToolRunner(registry, _tools!.env), m.id, ord, tapped: true);
  }

  /// Runs failed action [ord] of [m] again, after the user fixed its cause.
  Future<void> retryAction(ChatMessage m, int ord) async {
    final runs = actions[m.id];
    if (runs == null || runs[ord].state != RunState.failed) return;
    if (!_resolving.add('${m.id}/$ord')) return;
    try {
      await _runAgain(m, ord);
    } finally {
      _resolving.remove('${m.id}/$ord');
    }
  }

  /// Reverses done action [ord] of [m]; the reason it could not be, if so.
  Future<String?> undoAction(ChatMessage m, int ord) async {
    final runs = actions[m.id];
    if (runs == null || runs[ord].state != RunState.done) return null;
    final r = await ToolRunner.undo(_tools!.env, runs[ord]);
    runs[ord] = r.run;
    await _native.dbUpdateAction(m.id, ord, jsonEncode(r.run.toJson()));
    notifyListeners();
    return r.error;
  }

  /// Changes the arguments of proposal [ord] of [m] to [args]; the reason
  /// they cannot run, if so.
  Future<String?> editAction(
    ChatMessage m,
    int ord,
    Map<String, Object?> args,
  ) async {
    final runs = actions[m.id];
    if (runs == null || runs[ord].state != RunState.pending) return null;
    final registry = await _tools?.registry();
    if (registry == null) return 'Acting on the phone is switched off.';
    final r = await ToolRunner(registry, _tools!.env).edit(runs[ord], args);
    if (r.run case final edited?) {
      runs[ord] = edited;
      await _native.dbUpdateAction(m.id, ord, jsonEncode(edited.toJson()));
      notifyListeners();
    }
    return r.error;
  }

  /// Settles action [ord] of [m], which waits on the user's pick, with
  /// [choice], and runs it: the pick is the user's go-ahead.
  Future<void> chooseAction(ChatMessage m, int ord, Choice choice) async {
    final error = await editAction(m, ord, choice.args);
    if (error != null) throw StateError('A choice did not settle: $error');
    await resolveAction(m, ord, run: true);
  }

  /// The model's replies to one user message, oldest first, that [m] is
  /// one of: a request's chain of actions and answers.
  List<ChatMessage> chainOf(ChatMessage m) {
    final i = _messages.indexWhere((x) => x.id == m.id);
    var newest = i, oldest = i;
    while (newest > 0 && _messages[newest - 1].role == Role.model) {
      newest--;
    }
    while (oldest + 1 < _messages.length &&
        _messages[oldest + 1].role == Role.model) {
      oldest++;
    }
    return [for (var j = oldest; j >= newest; j--) _messages[j]];
  }

  /// What to look up in the documents for the newest question: it and the
  /// user message before it, so a follow-up such as "and the fees?" still
  /// carries its subject.
  String _documentQuestion(List<ChatMessage> history) {
    final asked = history.where(_isUser).toList();
    return [
      for (final m in asked.skip(max(0, asked.length - 2))) m.content,
    ].join('\n');
  }

  /// The reasoning behind a reply asked to think longer, by message id, for
  /// this session.
  final Map<int, String> thoughts = {};

  /// Whether the user asked, with [message], to compare the documents.
  bool comparing(ChatMessage message) => _compared.contains(message.id);

  /// Ids of the user messages that asked to compare the documents (a seq is
  /// reused by an edit's new message; an id never is).
  final Set<int> _compared = {};

  /// Stores and shows what the reply at [replyId] cites: the source tags it
  /// wrote, or, when it wrote none, the passages it was given by search.
  Future<void> _recordSources(
    int replyId,
    String convId,
    DocumentContext reading,
    String reply,
  ) async {
    final tags = reading.citedIn(reply);
    final cites = tags.isNotEmpty
        ? [
            for (final t in tags) {'docId': t.docId, 'page': t.page},
          ]
        : [
            for (final p in reading.cited) {'docId': p.docId, 'ord': p.ord},
          ];
    if (cites.isEmpty) return;
    await _native.putCitations(replyId, cites);
    final stored = await _native.citations(convId);
    sources[replyId] = [
      for (final c in stored)
        if (c['msgId'] == replyId) Source.fromMap(c),
    ];
  }

  /// Shows a failure of [work], which runs after the reply, under it.
  void _reportFailures(int replySeq, Future<void> work) {
    unawaited(
      work.catchError((Object e) {
        if (e is! PlatformException) throw e;
        if (_disposed) return;
        notices[replySeq] = ReplyNotice(
          'Background task failed',
          'After this reply Aithra could not finish its housekeeping '
              '(naming the chat, updating memory or summarizing): '
              '${e.message ?? e.code}',
        );
        notifyListeners();
      }),
    );
  }

  /// Housekeeping once the reply is in and the engine is free: naming a new
  /// chat, letting the model update the user's profile and embedding the new
  /// messages for recall. Each step yields to the user's next message (see
  /// [BackgroundRun]); a new message ends the whole run.
  Future<void> _afterReply(
    String convId,
    int replySeq,
    List<ChatMessage> history,
    String asked,
    String reply, {
    required int replyId,
  }) async {
    final run = _assistant.engine.backgroundRun();
    await _repairCharts(run, replyId);
    final firstUser = history.where((m) => m.role == Role.user).toList();
    if (firstUser.length == 1 && history.first.seq == 0) {
      final provisional = titleFrom(firstUser.single.content);
      final raw = await run.generate(ChatTitler.prompt(asked, reply));
      final title = raw == null ? null : ChatTitler.parse(raw);
      final current = await _native.dbConversation(convId);
      // Only replace the provisional title, never one the user chose.
      if (title != null && current?['title'] == provisional) {
        await _store.rename(convId, title);
        if (!_disposed && _conversation?.id == convId) {
          _conversation = _conversation!.copyWith(title: title);
          notifyListeners();
        }
      }
    }
    if (_remembering) {
      final update = await _keeper.learn(run, asked: asked);
      if (update != null && !_disposed) {
        memoryUpdates[replySeq] = update;
        notifyListeners();
      }
    }
    await _keeper.catchUp(run);
    if (!run.preempted) _recallIndex.indexInBackground();
  }

  /// Has the model fix each chart in the reply [replyId] that cannot be
  /// drawn, replacing the fence in the stored reply with the corrected spec
  /// once it parses. A chart whose repair fails stays as written and shows
  /// the code with the parser's reason.
  Future<void> _repairCharts(BackgroundRun run, int replyId) async {
    final start = _messages.indexWhere((m) => m.id == replyId);
    if (start < 0) return;
    final fixes = <({String source, String fixed})>[];
    for (final chart in ChartRepair.broken(_messages[start].content)) {
      final raw = await run.generate(ChartRepair.prompt(chart));
      if (raw == null) break;
      final fixed = ChartRepair.corrected(chart.language, raw);
      if (fixed != null) fixes.add((source: chart.source, fixed: fixed));
    }
    // The generations above ran while the user could act: the message may
    // have been edited, versioned or continued since the charts were read,
    // and a reply in progress holds the message it is writing to. Each
    // correction applies only where its fence is still in the message as
    // it stands now.
    if (fixes.isEmpty || _disposed || busy) return;
    final at = _messages.indexWhere((m) => m.id == replyId);
    if (at < 0) return;
    final m = _messages[at];
    var content = m.content;
    for (final fix in fixes) {
      if (content.contains(fix.source)) {
        content = content.replaceFirst(fix.source, fix.fixed);
      }
    }
    if (content == m.content) return;
    _messages[at] = ChatMessage(
      id: m.id,
      seq: m.seq,
      role: m.role,
      content: content,
      imageIds: m.imageIds,
      created: m.created,
      stats: m.stats,
      version: m.version,
      versionCount: m.versionCount,
    );
    notifyListeners();
    await _native.dbUpdateMessage(
      replyId,
      content,
      jsonEncode(m.stats!.toJson()),
    );
  }

  /// Token counts for [history] and [system] under [spec], and a [cost]
  /// for re-measuring a shortened message. Exact with a tokenizer: messages
  /// keep their count in the database, so only those new since the last
  /// turn (or counted by another model) are tokenized, in one call with the
  /// system prompt and the [known] texts the prompt is fitted with. Without
  /// one, every count is an [estimateTokens] and the prompt's template
  /// markup is folded into the measured ratio.
  Future<
    ({
      Map<int, int> messages,
      int system,
      int overhead,
      bool estimated,
      Future<int> Function(String text) cost,
      Future<List<int>> Function(List<String> texts) costs,
    })
  >
  _countTokens(
    ModelSpec spec,
    String system,
    List<ChatMessage> history,
    List<String> known,
  ) async {
    final cached = {
      for (final m in history)
        if (m.tokens != null && m.tokensModel == spec.id) m.id: m.tokens!,
    };
    final missing = [
      for (final m in history)
        if (!cached.containsKey(m.id)) m,
    ];
    final engine = _assistant.engine;
    final r = await engine.countTokens([
      EngineTurn('system', system),
      for (final m in missing)
        EngineTurn(m.role == Role.user ? 'user' : 'model', m.content),
      for (final t in known) EngineTurn('user', t),
    ]);
    final counts = r.counts;
    if (counts == null) {
      final ratio = _assistant.tokensPerByte(spec);
      return (
        messages: {
          for (final m in history) m.id: estimateTokens(m.content, ratio),
        },
        system: estimateTokens(system, ratio),
        overhead: 0,
        estimated: true,
        cost: (String text) async => estimateTokens(text, ratio),
        costs: (List<String> texts) async => [
          for (final t in texts) estimateTokens(t, ratio),
        ],
      );
    }
    final fresh = {
      for (var i = 0; i < missing.length; i++) missing[i].id: counts[i + 1],
    };
    if (fresh.isNotEmpty) await _native.dbSetTokens(fresh, spec.id);
    // A text's count depends only on the text, so each is asked of the
    // engine once per reply; every request is a round trip queued behind
    // the engine.
    final tokens = <String, int>{
      for (final (i, t) in known.indexed) t: counts[1 + missing.length + i],
    };
    Future<List<int>> costs(List<String> texts) async {
      final ask = {
        for (final t in texts)
          if (!tokens.containsKey(t)) t,
      }.toList();
      if (ask.isNotEmpty) {
        final got = (await engine.countTokens([
          for (final t in ask) EngineTurn('user', t),
        ])).counts!;
        for (final (i, t) in ask.indexed) {
          tokens[t] = got[i];
        }
      }
      return [for (final t in texts) tokens[t]!];
    }

    return (
      messages: {...cached, ...fresh},
      system: counts.first,
      overhead: r.overhead!,
      estimated: false,
      cost: (String text) async => (await costs([text])).single,
      costs: costs,
    );
  }

  /// The chat's documents, with any scanned pages read first by the vision
  /// model so the question can be answered from them.
  Future<List<DocInfo>> _documents(String convId, ModelSpec spec) async {
    final docs = [
      for (final r in await _native.documentsOf(convId)) DocInfo.fromMap(r),
    ];
    if (!spec.vision || docs.every((d) => d.unreadPages == 0)) {
      return docs;
    }
    final clock = Stopwatch()..start();
    var read = 0;
    try {
      for (final d in docs.where((d) => d.unreadPages > 0)) {
        final pages = await _native.unreadPages(d.id);
        for (final (i, p) in pages.indexed) {
          final page = p['page']! as int;
          activity.value =
              'Reading ${d.name}, page $page (${i + 1} of ${pages.length})';
          final image = await _native.dbImage(
            p['image']! as String,
            thumb: false,
          );
          final g = _assistant.engine.generate([
            EngineTurn('user', readPagePrompt, [image!]),
          ], temperature: 0);
          _generation = g;
          final text = await g.text.join();
          await g.done;
          if (g.cancelled) return docs;
          await _native.setPageText(d.id, page, text);
          read++;
        }
      }
    } finally {
      _generation = null;
      activity.value = null;
      logStage(
        'aithra.docs',
        'scannedAtQuestion pages=$read ms=${clock.elapsedMilliseconds}',
      );
    }
    return [
      for (final r in await _native.documentsOf(convId)) DocInfo.fromMap(r),
    ];
  }

  /// What the user should know about how the documents were read.
  ReplyNotice? _documentNotice(
    List<DocInfo> docs,
    DocumentContext? reading,
    ModelSpec spec,
  ) {
    final unread = docs.fold(0, (n, d) => n + d.unreadPages);
    final unreadable = docs.fold(0, (n, d) => n + d.unreadablePages);
    if (unread > 0) {
      return ReplyNotice(
        'Scanned pages not read',
        "$unread scanned ${unread == 1 ? 'page has' : 'pages have'} no text "
            "layer, and ${spec.name} can't read images. Choose a model that "
            'understands images in Models to include them.',
      );
    }
    if (reading != null && !reading.whole && !reading.searched) {
      return const ReplyNotice(
        'Read the beginning only',
        'The document is longer than fits in one answer, so Aithra read its '
            'opening passages. Download "Memory across chats" in Models and '
            'Aithra finds the passages your question is about.',
      );
    }
    if (unreadable > 0) {
      return ReplyNotice(
        'Some pages not read',
        '$unreadable scanned ${unreadable == 1 ? 'page' : 'pages'} had no '
            'text Aithra could read.',
      );
    }
    return null;
  }

  /// Images are sent for the two most recent user messages that have any;
  /// older ones stay in the chat but not in the prompt.
  int _imagesSent(List<ChatMessage> history, ChatMessage m) {
    if (m.imageIds.isEmpty) return 0;
    final withImages = history.where((h) => h.imageIds.isNotEmpty).toList();
    final recent = withImages.skip(
      withImages.length - 2 < 0 ? 0 : withImages.length - 2,
    );
    return recent.contains(m) ? m.imageIds.length : 0;
  }

  /// Folds older turns into the conversation summary so the chat keeps its
  /// meaning while staying inside the model's context. It prefills most of
  /// a context, so it yields to the user's next message like other
  /// background work; until a later turn completes it, the prompt drops
  /// the oldest turns instead (see [planPrompt]).
  Future<void> _summarize({
    required Future<int> Function(String text) cost,
    required int contextTokens,
  }) async {
    final conv = _conversation;
    if (conv == null) return;
    final fresh = ConversationInfo.fromMap(
      (await _native.dbConversation(conv.id))!,
    );
    final history = [
      for (final r in await _native.dbMessageRange(
        conv.id,
        fresh.summarizedUpto,
        1 << 30,
      ))
        ChatMessage.fromMap(r),
    ];
    final fold = messagesToSummarize(history);
    if (fold.isEmpty) return;
    final text = summarizePrompt(fresh.summary, [
      for (final m in fold) (isUser: m.role == Role.user, text: m.content),
    ]);
    // The folded turns include any message that was shortened to fit its
    // own reply, so the summary request is fitted the same way.
    final request = await fitMessage(
      PromptMessage(seq: 0, isUser: true, text: text, tokens: await cost(text)),
      room: contextTokens - taskHeadroom(contextTokens),
      cost: cost,
    );
    final raw = await _assistant.engine.backgroundRun().generate([
      EngineTurn('user', request.text),
    ], temperature: 0.2);
    if (raw == null) return;
    final summary = raw.trim();
    if (summary.isEmpty) return;
    await _native.dbUpdateConversation(conv.id, {
      'summary': summary,
      'summarizedUpto': fold.last.seq + 1,
    });
  }

  /// Stops the reply in any phase: while it waits for another chat's
  /// reply, while the model loads, while it waits for the engine, or while
  /// it streams.
  Future<void> stop() async {
    unawaited(HapticFeedback.mediumImpact());
    _stopRequested = true;
    _queue.withdraw(this);
    await _tools?.cancelCalls();
    await _generation?.cancel();
  }

  /// Replaces the last reply with a new one; the old one stays among the
  /// reply's versions (see [messageVersions]).
  Future<void> regenerate({bool thinking = false}) async {
    if (busy || _messages.isEmpty) return;
    final last = _messages.first;
    if (last.role != Role.model) return;
    _messages.removeAt(0);
    notifyListeners();
    await _native.dbTruncate(_conversation!.id, last.seq, archive: true);
    final lastUser = _messages.firstWhere((m) => m.role == Role.user);
    await _reply(recallQuery: lastUser.content, thinking: thinking);
  }

  /// Whether [m] is the newest reply and stopped because the context
  /// filled, so [continueReply] can write the rest.
  bool canContinue(ChatMessage m) =>
      !busy &&
      _messages.isNotEmpty &&
      identical(_messages.first, m) &&
      m.role == Role.model &&
      switch (m.stats) {
        final stats? => switch (stats.contextFull) {
          final full? => full,
          // Written before the engine reported it: cut at the old cap?
          null => (stats.decodeTokens ?? 0) >= legacyReplyCap,
        },
        null => false,
      };

  /// Writes the rest of the newest reply, which filled the context.
  Future<void> continueReply() async {
    if (_messages.isEmpty || !canContinue(_messages.first)) return;
    _assistant.engine.preemptBackground();
    error = null;
    errorAction = null;
    await _reply(continuing: _messages.first);
  }

  /// Every version of the reply at [seq], oldest first.
  Future<List<MessageVersion>> messageVersions(int seq) async => [
    for (final v in await _native.dbMessageVersions(_conversation!.id, seq))
      MessageVersion.fromMap(v),
  ];

  /// Shows version [ord] of the message at [seq]. A reply's version
  /// replaces it; a user message's version brings back the chat that
  /// followed it.
  Future<void> selectVersion(int seq, int ord) async {
    if (busy) return;
    final conv = _conversation!;
    await _native.dbSelectVersion(conv.id, seq, ord);
    final selected = _messages.firstWhere((m) => m.seq == seq);
    if (selected.role == Role.user) {
      notices.removeWhere((s, _) => s >= seq);
      memoryUpdates.removeWhere((s, _) => s >= seq);
      _messages.clear();
      _hasMore = true;
      await loadMore();
      return;
    }
    final row = (await _native.dbMessageRange(conv.id, seq, seq + 1)).single;
    final at = _messages.indexWhere((m) => m.seq == seq);
    if (at >= 0) _messages[at] = ChatMessage.fromMap(row);
    notifyListeners();
  }

  /// Rewrites [message], a user message, and answers it again. What
  /// followed it is not lost: it stays as the message's earlier version (see
  /// [selectVersion]). Its photos and documents carry over.
  Future<void> edit(ChatMessage message, String text) async {
    if (busy || message.role != Role.user) return;
    final docs = attachments[message.id] ?? const <DocInfo>[];
    // A message with nothing left in it would leave the archived branch
    // without a live message to page from.
    if (text.trim().isEmpty && message.imageIds.isEmpty && docs.isEmpty) return;
    await _native.dbBranchFrom(_conversation!.id, message.seq);
    _messages.removeWhere((m) => m.seq >= message.seq);
    notices.removeWhere((s, _) => s >= message.seq);
    memoryUpdates.removeWhere((s, _) => s >= message.seq);
    await send(text, const [], keepImageIds: message.imageIds, docs: docs);
  }

  /// Answers again after an error.
  /// Has the engine process the opening this new chat's first reply will
  /// send, its system message and declared tools, while the app is idle on
  /// the empty chat, so that reply prefills only the user's message. Built
  /// as the reply builds it, with an empty message; a reply whose opening
  /// comes out different (a long message that leaves room for fewer tools,
  /// a voice reply) prefills in full. Only when every tool is declared: a
  /// partial selection depends on the message.
  Future<void> prepareOpening() async {
    if (_conversation != null || busy || !_assistant.idle) return;
    final spec = _assistant.engine.lastLoad!.spec;
    final contextSize = _assistant.engine.contextSize!;
    final settings = _assistant.settings;
    final profile = _remembering
        ? await _keeper.forPrompt('')
        : (stable: const <String>[], related: const <String>[]);
    final draft = SystemContext(
      now: DateTime.now(),
      aboutUser: settings.aboutUser,
      replyStyle: settings.replyStyle,
      memories: profile.stable,
      summary: null,
      spoken: false,
      direct: direct,
    );
    final counted = await _countTokens(
      spec,
      buildSystemPrompt(draft),
      const [],
      tierPrompts(draft),
    );
    final tier = await chooseTier(
      draft,
      budget: systemBudget(contextSize),
      cost: counted.cost,
    );
    final offer = await _tools?.offer(
      native: spec.runtime == Runtime.litertlm,
      budget: toolBudget(contextSize, overhead: counted.overhead, message: 0),
      modelId: spec.id,
      request: '',
      costs: counted.costs,
    );
    if (offer == null ||
        offer.declarations == null ||
        offer.instructions.isNotEmpty) {
      return;
    }
    final context = draft.withTier(tier).withTools('', canAct: true);
    final full = buildSystemPrompt(context);
    final system = await fitSystemPrompt(
      context,
      budget: systemBudget(contextSize),
      firstCost: await counted.cost(full),
      cost: counted.cost,
    );
    if (_conversation != null || busy || !_assistant.idle) return;
    await _assistant.engine.prepareOpening(system, tools: offer.declarations);
  }

  Future<void> retry() async {
    if (busy || _messages.isEmpty) return;
    final lastUser = _messages.firstWhere((m) => m.role == Role.user);
    error = null;
    errorAction = null;
    await _reply(recallQuery: lastUser.content);
  }

  // A reply stopped by [dispose] (voice mode closed mid-answer) still winds
  // down afterwards; nobody listens any more, so its updates go nowhere.
  // [streaming] is left undisposed for the same reason; it holds nothing
  // but text.
  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _stopRequested = true;
    _queue.withdraw(this);
    _generation?.cancel();
    finding.dispose();
    super.dispose();
  }
}
