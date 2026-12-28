import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../chat/chart_repair.dart';
import '../chat/chat_models.dart';
import '../chat/chat_session.dart';
import '../chat/context_builder.dart';
import '../engine/engine_service.dart';
import '../engine/run_metrics.dart';
import '../models/catalog.dart';
import '../platform/native.dart';
import '../prompt_dates.dart';
import '../tools/action_writer.dart';
import '../tools/engine_calls.dart';
import '../tools/phone_areas.dart';
import '../tools/tool.dart';
import '../tools/tool_history.dart';
import '../tools/tool_protocol.dart';
import '../tools/tool_run.dart';
import '../ui/widgets/action_card.dart' show RunControls;
import 'ask_controller.dart';

/// One line of the assist sheet's conversation.
sealed class AssistEntry {
  const AssistEntry();
}

class AssistQuestion extends AssistEntry {
  const AssistQuestion(this.text);
  final String text;
}

class AssistReply extends AssistEntry {
  AssistReply(this.text, this.runs);
  final String text;
  final List<ToolRun> runs;
}

/// "Ask about this screen": a short conversation over what the system
/// handed the assist session, the text of the screen below and, if the
/// user allows it and the model can see, a screenshot. Nothing leaves the
/// phone, and nothing is stored unless the user continues in the app.
/// Tools work as in a chat; their cards sit in the conversation.
class AssistController extends ChangeNotifier {
  AssistController(this.base, this.native, {this.screenText, this.screenshot});

  final AskController base;
  final NativeBridge native;

  /// The visible text of the app below, or null while the system has given
  /// none.
  String? screenText;
  Uint8List? screenshot;

  StreamSubscription<Map<String, Object?>>? _updates;

  /// Takes the screen context in [updates] as it arrives, until disposed.
  void follow(Stream<Map<String, Object?>> updates) =>
      _updates = updates.listen(receive);

  /// Takes screen context the system handed over (see
  /// NativeBridge.assistUpdates). The first question carries what has
  /// arrived by the time it is asked.
  void receive(Map<String, Object?> context) {
    if (context.containsKey('screenText')) {
      screenText = context['screenText'] as String?;
    }
    if (context.containsKey('screenshot')) {
      screenshot = context['screenshot'] as Uint8List?;
    }
    notifyListeners();
  }

  final List<AssistEntry> entries = [];
  final StreamingText answer = StreamingText();
  String? error;
  bool busy = false;

  /// What is being prepared on the phone, in words (see ChatSession.doing).
  String? doing;

  final List<EngineTurn> _history = [];

  /// Whether the first turn, which carries the screen's text, has been cut
  /// to the model's context.
  bool _firstFitted = false;
  AssistReply? _awaiting;
  ToolMode _mode = ToolMode.native;
  PhoneOffer? _phone;

  /// What the declared tool costs in the prompt, beside the system message.
  int _declarationTokens = 0;
  Generation? _generation;
  bool _stopRequested = false;
  int? _usedTokens;

  /// Whether the screenshot goes to the model; null when there is none.
  bool? get screenshotUsed {
    if (screenshot == null) return null;
    return base.assistant.activeModel?.vision ?? false;
  }

  Future<void> ask(String question) async {
    if (busy || !base.canAsk || question.trim().isEmpty) return;
    await _skipPending();
    error = null;
    entries.add(AssistQuestion(question.trim()));
    final first = _history.isEmpty;
    final images = first && screenshotUsed == true
        ? [screenshot!]
        : const <Uint8List>[];
    _history.add(
      EngineTurn(
        'user',
        first ? _firstTurn(question.trim()) : question.trim(),
        images,
        clockNote(base.tools.env.now()),
      ),
    );
    notifyListeners();
    await _run();
  }

  String _firstTurn(String question) {
    final b = StringBuffer();
    if (screenText != null && screenText!.trim().isNotEmpty) {
      b
        ..writeln(
          'The user is looking at an app on their phone and asks about it. '
          'This is the text on their screen:',
        )
        ..writeln('---')
        ..writeln(screenText!.trim())
        ..writeln('---');
    }
    if (screenshotUsed == true) {
      b.writeln('A screenshot of the screen is attached.');
    }
    b.write(question);
    return b.toString();
  }

