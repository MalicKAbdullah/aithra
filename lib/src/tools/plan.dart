import 'tool.dart';
import 'tool_run.dart';

/// The model's checklist for a request that takes several actions. It is
/// a tool so the model alone decides when a request needs one; Aithra only
/// shows it and ticks steps off as their actions finish.
class PlanTool extends Tool {
  const PlanTool();

  static const toolName = 'update_plan';
  static const statuses = ['pending', 'in_progress', 'done'];

  @override
  String get name => toolName;
  @override
  String get description =>
      'For a request that needs two or more actions, first write the plan: '
      'every step, in order, as pending. Then, with each step, call this '
      'again with the whole list, the step being done now in_progress and '
      'finished steps done, alongside that step\'s action. When every step '
      'is done, end with one or two sentences on what was done. Never use '
      'it for a request that needs one action or none.';
  @override
  String get title => 'Plan';
  @override
  String verb(Map<String, Object?> a) => 'Plan';
  @override
  String get blurb => 'Plans requests that take several steps.';
  @override
  ToolRisk get risk => ToolRisk.readOnly;
  @override
  Map<String, Object?> get inputSchema => objectSchema(
    {
      'steps': {
        'type': 'array',
        'description': 'Every step of the plan, in order.',
        'items': objectSchema(
          {
            'step': stringProp('The step, a few words.'),
            'status': stringProp('Its state.', options: statuses),
          },
          required: ['step', 'status'],
        ),
      },
    },
    required: ['steps'],
  );

  @override
  String summary(Map<String, Object?> a) =>
      '${(a['steps']! as List).length} steps';

  @override
  Future<ToolResult> run(
    ToolEnv env,
    Map<String, Object?> a,
    RunContext context,
  ) async {
    final steps = (a['steps']! as List).cast<Map>();
    final next = steps.indexed
        .where((s) => s.$2['status'] != 'done')
        .map((s) => s.$1 + 1)
        .firstOrNull;
    return ToolResult.ok(
      next == null
          ? 'Every step is done. Tell the user in one or two sentences what '
                'was done.'
          : 'Plan saved. Carry out step $next now.',
      Outcome(OutcomeKind.read, 'Plan', detail: summary(a)),
    );
  }
}

/// How a step stands on the card.
enum PlanStepState {
  /// Not started.
  pending,

  /// The model is working on it and no action of it has started yet.
  active,

  /// Its action waits for the user's tap.
  waiting,
  running,
  done,
  failed,

  /// Its action was cancelled or passed over.
  skipped,
}

class PlanStep {
  const PlanStep(this.text, this.state, this.runs);

  final String text;
  final PlanStepState state;

  /// The actions done for this step, as (reply, ord) positions in the
  /// chain [planOf] read.
  final List<(int, int)> runs;
}

class PlanView {
  const PlanView(this.anchor, this.steps);

  /// The reply (index in the chain) whose plan call starts the checklist;
  /// it, and every reply after it in the chain, show their actions inside
  /// the checklist.
  final int anchor;
  final List<PlanStep> steps;
}

/// Runs that show as cards: not calls the model got wrong and corrects
/// itself, unless they carry something for the user (an app switched off).
bool shownRun(ToolRun r) => r.state != RunState.rejected || r.failure != null;

/// The checklist of one request: the replies of [chain] (oldest first, the
/// model's replies to one user message), or null when none wrote a plan.
///
/// Steps take their text and stated progress from the newest plan call.
/// The actions of a reply belong to the steps that reply's plan marks
/// in_progress, in order; when it marks none, to the next steps that are
/// neither done nor already given an action, one each, in plan order. A
/// step with actions shows what Android reported for them, whatever the
/// model stated, so the checklist ticks as soon as an action finishes.
PlanView? planOf(List<List<ToolRun>> chain) {
  int? anchor;
  var steps = <({String text, String status})>[];
  final attached = <int, List<(int, int)>>{};
  for (final (ri, runs) in chain.indexed) {
    for (final r in runs) {
      if (r.name != PlanTool.toolName || r.state != RunState.done) continue;
      anchor ??= ri;
      steps = [
        for (final s in ((r.arguments! as Map)['steps']! as List).cast<Map>())
          (text: s['step']! as String, status: s['status']! as String),
      ];
    }
    if (anchor == null) continue;
    final actions = [
      for (final (ord, r) in runs.indexed)
        if (r.name != PlanTool.toolName && shownRun(r)) (ri, ord),
    ];
    if (actions.isEmpty) continue;
    var targets = [
      for (final (i, s) in steps.indexed)
        if (s.status == 'in_progress') i,
    ];
    if (targets.isEmpty) {
      targets = [
        for (final (i, s) in steps.indexed)
          if (s.status != 'done' && !attached.containsKey(i)) i,
      ].take(actions.length).toList();
    }
    if (targets.isEmpty) continue;
    for (final (j, a) in actions.indexed) {
      (attached[targets[j < targets.length ? j : targets.length - 1]] ??= [])
          .add(a);
    }
  }
  if (anchor == null) return null;
  return PlanView(anchor, [
    for (final (i, s) in steps.indexed)
      PlanStep(s.text, switch (attached[i]) {
        final runs? => _observed([
          for (final (ri, ord) in runs) chain[ri][ord].state,
        ]),
        null => switch (s.status) {
          'done' => PlanStepState.done,
          'in_progress' => PlanStepState.active,
          _ => PlanStepState.pending,
        },
      }, attached[i] ?? const []),
  ]);
}

PlanStepState _observed(List<RunState> states) {
  if (states.contains(RunState.running)) return PlanStepState.running;
  if (states.contains(RunState.pending)) return PlanStepState.waiting;
  if (states.any((s) => s == RunState.failed || s == RunState.rejected)) {
    return PlanStepState.failed;
  }
  if (states.every((s) => s == RunState.done || s == RunState.undone)) {
    return PlanStepState.done;
  }
  return PlanStepState.skipped;
}
