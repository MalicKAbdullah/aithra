import 'dart:async';
import 'dart:convert';

import '../platform/native.dart';
import '../tools/tool.dart';
import '../tools/tool_kit.dart';
import '../tools/tool_registry.dart';
import '../tools/tool_run.dart';

/// The actions of one chat: what each reply had Aithra do, stored with the
/// reply and shown as its cards, and the user's answers to them.
class ChatActions {
  ChatActions(this._native, this._tools, {required void Function() changed})
    : _changed = changed;

  final NativeBridge _native;
  final ToolKit? _tools;
  final void Function() _changed;

  /// By message id, in the order they were asked for.
  final Map<int, List<ToolRun>> runs = {};

  /// Cards whose answer is being carried out: `message/order`.
  final Set<String> _resolving = {};

  /// Reads the stored actions of chat [convId].
  Future<void> load(String convId) async {
    runs.clear();
    for (final a in await _native.dbActions(convId)) {
      (runs[a['msgId']! as int] ??= []).add(
        ToolRun.fromJson(
          Map<String, Object?>.from(jsonDecode(a['data']! as String) as Map),
        ),
      );
    }
  }

  /// Stores [proposed] with reply [msgId] and runs those that run on their
  /// own (Auto, read-only), in order; the rest wait on cards.
  /// [already] is what earlier replies to the same message did. Without a
  /// [registry] none of them is an action on the phone.
  Future<void> begin(
    int msgId,
    ToolRegistry? registry,
    List<ToolRun> proposed, {
    required List<ToolRun> already,
  }) async {
    runs[msgId] = [...proposed];
    await _native.dbPutActions(msgId, [
      for (final r in proposed) jsonEncode(r.toJson()),
    ]);
    _changed();
    if (registry == null) return;
    final runner = ToolRunner(registry, _tools!.env);
    for (final (i, r) in proposed.indexed) {
      if (runner.runsOnItsOwn(r, already)) {
        await _execute(runner, msgId, i, tapped: false);
      }
    }
  }

  /// Runs action [ord] of reply [msgId], showing it running. It is stored
  /// as running first, so an app closed under it reads back as unfinished.
  Future<void> _execute(
    ToolRunner runner,
    int msgId,
    int ord, {
    required bool tapped,
  }) async {
    final its = runs[msgId]!;
    final done = await runner.execute(
      its[ord],
      tapped: tapped,
      update: (r) {
        if (its[ord].state != RunState.running) {
          unawaited(_native.dbUpdateAction(msgId, ord, jsonEncode(r.toJson())));
        }
        its[ord] = r;
        _changed();
      },
    );
    await _store(msgId, ord, done);
  }

  Future<void> _store(int msgId, int ord, ToolRun run) async {
    runs[msgId]![ord] = run;
    await _native.dbUpdateAction(msgId, ord, jsonEncode(run.toJson()));
    _changed();
  }

  /// A new message from the user answers none of the open cards.
  Future<void> skipPending() async {
    for (final e in runs.entries) {
      for (final (i, r) in e.value.indexed) {
        if (r.state != RunState.pending) continue;
        e.value[i] = r.withState(RunState.skipped);
        await _native.dbUpdateAction(e.key, i, jsonEncode(e.value[i].toJson()));
      }
    }
  }

  /// The user's tap on action [ord] of reply [msgId]: its verb ([run]) or
  /// Cancel; Cancel on a running action stops a provider's call. Whether
  /// this answered the last of the reply's open cards.
  Future<bool> resolve(int msgId, int ord, {required bool run}) async {
    final its = runs[msgId];
    if (its == null) return false;
    if (its[ord].state == RunState.running && !run) {
      await _tools?.cancelCalls();
      return false;
    }
    if (its[ord].state != RunState.pending) return false;
    if (!_resolving.add('$msgId/$ord')) return false;
    try {
      if (run) {
        await _runTapped(msgId, ord);
      } else {
        await _store(msgId, ord, its[ord].withState(RunState.declined));
      }
    } finally {
      _resolving.remove('$msgId/$ord');
    }
    return its.every((r) => r.resolved);
  }

  /// Runs action [ord] of [msgId] on the user's tap: a proposal, or a failed
  /// action tried again.
  Future<void> _runTapped(int msgId, int ord) async {
    final registry = await _tools?.registry();
    if (registry == null) {
      await _store(
        msgId,
        ord,
        runs[msgId]![ord].failedWith(
          'Acting on the phone is switched off.',
          const Failure('Aithra can’t act on your phone right now.'),
        ),
      );
      return;
    }
    await _execute(ToolRunner(registry, _tools!.env), msgId, ord, tapped: true);
  }

  /// Runs failed action [ord] of [msgId] again.
  Future<void> retry(int msgId, int ord) async {
    if (runs[msgId]?[ord].state != RunState.failed) return;
    if (!_resolving.add('$msgId/$ord')) return;
    try {
      await _runTapped(msgId, ord);
    } finally {
      _resolving.remove('$msgId/$ord');
    }
  }

  /// Reverses done action [ord] of [msgId]; the reason it could not be, if
  /// so.
  Future<String?> undo(int msgId, int ord) async {
    final its = runs[msgId];
    if (its == null || its[ord].state != RunState.done) return null;
    final r = await ToolRunner.undo(_tools!.env, its[ord]);
    await _store(msgId, ord, r.run);
    return r.error;
  }

  /// Changes the arguments of proposal [ord] of [msgId] to [args]; the
  /// reason they cannot run, if so.
  Future<String?> edit(int msgId, int ord, Map<String, Object?> args) async {
    final its = runs[msgId];
    if (its == null || its[ord].state != RunState.pending) return null;
    final registry = await _tools?.registry();
    if (registry == null) return 'Acting on the phone is switched off.';
    final r = await ToolRunner(registry, _tools!.env).edit(its[ord], args);
    if (r.run case final edited?) await _store(msgId, ord, edited);
    return r.error;
  }
}
