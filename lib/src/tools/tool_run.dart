import 'dart:convert';

import 'modes.dart';
import 'phone_areas.dart';
import 'tool.dart';
import 'tool_registry.dart';

enum RunState {
  /// Proposed: waits for the user's tap (Ask first).
  pending,

  /// Working now. Never stored as the last word: a run found stored in
  /// this state had its app closed under it (see [ToolRun.fromJson]).
  running,
  done,
  failed,

  /// The user tapped Cancel.
  declined,

  /// The user wrote again without answering the card.
  skipped,

  /// The call did not match the tool's schema (or no such tool, or its app
  /// is off); the error went back to the model.
  rejected,

  /// Done, then reversed by the user's Undo.
  undone,
}

/// One tool call in a chat: what was asked, what the card says and what
/// came of it. Stored with the message it belongs to.
class ToolRun {
  const ToolRun({
    required this.name,
    required this.arguments,
    required this.app,
    required this.title,
    required this.verb,
    required this.summary,
    required this.risk,
    required this.state,
    this.result,
    this.outcome,
    this.failure,
    this.status,
    this.choices = const [],
    this.handoff,
    this.card,
  });

  /// A stored run. One stored while it was running did not finish: Aithra
  /// closed before it answered.
  factory ToolRun.fromJson(Map<String, Object?> j) {
    final run = ToolRun(
      name: j['name']! as String,
      arguments: j['arguments'],
      app: j['app'] as String?,
      title: j['title']! as String,
      // A run stored without its own verb is named by its title.
      verb: j['verb'] as String? ?? j['title']! as String,
      summary: j['summary']! as String,
      risk: ToolRisk.values.byName(j['risk']! as String),
      state: RunState.values.byName(j['state']! as String),
      result: j['result'] as String?,
      outcome: switch (j['outcome']) {
        final Map m => Outcome.fromJson(Map<String, Object?>.from(m)),
        _ => _storedOutcome(j),
      },
      failure: switch (j['failure']) {
        final Map m => Failure.fromJson(Map<String, Object?>.from(m)),
        _ when j['state'] == RunState.failed.name => Failure(
          j['result']! as String,
        ),
        _ => null,
      },
      choices: [
        for (final c in (j['choices'] as List?) ?? const [])
          Choice.fromJson(Map<String, Object?>.from(c as Map)),
      ],
      handoff: switch (j['handoff']) {
        final Map m => Handoff.fromJson(Map<String, Object?>.from(m)),
        _ => null,
      },
    );
    return run.state == RunState.running ? run.interrupted() : run;
  }

  /// The outcome of a done run stored without one (Aithra 0.7 and
  /// before): the words its card showed then, the tool's title and the
  /// answer of a read-only tool or the arguments of an action.
  static Outcome? _storedOutcome(Map<String, Object?> j) {
    if (j['state'] != RunState.done.name) return null;
    final read = j['risk'] == ToolRisk.readOnly.name;
    return Outcome(
      read ? OutcomeKind.read : OutcomeKind.completed,
      j['title']! as String,
      detail: read ? j['result']! as String : j['summary']! as String,
    );
  }

  final String name;

  /// The arguments the call runs with: as the model wrote them, as
  /// [Tool.resolve] settled them, or as the user edited them.
  final Object? arguments;

  /// The id of the app ([ToolProvider.id]) the tool belongs to; null for a
  /// call to no known tool.
  final String? app;

  /// The proposal's heading: "Start a timer".
  final String title;

  /// The button that runs it: "Start timer".
  final String verb;

  /// The arguments in words.
  final String summary;
  final ToolRisk risk;
  final RunState state;

  /// What the model reads: the tool's text, or the error.
  final String? result;
  final Outcome? outcome;
  final Failure? failure;

  /// What a running action is doing now, for the card; not stored.
  final String? status;

  /// The matches a proposal waits on the user to pick from (several
  /// contacts with the name asked for), with [result] telling the model
  /// so; empty for a settled call.
  final List<Choice> choices;

  /// What the chat model asked for that this call carries out; null for a
  /// call it wrote itself (Aithra 0.9 and before). Calls next to each other
  /// with the same one answer the same request.
  final Handoff? handoff;

  /// For a refused call: [Unresolved.card]. Not stored: a card shows the
  /// [failure] made of it ([ToolRunner.notDone]).
  final String? card;

