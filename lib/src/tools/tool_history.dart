import '../memory/remember.dart';
import 'phone_areas.dart';
import 'tool.dart';
import 'tool_protocol.dart';
import 'tool_run.dart';

/// How tool calls reach the model.
enum ToolMode {
  /// The fenced-block protocol, in plain text turns (llama.cpp).
  text,

  /// The runtime's own tool calling (LiteRT-LM), in structured turns.
  native,
}

/// A call as the model that wrote it reads it back.
class SentCall {
  const SentCall(this.name, this.arguments);
  final String name;
  final Map<String, Object?> arguments;
}

/// What a call came to, as the model reads it.
class SentResult {
  const SentResult(this.name, this.text, {required this.isError});
  final String name;
  final String text;
  final bool isError;
}

/// One turn of a prompt made from a reply and its tool calls.
class ToolTurn {
  const ToolTurn(
    this.role,
    this.text, {
    this.calls = const [],
    this.results = const [],
  });

  /// `model`, `user` (text results) or `tool` (structured results).
  final String role;
  final String text;

  /// Calls of a native model turn.
  final List<SentCall> calls;

  /// Results of a native `tool` turn, in the order of the calls.
  final List<SentResult> results;
}

/// The prompt turns for a model reply [content] that made [runs]: the
/// reply, then (when it made calls) what came of them. A chat model reads
/// back what it handed over, never the calls written for it.
///
/// They are never told as words of the reply: the model answers the next
/// request with the same words, and nothing is done.
List<ToolTurn> expandRuns(String content, List<ToolRun> runs, ToolMode mode) {
  if (runs.isEmpty) return [ToolTurn('model', content)];
  final calls = <SentCall>[];
  final results = <SentResult>[];
  for (var i = 0; i < runs.length;) {
    if (runs[i] case ToolRun(app: Remember.app, :final arguments!)) {
      calls.add(SentCall(Remember.tool, (arguments as Map).cast()));
      results.add(
        SentResult(
          Remember.tool,
          runs[i].modelResult,
          isError: runs[i].isError,
        ),
      );
      i++;
      continue;
    }
    final handoff = runs[i].handedOver;
    final its = <ToolRun>[];
    while (i < runs.length &&
        runs[i].app != Remember.app &&
        runs[i].handedOver == handoff) {
      its.add(runs[i++]);
    }
    calls.add(SentCall(phoneToolName, handoff.toJson()));
    results.add(
      SentResult(
        phoneToolName,
        its.map((r) => r.modelResult).join('\n'),
        isError: its.every((r) => r.isError),
      ),
    );
  }
  return switch (mode) {
    ToolMode.text => [
      ToolTurn(
        'model',
        [
          if (content.isNotEmpty) content,
          for (final c in calls) renderCall(c.name, c.arguments),
        ].join('\n'),
      ),
      ToolTurn('user', renderResults(results)),
    ],
    _ => [
      ToolTurn('model', content, calls: calls),
      ToolTurn('tool', '', results: results),
    ],
  };
}

/// What the system message says about what the model can do besides writing:
/// act on the phone as [offer] allows, and keep what the user asks it to
/// ([remember]), with the form of a call where the runtime has no tool
/// calling of its own. Without an offer it says that Aithra cannot act, and
/// what was [done] earlier in the chat, when it could.
String toolsPrompt(
  PhoneOffer? offer,
  ToolMode mode, {
  required bool remember,
  List<ToolRun> done = const [],
}) {
  final declarations = [
    if (remember) Remember.declaration,
    ?offer?.declaration,
  ];
  return [
    if (offer != null)
      PhoneOffer.note
    else ...[
      PhoneOffer.offNote,
      if (done.isNotEmpty) ...[
        '',
        'Earlier in this chat, while acting was turned on, you did this on '
            'the phone:',
        for (final r in done)
          r.risk == ToolRisk.readOnly
              ? '- ${r.title}: ${r.result}'
              : '- ${r.title}: ${r.summary}',
        '',
      ],
    ],
    if (remember) Remember.note,
    if (mode == ToolMode.text && declarations.isNotEmpty)
      toolInstructions(declarations),
  ].join('\n');
}
