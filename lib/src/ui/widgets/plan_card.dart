import 'dart:async';

import 'package:core_theme/core_theme.dart';
import 'package:flutter/material.dart';

import '../../tools/plan.dart';
import '../../tools/tool_run.dart';
import '../aithra_type.dart';
import 'action_card.dart';

/// A request's plan as one checklist: each step ticks off as soon as its
/// action finishes. The one step that needs the user shows its buttons;
/// a step with actions opens their full cards (View, Undo) on a tap.
class PlanCard extends StatelessWidget {
  const PlanCard({
    required this.plan,
    required this.chain,
    required this.controls,
    required this.host,
    required this.working,
    this.compact = false,
    super.key,
  });

  final PlanView plan;

  /// The runs of each reply of the request, oldest first (see planOf).
  final List<List<ToolRun>> chain;

  /// The controls of the run at (reply, ord).
  final RunControls Function(int reply, int ord) controls;
  final ActionsHost host;

  /// The model is still working on the request.
  final bool working;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final c = SuiteColors.of(context);
    final done = plan.steps.where((s) => s.state == PlanStepState.done).length;
    final needs = _needsUser();
    final buttons = needs == null
        ? const <CardButton>[]
        : runButtons(
            context,
            chain[needs.$1][needs.$2],
            controls(needs.$1, needs.$2),
            host,
          );
    return Container(
      padding: const EdgeInsets.all(AppSpacing.smd),
      decoration: BoxDecoration(
        color: c.surface,
        border: Border.all(color: c.border),
        borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.checklist_rounded, size: 18, color: c.textSecondary),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text(
                  'Plan',
                  style: AithraType.caption.copyWith(
                    color: c.textSecondary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              Text(
                '$done of ${plan.steps.length}',
                style: AithraType.caption.copyWith(color: c.textTertiary),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.xs),
          for (final step in plan.steps)
            _StepRow(
              step: step,
              chain: chain,
              host: host,
              working: working,
              compact: compact,
              onOpen: step.runs.isEmpty || compact
                  ? null
                  : () => unawaited(_openStep(context, step)),
            ),
          if (buttons.isNotEmpty) ...[
            const SizedBox(height: AppSpacing.sm),
            Wrap(
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.sm,
              children: compact ? buttons.take(1).toList() : buttons,
            ),
          ],
        ],
      ),
    );
  }

  /// The run the user is asked about: the first waiting for a tap, else
  /// the first that failed.
  (int, int)? _needsUser() {
    for (final want in [RunState.pending, RunState.failed]) {
      for (final s in plan.steps) {
        for (final (r, o) in s.runs) {
          if (chain[r][o].state == want) return (r, o);
        }
      }
    }
    return null;
  }

  Future<void> _openStep(BuildContext context, PlanStep step) =>
      showModalBottomSheet<void>(
        context: context,
        showDragHandle: true,
        builder: (sheet) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.gutter,
              0,
              AppSpacing.gutter,
              AppSpacing.md,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  step.text,
                  style: AithraType.h2.copyWith(
                    color: SuiteColors.of(sheet).textPrimary,
                  ),
                ),
                ActionCards(
                  runs: [
                    for (final (r, o) in step.runs)
                      (chain[r][o], controls(r, o)),
                  ],
                  host: host,
                ),
              ],
            ),
          ),
        ),
      );
}

class _StepRow extends StatelessWidget {
  const _StepRow({
    required this.step,
    required this.chain,
    required this.host,
    required this.working,
    required this.compact,
    required this.onOpen,
  });

  final PlanStep step;
  final List<List<ToolRun>> chain;
  final ActionsHost host;
  final bool working;
  final bool compact;
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context) {
    final c = SuiteColors.of(context);
    final runs = [for (final (r, o) in step.runs) chain[r][o]];
    final last = runs.lastOrNull;
    final note = last == null || compact
        ? null
        : switch (last.state) {
            RunState.pending => null,
            _ => runWords(last).headline,
          };
    return InkWell(
      onTap: onOpen,
      borderRadius: BorderRadius.circular(AppSpacing.radiusSm),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs + 2),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 1),
              child: StepTick(state: step.state, working: working),
            ),
            const SizedBox(width: AppSpacing.smd),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    step.text,
                    style: AithraType.bodySmall.copyWith(
                      color: switch (step.state) {
                        PlanStepState.done => c.textSecondary,
                        PlanStepState.skipped => c.textTertiary,
                        _ => c.textPrimary,
                      },
                      fontWeight:
                          step.state == PlanStepState.active ||
                              step.state == PlanStepState.running ||
                              step.state == PlanStepState.waiting
                          ? FontWeight.w600
                          : FontWeight.w400,
                    ),
                  ),
                  if (note != null && note != step.text)
                    Text(
                      note,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AithraType.caption.copyWith(
                        color: step.state == PlanStepState.failed
                            ? c.warning
                            : c.textTertiary,
                      ),
                    ),
                ],
              ),
            ),
            if (last != null) ...[
              const SizedBox(width: AppSpacing.sm),
              RunApp(run: last, host: host, size: 18, showName: false),
            ],
          ],
        ),
      ),
    );
  }
}

/// A step's mark. Ticking off is the one motion here, and it carries the
/// news; with animations off it changes in place.
class StepTick extends StatelessWidget {
  const StepTick({required this.state, required this.working, super.key});

  static const double size = 18;

  final PlanStepState state;
  final bool working;

  @override
  Widget build(BuildContext context) {
    final c = SuiteColors.of(context);
    final still = MediaQuery.disableAnimationsOf(context);
    Widget ring(Color color, {Widget? child}) => Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(color: color, width: 1.5),
      ),
      child: child,
    );
    final spinning =
        state == PlanStepState.running ||
        (state == PlanStepState.active && working);
    final Widget mark = switch (state) {
      PlanStepState.done => Container(
        width: size,
        height: size,
        decoration: BoxDecoration(shape: BoxShape.circle, color: c.positive),
        child: Icon(Icons.check_rounded, size: size - 6, color: c.surface),
      ),
      PlanStepState.failed => Icon(
        Icons.error_outline_rounded,
        size: size,
        color: c.warning,
      ),
      PlanStepState.skipped => ring(
        c.border,
        child: Icon(
          Icons.remove_rounded,
          size: size - 6,
          color: c.textTertiary,
        ),
      ),
      _ when spinning && !still => SizedBox.square(
        dimension: size,
        child: Padding(
          padding: const EdgeInsets.all(1.5),
          child: CircularProgressIndicator(strokeWidth: 1.5, color: c.accent),
        ),
      ),
      PlanStepState.active ||
      PlanStepState.waiting ||
      PlanStepState.running => ring(c.accent),
      PlanStepState.pending => ring(c.border),
    };
    return AnimatedSwitcher(
      duration: still ? Duration.zero : AppMotion.base,
      switchInCurve: AppMotion.emphasized,
      transitionBuilder: (child, animation) =>
          ScaleTransition(scale: animation, child: child),
      child: KeyedSubtree(key: ValueKey((state, spinning)), child: mark),
    );
  }
}