  Map<String, Object?> toJson() => {
    'name': name,
    'arguments': arguments,
    'app': app,
    'title': title,
    'verb': verb,
    'summary': summary,
    'risk': risk.name,
    'state': state.name,
    'result': result,
    'outcome': ?outcome?.toJson(),
    'failure': ?failure?.toJson(),
    if (choices.isNotEmpty) 'choices': [for (final c in choices) c.toJson()],
    'handoff': ?handoff?.toJson(),
  };

  ToolRun _with({
    required RunState state,
    String? result,
    Outcome? outcome,
    Failure? failure,
    String? status,
    Object? arguments,
    String? summary,
    String? verb,
  }) => ToolRun(
    name: name,
    arguments: arguments ?? this.arguments,
    app: app,
    title: title,
    verb: verb ?? this.verb,
    summary: summary ?? this.summary,
    risk: risk,
    state: state,
    result: result,
    outcome: outcome,
    failure: failure,
    status: status,
    handoff: handoff,
  );

  ToolRun withState(RunState state) => _with(state: state);

  ToolRun running(String? status) =>
      _with(state: RunState.running, status: status);

  ToolRun finished(ToolResult r) => _with(
    state: r.ok ? RunState.done : RunState.failed,
    result: r.text,
    outcome: r.outcome,
    failure: r.failure,
  );

  ToolRun failedWith(String modelText, Failure failure) =>
      _with(state: RunState.failed, result: modelText, failure: failure);

  ToolRun undone() =>
      _with(state: RunState.undone, result: result, outcome: outcome);

  ToolRun interrupted() => failedWith(
    'Aithra closed before this action finished; whether it took effect is '
    'unknown.',
    const Failure('Aithra closed before this finished.', retry: true),
  );

  /// The same proposal with the user's edited arguments.
  ToolRun edited(Tool tool, Map<String, Object?> args) => _with(
    state: RunState.pending,
    arguments: args,
    summary: tool.summary(args),
    verb: tool.verb(args),
  );

  /// What the chat model handed over for this call. A call stored by a
  /// version without hand-overs is told as the one it would have made. The
  /// request holds no date or time of the call: the model copies its form,
  /// and would then settle a day the user did not say.
  Handoff get handedOver =>
      handoff ??
      Handoff(
        [
              for (final a in builtInAreas)
                if (a.providers.contains(app) &&
                    (a.only?.contains(name) ?? true))
                  a.id,
            ].firstOrNull ??
            title,
        title,
      );

  bool get resolved => state != RunState.pending && state != RunState.running;

  /// What the model reads as this call's result.
  String get modelResult => switch (state) {
    RunState.done when risk != ToolRisk.readOnly =>
      '$told\nThe user sees this on a card, so do not repeat it. Go on '
          'with what else they asked for, or write nothing.',
    // Asked for a chart, a model that looked up a sum first writes the sum
    // up in words.
    RunState.done =>
      '$told\nNow give the user what they asked for. If that is a chart or '
          'graph, draw it.',
    _ => told,
  };

  /// What came of this call, in words.
  String get told => switch (state) {
    // The user sees no more than that nothing was done, so the model tells
    // them why.
    RunState.rejected when failure == null =>
      '$result Nothing was done on the phone. If they asked for a chart, '
          'graph or text, give it now. Otherwise tell them, or ask for what '
          'is missing.',
    // Without this, a model asked to delete something takes having read it
    // for having deleted it.
    RunState.done when risk == ToolRisk.readOnly =>
      'Looked up; nothing was changed.\n$result',
    RunState.done || RunState.failed || RunState.rejected => result!,
    RunState.undone => '$result The user then undid it.',
    RunState.declined => 'The user declined this action.',
    RunState.skipped => 'The user moved on without confirming this action.',
    RunState.pending when choices.isNotEmpty => result!,
    RunState.pending => 'Waiting for the user to confirm this action.',
    RunState.running => 'This action is still running.',
  };

  bool get isError => state == RunState.failed || state == RunState.rejected;

  /// Whether the phone cannot do this at all (see [Unresolved.failure]). An
  /// app switched off in Linked apps can be switched on, so that is not one.
  bool get refusedForGood =>
      state == RunState.rejected && failure != null && failure!.fix == null;
}

/// Checks calls against the registry and runs them: on their own in Auto
/// (and read-only tools), on the user's tap in Ask first.
class ToolRunner {
  ToolRunner(this.registry, this.env);

