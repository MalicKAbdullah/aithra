import 'package:core_theme/core_theme.dart';
import 'package:core_ui/core_ui.dart';
import 'package:flutter/material.dart';

import '../../services.dart';
import '../../tools/builtin_providers.dart';
import '../../tools/external_provider.dart';
import '../../tools/modes.dart';
import '../../tools/tool.dart';
import '../../tools/tool_kit.dart';
import '../aithra_type.dart';
import '../widgets/app_glyph.dart';
import '../widgets/section_label.dart';
import 'linked_app_screen.dart';

/// Linked apps: whether Aithra acts on the phone, whether it does so
/// without asking, and each app it acts through, by app.
class LinkedAppsScreen extends StatefulWidget {
  const LinkedAppsScreen({super.key});

  @override
  State<LinkedAppsScreen> createState() => _LinkedAppsScreenState();
}

class _LinkedAppsScreenState extends State<LinkedAppsScreen>
    with WidgetsBindingObserver {
  late final ToolKit _kit = context.services.tools;
  late Future<List<ProviderApp>> _others = _kit.discoverProviders();

  /// Why each app cannot act now, from Android's answers when the screen
  /// shows (and again when the user comes back from settings).
  late Future<Map<String, String>> _problems = _readProblems();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    _kit.rereadHandlers();
    setState(() {
      _others = _kit.discoverProviders();
      _problems = _readProblems();
    });
  }

  Future<Map<String, String>> _readProblems() async {
    final out = <String, String>{};
    for (final p in builtInProviders) {
      if (p.handlerIntent != null && await _kit.handlerOf(p) == null) {
        out[p.id] = 'No app on this phone can do this';
      }
    }
    if (!(await _kit.env.device('dnd.access', {})).ok) {
      out['dnd'] = 'Needs Do Not Disturb access';
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.services.settings;
    final c = SuiteColors.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Linked apps')),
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
                  icon: Icons.touch_app_outlined,
                  title: 'Act on your phone',
                  subtitle: settings.actionsEnabled
                      ? 'Set alarms, add events, open apps and more'
                      : 'Off · Aithra only answers',
                  onTap: () => settings.update(
                    (x) => x.actionsEnabled = !x.actionsEnabled,
                  ),
                  trailing: Switch(
                    value: settings.actionsEnabled,
                    onChanged: (v) =>
                        settings.update((x) => x.actionsEnabled = v),
                  ),
                ),
                SettingsTile(
                  icon: Icons.bolt_outlined,
                  title: 'Run without asking',
                  subtitle: 'Calls and texts still wait for you in the app',
                  onTap: settings.actionsEnabled
                      ? () => settings.update((x) => x.autoRun = !x.autoRun)
                      : null,
                  trailing: Switch(
                    value: settings.autoRun,
                    onChanged: settings.actionsEnabled
                        ? (v) => settings.update((x) => x.autoRun = v)
                        : null,
                  ),
                ),
              ],
            ),
            const SectionLabel('On this phone'),
            FutureBuilder(
              future: _problems,
              builder: (context, snap) => RowGroup(
                children: [
                  for (final p in builtInProviders)
                    LinkedAppRow(
                      provider: p,
                      kit: _kit,
                      problem: snap.data?[p.id],
                    ),
                ],
              ),
            ),
            FutureBuilder(
              future: _others,
              builder: (context, snap) {
                final apps = snap.data;
                if (apps == null || apps.isEmpty) {
                  return const SizedBox.shrink();
                }
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const SectionLabel('Other apps'),
                    RowGroup(
                      children: [
                        for (final a in apps)
                          LinkedAppRow(
                            provider: a.provider,
                            kit: _kit,
                            problem: a.provider.problems.isEmpty
                                ? null
                                : a.provider.tools.isEmpty
                                ? 'Can’t be used'
                                : '${a.provider.problems.length} of its '
                                      'actions can’t be used',
                          ),
                      ],
                    ),
                  ],
                );
              },
            ),
            const SizedBox(height: AppSpacing.md),
            Text(
              'Other apps can offer actions to Aithra. They stay off until '
              'you switch them on, and then ask first.',
              style: AithraType.bodySmall.copyWith(color: c.textTertiary),
            ),
          ],
        ),
      ),
    );
  }
}

/// One app: its real icon and name, one quiet line on how it stands, and
/// its switch.
class LinkedAppRow extends StatelessWidget {
  const LinkedAppRow({
    required this.provider,
    required this.kit,
    required this.problem,
    super.key,
  });

  final ToolProvider provider;
  final ToolKit kit;
  final String? problem;

  @override
  Widget build(BuildContext context) {
    final settings = context.services.settings;
    final modes = settings.modes;
    final mode = modes.app(provider);
    final on = mode != ActionMode.off;
    return FutureBuilder<AppRef?>(
      future: kit.handlerOf(provider),
      builder: (context, snap) {
        final app = provider is ExternalProvider
            ? AppRef((provider as ExternalProvider).package, provider.title)
            : snap.data;
        return AppListRow(
          leading: AppGlyph(
            kit: kit,
            app: app,
            fallback: appIconFor(provider.id),
            size: 36,
          ),
          title: app?.label ?? provider.title,
          subtitle: !settings.actionsEnabled
              ? provider.description
              : !on
              ? 'Off'
              : problem ?? '${provider.description} · ${_modeLine(modes)}',
          subtitleMaxLines: 1,
          onTap: () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => LinkedAppScreen(appId: provider.id),
            ),
          ),
          trailing: Switch(
            value: on,
            onChanged: settings.actionsEnabled
                ? (v) => settings.update((x) {
                    if (v == (x.modes.app(provider) != ActionMode.off)) return;
                    if (v && provider.builtIn) {
                      x.appModes.remove(provider.id);
                    } else {
                      x.appModes[provider.id] = v
                          ? ActionMode.ask
                          : ActionMode.off;
                    }
                  })
                : null,
          ),
        );
      },
    );
  }

  /// How its actions run: the app's mode, or Custom when the user set
  /// actions apart from it.
  String _modeLine(ModeChoices modes) {
    final each = {for (final t in provider.tools) modes.tool(provider, t)};
    return each.length == 1 ? each.single.label : 'Custom';
  }
}
