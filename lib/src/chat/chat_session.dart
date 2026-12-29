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
import '../memory/remember.dart';
import '../models/catalog.dart';
import '../platform/native.dart';
import '../share/shared_item.dart';
import '../tools/action_writer.dart';
import '../tools/engine_calls.dart';
import '../tools/phone_areas.dart';
import '../tools/plan.dart';
import '../tools/tool_history.dart';
import '../tools/tool_kit.dart';
import '../tools/tool_protocol.dart';
import '../tools/tool.dart';
import '../tools/tool_run.dart';
import 'chart_repair.dart';
import 'chart_spec.dart';
import 'chat_actions.dart';
import 'chat_export.dart';
import 'chat_folder.dart';
import 'chat_models.dart';
import 'chat_titler.dart';
import 'chat_store.dart';
import 'context_builder.dart';
import 'prompts.dart' show PromptTier;
import 'reply_queue.dart';
import 'claim_judge.dart';
import 'token_counter.dart';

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
    DateTime Function() clock = DateTime.now,
  }) : _tools = tools,
       _now = clock,
       _native = native,
       _assistant = assistant,
       _store = store,
       _keeper = keeper,
       _recallIndex = recall,
       _queue = queue,
       _conversation = conversation {
    _assistant.engine.addListener(_onEngine);
  }

  static const int pageSize = 30;

  final NativeBridge _native;
  final Assistant _assistant;
  final ChatStore _store;
  final MemoryKeeper _keeper;
  final RecallIndex _recallIndex;
  final ReplyQueue _queue;
  final ToolKit? _tools;
  final DateTime Function() _now;

  late final TokenCounter _counter = TokenCounter(_native, _assistant);
  bool _disposed = false;

  ConversationInfo? _conversation;
  final List<ChatMessage> _messages = [];
  bool _hasMore = true;
  bool _loading = false;
  int _localSeq = -1;

  ReplyPhase phase = ReplyPhase.idle;

  /// What the reply in progress is preparing to do on the phone, in words;
  /// null while it writes or thinks.
  String? doing;
  final StreamingText streaming = StreamingText();
  Completer<void>? _replying;

  /// Completes once the reply in progress, if any, has ended and been
  /// saved.
  Future<void> get settled => _replying?.future ?? Future.value();
  Generation? _generation;
  late final ChatFolder _folder = ChatFolder(_native);

  /// The tokens the engine held after this chat's last reply, everything
  /// earlier questions brought along included; null when not known.
  int? _held;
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
  final Map<int, List<MemoryUpdate>> memoryUpdates = {};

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
  Map<int, List<ToolRun>> get actions => _acting.runs;
  late final ChatActions _acting = ChatActions(
    _native,
    _tools,
    changed: notifyListeners,
  );

  /// Set by a reply that made calls that all ran, so the model answers
  /// again with their results.
  bool _followUp = false;

  /// Whether the last run of the model ended with nothing for the user: no
  /// words, and no card from an earlier run for the same message.
  bool _blank = false;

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

  int _views = 0;
  Completer<void>? _unseen;

  /// A screen shows this session until it calls [hide].
  void show() => _views++;

  void hide() {
    if (--_views > 0) return;
    _unseen?.complete();
    _unseen = null;
  }

  /// Completes once no screen shows this session. A screen outlives the
  /// moment another chat is opened: it fades out, and saves its draft when
  /// it goes.
  Future<void> get unseen =>
      _views == 0 ? Future.value() : (_unseen ??= Completer<void>()).future;

  /// Whether a photo is among the messages read so far.
  bool get showsPhotos => _messages.any((m) => m.imageIds.isNotEmpty);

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
    await _acting.load(convId);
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
    await _acting.skipPending();
    error = null;
    errorAction = null;
    final now = _now();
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
    final id = _now().microsecondsSinceEpoch.toString();
    final now = _now().millisecondsSinceEpoch;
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
      var askedAgain = false;
      do {
        _followUp = _blank = false;
        delivered =
            await _replyIn(_conversation!, recallQuery, continuing, thinking) ||
            delivered;
        if (_blank && !askedAgain) {
          askedAgain = true;
          continue;
        }
        if (_blank) {
          error = 'Aithra found no words for this. Try again.';
          notifyListeners();
        }
        askedAgain = false;
        recallQuery = null;
        continuing = null;
        thinking = false;
      } while ((_followUp || _blank && askedAgain) && !_stopRequested);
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
      final draft = _draft(fresh, profile.stable);
      // Everything the prompt is fitted with that is known now is counted
      // in the same request as the history.
      final past = _pastActions(history);
      final known = [
        ...tierPrompts(draft),
        ...turnContextCandidates(related: profile.related, recalled: recalled),
        ?_declarations(null),
        for (final mayHoldClaim in [false, true])
          PhoneOffer.beside(
            draft.now,
            acting: _tools != null && _assistant.settings.actionsEnabled,
            repliedInWords: true,
            mayHoldClaim: mayHoldClaim,
            done: past.done,
          ),
      ];
      var counted = await _counter.count(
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
        counted = await _counter.count(
          spec,
          buildSystemPrompt(draft),
          history,
          known,
        );
      }
      final opening = await _openingFor(
        draft,
        spec,
        counted,
        contextSize,
        history,
      );
      final _Opening(:system, :phone, toolMode: toolMode, :declarations) =
          opening;
      logStage(
        'aithra.reply',
        'context=$contextSize tier=${opening.tier.name} '
            'tools=${phone == null ? 'off' : toolMode.name}',
      );
      // The tool turns of earlier replies are counted in one request.
      await counted.costs([
        for (final m in history) ..._runCostTexts(m, toolMode),
      ]);
      final messages = [
        for (final m in history)
          if (!opening.omits(m))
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
          opening.tokens -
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
      // What the phone answers is read against the clock: which event is
      // next, how long an alarm is away. A reply that may claim what
      // was never done must not be taken for proof that it was.
      final inWords = history
          .take(history.lastIndexWhere(_isUser))
          .where((m) => !_isUser(m) && !opening.acted.contains(m.seq));
      final now = PhoneOffer.beside(
        draft.now,
        acting: phone != null,
        repliedInWords: inWords.isNotEmpty,
        mayHoldClaim: inWords.any((m) => m.stats?.claimsAction != false),
        done: past.done,
      );
      final nowTokens = now.isEmpty ? 0 : await counted.cost(now);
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
        systemTokens: opening.tokens,
        overheadTokens: counted.overhead,
      );
      final turns = [
        EngineTurn('system', plan.system),
        for (final p in plan.messages)
          _engineTurn(p, history, identical(p, newest) ? contextText : ''),
      ];
      // The engine also still holds what earlier questions brought along,
      // which the plan does not carry.
      final reuse = switch (_held) {
        final held? =>
          held + newest.tokens + replyHeadroom(contextSize) <= contextSize,
        null => true,
      };

      // Stop pressed while the model loaded or the prompt was assembled.
      if (_stopRequested) return false;
      final generation = _assistant.engine.generate(
        turns,
        keepContext: true,
        reuse: reuse,
        thinking: thinking,
        tools: declarations,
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
      final run = (await generation.done).withRun(
        direct: fresh.direct,
        backend: _assistant.engine.lastLoad?.backend.id,
      );
      // The words it continues keep their own verdict, or the lack of one.
      final metrics = continuing == null
          ? run
          : run.judged(claimsAction: continuing.stats?.claimsAction);
      await sub.cancel();
      await thoughtSub.cancel();
      _held = metrics.contextTokens;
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
      final List<RawCall> called;
      final String said;
      if (toolMode == ToolMode.text) {
        final parsed = parseToolReply(raw.toString());
        called = parsed.calls;
        said = parsed.text;
      } else {
        called = [
          for (final c in generation.toolCalls)
            RawCall(c['name']! as String, c['arguments']),
          for (final c in generation.unreadableCalls) unreadableCall(c),
        ];
        said = streaming.full;
      }
      final (text: written, calls: rawCalls) = ChartRepair.fenced(said, called);
      final shownText = await _drawable(
        written,
        question: history.lastWhere(_isUser).content,
      );
      final toKeep = [
        if (opening.remembers)
          for (final c in rawCalls)
            if (c.name == Remember.tool) c,
      ];
      if (phone == null &&
          rawCalls.length > toKeep.length &&
          toKeep.isEmpty &&
          shownText.trim().isEmpty) {
        throw _assistant.settings.actionsEnabled
            ? ReplyFailure(
                '${spec.name} has too little context on this phone to act '
                'on it.',
                ErrorAction.openModels,
              )
            : const ReplyFailure(
                'Acting on your phone is turned off.',
                ErrorAction.actOnPhone,
              );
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
        // A continuation with nothing to add leaves its reply as it is.
        _blank =
            !generation.cancelled && continuing == null && !_shown(history);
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
      // What earlier replies to the same message did.
      final chain = [
        for (final m in history.skip(history.lastIndexWhere(_isUser)))
          ...?actions[m.id],
      ];
      final toDo = [
        for (final c in rawCalls)
          if (!toKeep.contains(c)) c,
      ];
      final runs = newRuns([
        for (final c in toKeep) await _keep(c),
        if (phone != null && toDo.isNotEmpty)
          ...await _writeActions(
            phone,
            toDo,
            history,
            native: toolMode == ToolMode.native,
          ),
      ], chain);
      // Stopped before a call was written, or only repeats of this chain.
      if (text.isEmpty && runs.isEmpty) {
        _blank = !_stopRequested && !_shown(history);
        return false;
      }
      final saved = await _native.dbAddMessage(
        convId: conv.id,
        role: 'model',
        content: text,
        images: const [],
        stats: jsonEncode(metrics.toJson()),
        now: _now().millisecondsSinceEpoch,
      );
      _messages.insert(
        0,
        ChatMessage(
          id: saved['id']! as int,
          seq: saved['seq']! as int,
          role: Role.model,
          content: text,
          imageIds: const [],
          created: _now(),
          stats: metrics,
          version: saved['version']! as int,
          versionCount: saved['versionCount']! as int,
        ),
      );
      unawaited(HapticFeedback.selectionClick());
      unawaited(_store.upsert(conv.id));
      if (runs.isNotEmpty) {
        final id = saved['id']! as int;
        await _acting.begin(id, phone?.registry, runs, already: chain);
        _followUp = !interrupted && ToolRunner.goesOn(actions[id]!, chain);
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
      final asked = history.lastWhere(_isUser);
      _reportFailures(
        replySeq,
        _keepHouse(
          conv.id,
          spec: spec,
          contextSize: contextSize,
          used: metrics.contextTokens,
          fixed: opening.tokens + counted.overhead,
          costs: counted.costs,
          // The reply that follows the tool calls names the chat and
          // updates memory.
          learn: runs.isEmpty
              ? (run) => _learn(
                  run,
                  conv.id,
                  replySeq,
                  history,
                  asked.content,
                  text,
                  replyId: saved['id']! as int,
                )
              : null,
        ),
      );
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
      doing = null;
      streaming.value = '';
      streaming._buffer.clear();
      notifyListeners();
    }
  }

  static bool _isUser(ChatMessage m) => m.role == Role.user;

  /// Whether a reply to the newest message of [history] left a card.
  bool _shown(List<ChatMessage> history) => history
      .skip(history.lastIndexWhere(_isUser))
      .any((m) => actions[m.id]?.any(shownRun) ?? false);

  /// Stores what the chat model was asked to remember with [call].
  Future<ToolRun> _keep(RawCall call) async {
    final (:facts, :error) = Remember.read(call);
    return error == null
        ? Remember.kept(facts, known: await _keeper.keep(facts))
        : Remember.refused(call, error);
  }

  /// The tool calls that carry out what the chat model handed over in
  /// [handoffs], written apart from the chat (ActionWriter).
  Future<List<ToolRun>> _writeActions(
    PhoneOffer phone,
    List<RawCall> handoffs,
    List<ChatMessage> history, {
    required bool native,
  }) => writeHandoffs(
    ActionWriter(
      engineCalls(
        _assistant.engine,
        native: native,
        onStart: (g) => _generation = g,
      ),
    ),
    ToolRunner(phone.registry, _tools!.env),
    phone,
    handoffs,
    now: _tools.env.now(),
    said: history.lastWhere(_isUser).content,
    earlier: [
      for (final m in history)
        for (final r in actions[m.id] ?? const <ToolRun>[])
          if (r.state == RunState.done) r,
    ],
    onStart: (handoff) {
      doing = handoff.request;
      notifyListeners();
    },
  );

  /// What was done on the phone in the exchanges of [history] before the
  /// newest message, and the messages of those exchanges. While Aithra may
  /// not act they are told in the opening and not as turns: shown a request
  /// that was carried out, the model says the next one was too.
  ({List<ToolRun> done, Set<int> seqs}) _pastActions(
    List<ChatMessage> history,
  ) {
    final done = <ToolRun>[];
    final seqs = <int>{};
    var exchange = <ChatMessage>[];
    for (final m in history) {
      if (_isUser(m)) {
        final runs = [
          for (final e in exchange)
            for (final r in actions[e.id] ?? const <ToolRun>[])
              if (r.app != Remember.app) r,
        ];
        if (runs.isNotEmpty) {
          done.addAll(runs.where((r) => r.state == RunState.done));
          seqs.addAll(exchange.map((e) => e.seq));
        }
        exchange = [];
      }
      exchange.add(m);
    }
    return (done: done, seqs: seqs);
  }

  /// The prompt turns of [m]: itself, and for a reply that made tool calls
  /// what came of them.
  Future<List<PromptMessage>> _promptTurns(
    ChatMessage m,
    List<ChatMessage> history,
    ModelSpec spec,
    ToolMode mode,
    CountedPrompt counted,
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
          ofReply: true,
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

  /// The chat as stored now and its messages that are not folded.
  Future<({ConversationInfo fresh, List<ChatMessage> history})> _stored(
    String convId,
  ) async {
    final fresh = ConversationInfo.fromMap(
      (await _native.dbConversation(convId))!,
    );
    return (
      fresh: fresh,
      history: [
        for (final r in await _native.dbMessageRange(
          convId,
          fresh.summarizedUpto,
          1 << 30,
        ))
          ChatMessage.fromMap(r),
      ],
    );
  }

  /// [_stored], and what memory brings to the question: messages recalled
  /// for [recallQuery], from this chat's folded part and from other chats,
  /// and the profile lines.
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
    final (:fresh, :history) = await _stored(conv.id);
    final recalling = recallQuery != null
        ? _recallIndex.recall(
            recallQuery,
            conv.id,
            foldedUpto: fresh.summarizedUpto,
            others: remembering,
          )
        : Future<RecallOutcome>.value(const RecallOff());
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

  /// What the system message of [chat] is built from, before its size is
  /// settled.
  SystemContext _draft(ConversationInfo? chat, List<String> memories) =>
      SystemContext(
        now: _now(),
        aboutUser: _assistant.settings.aboutUser,
        replyStyle: _assistant.settings.replyStyle,
        memories: memories,
        summary: chat?.summary,
        spoken: spoken,
        direct: chat?.direct ?? direct,
        phone: toolsPrompt(null, ToolMode.native, remember: _remembering),
      );

  /// The tools a runtime with native tool calling is given, or null for none.
  /// While acting is off the phone is declared as switched off; in a context
  /// too small for the tools it is not declared at all.
  String? _declarations(PhoneOffer? phone) {
    final offered = [
      if (_remembering) Remember.declaration,
      if (phone != null)
        phone.declaration
      else if (!_assistant.settings.actionsEnabled)
        PhoneOffer.offDeclaration,
    ];
    return offered.isEmpty ? null : jsonEncode(offered);
  }

  /// The system message and declared tool a prompt opens with, fitted to
  /// the loaded model's context.
  Future<_Opening> _openingFor(
    SystemContext draft,
    ModelSpec spec,
    CountedPrompt counted,
    int contextSize,
    List<ChatMessage> history,
  ) async {
    final past = _pastActions(history);
    // The richest built-in instruction the context can afford, measured
    // rather than assumed from a model name.
    final tier = await chooseTier(
      draft,
      budget: systemBudget(contextSize),
      cost: counted.cost,
    );
    final native = spec.runtime == Runtime.litertlm;
    final notes = draft.summary == null
        ? 0
        : min(await counted.cost(draft.summary!), noteBudget(contextSize));

    final toolMode = native ? ToolMode.native : ToolMode.text;
    Future<_Opening> open(PhoneOffer? phone) async {
      final done = phone == null ? past.done : const <ToolRun>[];
      final context = draft
          .withTier(tier)
          .withPhone(
            toolsPrompt(phone, toolMode, remember: _remembering, done: done),
          );
      final full = buildSystemPrompt(context);
      final fullTokens = tier == draft.tier && context.phone == draft.phone
          ? counted.system
          : await counted.cost(full);
      // What the note on the phone and the notes on this chat take comes
      // from the conversation's room, never from what is known about the
      // user.
      final system = await fitSystemPrompt(
        context,
        budget:
            systemBudget(contextSize) +
            notes +
            (context.phone == draft.phone
                ? 0
                : await counted.cost(context.phone)),
        firstCost: fullTokens,
        cost: counted.cost,
      );
      final declarations = native ? _declarations(phone) : null;
      return _Opening(
        system: system,
        tier: tier,
        phone: phone,
        acted: past.seqs,
        remembers: _remembering,
        toolMode: toolMode,
        declarations: declarations,
        tokens:
            (system == full ? fullTokens : await counted.cost(system)) +
            (declarations == null ? 0 : await counted.cost(declarations)),
      );
    }

    final phone = await _tools?.phone();
    final opening = await open(phone);
    // A context too small for the tools and a message goes without the
    // tools: the message keeps at least the room the reply has.
    return phone != null &&
            contextSize - opening.tokens - counted.overhead <
                2 * replyHeadroom(contextSize)
        ? open(null)
        : opening;
  }

  /// [p] as the engine takes it, with what was looked up for it.
  EngineTurn _engineTurn(
    PromptMessage p,
    List<ChatMessage> history,
    String context,
  ) {
    final isTool = p.results.isNotEmpty;
    return EngineTurn(
      isTool
          ? 'tool'
          : p.isUser
          ? 'user'
          : 'model',
      isTool ? '' : p.text,
      const [],
      context,
      [
        for (final c in p.calls) {'name': c.name, 'arguments': c.arguments},
      ],
      [
        for (final r in p.results)
          {'name': r.name, (r.isError ? 'error' : 'result'): r.text},
      ],
      p.imageCount > 0
          ? history.firstWhere((h) => h.seq == p.seq).imageIds
          : const [],
    );
  }

  /// The user's tap on action [ord] of reply [m]: its verb ([run]) or
  /// Cancel. When every action of the reply is answered, the model finishes
  /// its answer with the results.
  Future<void> resolveAction(
    ChatMessage m,
    int ord, {
    required bool run,
  }) async {
    if (!await _acting.resolve(m.id, ord, run: run)) return;
    if (!busy && _messages.isNotEmpty && identical(_messages.first, m)) {
      await _reply();
    }
  }

  /// Runs failed action [ord] of [m] again, after the user fixed its cause.
  Future<void> retryAction(ChatMessage m, int ord) => _acting.retry(m.id, ord);

  /// Reverses done action [ord] of [m]; the reason it could not be, if so.
  Future<String?> undoAction(ChatMessage m, int ord) => _acting.undo(m.id, ord);

  /// Changes the arguments of proposal [ord] of [m] to [args]; the reason
  /// they cannot run, if so.
  Future<String?> editAction(
    ChatMessage m,
    int ord,
    Map<String, Object?> args,
  ) => _acting.edit(m.id, ord, args);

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

  /// Housekeeping once the reply is in and the engine is free. Each step
  /// yields to the user's next message (see [BackgroundRun]); a new message
  /// ends the whole run.
  Future<void> _keepHouse(
    String convId, {
    required ModelSpec spec,
    required int contextSize,
    required int? used,
    required int fixed,
    required Future<List<int>> Function(List<String> texts) costs,
    required Future<void> Function(BackgroundRun run)? learn,
  }) async {
    final run = _assistant.engine.backgroundRun();
    await learn?.call(run);
    await _folder.run(
      convId: convId,
      run: run,
      used: used,
      fixed: fixed,
      contextTokens: contextSize,
      costs: costs,
      told: (m) => [
        if (m.content.isNotEmpty) m.content,
        for (final r in actions[m.id] ?? const <ToolRun>[])
          '(${r.title}: ${r.summary}. ${r.told})',
      ].join('\n'),
    );
    await _prepareNext(
      run,
      convId,
      spec,
      contextSize,
      reuse: used == null || used <= chatLimit(contextSize),
    );
    if (learn == null) return;
    await _keeper.catchUp(run);
    await _judgeReplies(run);
    if (!run.preempted) _recallIndex.indexInBackground();
  }

  /// Whether the user began a message here since the chat was opened.
  bool _writing = false;
  EngineStatus? _lastStatus;

  /// The user is writing a message: its reply needs the verdicts on the
  /// replies before it. A chat that is only read needs none.
  void onWriting() {
    if (_writing) return;
    _writing = true;
    unawaited(_judgeInBackground());
  }

  void _onEngine() {
    final now = _assistant.engine.status;
    if (_writing &&
        now == EngineStatus.ready &&
        _lastStatus != EngineStatus.ready) {
      unawaited(_judgeInBackground());
    }
    _lastStatus = now;
  }

  /// [_judgeReplies] in a run of its own. What it leaves is judged after the
  /// next reply, and brings the note until then.
  Future<void> _judgeInBackground() async {
    try {
      await _judgeReplies(_assistant.engine.backgroundRun());
    } on PlatformException catch (e) {
      logStage('aithra.judge', 'failed=${e.message ?? e.code}');
    }
  }

  /// Has the model judge the replies of the prompt that nobody judged and
  /// that ran no action, newest first (see [ClaimJudge]).
  Future<void> _judgeReplies(BackgroundRun run) async {
    final conv = _conversation;
    final contextTokens = _assistant.engine.contextSize;
    if (conv == null || contextTokens == null) return;
    var asked = '';
    final unjudged = <(String, ChatMessage)>[];
    for (final m in (await _stored(conv.id)).history) {
      if (_isUser(m)) {
        asked = m.content;
      } else if (m.stats?.claimsAction == null &&
          (actions[m.id]?.isEmpty ?? true)) {
        unjudged.add((asked, m));
      }
    }
    for (final (asked, m) in unjudged.reversed) {
      final raw = await run.generate(
        ClaimJudge.prompt(asked, m.content, contextTokens: contextTokens),
      );
      if (raw == null || _disposed) return;
      // The user may have changed the reply meanwhile.
      final at = _messages.indexWhere((x) => x.id == m.id);
      if (at >= 0 && _messages[at].content != m.content) continue;
      final stats = (m.stats ?? const RunMetrics()).judged(
        claimsAction: ClaimJudge.parse(raw),
      );
      await _native.dbSetStats(m.id, jsonEncode(stats.toJson()));
      final now = _messages.indexWhere((x) => x.id == m.id);
      if (now >= 0) _messages[now] = _messages[now].withStats(stats);
    }
  }

  /// Has the engine hold what the next message of this chat will follow,
  /// when the housekeeping changed it: older messages folded into notes,
  /// something learned about the user. Without [reuse] it also lets go of
  /// what earlier questions brought along.
  Future<void> _prepareNext(
    BackgroundRun run,
    String convId,
    ModelSpec spec,
    int contextSize, {
    required bool reuse,
  }) async {
    final (:fresh, :history) = await _stored(convId);
    // A reply whose actions wait for the user goes on from their outcome.
    if (history.isEmpty ||
        _isUser(history.last) ||
        (actions[history.last.id] ?? const []).any((r) => !r.resolved)) {
      return;
    }
    final draft = _draft(
      fresh,
      _remembering ? (await _keeper.forPrompt('')).stable : const [],
    );
    final counted = await _counter.count(
      spec,
      buildSystemPrompt(draft),
      history,
      tierPrompts(draft),
    );
    final opening = await _openingFor(
      draft,
      spec,
      counted,
      contextSize,
      history,
    );
    final messages = [
      for (final m in history)
        if (!opening.omits(m))
          ...await _promptTurns(m, history, spec, opening.toolMode, counted),
    ];
    final taken = messages.fold(0, (n, m) => n + m.tokens);
    // Not folded yet: the next reply decides which messages it leaves out.
    if (opening.tokens + counted.overhead + taken > chatLimit(contextSize)) {
      return;
    }
    if (run.preempted) return;
    await run.prepare(
      [
        EngineTurn('system', opening.system),
        for (final p in messages) _engineTurn(p, history, ''),
      ],
      tools: opening.declarations,
      reuse: reuse,
    );
    if (!run.preempted && !reuse) _held = null;
  }

  /// Names a new chat and lets the model update the user's profile.
  Future<void> _learn(
    BackgroundRun run,
    String convId,
    int replySeq,
    List<ChatMessage> history,
    String asked,
    String reply, {
    required int replyId,
  }) async {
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
      // What the user asked to have remembered is stored already.
      final kept = chainOf(_messages.firstWhere((m) => m.id == replyId)).any(
        (m) => (actions[m.id] ?? const []).any((r) => r.app == Remember.app),
      );
      final updates = await _keeper.learn(run, asked: kept ? '' : asked);
      if (updates.isNotEmpty && !_disposed) {
        memoryUpdates[replySeq] = updates;
        notifyListeners();
      }
    }
  }

  /// [reply] with each chart that cannot be drawn written again by the model,
  /// told why, for as long as it gives an answer not refused before. Part of
  /// the reply: the user sees the chart being drawn, never a failed try. One
  /// it cannot fix stays as written, for the model to read in the next turn.
  Future<String> _drawable(String reply, {required String question}) async {
    var text = reply;
    for (final broken in ChartRepair.broken(reply).reversed) {
      final tried = {broken.source};
      BrokenChart? chart = broken;
      while (chart != null && !_stopRequested) {
        final spec = await _corrected(chart, question);
        if (spec == null) return text;
        chart = ChartRepair.check(ChartRepair.languageFor(spec, broken), spec);
        if (chart == null) {
          text = ChartRepair.replaced(text, broken, spec);
        } else if (!tried.add(spec)) {
          break;
        }
      }
    }
    for (final chart in ChartRepair.points(text).reversed) {
      if (_stopRequested) return text;
      final spec = await _corrected(chart, question);
      if (spec == null) return text;
      // Anything but a formula leaves the points as they were written.
      if (ChartSpec.languageOf(spec, closed: true) == 'plot' &&
          ChartRepair.check('plot', spec) == null) {
        text = ChartRepair.replaced(text, chart, spec);
      }
    }
    return text;
  }

  /// What the model makes of [chart], or null when it was stopped.
  Future<String?> _corrected(BrokenChart chart, String question) async {
    final fix = _generation = _assistant.engine.generate(
      ChartRepair.prompt(chart, question: question),
      temperature: 0,
    );
    final out = StringBuffer();
    final sub = fix.text.listen(out.write);
    await fix.done;
    await sub.cancel();
    return fix.cancelled ? null : ChartRepair.specIn('$out');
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
    _folder.forget();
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
    _folder.forget();
    await _native.dbBranchFrom(_conversation!.id, message.seq);
    _messages.removeWhere((m) => m.seq >= message.seq);
    notices.removeWhere((s, _) => s >= message.seq);
    memoryUpdates.removeWhere((s, _) => s >= message.seq);
    await send(text, const [], keepImageIds: message.imageIds, docs: docs);
  }

  /// Has the engine process the opening this new chat's first reply will
  /// send, its system message and declared tool, while the app is idle on
  /// the empty chat, so that reply prefills only the user's message. Built
  /// as the reply builds it; a reply whose opening comes out different (a
  /// voice reply, a setting changed since) prefills in full.
  Future<void> prepareOpening() async {
    if (_conversation != null || busy || !_assistant.idle) return;
    final spec = _assistant.engine.lastLoad!.spec;
    final contextSize = _assistant.engine.contextSize!;
    final draft = _draft(
      null,
      _remembering ? (await _keeper.forPrompt('')).stable : const [],
    );
    final counted = await _counter.count(
      spec,
      buildSystemPrompt(draft),
      const [],
      tierPrompts(draft),
    );
    final opening = await _openingFor(
      draft,
      spec,
      counted,
      contextSize,
      const [],
    );
    if (_conversation != null || busy || !_assistant.idle) return;
    await _assistant.engine.prepare([
      EngineTurn('system', opening.system),
    ], tools: opening.declarations);
  }

  /// Answers again after an error.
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
    _assistant.engine.removeListener(_onEngine);
    finding.dispose();
    super.dispose();
  }
}

/// What a prompt opens with, and what it costs.
class _Opening {
  const _Opening({
    required this.system,
    required this.tier,
    required this.phone,
    required this.acted,
    required this.remembers,
    required this.toolMode,
    required this.declarations,
    required this.tokens,
  });

  final String system;
  final PromptTier tier;
  final PhoneOffer? phone;

  /// The messages of the exchanges that ran actions on the phone.
  final Set<int> acted;

  /// Whether the model may keep what the user asks it to remember.
  final bool remembers;

  /// Whether [m] is told in [system] and not as a turn.
  bool omits(ChatMessage m) => phone == null && acted.contains(m.seq);

  final ToolMode toolMode;
  final String? declarations;

  /// The system message and the declarations.
  final int tokens;
}
