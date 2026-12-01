import 'package:core_theme/core_theme.dart';
import 'package:flutter/material.dart';

import '../../services.dart';
import '../aithra_type.dart';

/// Explains Direct mode before the first time it is turned on, and asks
/// for the go-ahead; true when the user agrees. Once seen, it agrees at
/// once.
Future<bool> confirmDirectMode(BuildContext context) async {
  final s = context.services;
  if (s.settings.directIntroSeen) return true;
  final ok = await showModalBottomSheet<bool>(
    context: context,
    showDragHandle: true,
    builder: (sheet) {
      final c = SuiteColors.of(sheet);
      return SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.gutter,
            0,
            AppSpacing.gutter,
            AppSpacing.md,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Direct mode',
                style: AithraType.h2.copyWith(color: c.textPrimary),
              ),
              const SizedBox(height: AppSpacing.sm),
              Text(
                'Direct mode answers frankly, without warnings or '
                'disclaimers. It still won\'t help with weapons of mass '
                'harm or malware. Answers can be wrong; check what matters.',
                style: AithraType.body.copyWith(color: c.textSecondary),
              ),
              const SizedBox(height: AppSpacing.lg),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: () => Navigator.pop(sheet, false),
                    child: const Text('Not now'),
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  FilledButton(
                    onPressed: () => Navigator.pop(sheet, true),
                    child: const Text('Turn on'),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    },
  );
  if (ok != true) return false;
  await s.settings.update((x) => x.directIntroSeen = true);
  return true;
}

/// The small "Direct" pill that marks a chat answering in Direct mode.
class DirectPill extends StatelessWidget {
  const DirectPill({super.key});

  @override
  Widget build(BuildContext context) {
    final c = SuiteColors.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: c.accent.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(AppSpacing.radiusPill),
      ),
      child: Text(
        'Direct',
        style: AithraType.caption.copyWith(
          color: c.accent,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}
