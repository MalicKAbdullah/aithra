import 'dart:async';

import 'package:core_theme/core_theme.dart';
import 'package:core_ui/core_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../models/download_state.dart';
import '../../models/model_switch.dart';
import '../../services.dart';
import '../aithra_type.dart';

/// Offers the newer file of the model on the phone and follows the change to
/// it. Shown while [ModelSwitch.stage] is not null.
class ModelSwitchCard extends StatefulWidget {
  const ModelSwitchCard({super.key});

  @override
  State<ModelSwitchCard> createState() => _ModelSwitchCardState();
}

class _ModelSwitchCardState extends State<ModelSwitchCard> {
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final change = context.services.modelSwitch;
    // Marking it seen rebuilds the listeners of this very frame.
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => unawaited(change.markSeen()),
    );
  }

  Future<void> _start() async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await context.services.modelSwitch.start();
    } on PlatformException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(e.message ?? e.code)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final change = context.services.modelSwitch;
    return ListenableBuilder(
      listenable: change,
      builder: (context, _) {
        final stage = change.stage;
        if (stage == null) return const SizedBox.shrink();
        final from = change.from!;
        final to = change.to!;
        final repairs = change.repairs;
        final size = formatBytes(to.sizeBytes);
        final (String title, String body) = switch (stage) {
          SwitchOffered(:final neededBytes, :final missingBytes) => (
            repairs ? 'Another file of ${to.name}' : 'A faster ${to.name}',
            '${repairs ? 'The one you have does not run on this phone. This one is made for phones like yours.' : 'It answers sooner and uses less memory.'} '
                'The download is $size; on mobile data it counts toward your '
                'plan. ${repairs ? 'The file you have is deleted after it.' : 'The model you have keeps answering until the new one is checked, and is then deleted.'} '
                'Your chats, memories and settings stay.\n\n'
                '${missingBytes == 0 ? 'It needs ${formatBytes(neededBytes)} free during the change; you have ${formatBytes(change.models.freeBytes)}.' : 'It needs ${formatBytes(neededBytes)} free during the change. Free up ${formatBytes(missingBytes)} more to start.'}',
          ),
          SwitchDownloading(:final download) => (
            'Downloading the ${repairs ? 'other' : 'faster'} ${to.name}',
            download.waitingReason ??
                '${formatBytes(download.downloaded)} of '
                    '${formatBytes(download.total)}. You can '
                    '${repairs ? '' : 'keep chatting or '}leave the app.',
          ),
          SwitchFailed(:final message) => (
            'The download stopped',
            repairs ? message : '$message. The model you have still works.',
          ),
          SwitchChecking() => (
            'Checking the new ${to.name}',
            'A message you send now is answered once this finishes, in a '
                'minute or two. ${formatBytes(from.sizeBytes)} is freed '
                'after it.',
          ),
          SwitchImpossible(:final reason) => (
            '${repairs ? '' : 'The faster '}${to.name} cannot run on this phone',
            repairs ? reason : '$reason. The model you have stays.',
          ),
        };
        final (String, VoidCallback?)? action = switch (stage) {
          SwitchOffered(:final missingBytes) => (
            'Download $size',
            missingBytes > 0 || change.models.starting(to) ? null : _start,
          ),
          SwitchFailed() => (
            'Try again',
            change.models.starting(to) ? null : _start,
          ),
          SwitchDownloading() => ('Cancel', change.cancel),
          SwitchChecking() || SwitchImpossible() => null,
        };
        final c = SuiteColors.of(context);
        return VaultCard(
          padding: const EdgeInsets.all(AppSpacing.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: AithraType.title.copyWith(
                  color: c.textPrimary,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: AppSpacing.xs),
              Text(
                body,
                style: AithraType.bodySmall.copyWith(color: c.textSecondary),
              ),
              if (stage case SwitchDownloading(
                download: Downloading(:final fraction?),
              )) ...[
                const SizedBox(height: AppSpacing.smd),
                AppProgressBar(value: fraction, height: 6),
              ],
              if (action case (final label, final onPressed)) ...[
                const SizedBox(height: AppSpacing.smd),
                Align(
                  alignment: Alignment.centerRight,
                  child: stage is SwitchDownloading
                      ? TextButton(onPressed: onPressed, child: Text(label))
                      : FilledButton(onPressed: onPressed, child: Text(label)),
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}
