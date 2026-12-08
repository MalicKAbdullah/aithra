import 'package:core_theme/core_theme.dart';
import 'package:core_update/core_update.dart';
import 'package:flutter/material.dart';

import '../../updates.dart';

/// Offers a newer release of Aithra; nothing shows when there is none.
class UpdateCard extends StatelessWidget {
  const UpdateCard({required this.updates, super.key});

  final UpdateWatcher updates;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: updates,
    builder: (context, _) {
      final info = updates.offered;
      if (info == null) return const SizedBox.shrink();
      return Padding(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.gutter,
          0,
          AppSpacing.gutter,
          AppSpacing.sm,
        ),
        child: UpdateBanner(
          info: info,
          onUpdate: () => updates.install(info),
          onDismiss: updates.dismiss,
        ),
      );
    },
  );
}
