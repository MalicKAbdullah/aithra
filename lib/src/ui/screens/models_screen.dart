import 'package:core_theme/core_theme.dart';
import 'package:flutter/material.dart';

import 'package:core_ui/core_ui.dart';
import '../../models/catalog.dart';
import '../../models/import_candidate.dart';
import '../../models/download_state.dart';
import '../../services.dart';
import '../aithra_type.dart';
import '../widgets/model_switch_card.dart';
import '../widgets/model_tile.dart';
import '../widgets/section_label.dart';

class ModelsScreen extends StatelessWidget {
  const ModelsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final s = context.services;
    final c = SuiteColors.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Models')),
      body: ListenableBuilder(
        listenable: Listenable.merge([s.models, s.assistant, s.modelSwitch]),
        builder: (context, _) {
          final imported = s.models.importedModels;
          final change = s.modelSwitch;
          // The new file of a model on the phone is offered by the card, and
          // one that is not for this phone only to who has it.
          final offered = {...?s.assistant.files?.chat.map((m) => m.id)};
          bool listed(ModelSpec m) =>
              m.id != change.to?.id &&
              (offered.contains(m.id) || s.models.onDisk(m));
          return ListView(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.gutter,
              0,
              AppSpacing.gutter,
              AppSpacing.xxl,
            ),
            children: [
              Text(
                'Using ${formatBytes(s.models.usedBytes)} · '
                '${formatBytes(s.models.freeBytes)} free',
                style: AithraType.bodySmall.copyWith(color: c.textSecondary),
              ),
              const SizedBox(height: AppSpacing.smd),
              if (change.stage != null) ...[
                const ModelSwitchCard(),
                const SizedBox(height: AppSpacing.sm + 2),
              ],
              if (s.assistant.recommended case final pick?
                  when listed(pick)) ...[
                const SectionLabel('Recommended for this phone'),
                ModelTile(spec: pick),
                const SizedBox(height: AppSpacing.sm + 2),
              ],
              const SectionLabel('All chat models'),
              for (final m in catalog)
                if (m.kind == ModelKind.chat &&
                    listed(m) &&
                    m != s.assistant.recommended) ...[
                  ModelTile(spec: m),
                  const SizedBox(height: AppSpacing.sm + 2),
                ],
              const SectionLabel('Helpers'),
              const ModelTile(spec: embeddingModel),
              const SizedBox(height: AppSpacing.sm + 2),
              if (imported.isNotEmpty || s.models.unreadable.isNotEmpty) ...[
                const SectionLabel('Imported'),
                for (final u in s.models.unreadable) ...[
                  _UnreadableFile(name: u.name, problem: u.problem),
                  const SizedBox(height: AppSpacing.smd),
                ],
                for (final m in imported) ...[
                  ModelTile(spec: m),
                  const SizedBox(height: AppSpacing.smd),
                ],
              ],
              const SizedBox(height: AppSpacing.sm),
              OutlinedButton.icon(
                onPressed: s.models.importing ? null : () => _import(context),
                icon: const Icon(Icons.file_open_outlined),
                label: Text(
                  s.models.importing
                      ? 'Importing… ${s.models.importProgress == null ? '' : '${(s.models.importProgress! * 100).round()}%'}'
                      : 'Import a .litertlm or .gguf file',
                ),
              ),
              const SizedBox(height: AppSpacing.lg),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    Icons.info_outline_rounded,
                    size: 18,
                    color: c.textTertiary,
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    child: Text(
                      'Models download from Hugging Face. Apart from the '
                      'optional update check on GitHub, that is the only '
                      'network access Aithra has; your chats never leave the phone.',
                      style: AithraType.caption.copyWith(color: c.textTertiary),
                    ),
                  ),
                ],
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _import(BuildContext context) async {
    final s = context.services;
    final messenger = ScaffoldMessenger.of(context);
    try {
      final candidate = await s.models.pick();
      if (candidate == null || !context.mounted) return;
      if (!await confirmImport(context, candidate)) return;
      final spec = await s.models.import(candidate);
      if (spec != null) await s.assistant.select(spec);
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('Import failed: $e')));
    }
  }
}

/// Shows what a picked model file is and asks to import it. A file that
/// cannot be imported says why and offers nothing; a file that may be too
/// big for the phone offers "Import anyway". True to import.
Future<bool> confirmImport(BuildContext context, ImportCandidate c) async {
  final ok = await showModalBottomSheet<bool>(
    context: context,
    showDragHandle: true,
    builder: (sheet) {
      final colors = SuiteColors.of(sheet);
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
                c.name,
                style: AithraType.h2.copyWith(color: colors.textPrimary),
              ),
              const SizedBox(height: AppSpacing.xs),
              Text(
                c.details,
                style: AithraType.bodySmall.copyWith(
                  color: colors.textSecondary,
                ),
              ),
              if (c.error != null) ...[
                const SizedBox(height: AppSpacing.md),
                Text(
                  c.error!,
                  style: AithraType.body.copyWith(color: colors.negative),
                ),
              ] else ...[
                if (c.warning != null) ...[
                  const SizedBox(height: AppSpacing.md),
                  Text(
                    c.warning!,
                    style: AithraType.body.copyWith(color: colors.warning),
                  ),
                ],
                const SizedBox(height: AppSpacing.sm),
                Text(
                  'Imported models read text only.',
                  style: AithraType.caption.copyWith(
                    color: colors.textTertiary,
                  ),
                ),
              ],
              const SizedBox(height: AppSpacing.lg),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: () => Navigator.pop(sheet, false),
                    child: Text(c.error == null ? 'Cancel' : 'Close'),
                  ),
                  if (c.error == null) ...[
                    const SizedBox(width: AppSpacing.sm),
                    FilledButton(
                      onPressed: () => Navigator.pop(sheet, true),
                      child: Text(
                        c.warning == null ? 'Import' : 'Import anyway',
                      ),
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
      );
    },
  );
  return ok ?? false;
}

/// An imported file that cannot be used, with the reason, in place of its
/// tile; the other models list normally.
class _UnreadableFile extends StatelessWidget {
  const _UnreadableFile({required this.name, required this.problem});

  final String name;
  final String problem;

  @override
  Widget build(BuildContext context) {
    final c = SuiteColors.of(context);
    return VaultCard(
      padding: const EdgeInsets.all(AppSpacing.md),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.error_outline_rounded, size: 20, color: c.negative),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name.split('/').last,
                  style: AithraType.label.copyWith(color: c.textPrimary),
                ),
                const SizedBox(height: 2),
                Text(
                  problem,
                  style: AithraType.caption.copyWith(color: c.textSecondary),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: 'Remove file',
            icon: const Icon(Icons.delete_outline_rounded),
            onPressed: () async {
              final s = context.services;
              final file = s.models.unreadableFile(name);
              if (file != null) {
                await s.native.deleteFile(file.path);
                await s.models.refresh();
              }
            },
          ),
        ],
      ),
    );
  }
}
