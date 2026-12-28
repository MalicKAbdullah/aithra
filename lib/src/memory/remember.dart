import '../tools/schema.dart';
import '../tools/tool.dart';
import '../tools/tool_protocol.dart';
import '../tools/tool_run.dart';

/// The call with which the chat model keeps what the user asks it to
/// remember. The app stores the facts and only then does the model answer,
/// so a reply that says something is remembered is told so by the store.
///
/// It is offered wherever memory is on, and has nothing to do with acting on
/// the phone. What the user mentions without asking is noticed in the
/// background instead (MemoryGate).
abstract final class Remember {
  static const String tool = 'remember';

  /// The [ToolRun.app] of its runs.
  static const String app = 'memory';

  static final Map<String, Object?> declaration = {
    'name': tool,
    'description':
        'Save a fact about the user for all later chats. Only when their '
        'newest message asks you to remember it, note it, keep it in mind or '
        'not forget it. Not for a question, for thanks, for what they just '
        'mention, or for a reminder or anything to do at a time.',
    'parameters': _parameters,
  };

  static final Map<String, Object?> _parameters = objectSchema(
    {
      'facts': {
        'type': 'array',
        'items': {'type': 'string'},
        'description':
            'What to keep, each fact on its own: a short phrase about the '
            'user in their language, such as "Lives in Oslo".',
      },
    },
    required: ['facts'],
  );

  /// What the system message says about it.
  static const String note =
      'When the user, in any language, asks you to remember, note or not '
      'forget something, call $tool: only that call keeps it.';

  /// The facts of [call], or why they cannot be read.
  static ({List<String> facts, String? error}) read(RawCall call) {
    final out = <String, Object?>{};
    final error =
        call.error ?? checkArguments(tool, _parameters, call.arguments, out);
    if (error != null) return (facts: const [], error: error);
    final facts = {
      for (final f in out['facts']! as List<String>)
        if (f.trim().isNotEmpty) f.trim(),
    }.toList();
    return facts.isEmpty
        ? (facts: const [], error: '"facts" must name at least one fact.')
        : (facts: facts, error: null);
  }

  /// The record of a call that kept [facts], [known] of which were known.
  static ToolRun kept(List<String> facts, {required List<String> known}) {
    final added = [
      for (final f in facts)
        if (!known.contains(f)) f,
    ];
    return _run(
      facts,
      RunState.done,
      result: [
        if (added.isNotEmpty) 'Kept for all later chats: ${added.join('; ')}.',
        if (known.isNotEmpty) 'You knew already: ${known.join('; ')}.',
      ].join(' '),
      outcome: Outcome(
        OutcomeKind.completed,
        added.isEmpty ? 'Already remembered' : 'Remembered',
        detail: facts.join('\n'),
      ),
    );
  }

  /// The record of a call that could not be read; the model hears [error].
  static ToolRun refused(RawCall call, String error) =>
      _run(const [], RunState.rejected, result: '$error Nothing was kept.');

  static ToolRun _run(
    List<String> facts,
    RunState state, {
    required String result,
    Outcome? outcome,
  }) => ToolRun(
    name: tool,
    arguments: {'facts': facts},
    app: app,
    title: 'Remember',
    verb: 'Remember',
    summary: facts.join('; '),
    risk: ToolRisk.readOnly,
    state: state,
    result: result,
    outcome: outcome,
  );
}
