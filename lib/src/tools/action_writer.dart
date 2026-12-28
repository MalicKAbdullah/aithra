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
  });

  /// The same for every request to one part on one day, so the engine can
  /// keep it processed.
  final String system;

  /// The tools of the part.
  final List<Tool> tools;

  /// The request, then for each call that could not run the call and why.
  final List<CallTurn> turns;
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
  /// does not fit its tool is shown its error and written again, for as long
  /// as that gives a call not already refused. Null when it was stopped.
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

    final turns = <CallTurn>[
      AskTurn(ask(handoff, said: said, earlier: earlier)),
    ];
    final tried = <String>{};
    final settled = <ToolRun>[];
    var failed = <ToolRun>[];
    while (true) {
      final written = await _write(
        CallPrompt(system: system(now), tools: tools, turns: [...turns]),
      );
      if (written == null) return null;
      if (written.calls.isEmpty) {
        // After a refused call the model may claim it went through, so what
        // the chat is told is why it did not.
        return settled.isEmpty && failed.isEmpty
            ? [runner.refused(handoff, written.text.trim())]
            : [...settled, ...failed];
      }
      final refused = <RefusedTurn>[];
      failed = [];
      for (final call in written.calls) {
        final run = await runner.propose(
          call.name,
          call.arguments,
          error: call.error,
          handoff: handoff,
        );
        // Only the form of a call can be corrected: one that is refused
        // because its app is off stays so.
        if (run.state == RunState.rejected && run.failure == null) {
          refused.add(RefusedTurn(call, '${run.result!} $_again'));
          failed.add(run);
        } else if (!settled.any((r) => _same(r, run))) {
          // Written again beside the corrected one, a call still runs once.
          settled.add(run);
        }
      }
      final again = [
        for (final r in refused)
          if (tried.add(renderSignatureCall(r.call.name, r.call.arguments))) r,
      ];
      if (again.isEmpty) return [...settled, ...failed];
      turns.addAll(again);
    }
  }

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

/// [call] as a [Handoff], checked against the declaration, with why it is
/// not a good one.
({Handoff handoff, String? error}) readHandoff(PhoneOffer offer, RawCall call) {
  final parameters = (offer.declaration['parameters']! as Map)
      .cast<String, Object?>();
  final out = <String, Object?>{};
  final malformed =
      call.error ??
      (call.name == phoneToolName
          ? checkArguments(phoneToolName, parameters, call.arguments, out)
          : 'There is no tool "${call.name}"; the tool is $phoneToolName.');
  final error = malformed == null
      ? null
      : '$malformed If no part does it, answer the user in words; do not say it '
            'was done.';
  return error == null
      ? (handoff: Handoff.fromJson(out), error: null)
      : (handoff: Handoff(call.name, '${call.arguments}'), error: error);
}