  Future<void> _skipPending() async {
    final waiting = _awaiting;
    if (waiting == null) return;
    for (final (i, r) in waiting.runs.indexed) {
      if (r.state == RunState.pending) {
        waiting.runs[i] = r.withState(RunState.skipped);
      }
    }
    _finishExchange(waiting);
  }

  void _finishExchange(AssistReply reply) {
    _awaiting = null;
    for (final t in expandRuns(reply.text, reply.runs, _mode)) {
      _history.add(_engineTurn(t));
    }
  }

  EngineTurn _engineTurn(ToolTurn t) => EngineTurn(
    t.role,
    t.role == 'tool' ? '' : t.text,
    const [],
    '',
    [
      for (final c in t.calls) {'name': c.name, 'arguments': c.arguments},
    ],
    [
      for (final r in t.results)
        {'name': r.name, (r.isError ? 'error' : 'result'): r.text},
    ],
  );

  /// Generates the model's reply to the conversation; when it calls tools
  /// that all ran, answers again with their results.
  Future<void> _run() async {
    busy = true;
    _stopRequested = false;
    notifyListeners();
    final engine = base.engine;
    final hold = engine.holdReply(onStop: () => unawaited(stop()));
    try {
      while (!_stopRequested) {
        answer.reset();
        final prepared = await base.assistant.prepare();
        final (spec, _) = prepared!;
        final contextSize = engine.contextSize!;
        if (_usedTokens case final used?
            when used + replyHeadroom(contextSize) > contextSize) {
          _makeRoom();
        }
        final setup = await _setup(spec, contextSize);
        if (_stopRequested) return;
        if (!_firstFitted) {
          _history[0] = await _fitFirstTurn(spec, setup.system, contextSize);
          _firstFitted = true;
        }
        if (_stopRequested) return;
        final g = _generation = engine.generate(
          [EngineTurn('system', setup.system), ..._history],
          keepContext: true,
          tools: _mode == ToolMode.native ? _phone?.declarations : null,
        );
        final raw = StringBuffer();
        var shown = 0;
        final sub = g.text.listen((original) {
          if (_mode != ToolMode.text) return answer.add(original);
          raw.write(original);
          final visible = visibleReplyText(raw.toString());
          final chunk = visible.substring(shown);
          shown = visible.length;
          if (chunk.isNotEmpty) answer.add(chunk);
        });
        final metrics = await g.done;
        await sub.cancel();
        _usedTokens = metrics.contextTokens;
        if (g.cancelled) {
          if (!_stopRequested) error = 'Android needed memory back. Try again.';
          return;
        }
        final List<RawCall> called;
        final String said;
        if (_mode == ToolMode.text) {
          final parsed = parseToolReply(raw.toString());
          called = parsed.calls;
          said = parsed.text;
        } else {
          called = [
            for (final c in g.toolCalls)
              RawCall(c['name']! as String, c['arguments']),
            for (final c in g.unreadableCalls) unreadableCall(c),
          ];
          said = answer.full.trim();
        }
        final (:text, :calls) = ChartRepair.fenced(said, called);
        final phone = _phone;
        if (phone == null && calls.isNotEmpty && text.isEmpty) {
          error = 'Acting on your phone is turned off in Settings.';
          return;
        }
        final runner = phone == null || calls.isEmpty
            ? null
            : ToolRunner(phone.registry, base.tools.env);
        // What earlier replies to the same question did.
        final chain = [
          for (final e in entries.skip(
            entries.lastIndexWhere((e) => e is AssistQuestion),
          ))
            if (e is AssistReply) ...e.runs,
        ];
        final runs = runner == null
            ? <ToolRun>[]
            : newRuns(
                await writeHandoffs(
                  ActionWriter(
                    engineCalls(
                      engine,
                      native: _mode == ToolMode.native,
                      onStart: (g) => _generation = g,
                    ),
                  ),
                  runner,
                  phone!,
                  calls,
                  now: base.tools.env.now(),
                  said: entries.whereType<AssistQuestion>().last.text,
                  earlier: [
                    for (final e in entries)
                      if (e is AssistReply)
                        for (final r in e.runs)
                          if (r.state == RunState.done) r,
                  ],
                  onStart: (handoff) {
                    doing = handoff.request;
                    notifyListeners();
                  },
                ),
                chain,
              );
        doing = null;
        final reply = AssistReply(text, runs);
        if (text.isNotEmpty || runs.isNotEmpty) entries.add(reply);
        answer.reset();
        notifyListeners();
        for (final (i, r) in runs.indexed) {
          if (runner!.runsOnItsOwn(r, chain)) {
            await _execute(runner, reply, i, false);
          }
        }
        if (runs.isEmpty) {
          _history.add(EngineTurn('model', text));
          return;
        }
        if (runs.any((r) => !r.resolved)) {
          _awaiting = reply;
          return;
        }
        _finishExchange(reply);
        notifyListeners();
        if (!ToolRunner.goesOn(runs, chain)) return;
      }
    } on PlatformException catch (e) {
      error = e.message ?? e.code;
    } on ReplyFailure catch (e) {
      error = e.message;
    } finally {
      doing = null;
      busy = false;
      hold.end();
      _generation = null;
      notifyListeners();
    }
  }

