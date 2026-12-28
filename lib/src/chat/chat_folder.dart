import '../engine/engine_service.dart';
import '../platform/native.dart';
import 'chat_models.dart';
import 'context_builder.dart';

/// Keeps a chat of any length inside the model's context: its older part
/// lives on as notes in the system message, its newest exchanges word for
/// word.
///
/// The notes are written ahead, a stretch at a time, while the messages they
/// cover are still in the prompt. Folding is then only the switch from one to
/// the other, which needs no model, so a chat that fills never waits for it.
/// Every note is background work that gives way to the user's next message
/// and is written again after a later one.
class ChatFolder {
  ChatFolder(this._native);

  final NativeBridge _native;

  /// Notes on messages the prompt still carries: what the chat's summary
  /// becomes once [upto] is folded. It holds while the stored summary is the
  /// one it continues.
  ({ConversationInfo after, String summary, int upto})? _ahead;

  /// A message the notes may cover was rewritten.
  void forget() => _ahead = null;

  /// Writes the notes that are due in [convId] and folds the chat when it
  /// takes more than its share of the context, reading each message as
  /// [told]: [used], what the engine holds
  /// of it, or what its messages and [fixed], the rest of the prompt, are
  /// counted at.
  Future<void> run({
    required String convId,
    required BackgroundRun run,
    required int? used,
    required int fixed,
    required int contextTokens,
    required Future<List<int>> Function(List<String> texts) costs,
    required String Function(ChatMessage message) told,
  }) async {
    final chat = ConversationInfo.fromMap(
      (await _native.dbConversation(convId))!,
    );
    final messages = [
      for (final r in await _native.dbMessageRange(
        convId,
        chat.summarizedUpto,
        1 << 30,
      ))
        ChatMessage.fromMap(r),
    ];
    final tokens = await costs([for (final m in messages) told(m)]);
    final limit = chatLimit(contextTokens);
    final counted = fixed + tokens.fold(0, (a, b) => a + b);
    final full = (used ?? counted) > limit || counted > limit;
    final past = messagesPast(
      tokens: tokens,
      fromUser: [for (final m in messages) m.role == Role.user],
      keep: (limit - fixed) ~/ 2,
    );

    if (_ahead case final a?
        when a.after.summarizedUpto != chat.summarizedUpto ||
            a.after.summary != chat.summary) {
      _ahead = null;
    }
    var next = switch (_ahead) {
      null => 0,
      final a => messages.indexWhere((m) => m.seq >= a.upto),
    };
    while (next < past) {
      final end = stretch(
        tokens: tokens.sublist(0, past),
        fromUser: [for (final m in messages.take(past)) m.role == Role.user],
        from: next,
        atLeast: noteBudget(contextTokens),
      );
      // A stretch too short to be worth a note waits for more messages,
      // unless the chat has to fold now.
      if (end == null && !full) break;
      final upto = end ?? past;
      final summary = await _note(
        run,
        so: _ahead?.summary ?? chat.summary,
        messages: messages.sublist(next, upto),
        contextTokens: contextTokens,
        costs: costs,
        told: told,
      );
      if (summary == null) break;
      _ahead = (
        after: chat,
        summary: summary,
        upto: messages[upto - 1].seq + 1,
      );
      next = upto;
    }

    if (!full) return;
    final ahead = _ahead;
    if (ahead == null) return;
    _ahead = null;
    await _native.dbUpdateConversation(convId, {
      'summary': ahead.summary,
      'summarizedUpto': ahead.upto,
    });
  }

  /// The notes [so] far with those on [messages] after them; null when the
  /// user's next message came first.
  Future<String?> _note(
    BackgroundRun run, {
    required String? so,
    required List<ChatMessage> messages,
    required int contextTokens,
    required Future<List<int>> Function(List<String> texts) costs,
    required String Function(ChatMessage message) told,
  }) async {
    Future<int> cost(String text) async => (await costs([text])).single;

    Future<String?> write(String ask) async {
      final request = await fitMessage(
        PromptMessage(seq: 0, isUser: true, text: ask, tokens: await cost(ask)),
        room: contextTokens - taskHeadroom(contextTokens),
        cost: cost,
      );
      final raw = await run.generate([EngineTurn('user', request.text)]);
      final text = raw?.trim();
      return text == null || text.isEmpty ? null : text;
    }

    final note = await write(
      summarizePrompt([
        for (final m in messages)
          if (told(m) case final text when text.isNotEmpty)
            (isUser: m.role == Role.user, text: text),
      ]),
    );
    if (note == null) return null;
    final all = [?so, note].join('\n');
    return await cost(all) > noteBudget(contextTokens)
        ? write(condensePrompt(all))
        : all;
  }
}
