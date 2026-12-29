import 'dart:convert';

import '../prompt_dates.dart';
import 'phone_areas.dart';
import 'schema.dart';
import 'tool.dart';
import 'tool_protocol.dart';
import 'tool_run.dart';

/// One request to the model for a tool call. It is separate from the chat:
/// it is decoded greedily, holds only one part's tools, and nothing of it
/// is shown.
class CallPrompt {
  const CallPrompt({
    required this.system,
    required this.tools,
    required this.turns,
    this.inFull,
  });

  /// The same for every request to one part on one day, so the engine can
  /// keep it processed.
  final String system;

  /// The tools of the part.
  final List<Tool> tools;

  /// The request, then for each call that could not run the call and why.
  final List<CallTurn> turns;

  /// The tool whose arguments are written as JSON, every one of them, null
  /// for one the user did not say; null when the model also chooses the tool.
  final Tool? inFull;

  /// More tokens than the calls can take, so a model that goes on without end
  /// is stopped. A value is copied from the request or has a fixed form, a
  /// token is at least a byte, and there is at most one call per word.
  int get room {
    int bytes(String s) => utf8.encode(s).length;
    final asked = [
      for (final t in turns)
        if (t is AskTurn) t.text,
    ].join('\n');
    final longest = [
      for (final t in tools)
        bytes(
          jsonEncode({
            for (final p in askedProperties(t.inputSchema).keys)
              p: '0000-00-00',
          }),
        ),
    ].reduce((a, b) => a > b ? a : b);
    final name = [
      for (final t in tools) bytes(t.name),
    ].reduce((a, b) => a > b ? a : b);
    return bytes(asked) + longest + asked.split(RegExp(r'\s+')).length * name;
  }
}

sealed class CallTurn {
  const CallTurn();
}

class AskTurn extends CallTurn {
  const AskTurn(this.text);
  final String text;
}

class RefusedTurn extends CallTurn {
  const RefusedTurn(this.call, this.error);
  final RawCall call;
  final String error;
}

/// What the model wrote: its calls, or words when it made none.
class WrittenCalls {
  const WrittenCalls(this.calls, this.text);
  final List<RawCall> calls;
  final String text;
}

/// Runs a [CallPrompt] on the loaded model; null when it was stopped.
typedef WriteCalls = Future<WrittenCalls?> Function(CallPrompt prompt);

/// Turns what the chat model handed over into checked tool calls.
class ActionWriter {
  const ActionWriter(this._write);
  final WriteCalls _write;

  static String system(DateTime now) =>
      "You carry out one request on the user's phone by calling the tool it "
      'needs.\n'
      '- Take every value from what the user said. The request says which '
      'part of it to do now, and what words like "it" mean; where the two '
      'differ, what the user said is right.\n'
      '- Never fill in a value they did not say, such as a time: leave it '
      'out, and they are asked for it.\n'
      '- If none of your tools does it, answer in one sentence that it cannot '
      'be done here.\n'
      '- Write names, titles and messages as the user wrote them.\n'
      '${todayLine(now)}';

  /// The request as the model reads it: [handoff] with the user's own words
  /// ([said]) and what was done earlier in the chat ([earlier]), which "it"
  /// or "that alarm" may mean.
  static String ask(
    Handoff handoff, {
    required String said,
    required List<ToolRun> earlier,
  }) => [
    if (earlier.isNotEmpty) ...[
      'Done earlier in this chat:',
      for (final r in earlier)
        '- ${renderSignatureCall(r.name, r.arguments)}: ${r.told}',
    ],
    'The user said: $said',
    'Do this: ${handoff.request}',
  ].join('\n');

  /// The proposals for [handoff], each checked against its tool. A call that
  /// does not fit its tool is shown its error and written again, once, with
  /// every argument. Null when it was stopped.
  Future<List<ToolRun>?> propose(
    ToolRunner runner,
    PhoneOffer offer,
    Handoff handoff, {
    required DateTime now,
    required String said,
    required List<ToolRun> earlier,
  }) async {
    final area = offer.area(handoff.part);
    if (area == null) {
      return [
        runner.refused(
          handoff,
          'There is no part "${handoff.part}". The parts are '
          '${offer.areas.map((a) => a.id).join(', ')}.',
        ),
      ];
    }
    final tools = offer.toolsOf(area);
    if (tools.isEmpty) return [runner.off(handoff, area)];

    final request = AskTurn(
      ActionWriter.ask(handoff, said: said, earlier: earlier),
    );
    final first = await _write(
      CallPrompt(system: system(now), tools: tools, turns: [request]),
    );
    if (first == null) return null;
    if (first.calls.isEmpty) {
      return [runner.refused(handoff, first.text.trim())];
    }
    final settled = <ToolRun>[];
    final refused = <(RawCall, ToolRun)>[];
    for (final call in first.calls) {
      final run = await _check(runner, call, handoff);
      // Only the form of a call can be corrected: one that is refused
      // because its app is off stays so.
      if (run.state == RunState.rejected && run.failure == null) {
        refused.add((call, run));
      } else {
        settled.add(run);
      }
    }
    for (final (call, run) in refused) {
      final tool = tools.where((t) => t.name == call.name).firstOrNull;
      final again = await _write(
        CallPrompt(
          system: system(now),
          tools: tools,
          turns: [request, RefusedTurn(call, '${run.result!} $_again')],
          inFull: tool,
        ),
      );
      if (again == null) return null;
      final written = again.calls.isEmpty
          // After a refused call the model may claim it went through, so
          // what the chat is told is why it did not.
          ? [run]
          : [
              for (final c in again.calls)
                await _check(
                  runner,
                  tool == null ? c : _merged(tool, call, c),
                  handoff,
                ),
            ];
      for (final r in written) {
        final ended = r.state == RunState.rejected && r.failure == null
            ? runner.notDone(r)
            : r;
        // Written again beside the corrected one, a call still runs once.
        if (!settled.any((s) => _same(s, ended))) settled.add(ended);
      }
    }
    return settled;
  }

