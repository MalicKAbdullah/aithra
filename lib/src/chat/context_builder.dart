import 'dart:convert';

import '../model_output.dart';
import '../tools/tool_run.dart';
import 'prompts.dart';

/// What one tap can do about a failed reply.
enum ErrorAction { newChat, openModels, openMemories }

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
  });

  final int seq;

  /// Whether the turn is the user's side of the conversation; a turn that
  /// carries tool results is.
  final bool isUser;

  /// Tool calls a model turn made, for a runtime with native tool calling.
  final List<ToolRun> calls;

  /// Results a `tool` turn carries (native tool calling); [text] is their
  /// text form, for counting.
  final List<ToolRun> results;
  final String text;
  final int imageCount;

  /// Tokens this message adds to a prompt: exact under the loaded model's
  /// tokenizer, or [estimateTokens] when the runtime has none.
  final int tokens;

  PromptMessage withText(String text, int tokens) => PromptMessage(
    seq: seq,
    isUser: isUser,
    text: text,
    tokens: tokens,
    imageCount: imageCount,
    calls: calls,
    results: results,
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

/// A message from another chat, recalled for its meaning.
class RecalledMessage {
  const RecalledMessage({required this.fromUser, required this.text});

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
    this.tools = '',
    this.canAct = false,
  });

  final DateTime now;

  /// What the system message says about tools (see ToolOffer.instructions):
  /// the text protocol's instructions, or beside native declarations the
  /// line naming tools not declared this turn; empty otherwise.
  final String tools;

  /// Tools are offered this turn (natively or as [tools]): the model may act
  /// on the phone. Without them it is told it cannot, so it never claims an
  /// action it did not take.
  final bool canAct;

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
  /// (half at a time), then the custom instructions are shortened; this
  /// chat's own summary is always kept.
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
    tools: tools,
    canAct: canAct,
  );

  SystemContext withTools(String tools, {required bool canAct}) =>
      SystemContext(
        now: now,
        aboutUser: aboutUser,
        replyStyle: replyStyle,
        memories: memories,
        summary: summary,
        spoken: spoken,
        tier: tier,
        direct: direct,
        tools: tools,
        canAct: canAct,
      );

  SystemContext _copy({
    String? aboutUser,
    String? replyStyle,
    List<String>? memories,
  }) => SystemContext(
    now: now,
    aboutUser: aboutUser ?? this.aboutUser,
    replyStyle: replyStyle ?? this.replyStyle,
    memories: memories ?? this.memories,
    summary: summary,
    spoken: spoken,
    tier: tier,
    direct: direct,
    tools: tools,
    canAct: canAct,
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

/// The tokens tools may take in a turn. They take from the conversation's
/// room, not the instructions' share: what the instructions at their full
/// share, the template [overhead], the reply's headroom and the user's
/// newest [message] leave. Older turns give way to them as to any part of
/// the prompt.
int toolBudget(
  int contextTokens, {
  required int overhead,
  required int message,
}) =>
    contextTokens -
    replyHeadroom(contextTokens) -
    systemBudget(contextTokens) -
    overhead -
    message;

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
    :tools,
    :canAct,
  ) = context;
  final b = StringBuffer()
    ..writeln(
      spoken ? spokenPrompt(direct: direct) : basePrompt(tier, direct: direct),
    )
    ..writeln(dateLine(now));
  b.writeln(canAct ? canActNote : cannotActNote);
  if (tools.isNotEmpty) b.writeln('\n$tools');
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
  if (summary != null && summary.isNotEmpty) {
    b
      ..writeln('\nSummary of the earlier part of this conversation:')
      ..writeln(summary);
  }
  return b.toString().trimRight();
}

String _two(int v) => v.toString().padLeft(2, '0');

const _weekdays = [
  'Monday',
  'Tuesday',
  'Wednesday',
  'Thursday',
  'Friday',
  'Saturday',
  'Sunday',
];

String _isoDay(DateTime d) => '${d.year}-${_two(d.month)}-${_two(d.day)}';

/// Today with its weekday and the date of each of the next seven days, so
/// the model reads "Friday" or "next Monday" off a list instead of counting
/// days from a bare date, which small models get wrong. It changes once a
/// day, so the system message stays the same from turn to turn.
String dateLine(DateTime now) {
  final today = DateTime(now.year, now.month, now.day);
  final ahead = [
    for (var i = 1; i <= 7; i++)
      DateTime(today.year, today.month, today.day + i),
  ];
  return 'Today is ${_weekdays[today.weekday - 1]} ${_isoDay(today)}. '
      'The next days: '
      '${ahead.map((d) => '${_weekdays[d.weekday - 1]} ${_isoDay(d)}').join(', ')}.';
}

/// The time of day for the newest message, which goes with that turn (see
/// EngineTurn.context) rather than in the system message, so the system
/// message stays the same while the clock moves.
String nowNote(DateTime now) =>
    '(Now: ${_weekdays[now.weekday - 1]} ${_isoDay(now)} '
    '${_two(now.hour)}:${_two(now.minute)}.)';

