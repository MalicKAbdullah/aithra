import 'phone_areas.dart';
import 'tool_protocol.dart';
import 'tool_run.dart';

/// How tool calls reach the model.
enum ToolMode {
  /// The model cannot act: past calls are told as plain words.
  off,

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
/// back what it handed over, never the calls written for it; calls it wrote
/// itself (Aithra 0.9 and before) name tools it no longer has, so they are
/// told as words.
List<ToolTurn> expandRuns(String content, List<ToolRun> runs, ToolMode mode) {
  if (runs.isEmpty) return [ToolTurn('model', content)];
  if (mode == ToolMode.off || runs.any((r) => r.handoff == null)) {
    final notes = [
      for (final r in runs) '(${r.title}: ${r.summary}. ${r.modelResult})',
    ];
    return [
      ToolTurn('model', [if (content.isNotEmpty) content, ...notes].join('\n')),
    ];
  }
  final calls = <SentCall>[];
  final results = <SentResult>[];
  for (var i = 0; i < runs.length;) {
    final handoff = runs[i].handoff!;
    final its = <ToolRun>[];
    while (i < runs.length && runs[i].handoff == handoff) {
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

/// What the system message says about the phone under [mode]: nothing when
/// Aithra may not act, and how to write the call where the runtime has no
/// tool calling of its own.
String phonePrompt(PhoneOffer? offer, ToolMode mode) => switch (mode) {
  ToolMode.off => '',
  ToolMode.native => PhoneOffer.note,
  ToolMode.text =>
    '${PhoneOffer.note}\n${toolInstructions([offer!.declaration])}',
};