  final ToolRegistry registry;
  final ToolEnv env;

  /// A call as the model wrote it, checked: a proposal, or rejected with
  /// the error for the model. [error] is set when the reply could not be
  /// read as a call at all.
  Future<ToolRun> propose(
    String name,
    Object? arguments, {
    String? error,
    Handoff? handoff,
  }) async {
    if (error != null) return _rejected(name, arguments, error, handoff);
    switch (registry.check(name, arguments)) {
      case ToolOff(:final provider):
        return _off(name, arguments, provider, handoff);
      case ToolInvalid(:final error):
        return _rejected(name, arguments, error, handoff);
      case ToolValid(:final tool, :final args):
        final Map<String, Object?> settled;
        switch (await tool.resolve(env, args)) {
          case Unresolved(:final error, :final card, failure: null):
            return _rejected(name, arguments, error, handoff, card: card);
          case Unresolved(:final error, :final failure):
            return ToolRun(
              name: name,
              arguments: args,
              app: registry.providerOf(name)!.id,
              title: tool.title,
              verb: tool.verb(args),
              summary: tool.summary(args),
              risk: tool.risk,
              state: RunState.rejected,
              result: error,
              failure: failure,
              handoff: handoff,
            );
          case Ambiguous(:final named, :final choices, :final modelText):
            return ToolRun(
              name: name,
              arguments: args,
              app: registry.providerOf(name)!.id,
              title: tool.title,
              verb: tool.verb(args),
              summary: named,
              risk: tool.risk,
              state: RunState.pending,
              result: modelText,
              choices: choices,
              handoff: handoff,
            );
          case Resolved(:final args):
            settled = args;
        }
        return ToolRun(
          name: name,
          arguments: settled,
          app: registry.providerOf(name)!.id,
          title: tool.title,
          verb: tool.verb(settled),
          summary: tool.summary(settled),
          risk: tool.risk,
          state: RunState.pending,
          handoff: handoff,
        );
    }
  }

  /// Whether a proposal runs without waiting for the user.
  ///
  /// [already] is what earlier replies to the same message did. A tool among
  /// it waits for a tap this time, so what one message sets off without the
  /// user is at most one reply's calls per tool, whatever the model goes on
  /// to ask for.
  bool runsOnItsOwn(ToolRun run, Iterable<ToolRun> already) =>
      run.state == RunState.pending &&
      run.choices.isEmpty &&
      registry.modeOf(run.name) == ActionMode.auto &&
      !already.any((a) => a.name == run.name);

  /// Whether the model is asked again, with the outcome of [runs], without
  /// the user having tapped. Only a reply that brought in something new
  /// earns that: there are finitely many tools, so every chain ends.
  ///
  /// Nor is it asked about one its card explains in full.
  static bool goesOn(List<ToolRun> runs, Iterable<ToolRun> already) =>
      runs.every((r) => r.resolved) &&
      !runs.any((r) => r.refusedForGood) &&
      runs.any((r) => !already.any((a) => a.name == r.name));

  /// [run], refused and not put right, as it ends. A tool that changes
  /// something ends on a card that says it was not done, and the model adds
  /// no words: told that a reminder was refused, Gemma 4 says it is set.
  ToolRun notDone(ToolRun run) {
    final tool = registry.byName(run.name);
    if (tool == null || tool.risk == ToolRisk.readOnly) return run;
    return ToolRun(
      name: run.name,
      arguments: run.arguments,
      app: run.app,
      title: tool.title,
      verb: tool.title,
      summary: run.handoff!.request,
      risk: tool.risk,
      state: RunState.rejected,
      result: '${run.result!} Nothing was done.',
      failure: Failure(run.card ?? 'Not done: some of it was unclear'),
      handoff: run.handoff,
    );
  }

  /// What came of [handoff] when no call was made for it: [why], for the
  /// chat model.
  ToolRun refused(Handoff handoff, String why) =>
      _rejected(phoneToolName, handoff.toJson(), why, handoff);

  /// What came of [handoff] when the user switched off every tool of [area].
  ToolRun off(Handoff handoff, PhoneArea area) => _off(
    phoneToolName,
    handoff.toJson(),
    registry.provider(area.providers.first)!,
    handoff,
  );

