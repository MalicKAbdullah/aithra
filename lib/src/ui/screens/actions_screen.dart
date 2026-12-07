import 'package:core_theme/core_theme.dart';
import 'package:core_ui/core_ui.dart';
import 'package:flutter/material.dart';

import '../../services.dart';
import '../../tools/external_provider.dart';
import '../../tools/tool.dart';
import '../../tools/tool_kit.dart';
import '../aithra_type.dart';
import '../widgets/section_label.dart';

/// Settings → Actions: whether Aithra can act on the phone, and which
/// tools of which providers it may use. Third-party providers (other apps
/// that offer tools) are off until switched on here.
class ActionsScreen extends StatefulWidget {
  const ActionsScreen({super.key});

  @override
  State<ActionsScreen> createState() => _ActionsScreenState();
}

class _ActionsScreenState extends State<ActionsScreen> {
  late final ToolKit _kit = context.services.tools;
  late final Future<List<ToolProvider>> _providers = _kit.allProviders();

  @override
  Widget build(BuildContext context) {
    final settings = context.services.settings;
    final c = SuiteColors.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Actions')),
      body: ListenableBuilder(
        listenable: settings,
        builder: (context, _) => ListView(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.gutter,
            0,
            AppSpacing.gutter,
            AppSpacing.xxl,
          ),
          children: [
            const SizedBox(height: AppSpacing.md),
            RowGroup(
              children: [
                SettingsTile(
                  icon: Icons.bolt_rounded,
                  title: 'Actions',
                  subtitle: settings.actionsEnabled
                      ? 'Aithra can set alarms, open apps and more. Anything '
                            'that changes your phone waits for your tap.'
                      : 'Off: Aithra only answers',
                  onTap: () => settings.update(
                    (x) => x.actionsEnabled = !x.actionsEnabled,
                  ),
                  trailing: Switch(
                    value: settings.actionsEnabled,
                    onChanged: (v) =>
                        settings.update((x) => x.actionsEnabled = v),
                  ),
                ),
              ],
            ),
            FutureBuilder(
              future: _providers,
              builder: (context, snap) {
                final providers = snap.data;
                if (providers == null) {
                  return const Padding(
                    padding: EdgeInsets.all(AppSpacing.xl),
                    child: Center(child: CircularProgressIndicator()),
                  );
                }
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final p in providers) ...[
                      SectionLabel(p.title),
                      _Provider(provider: p, kit: _kit),
                    ],
                    const SizedBox(height: AppSpacing.md),
                    Text(
                      'Other apps can offer tools to Aithra. They appear '
                      'here and stay off until you switch them on; each of '
                      'their actions asks for your tap.',
                      style: AithraType.bodySmall.copyWith(
                        color: c.textTertiary,
                      ),
                    ),
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

class _Provider extends StatelessWidget {
  const _Provider({required this.provider, required this.kit});

  final ToolProvider provider;
  final ToolKit kit;

  @override
  Widget build(BuildContext context) {
    final settings = context.services.settings;
    final external = provider is ExternalProvider
        ? provider as ExternalProvider
        : null;
    final on =
        external == null || settings.enabledProviders.contains(provider.id);
    return RowGroup(
      children: [
        if (external != null)
          SettingsTile(
            icon: Icons.extension_outlined,
            title: 'Allow ${provider.title}',
            subtitle: external.problems.isEmpty
                ? provider.description
                : 'Some tools cannot be used: ${external.problems.join(' ')}',
            onTap: () => settings.update(
              (x) => on
                  ? x.enabledProviders.remove(provider.id)
                  : x.enabledProviders.add(provider.id),
            ),
            trailing: Switch(
              value: on,
              onChanged: (v) => settings.update(
                (x) => v
                    ? x.enabledProviders.add(provider.id)
                    : x.enabledProviders.remove(provider.id),
              ),
            ),
          )
        else
          SettingsTile(
            icon: Icons.info_outline_rounded,
            title: provider.description,
            subtitle: null,
          ),
        for (final t in provider.tools)
          SettingsTile(
            icon: t.risk == ToolRisk.readOnly
                ? Icons.visibility_outlined
                : Icons.touch_app_outlined,
            title: t.title,
            subtitle: [
              t.description,
              if (t.risk == ToolRisk.confirm) 'Asks for your tap.',
              if (t.permission != null) 'Asks for permission on first use.',
            ].join(' '),
            onTap: on
                ? () => settings.update(
                    (x) => x.disabledTools.contains(t.name)
                        ? x.disabledTools.remove(t.name)
                        : x.disabledTools.add(t.name),
                  )
                : null,
            trailing: Switch(
              value: on && !settings.disabledTools.contains(t.name),
              onChanged: on
                  ? (v) => settings.update(
                      (x) => v
                          ? x.disabledTools.remove(t.name)
                          : x.disabledTools.add(t.name),
                    )
                  : null,
            ),
          ),
      ],
    );
  }
}
