import 'tool_protocol.dart';
import 'tool_run.dart';

/// How tool calls reach the model.
enum ToolMode {
  /// Tools are not offered: past calls are told as plain words.
  off,

  /// The fenced-block protocol, in plain text turns (llama.cpp).
  text,

  /// The runtime's own tool calling (LiteRT-LM), in structured turns.
  native,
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
  final List<ToolRun> calls;

  /// Results of a native `tool` turn, in the order of the calls.
  final List<ToolRun> results;
}

/// The prompt turns for a model reply [content] that made [runs]: the
/// reply, then (when it made calls) what came of them.
List<ToolTurn> expandRuns(String content, List<ToolRun> runs, ToolMode mode) {
  if (runs.isEmpty) return [ToolTurn('model', content)];
  switch (mode) {
    case ToolMode.off:
      final notes = [
        for (final r in runs) '(${r.title}: ${r.summary}. ${r.modelResult})',
      ];
      return [
        ToolTurn(
          'model',
          [if (content.isNotEmpty) content, ...notes].join('\n'),
        ),
      ];
    case ToolMode.text:
      return [
        ToolTurn(
          'model',
          [
            if (content.isNotEmpty) content,
            for (final r in runs) renderCall(r.name, r.arguments),
          ].join('\n'),
        ),
        ToolTurn('user', renderResults(runs)),
      ];
    case ToolMode.native:
      return [
        ToolTurn('model', content, calls: runs),
        ToolTurn('tool', '', results: runs),
      ];
  }
}
