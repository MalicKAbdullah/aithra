import '../assistant.dart';
import '../models/catalog.dart';
import '../platform/native.dart';
import 'chat_models.dart';
import 'context_builder.dart';

/// Token counts of one prompt's parts.
class CountedPrompt {
  const CountedPrompt({
    required this.messages,
    required this.system,
    required this.overhead,
    required this.estimated,
    required this.costs,
  });

  /// By message id.
  final Map<int, int> messages;
  final int system;
  final int overhead;

  /// Whether the counts are [estimateTokens], for a runtime without a
  /// tokenizer.
  final bool estimated;
  final Future<List<int>> Function(List<String> texts) costs;

  Future<int> cost(String text) async => (await costs([text])).single;
}

/// Counts what a chat's prompt is fitted with. Exact with a tokenizer:
/// messages keep their count in the database, so only those new since the
/// last turn (or counted by another model) are tokenized, in one call with
/// the system prompt and the known texts. Without one, every count is an
/// [estimateTokens] and the prompt's template markup is folded into the
/// measured ratio.
class TokenCounter {
  const TokenCounter(this._native, this._assistant);

  final NativeBridge _native;
  final Assistant _assistant;

  Future<CountedPrompt> count(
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
      return CountedPrompt(
        messages: {
          for (final m in history) m.id: estimateTokens(m.content, ratio),
        },
        system: estimateTokens(system, ratio),
        overhead: 0,
        estimated: true,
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

    return CountedPrompt(
      messages: {...cached, ...fresh},
      system: counts.first,
      overhead: r.overhead!,
      estimated: false,
      costs: costs,
    );
  }
}
