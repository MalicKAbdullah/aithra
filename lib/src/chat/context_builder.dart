import 'dart:convert';

import '../model_output.dart';
import '../prompt_dates.dart';
import '../tools/tool_history.dart';
import 'prompts.dart';

/// What one tap can do about a failed reply.
enum ErrorAction { openModels, actOnPhone }

/// A reply that cannot be written for a reason the user can fix, with the
/// action that fixes it.
class ReplyFailure implements Exception {
  const ReplyFailure(this.message, this.action);

  final String message;
  final ErrorAction action;

  @override
  String toString() => message;
}

/// One message of history as the prompt builder sees it.
class PromptMessage {
  const PromptMessage({
    required this.seq,
    required this.isUser,
    required this.text,
    required this.tokens,
    this.imageCount = 0,
    this.calls = const [],
    this.results = const [],
    this.ofReply = false,
  });

  final int seq;

  /// Whether the turn is the user's side of the conversation; a turn that
  /// carries tool results is.
  final bool isUser;

  /// Tool calls a model turn made, for a runtime with native tool calling.
  final List<SentCall> calls;

  /// Results a `tool` turn carries (native tool calling); [text] is their
  /// text form, for counting.
  final List<SentResult> results;

  /// Made from a reply: its text, its calls or what came of them.
  final bool ofReply;
  final String text;
  final int imageCount;

  /// Tokens this message adds to a prompt: exact under the loaded model's
  /// tokenizer, or [estimateTokens] when the runtime has none.
  final int tokens;

  /// Whether the user wrote it: what came of a reply's actions also stands
  /// on the user's side of the prompt.
  bool get asks => isUser && !ofReply;

  PromptMessage withText(String text, int tokens) => PromptMessage(
    seq: seq,
    isUser: isUser,
    text: text,
    tokens: tokens,
    imageCount: imageCount,
    calls: calls,
    results: results,
    ofReply: ofReply,
  );
}

class PromptPlan {
  const PromptPlan(this.system, this.messages, this.promptTokens);

  final String system;

  /// The suffix of the history that fits, oldest first.
  final List<PromptMessage> messages;

  /// Prompt size, exact or estimated like the messages' counts.
  final int promptTokens;
}

/// A message the prompt no longer carries, recalled for its meaning.
class RecalledMessage {
  const RecalledMessage({
    required this.fromUser,
    required this.text,
    this.ofThisChat = false,
  });

  /// From the folded part of the chat it is recalled in, not another chat.
  final bool ofThisChat;

  /// Whether the user wrote it; otherwise it is one of Aithra's replies.
  final bool fromUser;
  final String text;
}

/// Everything the hidden system message carries besides who Aithra is. It
/// holds only what stays the same from turn to turn, so the engine can keep
/// the processed conversation and prefill just the new message; material
/// retrieved per turn goes with that turn (see [buildTurnContext]).
class SystemContext {
  const SystemContext({
    required this.now,
    this.aboutUser = '',
    this.replyStyle = '',
    this.memories = const [],
    this.summary,
    this.spoken = false,
    this.tier = PromptTier.full,
    this.direct = false,
    this.phone = '',
  });

  final DateTime now;

  /// What the system message says about acting on the phone
  /// (PhoneOffer.note); empty when Aithra may not act, and the message then
  /// says nothing about it.
  final String phone;

  /// The reply is spoken (voice mode), not read.
  final bool spoken;

  /// How much built-in instruction the model's context can afford.
  final PromptTier tier;

  /// Direct mode: frank answers without the cautious defaults.
  final bool direct;

  /// The user's custom instructions.
  final String aboutUser;
  final String replyStyle;

  /// Long-term memories, most important first.
  final List<String> memories;

  /// The summary of this chat's earlier turns.
  final String? summary;

