import 'dart:convert';

import 'schema.dart';
import 'tool_history.dart';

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

/// How to call a tool in text, and the tools of [declarations] (each
/// `{name, description, parameters}`).
String toolInstructions(List<Map<String, Object?>> declarations) => [
  'To call a tool, end your reply with a fenced block per call and nothing '
      'after it:',
  _open,
  '{"name": …, "arguments": {…}}',
  _close,
  'The answer comes in the next message as a "tool_result" block. Tools:',
  for (final d in declarations)
    '- ${signature(d['name']! as String, (d['parameters']! as Map).cast())}: '
        '${d['description']}',
].join('\n');

/// The call as a one-line expression, for a note of what was done.
String renderSignatureCall(String name, Object? arguments) =>
    '$name(${arguments == null ? '' : jsonEncode(arguments)})';

/// A tool call as written in a model reply.
class RawCall {
  const RawCall(this.name, this.arguments, {this.error, this.written});

  final String name;
  final Object? arguments;

  /// Why the block could not be read as a call.
  final String? error;

  /// The arguments as the model wrote them, when they could not be read.
  final String? written;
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
    written: open < 0 ? '' : written.substring(open),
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

/// The user turn that tells the model its call to [name] could not run.
String renderError(String name, String error) =>
    renderResults([SentResult(name, error, isError: true)]);

/// The user turn that carries [results] back to the model.
String renderResults(List<SentResult> results) => [
  for (final r in results)
    '```tool_result\n${jsonEncode({'name': r.name, r.isError ? 'error' : 'result': r.text})}\n```',
].join('\n');