  /// [again] on top of what was right in [first]. Asked for a missing
  /// argument, the model often writes that one and leaves out another it had
  /// already given. A null takes one back.
  static RawCall _merged(Tool tool, RawCall first, RawCall again) {
    final written = again.arguments;
    if (again.name != tool.name || written is! Map) return again;
    return RawCall(
      tool.name,
      {
        if (first.arguments case final Map given)
          ...fittingArguments(tool.inputSchema, given),
        for (final MapEntry(:key, :value) in written.entries) '$key': value,
      }..removeWhere((_, value) => value == null),
    );
  }

  static Future<ToolRun> _check(
    ToolRunner runner,
    RawCall call,
    Handoff handoff,
  ) => runner.propose(
    call.name,
    call.arguments,
    error: call.error,
    handoff: handoff,
  );

  /// Follows why a call was refused. The chat model is not told this: it
  /// would take it for done.
  static const String _again =
      'If the user said what is missing, write the call again with it.';

  static bool _same(ToolRun a, ToolRun b) =>
      renderSignatureCall(a.name, a.arguments) ==
      renderSignatureCall(b.name, b.arguments);
}

/// Those of [written] that are neither in [before], the runs of earlier
/// replies to the same message, nor written twice. A model that hands over
/// again what it was just told the outcome of would act without end.
List<ToolRun> newRuns(List<ToolRun> written, Iterable<ToolRun> before) {
  final kept = <ToolRun>[];
  for (final run in written) {
    if (![...before, ...kept].any((b) => ActionWriter._same(b, run))) {
      kept.add(run);
    }
  }
  return kept;
}

/// The proposals for everything the chat model handed over in one reply, in
/// its order. A hand-off that is not one is refused, for the chat model to
/// answer; what was not written yet when the user pressed Stop is left out.
/// [onStart] is told each one before its request to the model, which can take
/// long on a slow phone.
Future<List<ToolRun>> writeHandoffs(
  ActionWriter writer,
  ToolRunner runner,
  PhoneOffer offer,
  List<RawCall> calls, {
  required DateTime now,
  required String said,
  required List<ToolRun> earlier,
  required void Function(Handoff handoff) onStart,
}) async {
  final runs = <ToolRun>[];
  for (final call in calls) {
    final read = readHandoff(offer, call);
    if (read.error case final error?) {
      runs.add(runner.refused(read.handoff, error));
      continue;
    }
    onStart(read.handoff);
    final its = await writer.propose(
      runner,
      offer,
      read.handoff,
      now: now,
      said: said,
      earlier: earlier,
    );
    if (its == null) break;
    runs.addAll(its);
  }
  return runs;
}

/// [arguments] with the part under its own name. The declaration lists each as
/// "device: volume, …", and the model may write "device:volume" back.
Object? _partNamed(PhoneOffer offer, Object? arguments) {
  if (arguments case {'part': final String part}) {
    final id = part.split(':').first.trim();
    if (offer.area(id) != null) return {...arguments, 'part': id};
  }
  return arguments;
}

/// [call] as a [Handoff], checked against the declaration, with why it is
/// not a good one.
({Handoff handoff, String? error}) readHandoff(PhoneOffer offer, RawCall call) {
  final parameters = (offer.declaration['parameters']! as Map)
      .cast<String, Object?>();
  final out = <String, Object?>{};
  final malformed =
      call.error ??
      (call.name == phoneToolName
          ? checkArguments(
              phoneToolName,
              parameters,
              _partNamed(offer, call.arguments),
              out,
            )
          : 'There is no tool "${call.name}"; the tool is $phoneToolName.');
  final error = malformed == null
      ? null
      : '$malformed If no part does it, answer the user in words; do not say it '
            'was done.';
  return error == null
      ? (handoff: Handoff.fromJson(out), error: null)
      : (handoff: Handoff(call.name, '${call.arguments}'), error: error);
}
