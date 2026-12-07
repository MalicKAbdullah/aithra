import 'package:core_theme/core_theme.dart';
import 'package:flutter/material.dart';

import '../../engine/run_metrics.dart';
import '../../models/catalog.dart';
import '../../services.dart';
import '../aithra_type.dart';

/// "15.0 tok/s · first word 1.4 s · GPU" from what the engine measured; a
/// value that was not measured is left out. Null when none was.
String? speedText(RunMetrics m) {
  final parts = [
    if (m.decodeTps case final tps?) '${tps.toStringAsFixed(1)} tok/s',
    if (m.ttftMs case final ms?)
      'first word ${(ms / 1000).toStringAsFixed(1)} s',
    if (m.backend case final id?) BackendOption.byId(id).label,
  ];
  return parts.isEmpty ? null : parts.join(' · ');
}

/// The quiet speed line under a finished reply, unless hidden in Settings.
class SpeedLine extends StatelessWidget {
  const SpeedLine(this.metrics, {super.key});

  final RunMetrics metrics;

  @override
  Widget build(BuildContext context) {
    final settings = context.services.settings;
    return ListenableBuilder(
      listenable: settings,
      builder: (context, _) {
        final text = settings.showSpeed ? speedText(metrics) : null;
        if (text == null) return const SizedBox.shrink();
        return Padding(
          padding: const EdgeInsets.only(top: AppSpacing.xs),
          child: Text(
            text,
            style: AithraType.caption.copyWith(
              color: SuiteColors.of(context).textTertiary,
            ),
          ),
        );
      },
    );
  }
}
