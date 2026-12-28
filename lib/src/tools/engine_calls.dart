import 'dart:convert';

import '../engine/engine_service.dart';
import '../model_output.dart';
import '../platform/native.dart';
import 'action_writer.dart';
import 'schema.dart';
import 'tool.dart';
import 'tool_protocol.dart';

/// Writes tool calls on the loaded model: natively when the runtime has tool
/// calling ([native]), else in the text protocol. Greedy, because an
/// argument has one right value; the prompt's opening is held by the engine
/// for the next request to the same tools. [onStart] is given each
/// generation, for Stop.
WriteCalls engineCalls(
  EngineService engine, {
  required bool native,
  required void Function(Generation generation) onStart,
}) => (prompt) async {
  final declarations = [for (final t in prompt.tools) t.declaration()];
  // A reply held to a form is opened apart, so it takes no held opening.
  final inFull = native ? prompt.inFull : null;
  final generation = engine.generate(
    [
      EngineTurn(
        'system',
        native
            ? prompt.system
            : '${prompt.system}\n${toolInstructions(declarations)}',
      ),
      for (final t in prompt.turns) ..._turns(t, native: native),
      if (inFull != null) const EngineTurn('user', _inFull),
    ],
    temperature: 0,
    maxTokens: prompt.room,
    holdOpening: inFull == null,
    tools: native ? declarationsJson(prompt.tools) : null,
    schema: inFull == null
        ? null
        : jsonEncode(writtenInFull(inFull.inputSchema)),
  );
  onStart(generation);
  final text = StringBuffer();
  final sub = generation.text.listen(text.write);
  await generation.done;
  await sub.cancel();
  if (generation.cancelled) return null;
  if (inFull != null) {
    final arguments = jsonObjectIn(text.toString());
    return WrittenCalls([
      if (arguments != null)
        RawCall(inFull.name, {
          for (final MapEntry(:key, :value) in arguments.entries) key: ?value,
        }),
    ], text.toString());
  }
  if (!native) {
    final parsed = parseToolReply(text.toString());
    return WrittenCalls(parsed.calls, parsed.text);
  }
  return WrittenCalls([
    for (final c in generation.toolCalls)
      RawCall(c['name']! as String, c['arguments']),
    for (final c in generation.unreadableCalls) unreadableCall(c),
  ], text.toString());
};

const String _inFull =
    'Write the arguments of that call as JSON, every one of them. Take each '
    'from what the user said, and write null for what they did not say.';

List<EngineTurn> _turns(CallTurn turn, {required bool native}) =>
    switch (turn) {
      AskTurn(:final text) => [EngineTurn('user', text)],
      RefusedTurn(:final call, :final error) when !native => [
        EngineTurn('model', renderCall(call.name, call.arguments)),
        EngineTurn('user', renderError(call.name, error)),
      ],
      // A call the runtime could not read has no structured form to send
      // back, so its error is told in words.
      RefusedTurn(:final call, :final error) when call.arguments is! Map => [
        const EngineTurn('model', ''),
        EngineTurn('user', error),
      ],
      RefusedTurn(:final call, :final error) => [
        EngineTurn('model', '', const [], '', [
          {'name': call.name, 'arguments': call.arguments},
        ]),
        EngineTurn('tool', '', const [], '', const [], [
          {'name': call.name, 'error': error},
        ]),
      ],
    };