/// Material for the newest user turn only: the profile lines picked for
/// this message ([related]) and messages [recalled] from other chats.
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
  if (recalled.isNotEmpty) {
    b.writeln('Possibly relevant messages from earlier chats:');
    for (final r in recalled) {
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
/// attempt with [cost]. Returns it unchanged when it already fits.
Future<PromptMessage> fitMessage(
  PromptMessage newest, {
  required int room,
  required Future<int> Function(String text) cost,
}) async {
  if (room <= 0) {
    throw const ReplyFailure(
      "Your memories and this chat's summary fill the model's context. "
      'Remove some memories or start a new chat.',
      ErrorAction.openMemories,
    );
  }
  var fitted = newest;
  var keep = newest.text.length;
  while (fitted.tokens > room) {
    // Proportional to the overshoot, and always shorter than the last
    // attempt, so the loop ends even where the marker's own cost dominates.
    final proportional = (keep * room / fitted.tokens).floor();
    keep = proportional < keep ? proportional : keep - 1;
    if (keep <= 0) {
      throw const ReplyFailure(
        "This message cannot fit in the model's context. Start a new chat "
        'and send it in parts.',
        ErrorAction.newChat,
      );
    }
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
/// continue turn. The question and the continue turn are kept, and the
/// reply keeps its most recent part (by [cost], the real token count) so
/// that all three fit in [room] tokens and the model continues the text it
/// actually wrote. Throws [ReplyFailure] when nothing of the reply fits.
Future<List<PromptMessage>> fitContinuation(
  List<PromptMessage> messages, {
  required int room,
  required Future<int> Function(String text) cost,
}) async {
  final n = messages.length;
  final ask = n >= 3 ? messages[n - 3] : null;
  final reply = messages[n - 2];
  final cont = messages[n - 1];
  final replyRoom = room - cont.tokens - (ask?.tokens ?? 0);
  if (replyRoom <= 0) {
    throw const ReplyFailure(
      "The question and the reply fill the model's memory, so there is no "
      'room to continue. Start a new chat and ask for the rest.',
      ErrorAction.newChat,
    );
  }
  if (reply.tokens <= replyRoom) return messages;
  var keep = reply.text.length;
  var fitted = reply;
  while (fitted.tokens > replyRoom) {
    final proportional = (keep * replyRoom / fitted.tokens).floor();
    keep = proportional < keep ? proportional : keep - 1;
    if (keep <= 0) {
      throw const ReplyFailure(
        "The reply is too long for the model's memory to continue. Start a "
        'new chat and ask for the rest.',
        ErrorAction.newChat,
      );
    }
    final text = clipHead(reply.text, keep);
    fitted = reply.withText(text, await cost(text));
  }
  return [...messages.take(n - 2), fitted, cont];
}

/// Keeps the newest messages that fit in [contextTokens] minus room for the
/// reply: [systemTokens] for the system turn, [overheadTokens] for the rest
/// of the prompt and each message's [PromptMessage.tokens]. The newest
/// message is always kept; [fitMessage] makes sure it fits on its own.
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
  final kept = <PromptMessage>[];
  for (final m in history.reversed) {
    final cost = m.tokens;
    if (kept.isNotEmpty && used + cost > budget) break;
    kept.add(m);
    used += cost;
  }
  return PromptPlan(system, kept.reversed.toList(), used);
}

/// Whether the chat should fold its older turns into the summary now, from
/// [usedTokens], the context the engine reported for the last turn: the
/// next turn needs that much again plus a new message and the reply headroom,
/// so summarizing starts once that would pass [threshold] of the context.
bool shouldSummarize({
  required int usedTokens,
  required int contextTokens,
  double threshold = 0.8,
}) => usedTokens + replyHeadroom(contextTokens) > contextTokens * threshold;

/// Which messages to fold into the summary: everything but the last
/// [keepRecent], starting after what is already summarized.
List<T> messagesToSummarize<T>(List<T> history, {int keepRecent = 6}) =>
    history.length <= keepRecent
    ? const []
    : history.sublist(0, history.length - keepRecent);

/// The hidden user turn that asks for the rest of a reply that filled the
/// context. What it writes is appended to the stored reply as is, so the
/// model is the one to decide how the two join.
const continuePrompt =
    'Your last reply stopped before it was finished. Continue it exactly '
    'where it stopped: start with the very next characters (a leading '
    'space only if one belongs there), do not repeat anything, and add no '
    'preamble.';

String summarizePrompt(
  String? previous,
  List<({bool isUser, String text})> messages,
) {
  final b = StringBuffer()
    ..writeln(
      'Summarize this conversation between a user and an assistant in '
      'at most 120 words. Keep facts about the user, decisions, names, '
      'numbers and open questions. Write plain sentences, no preamble.',
    );
  if (previous != null && previous.isNotEmpty) {
    b
      ..writeln('\nEarlier summary:')
      ..writeln(previous);
  }
  b.writeln('\nConversation:');
  for (final m in messages) {
    b.writeln('${m.isUser ? 'User' : 'Assistant'}: ${m.text}');
  }
  return b.toString();
}
