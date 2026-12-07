import 'package:core_theme/core_theme.dart';
import 'package:flutter/material.dart';

import '../../tools/tool.dart';
import '../../tools/tool_run.dart';
import '../aithra_type.dart';

/// The tool calls of a reply: a card per call saying what will happen (or
/// happened), with Do it and Cancel while it waits for the user.
class ActionCards extends StatelessWidget {
  const ActionCards({required this.runs, required this.onResolve, super.key});

  final List<ToolRun> runs;

  /// The tap on card [ord]: Do it (true) or Cancel (false).
  final void Function(int ord, bool run) onResolve;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      for (final (i, r) in runs.indexed)
        Padding(
          padding: const EdgeInsets.only(top: AppSpacing.sm),
          child: _Card(run: r, onResolve: (run) => onResolve(i, run)),
        ),
    ],
  );
}

class _Card extends StatelessWidget {
  const _Card({required this.run, required this.onResolve});

  final ToolRun run;
  final void Function(bool run) onResolve;

  @override
  Widget build(BuildContext context) {
    final c = SuiteColors.of(context);
    final pending = run.state == RunState.pending;
    final (label, color) = switch (run.state) {
      RunState.pending => ('', c.textSecondary),
      RunState.done => (
        run.risk == ToolRisk.readOnly ? (run.result ?? '') : 'Done',
        c.textSecondary,
      ),
      RunState.failed => (run.result ?? 'Failed', c.negative),
      RunState.declined => ('Cancelled', c.textSecondary),
      RunState.skipped => ('Not confirmed', c.textSecondary),
      RunState.rejected => (run.result ?? 'Not understood', c.negative),
    };
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: c.surface,
        border: Border.all(color: c.border),
        borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                run.risk == ToolRisk.readOnly
                    ? Icons.calculate_outlined
                    : Icons.bolt_rounded,
                size: 18,
                color: c.textSecondary,
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text(
                  run.title,
                  style: AithraType.bodySmall.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(run.summary, style: AithraType.bodySmall),
          if (pending)
            Padding(
              padding: const EdgeInsets.only(top: AppSpacing.sm),
              child: Row(
                children: [
                  FilledButton(
                    onPressed: () => onResolve(true),
                    child: const Text('Do it'),
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  TextButton(
                    onPressed: () => onResolve(false),
                    child: const Text('Cancel'),
                  ),
                ],
              ),
            )
          else if (label.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: AppSpacing.xs),
              child: Text(
                label,
                style: AithraType.bodySmall.copyWith(color: color),
              ),
            ),
        ],
      ),
    );
  }
}