  /// Drops the older half of the exchanges between the first question, which
  /// carries the screen, and the newest.
  void _makeRoom() {
    final asked = [
      for (final (i, t) in _history.indexed)
        if (i > 0 && t.role == 'user') i,
    ];
    if (asked.length < 2) return;
    _history.removeRange(asked.first, asked[asked.length ~/ 2]);
    _usedTokens = null;
  }

  /// The first turn, its screen text shortened to what the context leaves
  /// beside the system message and the reply (as the Ask sheet does for a
  /// long selection).
  Future<EngineTurn> _fitFirstTurn(
    ModelSpec spec,
    String system,
    int contextSize,
  ) async {
    final engine = base.engine;
    final first = _history.first;
    final ratio = base.assistant.tokensPerByte(spec);
    final counted = await engine.countTokens([
      EngineTurn('system', system),
      EngineTurn('user', first.text),
    ]);
    Future<int> cost(String text) async => counted.counts == null
        ? estimateTokens(text, ratio)
        : (await engine.countTokens([EngineTurn('user', text)])).counts!.single;
    final fitted = await fitMessage(
      PromptMessage(
        seq: 0,
        isUser: true,
        text: first.text,
        tokens: counted.counts?[1] ?? estimateTokens(first.text, ratio),
      ),
      room:
          contextSize -
          replyHeadroom(contextSize) -
          (counted.counts?.first ?? estimateTokens(system, ratio)) -
          (counted.overhead ?? 0) -
          _declarationTokens,
      cost: cost,
    );
    return EngineTurn(first.role, fitted.text, first.images);
  }

  /// The system message, and what the user lets Aithra do on the phone.
  Future<({String system})> _setup(ModelSpec spec, int contextSize) async {
    final settings = base.settings;
    final engine = base.engine;
    final ratio = base.assistant.tokensPerByte(spec);
    Future<int> cost(String text) async =>
        (await engine.countTokens([EngineTurn('user', text)])).counts?.single ??
        estimateTokens(text, ratio);
    final draft = SystemContext(
      now: DateTime.now(),
      aboutUser: settings.aboutUser,
      replyStyle: settings.replyStyle,
      direct: settings.directDefault,
    );
    final tier = await chooseTier(
      draft,
      budget: systemBudget(contextSize),
      cost: cost,
    );
    final phone = _phone = await base.tools.phone();
    final native = spec.runtime == Runtime.litertlm;
    _mode = native ? ToolMode.native : ToolMode.text;
    _declarationTokens = native && phone != null
        ? await cost(phone.declarations)
        : 0;
    return (
      system: buildSystemPrompt(
        draft
            .withTier(tier)
            .withPhone(toolsPrompt(phone, _mode, remember: false)),
      ),
    );
  }

