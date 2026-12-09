import 'dart:convert';

import 'tool.dart';
import 'tool_registry.dart';
import 'tool_run.dart';
import 'tool_selector.dart';

/// The text protocol for runtimes without native tool calling (llama.cpp):
/// a call is a fenced block, one per call, ending the reply:
///
///     ```tool
///     {"name":"set_timer","arguments":{"seconds":600}}
///     ```
///
/// and its result comes back as the next user turn.
const String _open = '```tool';
const String _close = '```';

/// What the system prompt says about tools: how to call one, the [offered]
/// tools' signatures, and the [named] ones by name only.
String toolInstructions(List<Tool> offered, List<String> named) {
  final b = StringBuffer()
    ..writeln('Tools')
    ..writeln(
      "You can act on the user's phone by calling a tool, but only when "
      'the user asks for what it does. To call one, end your reply with a '
      'fenced block per call and nothing after it:',
    )
    ..writeln(_open)
    ..writeln('{"name":"set_timer","arguments":{"seconds":600}}')
    ..writeln(_close)
    ..writeln(
      'The app runs the call (some wait for the user to confirm) and '
      'answers in the next message as a "tool_result" block; then finish '
      'your answer in plain words. If it reports an error, fix the call '
      'or tell the user. Tools:',
    );
  for (final t in offered) {
    b.writeln(toolLine(t));
  }
  if (named.isNotEmpty) b.writeln(catalogLine(named));
  return b.toString().trimRight();
}

/// One tool as the text protocol lists it.
String toolLine(Tool t) => '- ${ToolRegistry.signature(t)}: ${t.description}';

/// A tool call as written in a model reply.
class RawCall {
  const RawCall(this.name, this.arguments, {this.error});

  final String name;
  final Object? arguments;

  /// Why the block could not be read as a call.
  final String? error;
}

/// A call the engine could not parse, [written] as the model wrote it
/// (`<|tool_call>call:name{…}`), whose error tells the model to write it
/// again.
RawCall unreadableCall(String written) {
  const head = '<|tool_call>call:';
  final open = written.indexOf('{');
  final name = written.startsWith(head) && open > head.length
      ? written.substring(head.length, open)
      : '';
  return RawCall(
    name,
    null,
    error:
        'This call could not be read: $written\n'
        'Call the tool again, with every string argument a complete quoted '
        'value.',
  );
}

class ParsedReply {
  const ParsedReply(this.text, this.calls);

  /// The reply without its tool blocks.
  final String text;
  final List<RawCall> calls;
}

/// Where a tool block opens in [raw] at or after [from]: the index of its
/// fence and of its body, or null. The fence's info string must be exactly
/// `tool`, so a "```tool_result" block (which the model may echo) is not one.
/// A fence cut off right after `tool` counts: its next characters decide.
({int start, int body})? _findOpen(String raw, int from) {
  var at = raw.indexOf(_open, from);
  while (at >= 0) {
    var i = at + _open.length;
    while (i < raw.length && (raw[i] == ' ' || raw[i] == '\t')) {
      i++;
    }
    if (i == raw.length) return (start: at, body: i);
    if (raw[i] == '\n' || raw[i] == '\r') return (start: at, body: i);
    at = raw.indexOf(_open, at + 1);
  }
  return null;
}

/// Splits [raw] into its prose and its tool calls. A block that is cut off
/// or is not valid JSON becomes a call with an [RawCall.error].
ParsedReply parseToolReply(String raw) {
  final text = StringBuffer();
  final calls = <RawCall>[];
  var at = 0;
  while (true) {
    final open = _findOpen(raw, at);
    if (open == null) {
      text.write(raw.substring(at));
      break;
    }
    text.write(raw.substring(at, open.start));
    final bodyStart = open.body;
    final end = raw.indexOf(_close, bodyStart);
    if (end < 0) {
      calls.add(
        const RawCall('', null, error: 'The tool block was not closed.'),
      );
      break;
    }
    calls.add(_call(raw.substring(bodyStart, end)));
    at = end + _close.length;
  }
  return ParsedReply(text.toString().trim(), calls);
}

RawCall _call(String body) {
  final Object? j;
  try {
    j = jsonDecode(body.trim());
  } on FormatException catch (e) {
    return RawCall(
      '',
      null,
      error: 'The tool block is not valid JSON: ${e.message}',
    );
  }
  if (j is! Map || j['name'] is! String) {
    return const RawCall(
      '',
      null,
      error: 'A tool block must be {"name": ..., "arguments": {...}}.',
    );
  }
  return RawCall(j['name'] as String, j['arguments']);
}

/// The part of a streaming reply to show: everything before a tool block,
/// and nothing of a block still being written.
String visibleReplyText(String raw) {
  final open = _findOpen(raw, 0);
  if (open != null) return raw.substring(0, open.start);
  // The tail may be the first characters of a block to come.
  for (var n = _open.length - 1; n > 0; n--) {
    if (raw.endsWith(_open.substring(0, n))) {
      return raw.substring(0, raw.length - n);
    }
  }
  return raw;
}

/// A call as the model wrote it, for a history turn.
String renderCall(String name, Object? arguments) =>
    '$_open\n${jsonEncode({'name': name, 'arguments': arguments})}\n$_close';

/// The user turn that carries [runs]' results back to the model.
String renderResults(List<ToolRun> runs) => [
  for (final r in runs)
    '```tool_result\n${jsonEncode({'name': r.name, r.isError ? 'error' : 'result': r.modelResult})}\n```',
].join('\n');