  /// A smaller version for a system message over its budget, or null when
  /// nothing optional is left. Memories go first, from the end of the list
  /// (half at a time), then the custom instructions are shortened, then the
  /// notes on this chat, from their oldest: written for a larger context,
  /// they can be longer than this one allows.
  SystemContext? shed() {
    if (memories.isNotEmpty) {
      return _copy(memories: memories.sublist(0, memories.length ~/ 2));
    }
    if (aboutUser.length > _minInstructionChars ||
        replyStyle.length > _minInstructionChars) {
      String half(String s) =>
          s.length > _minInstructionChars ? clipChars(s, s.length ~/ 2) : s;
      return _copy(aboutUser: half(aboutUser), replyStyle: half(replyStyle));
    }
    if (summary case final notes? when notes.length > _minInstructionChars) {
      return _copy(summary: '…${notes.substring(notes.length ~/ 2)}');
    }
    return null;
  }

  static const _minInstructionChars = 100;

  SystemContext withTier(PromptTier tier) => SystemContext(
    now: now,
    aboutUser: aboutUser,
    replyStyle: replyStyle,
    memories: memories,
    summary: summary,
    spoken: spoken,
    tier: tier,
    direct: direct,
    phone: phone,
  );

  SystemContext withPhone(String phone) => SystemContext(
    now: now,
    aboutUser: aboutUser,
    replyStyle: replyStyle,
    memories: memories,
    summary: summary,
    spoken: spoken,
    tier: tier,
    direct: direct,
    phone: phone,
  );

  SystemContext _copy({
    String? aboutUser,
    String? replyStyle,
    List<String>? memories,
    String? summary,
  }) => SystemContext(
    now: now,
    aboutUser: aboutUser ?? this.aboutUser,
    replyStyle: replyStyle ?? this.replyStyle,
    memories: memories ?? this.memories,
    summary: summary ?? this.summary,
    spoken: spoken,
    tier: tier,
    direct: direct,
    phone: phone,
  );
}

/// Tokens kept free when history is trimmed, so a reply always has room. A
/// reply is not limited to this: it may use everything still free, and ends
/// when the model finishes or the user stops it.
int replyHeadroom(int contextTokens) => contextTokens ~/ 4;

/// The same for background work (summaries, page reading), whose output is
/// shorter than a chat reply.
int taskHeadroom(int contextTokens) => contextTokens ~/ 8;

/// The share of the context the system message may take, so memories and
/// instructions never crowd out the conversation itself.
int systemBudget(int contextTokens) => (contextTokens * 0.3).floor();

/// The bare system messages (without the optional parts) [chooseTier]
/// measures, richest first; the smallest tier needs no measuring.
List<String> tierPrompts(SystemContext context) {
  final bare = SystemContext(
    now: context.now,
    spoken: context.spoken,
    direct: context.direct,
  );
  // PromptTier.values runs from richest to smallest.
  return [
    for (final tier in PromptTier.values.take(PromptTier.values.length - 1))
      buildSystemPrompt(bare.withTier(tier)),
  ];
}

/// The richest built-in instruction whose bare system message (without the
/// optional parts) costs at most [budget] tokens by [cost]; the smallest
/// tier when none does, since there is nothing smaller to give.
Future<PromptTier> chooseTier(
  SystemContext context, {
  required int budget,
  required Future<int> Function(String text) cost,
}) async {
  for (final (i, prompt) in tierPrompts(context).indexed) {
    if (await cost(prompt) <= budget) return PromptTier.values[i];
  }
  return PromptTier.values.last;
}

/// Builds the system message for [context], shedding optional parts (see
/// [SystemContext.shed]) until it costs at most [budget] tokens as measured
/// by [cost]. [firstCost] is the cost of the full message when the caller
/// already measured it.
Future<String> fitSystemPrompt(
  SystemContext context, {
  required int budget,
  required int firstCost,
  required Future<int> Function(String text) cost,
}) async {
  var current = context;
  var text = buildSystemPrompt(current);
  var tokens = firstCost;
  while (tokens > budget) {
    final smaller = current.shed();
    if (smaller == null) break;
    current = smaller;
    text = buildSystemPrompt(current);
    tokens = await cost(text);
  }
  return text;
}