  /// Runs action [ord] of [reply], showing it running.
  Future<void> _execute(
    ToolRunner runner,
    AssistReply reply,
    int ord,
    bool tapped,
  ) async {
    reply.runs[ord] = await runner.execute(
      reply.runs[ord],
      tapped: tapped,
      update: (r) {
        reply.runs[ord] = r;
        notifyListeners();
      },
    );
    notifyListeners();
  }

  /// The user's tap on card [ord] of [reply]. When every card is answered,
  /// the model finishes with the results.
  Future<void> resolve(AssistReply reply, int ord, {required bool run}) async {
    if (!identical(reply, _awaiting) ||
        reply.runs[ord].state != RunState.pending) {
      return;
    }
    if (run) {
      final registry = await base.tools.registry();
      if (registry == null) {
        reply.runs[ord] = reply.runs[ord].failedWith(
          'Acting on the phone is switched off.',
          const Failure('Aithra can’t act on your phone right now.'),
        );
      } else {
        await _execute(ToolRunner(registry, base.tools.env), reply, ord, true);
      }
    } else {
      reply.runs[ord] = reply.runs[ord].withState(RunState.declined);
    }
    notifyListeners();
    if (reply.runs.every((x) => x.resolved)) {
      _finishExchange(reply);
      await _run();
    }
  }

  /// What the sheet's compact cards can do with action [ord] of [reply].
  RunControls controls(AssistReply reply, int ord) => RunControls(
    confirm: () => unawaited(resolve(reply, ord, run: true)),
    cancel: () => reply.runs[ord].state == RunState.running
        ? unawaited(base.tools.cancelCalls())
        : unawaited(resolve(reply, ord, run: false)),
    undo: () async {
      final r = await ToolRunner.undo(base.tools.env, reply.runs[ord]);
      reply.runs[ord] = r.run;
      notifyListeners();
      return r.error;
    },
    choose: (choice) async {
      final registry = await base.tools.registry();
      if (registry == null) return;
      final r = await ToolRunner(
        registry,
        base.tools.env,
      ).edit(reply.runs[ord], choice.args);
      if (r.error != null) {
        throw StateError('A choice did not settle: ${r.error}');
      }
      reply.runs[ord] = r.run!;
      await resolve(reply, ord, run: true);
    },
  );

  Future<void> stop() async {
    _stopRequested = true;
    await base.tools.cancelCalls();
    await _generation?.cancel();
  }

  Future<void> close() => native.askClose();

  /// Saves the conversation as a chat and opens it in the app.
  Future<void> continueInChat() async {
    final id = DateTime.now().microsecondsSinceEpoch.toString();
    final now = DateTime.now().millisecondsSinceEpoch;
    final firstQuestion = entries.whereType<AssistQuestion>().first.text;
    await native.dbCreateConversation(id, titleFrom(firstQuestion), now);
    var at = now;
    for (final e in entries) {
      switch (e) {
        case AssistQuestion(:final text):
          await native.dbAddMessage(
            convId: id,
            role: 'user',
            content: text,
            images: const [],
            stats: null,
            now: at++,
          );
        case AssistReply(:final text, :final runs):
          final saved = await native.dbAddMessage(
            convId: id,
            role: 'model',
            content: text,
            images: const [],
            stats: jsonEncode(RunMetrics.unmeasured.toJson()),
            now: at++,
          );
          if (runs.isNotEmpty) {
            await native.dbPutActions(saved['id']! as int, [
              for (final r in runs)
                jsonEncode(
                  (r.state == RunState.pending
                          ? r.withState(RunState.skipped)
                          : r)
                      .toJson(),
                ),
            ]);
          }
      }
    }
    await native.askOpenChat(id);
  }

  @override
  void dispose() {
    unawaited(_updates?.cancel());
    unawaited(stop());
    super.dispose();
  }
}