  ToolRun _off(
    String name,
    Object? arguments,
    ToolProvider provider,
    Handoff? handoff,
  ) => ToolRun(
    name: name,
    arguments: arguments,
    app: provider.id,
    title: provider.title,
    verb: provider.title,
    summary: '',
    risk: ToolRisk.confirm,
    state: RunState.rejected,
    result:
        'The user switched off ${provider.title} in Linked apps, so '
        'this cannot run. Tell them they can turn it on there.',
    failure: Failure(
      '${provider.title} is off',
      fix: TurnOnFix('Turn on', provider.id),
    ),
    handoff: handoff,
  );

  ToolRun _rejected(
    String name,
    Object? arguments,
    String error,
    Handoff? handoff, {
    String? card,
  }) => ToolRun(
    name: name,
    arguments: arguments,
    app: registry.providerOf(name)?.id,
    title: 'Action not understood',
    verb: '',
    summary: name,
    risk: ToolRisk.readOnly,
    state: RunState.rejected,
    result: error,
    handoff: handoff,
    card: card,
  );

  /// Runs proposal [run]: on its own, or on the user's tap ([tapped]).
  /// [update] sees it running, with each status line, before it ends.
  Future<ToolRun> execute(
    ToolRun run, {
    required bool tapped,
    required void Function(ToolRun) update,
  }) async {
    assert(run.state == RunState.pending || run.state == RunState.failed);
    switch (registry.check(run.name, run.arguments)) {
      case ToolOff(:final provider):
        return run.failedWith(
          '${provider.title} is switched off in Linked apps.',
          Failure(
            '${provider.title} is off',
            fix: TurnOnFix('Turn on', provider.id),
          ),
        );
      case ToolInvalid(:final error):
        return run.failedWith(error, const Failure('This action can’t run.'));
      case ToolValid(:final tool, :final args):
        update(run.running(null));
        final permission = tool.permission;
        if (permission != null && !await env.permission(permission)) {
          return run.failedWith(
            'The user has not allowed ${tool.title} (permission '
            '$permission). It can be allowed in Android settings.',
            Failure(
              'Aithra isn’t allowed to ${tool.title.toLowerCase()}.',
              fix: PermissionFix('Allow', permission),
              retry: true,
            ),
          );
        }
        try {
          return run.finished(
            await tool.run(
              env,
              args,
              RunContext(tapped: tapped, status: (s) => update(run.running(s))),
            ),
          );
        } on Exception catch (e) {
          return run.failedWith(
            '$e',
            const Failure('Something went wrong.', retry: true),
          );
        }
    }
  }

  /// The proposal with [args] the user edited, or the reason they cannot
  /// run, in words for the user.
  Future<({ToolRun? run, String? error})> edit(
    ToolRun run,
    Map<String, Object?> args,
  ) async {
    switch (registry.check(run.name, args)) {
      case ToolValid(:final tool, args: final valid):
        return switch (await tool.resolve(env, valid)) {
          Resolved(:final args) => (run: run.edited(tool, args), error: null),
          Unresolved(:final error) => (run: null, error: error),
          Ambiguous(:final modelText) => (run: null, error: modelText),
        };
      case ToolInvalid(:final error):
        return (run: null, error: error);
      case ToolOff(:final provider):
        return (run: null, error: '${provider.title} is off.');
    }
  }

  /// Reverses a done [run] through its outcome's undo. The run as it
  /// stands after: undone, or unchanged with the reason it could not be.
  static Future<({ToolRun run, String? error})> undo(
    ToolEnv env,
    ToolRun run,
  ) async {
    switch (run.outcome!.undo!) {
      case DeviceUndo(:final op, :final args):
        final r = await env.device(op, args);
        return r.ok
            ? (run: run.undone(), error: null)
            : (run: run, error: r.text);
      case ProviderUndo(:final package, :final tool, :final arguments):
        try {
          final reply = jsonDecode(
            await env.callProvider(
              package,
              tool,
              arguments,
              onProgress: (_) {},
            ),
          );
          final failed = reply is! Map || reply['isError'] == true;
          return failed
              ? (run: run, error: 'The app couldn’t undo it.')
              : (run: run.undone(), error: null);
        } on Exception catch (e) {
          return (run: run, error: '$e');
        }
    }
  }
}

/// A message's tool calls as the model reads them back: one result per
/// call, in order.
String encodeRuns(List<ToolRun> runs) =>
    jsonEncode([for (final r in runs) r.toJson()]);