/// The system message: who Aithra is, the user's custom instructions, what
/// it remembers about the user, and the summary of this chat's earlier
/// turns.
String buildSystemPrompt(SystemContext context) {
  final SystemContext(
    :now,
    :aboutUser,
    :replyStyle,
    :memories,
    :summary,
    :spoken,
    :tier,
    :direct,
    :phone,
  ) = context;
  final b = StringBuffer()
    ..writeln(
      spoken ? spokenPrompt(direct: direct) : basePrompt(tier, direct: direct),
    )
    ..writeln(todayLine(now));
  if (phone.isNotEmpty) b.writeln('\n$phone');
  if (aboutUser.trim().isNotEmpty || replyStyle.trim().isNotEmpty) {
    b.writeln('\n$customInstructionsIntro');
    if (aboutUser.trim().isNotEmpty) {
      b
        ..writeln('What the user wants you to know about them:')
        ..writeln(aboutUser.trim());
    }
    if (replyStyle.trim().isNotEmpty) {
      b
        ..writeln('How the user wants you to respond:')
        ..writeln(replyStyle.trim());
    }
  }
  if (memories.isNotEmpty) {
    b.writeln('\nWhat you know about the user:');
    for (final m in memories) {
      b.writeln('- $m');
    }
  }
  // Last, where a small model heeds it.
  if (!spoken && tier == PromptTier.full) b.writeln('\n$drawingPrompt');
  if (summary != null && summary.isNotEmpty) {
    b
      ..writeln('\nSummary of the earlier part of this conversation:')
      ..writeln(summary);
  }
  return b.toString().trimRight();
}

/// Material for the newest user turn only: the profile lines picked for
/// this message ([related]) and [recalled] messages.
/// Empty when there is neither.
String buildTurnContext({
  List<String> related = const [],
  List<RecalledMessage> recalled = const [],
}) {
  if (related.isEmpty && recalled.isEmpty) return '';
  final b = StringBuffer()
    ..writeln('(Context for this message; the user has not repeated it.');
  if (related.isNotEmpty) {
    b.writeln('More of what you know about the user:');
    for (final m in related) {
      b.writeln('- $m');
    }
  }
  for (final (intro, lines) in [
    (
      'Possibly relevant, from earlier in this chat:',
      recalled.where((r) => r.ofThisChat),
    ),
    (
      'Possibly relevant messages from earlier chats:',
      recalled.where((r) => !r.ofThisChat),
    ),
  ]) {
    if (lines.isEmpty) continue;
    b.writeln(intro);
    for (final r in lines) {
      b.writeln(
        '- ${r.fromUser ? 'The user wrote' : 'You replied'}: ${r.text}',
      );
    }
  }
  b.write(')');
  return b.toString();
}

/// The largest [buildTurnContext] that costs at most [room] tokens by
/// [cost], and that cost; the user's message is fitted first, so this only
/// uses what it leaves. Recalled messages go first, from the end (the least
/// related), then profile lines from the end.
Future<({String text, int tokens})> fitTurnContext({
  required List<String> related,
  required List<RecalledMessage> recalled,
  required int room,
  required Future<int> Function(String text) cost,
}) async {
  // Dropping more never costs more, so the fewest drops that fit is found
  // by halving instead of measuring every smaller block in turn.
  String build(int drops) => _turnContextDropping(related, recalled, drops);

  Future<int> tokensOf(String text) async => text.isEmpty ? 0 : cost(text);

  var lo = 0;
  var hi = related.length + recalled.length;
  while (lo < hi) {
    final mid = (lo + hi) ~/ 2;
    if (await tokensOf(build(mid)) <= room) {
      hi = mid;
    } else {
      lo = mid + 1;
    }
  }
  final text = build(lo);
  return (text: text, tokens: await tokensOf(text));
}

/// Every block [fitTurnContext] may measure for [related] and [recalled],
/// so a caller with a tokenizer can count them in one request.
List<String> turnContextCandidates({
  required List<String> related,
  required List<RecalledMessage> recalled,
}) => [
  for (var drops = 0; drops <= related.length + recalled.length; drops++)
    if (_turnContextDropping(related, recalled, drops) case final t
        when t.isNotEmpty)
      t,
];

/// The turn context with [drops] lines left out from the end: recalled
/// messages first, then profile lines.
String _turnContextDropping(
  List<String> related,
  List<RecalledMessage> recalled,
  int drops,
) {
  final fromRecalled = drops < recalled.length ? drops : recalled.length;
  final fromRelated = drops - fromRecalled;
  return buildTurnContext(
    related: related.sublist(0, related.length - fromRelated),
    recalled: recalled.sublist(0, recalled.length - fromRecalled),
  );
}

