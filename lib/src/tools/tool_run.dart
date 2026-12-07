import 'dart:convert';

import 'tool.dart';
import 'tool_registry.dart';

enum RunState {
  /// A confirmation tool waiting for the user's tap.
  pending,
  done,
  failed,

  /// The user tapped Cancel.
  declined,

  /// The user wrote again without answering the card.
  skipped,

  /// The call did not match the tool's schema (or no such tool); the error
  /// went back to the model.
  rejected,
}

/// One tool call in a chat: what was asked, what the card said and what
/// came of it. Stored with the message it belongs to.
class ToolRun {
  const ToolRun({
    required this.name,
    required this.arguments,
    required this.title,
    required this.summary,
    required this.risk,
    required this.state,
    this.result,
  });

  factory ToolRun.fromJson(Map<String, Object?> j) => ToolRun(
    name: j['name']! as String,
    arguments: j['arguments'],
    title: j['title']! as String,
    summary: j['summary']! as String,
    risk: ToolRisk.values.byName(j['risk']! as String),
    state: RunState.values.byName(j['state']! as String),
    result: j['result'] as String?,
  );

  final String name;

  /// The arguments as the model wrote them.
  final Object? arguments;
  final String title;
  final String summary;
  final ToolRisk risk;
  final RunState state;
  final String? result;

  Map<String, Object?> toJson() => {
    'name': name,
    'arguments': arguments,
    'title': title,
    'summary': summary,
    'risk': risk.name,
    'state': state.name,
    'result': result,
  };

  ToolRun withState(RunState state, [String? result]) => ToolRun(
    name: name,
    arguments: arguments,
    title: title,
    summary: summary,
    risk: risk,
    state: state,
    result: result,
  );

  bool get resolved => state != RunState.pending;

  /// What the model reads as this call's result.
  String get modelResult => switch (state) {
    RunState.done || RunState.failed || RunState.rejected => result!,
    RunState.declined => 'The user declined this action.',
    RunState.skipped => 'The user moved on without confirming this action.',
    RunState.pending => 'Waiting for the user to confirm this action.',
  };

  bool get isError => state == RunState.failed || state == RunState.rejected;
}

/// Checks calls against the registry and runs them: read-only tools at
/// once, confirmation tools when the user taps.
class ToolRunner {
  ToolRunner(this.registry, this.env);

  final ToolRegistry registry;
  final ToolEnv env;

  /// A call as the model wrote it: [error] is set when the reply could not
  /// be read as a call at all.
  Future<ToolRun> begin(String name, Object? arguments, {String? error}) async {
    if (error != null) {
      return _rejected(name, arguments, error);
    }
    return switch (registry.check(name, arguments)) {
      ToolInvalid(:final error) => _rejected(name, arguments, error),
      ToolValid(:final tool, :final args) =>
        tool.risk == ToolRisk.readOnly
            ? await _execute(
                ToolRun(
                  name: name,
                  arguments: arguments,
                  title: tool.title,
                  summary: tool.summary(args),
                  risk: tool.risk,
                  state: RunState.pending,
                ),
                tool,
                args,
              )
            : ToolRun(
                name: name,
                arguments: arguments,
                title: tool.title,
                summary: tool.summary(args),
                risk: tool.risk,
                state: RunState.pending,
              ),
    };
  }

  ToolRun _rejected(String name, Object? arguments, String error) => ToolRun(
    name: name,
    arguments: arguments,
    title: 'Action not understood',
    summary: name,
    risk: ToolRisk.readOnly,
    state: RunState.rejected,
    result: error,
  );

  /// Runs a pending confirmation [run] after the user's tap.
  Future<ToolRun> confirm(ToolRun run) async {
    assert(run.state == RunState.pending && run.risk == ToolRisk.confirm);
    switch (registry.check(run.name, run.arguments)) {
      case ToolInvalid(:final error):
        return run.withState(RunState.failed, error);
      case ToolValid(:final tool, :final args):
        return _execute(run, tool, args);
    }
  }

  Future<ToolRun> _execute(
    ToolRun run,
    Tool tool,
    Map<String, Object?> args,
  ) async {
    final permission = tool.permission;
    if (permission != null && !await env.permission(permission)) {
      return run.withState(
        RunState.failed,
        'The user has not allowed ${tool.title} (permission '
        '$permission). It can be allowed in Android settings.',
      );
    }
    try {
      final r = await tool.run(env, args);
      return run.withState(r.ok ? RunState.done : RunState.failed, r.text);
    } on Exception catch (e) {
      return run.withState(RunState.failed, '$e');
    }
  }
}

/// A message's tool calls as the model reads them back: one result per
/// call, in order.
String encodeRuns(List<ToolRun> runs) =>
    jsonEncode([for (final r in runs) r.toJson()]);
