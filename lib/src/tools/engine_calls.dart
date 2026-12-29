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
  final inFull = prompt.inFull;
  final generation = engine.generate(
    [
      EngineTurn(
        'system',
        native
            ? prompt.system
            : '${prompt.system}\n${toolInstructions(declarations)}',
      ),
      for (final t in prompt.turns) ..._turns(t, native: native),
      if (inFull != null) EngineTurn('user', askInFull(inFull)),
    ],
    temperature: 0,
    maxTokens: prompt.room,
    holdOpening: true,
    tools: native ? declarationsJson(prompt.tools) : null,
  );
  onStart(generation);
  final text = StringBuffer();
  final sub = generation.text.listen(text.write);
  await generation.done;
  await sub.cancel();
  if (generation.cancelled) return null;
  if (inFull != null) {
    if (argumentsIn(text.toString()) case final arguments?) {
      return WrittenCalls([RawCall(inFull.name, arguments)], '');
    }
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

/// The arguments the model wrote as JSON in [raw]; null when there are none.
/// Asked for them alone, it can write the whole call around them.
Map<String, Object?>? argumentsIn(String raw) => switch (jsonObjectIn(raw)) {
  {'arguments': final Map<String, Object?> inside} => inside,
  final written => written,
};

/// Asks for every argument of [tool] by name, with the form of those that
/// have one. A model left to choose the keys leaves out the one it was told
/// is missing, and a schema that would hold it to them is not applied on every
/// GPU.
String askInFull(Tool tool) =>
    'Write the arguments of that call as one JSON object with all of these '
    'keys, in this order: '
    '${[for (final MapEntry(:key, :value) in askedProperties(tool.inputSchema).entries) '"$key"${_form(value)}'].join(', ')}. '
    'Take each from what the user said, and write null for what they did not '
    'say.';

String _form(Object? property) => switch (property) {
  {'format': 'local-time'} => ' (24-hour HH:MM)',
  {'format': 'duration'} => ' (like PT10M or PT1H30M)',
  {'format': 'date'} => ' (MM-DD or YYYY-MM-DD)',
  {'format': 'day'} => ' (today, tomorrow or a weekday)',
  _ => '',
};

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