/// Prompt tokens per UTF-8 byte when nothing has been measured: tokenizers
/// with byte fallback (SentencePiece, BPE) never produce more tokens than a
/// text has bytes, so this bound cannot underestimate.
const double byteBoundTokensPerByte = 1;

/// Tokens [text] costs on a runtime without a tokenizer, from the highest
/// prompt-tokens-per-byte ratio the model has shown on this phone. Each
/// measured ratio covers a whole prompt, template markup included, so
/// estimates for single messages err high.
int estimateTokens(String text, double tokensPerByte) =>
    (utf8.encode(text).length * tokensPerByte).ceil();

/// [text] with its middle replaced by a marker so that about [keepChars]
/// characters remain: a long paste usually carries its point (and the
/// question about it) at the start and the end.
String clipMiddle(String text, int keepChars) {
  final head = keepChars ~/ 2;
  final tail = keepChars - head;
  final skipped = text.length - keepChars;
  return '${text.substring(0, head)}\n\n[… $skipped characters left out to '
      "fit the model's memory …]\n\n${text.substring(text.length - tail)}";
}

/// Shortens [newest] until it costs at most [room] tokens, measuring each
/// attempt with [cost]. Returns it unchanged when it already fits. What else
/// is in a prompt is held to its share of the context, so there is room.
Future<PromptMessage> fitMessage(
  PromptMessage newest, {
  required int room,
  required Future<int> Function(String text) cost,
}) async {
  var fitted = newest;
  var keep = newest.text.length;
  while (fitted.tokens > room) {
    // Proportional to the overshoot, and always shorter than the last
    // attempt, so the loop ends even where the marker's own cost dominates.
    final proportional = (keep * room / fitted.tokens).floor();
    keep = proportional < keep ? proportional : keep - 1;
    if (keep <= 0) throw StateError('No room for a message: $room tokens');
    final text = clipMiddle(newest.text, keep);
    fitted = newest.withText(text, await cost(text));
  }
  return fitted;
}

/// [text] with its start replaced by a marker so that about [keepChars]
/// characters remain: the end of a reply is what a continuation must pick
/// up from.
String clipHead(String text, int keepChars) {
  final skipped = text.length - keepChars;
  return "[… the first $skipped characters of this reply are left out to fit "
      "the model's memory …]\n\n${text.substring(skipped)}";
}

/// The prompt messages for continuing a reply that filled the context:
/// [messages] ends with the user's question, the reply and the hidden
/// continue turn. The three fit in [room] tokens (by [cost], the real token
/// count): a question longer than half of it loses its middle, and the reply
/// keeps its most recent part, so the model continues the text it actually
/// wrote.
Future<List<PromptMessage>> fitContinuation(
  List<PromptMessage> messages, {
  required int room,
  required Future<int> Function(String text) cost,
}) async {
  final n = messages.length;
  final cont = messages[n - 1];
  final reply = messages[n - 2];
  final before = messages.sublist(0, n - 2);
  var replyRoom = room - cont.tokens;
  if (before.isNotEmpty) {
    final ask = await fitMessage(before.last, room: replyRoom ~/ 2, cost: cost);
    before.last = ask;
    replyRoom -= ask.tokens;
  }
  var keep = reply.text.length;
  var fitted = reply;
  while (fitted.tokens > replyRoom) {
    final proportional = (keep * replyRoom / fitted.tokens).floor();
    keep = proportional < keep ? proportional : keep - 1;
    if (keep <= 0) throw StateError('No room for a reply: $replyRoom tokens');
    final text = clipHead(reply.text, keep);
    fitted = reply.withText(text, await cost(text));
  }
  return [...before, fitted, cont];
}

/// Keeps the newest exchanges that fit in [contextTokens] minus room for the
/// reply: [systemTokens] for the system turn, [overheadTokens] for the rest
/// of the prompt and each message's [PromptMessage.tokens]. An exchange, a
/// message of the user with everything that answers it, stays or goes as one:
/// given the result of an action without the request behind it, the model
/// makes up a request. The newest exchange is always kept; [fitMessage]
/// makes sure its message fits on its own.
PromptPlan planPrompt({
  required String system,
  required List<PromptMessage> history,
  required int contextTokens,
  required int headroomTokens,
  required int systemTokens,
  required int overheadTokens,
}) {
  final budget = contextTokens - headroomTokens;
  var used = systemTokens + overheadTokens;
  var from = history.length;
  var exchange = 0;
  for (var i = history.length - 1; i >= 0; i--) {
    final m = history[i];
    exchange += m.tokens;
    if (i > 0 && !m.asks) continue;
    if (from < history.length && used + exchange > budget) break;
    from = i;
    used += exchange;
    exchange = 0;
  }
  return PromptPlan(system, history.sublist(from), used);
}

/// What a chat may take of the context, everything counted, before its older
/// part is folded into notes: a tenth stays free for the next message, beside
/// the reply's headroom. A longer message still fits, as [planPrompt] then
/// leaves out the oldest exchange.
int chatLimit(int contextTokens) =>
    (contextTokens * 0.9).floor() - replyHeadroom(contextTokens);

/// What the notes on a chat's folded part may take. A stretch of messages is
/// noted once it is as long as that: shorter ones cost a model run each and
/// leave less room for facts than they free.
int noteBudget(int contextTokens) => contextTokens ~/ 8;

/// How many of the oldest messages lie before the newest exchanges that fit
/// in [keep] tokens; the last exchange always stays.
///
/// Folding changes the opening, so the engine processes what stays again.
/// Keeping half the room frees the other half at once, and the chat goes on
/// for as long again before the next fold.
int messagesPast({
  required List<int> tokens,
  required List<bool> fromUser,
  required int keep,
}) {
  var kept = 0;
  var from = fromUser.lastIndexOf(true);
  if (from <= 0) return 0;
  for (var i = tokens.length - 1; i >= 0; i--) {
    kept += tokens[i];
    if (kept > keep) break;
    if (fromUser[i] && i < from) from = i;
  }
  return from;
}

/// Where the shortest run of whole exchanges from [from] that takes
/// [atLeast] tokens ends; null when all of them take less.
int? stretch({
  required List<int> tokens,
  required List<bool> fromUser,
  required int from,
  required int atLeast,
}) {
  var taken = 0;
  for (var i = from; i < tokens.length; i++) {
    taken += tokens[i];
    final whole = i + 1 == tokens.length || fromUser[i + 1];
    if (whole && taken >= atLeast) return i + 1;
  }
  return null;
}

/// The hidden user turn that asks for the rest of a reply that filled the
/// context. What it writes is appended to the stored reply as is, so the
/// model is the one to decide how the two join.
const continuePrompt =
    'Your last reply stopped before it was finished. Continue it exactly '
    'where it stopped: start with the very next characters (a leading '
    'space only if one belongs there), do not repeat anything, and add no '
    'preamble.';

/// Asks for the notes that replace [messages] in the prompt. They are added
/// to the notes of earlier ones, never merged with them by the model: asked
/// to rewrite both, Gemma 4 keeps the newest topic and loses the facts
/// before it.
String summarizePrompt(List<({bool isUser, String text})> messages) {
  final b = StringBuffer(
    'Below is part of a conversation between a user and an assistant. List '
    'what the assistant has to know from it later, one short line each:\n'
    '- every fact the user gave about themselves, other people, their things '
    'and their plans;\n'
    '- every decision;\n'
    '- everything the user still has to do, ask or decide.\n'
    'Copy names, numbers, dates, times and codes exactly. Leave out advice, '
    'explanations and general knowledge, and what was only asked. End with '
    'one line "Talked about:" and the topics in a few words. No headings, no '
    'preamble.\n\n'
    'Conversation:\n',
  );
  for (final m in messages) {
    b.writeln('${m.isUser ? 'User' : 'Assistant'}: ${m.text}');
  }
  return b.toString();
}

/// Asks for [notes] at half their length, once they have grown past what one
/// background answer holds.
String condensePrompt(String notes) =>
    'Shorten these notes of a conversation to half their length. Keep every '
    'name, number, date and code exactly as written, every fact about the '
    'user and other people, what was decided and what is still open. Join '
    'lines about the same thing, and put all topics talked about in one '
    'short line at the end. No preamble.\n\n$notes';
