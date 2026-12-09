import 'dart:async';
import 'dart:convert';

import 'package:core_theme/core_theme.dart';
import 'package:core_ui/core_ui.dart';
import 'package:flutter/material.dart';

import '../../chat/chat_models.dart';
import '../../platform/native.dart';
import '../../services.dart';
import '../../tools/builtin/calendar/calendar.dart';
import '../../tools/builtin/contacts/contacts.dart';
import '../../tools/builtin/messages/messages.dart';
import '../../tools/builtin/phone/phone.dart';
import '../../tools/builtin/reminders/reminders.dart';
import '../../tools/builtin_providers.dart';
import '../../tools/external_provider.dart';
import '../../tools/modes.dart';
import '../../tools/tool.dart';
import '../../tools/tool_kit.dart';
import '../../tools/tool_run.dart';
import '../aithra_type.dart';
import '../widgets/action_card.dart';
import '../widgets/app_glyph.dart';
import '../widgets/section_label.dart';

/// What a permission lets Aithra do, in the app's page.
const _permissionWords = {
  readCalendar: 'Read your calendar',
  writeCalendar: 'Add events directly, with Undo',
  readContacts: 'Find numbers in your contacts',
  callPhone: 'Call directly when you tap Call',
  sendSms: 'Send texts directly when you tap Send',
  postNotifications: 'Show reminders as notifications',
};

/// One linked app: how its actions run, what Android lets it do, and what
/// it did lately.
class LinkedAppScreen extends StatefulWidget {
  const LinkedAppScreen({required this.appId, super.key});

  final String appId;

  @override
  State<LinkedAppScreen> createState() => _LinkedAppScreenState();
}

class _LinkedAppScreenState extends State<LinkedAppScreen>
    with WidgetsBindingObserver {
  late final ToolKit _kit = context.services.tools;
  late final NativeBridge _native = context.services.native;
  late final Future<ToolProvider?> _provider = _find();
  late Future<_Access> _access = _readAccess();
  late final Future<List<(ToolRun, DateTime)>> _recent = _readRecent();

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
    if (state == AppLifecycleState.resumed) {
      setState(() => _access = _readAccess());
    }
  }

  Future<ToolProvider?> _find() async {
    for (final p in builtInProviders) {
      if (p.id == widget.appId) return p;
    }
    for (final a in await _kit.discoverProviders()) {
      if (a.provider.id == widget.appId) return a.provider;
    }
    return null;
  }

  Future<_Access> _readAccess() async {
    final p = await _provider;
    if (p == null) return const _Access({}, {}, assistant: false);
    final env = _kit.env;
    return _Access(
      {for (final perm in p.permissions) perm: await env.granted(perm)},
      {
        for (final a in p.access)
          a: (await env.device('access', {'what': a.what})).ok,
      },
      assistant: await _native.assistIsDefault(),
    );
  }

  Future<List<(ToolRun, DateTime)>> _readRecent() async {
    final p = await _provider;
    if (p == null) return const [];
    final names = {for (final t in p.tools) t.name};
    return [
      for (final row in await _native.dbRecentActions())
        if (ToolRun.fromJson(
              Map<String, Object?>.from(
                jsonDecode(row['data']! as String) as Map,
              ),
            )
            case final run when names.contains(run.name) && _shown(run))
          (run, DateTime.fromMillisecondsSinceEpoch(row['created']! as int)),
    ];
  }

  static bool _shown(ToolRun r) =>
      r.state != RunState.rejected && r.state != RunState.pending;

  @override
  Widget build(BuildContext context) {
    final c = SuiteColors.of(context);
    return Scaffold(
      appBar: AppBar(),
      body: FutureBuilder(
        future: _provider,
        builder: (context, snap) {
          final p = snap.data;
          if (p == null) {
            return snap.connectionState == ConnectionState.done
                ? Center(
                    child: Text(
                      'This app is no longer on the phone.',
                      style: AithraType.body.copyWith(color: c.textSecondary),
                    ),
                  )
                : const SizedBox.shrink();
          }
          return ListenableBuilder(
            listenable: context.services.settings,
            builder: (context, _) => _body(context, p),
          );
        },
      ),
    );
  }

  Widget _body(BuildContext context, ToolProvider p) {
    final c = SuiteColors.of(context);
    final settings = context.services.settings;
    final modes = settings.modes;
    final appMode = modes.app(p);
    final external = p is ExternalProvider ? p : null;
    return ListView(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.gutter,
        0,
        AppSpacing.gutter,
        AppSpacing.xxl,
      ),
      children: [
        FutureBuilder<AppRef?>(
          future: _kit.handlerOf(p),
          builder: (context, snap) {
            final app = external == null
                ? snap.data
                : AppRef(external.package, external.label);
            return Row(
              children: [
                AppGlyph(
                  kit: _kit,
                  app: app,
                  fallback: appIconFor(p.id),
                  size: 48,
                ),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        app?.label ?? p.title,
                        style: AithraType.h2.copyWith(color: c.textPrimary),
                      ),
                      Text(
                        external?.package ?? p.description,
                        style: AithraType.bodySmall.copyWith(
                          color: c.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
        const SizedBox(height: AppSpacing.lg),
        SizedBox(
          width: double.infinity,
          child: SegmentedButton<ActionMode>(
            showSelectedIcon: false,
            segments: [
              for (final m in ActionMode.values)
                ButtonSegment(value: m, label: Text(m.label)),
            ],
            selected: {appMode},
            onSelectionChanged: (s) =>
                settings.update((x) => x.appModes[p.id] = s.single),
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        Text(switch (appMode) {
          ActionMode.auto =>
            'Its actions run as soon as you ask. Anything another app '
                'finishes, like a call or a text, waits for you there.',
          ActionMode.ask => 'Each action waits for your tap on its card.',
          ActionMode.off => 'Aithra doesn’t use this app.',
        }, style: AithraType.bodySmall.copyWith(color: c.textTertiary)),
        if (appMode != ActionMode.off) ...[
          const SectionLabel('Actions'),
          RowGroup(
            children: [
              for (final t in p.tools)
                AppListRow(
                  title: t.title,
                  subtitle: t.blurb,
                  subtitleMaxLines: 2,
                  trailing: _ModeMenu(
                    mode: modes.tool(p, t),
                    onChanged: (m) => settings.update((x) {
                      x.toolModes.remove(t.name);
                      if (x.modes.tool(p, t) != m) x.toolModes[t.name] = m;
                    }),
                  ),
                ),
            ],
          ),
        ],
        FutureBuilder(
          future: _access,
          builder: (context, snap) {
            final access = snap.data;
            if (access == null) return const SizedBox.shrink();
            final rows = [
              for (final MapEntry(key: special, value: granted)
                  in access.special.entries)
                _PermissionRow(
                  title: special.reason,
                  detail: special.label,
                  granted: granted,
                  onAllow: () => _kit.open(special.settings),
                ),
              for (final MapEntry(key: perm, value: granted)
                  in access.granted.entries)
                // Texts go out directly only for the phone's assistant.
                if (perm != sendSms || access.assistant)
                  _PermissionRow(
                    title: _permissionWords[perm]!,
                    granted: granted,
                    onAllow: () async {
                      if (!await _kit.env.permission(perm)) {
                        await _kit.open(appSettings);
                      }
                      setState(() => _access = _readAccess());
                    },
                  ),
            ];
            if (rows.isEmpty) return const SizedBox.shrink();
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const SectionLabel('Permissions'),
                RowGroup(children: rows),
              ],
            );
          },
        ),
        if (external != null && external.problems.isNotEmpty) ...[
          const SectionLabel('Can’t be used'),
          for (final problem in external.problems)
            Padding(
              padding: const EdgeInsets.only(bottom: AppSpacing.xs),
              child: Text(
                problem,
                style: AithraType.bodySmall.copyWith(color: c.textSecondary),
              ),
            ),
        ],
        FutureBuilder(
          future: _recent,
          builder: (context, snap) {
            final recent = snap.data;
            if (recent == null || recent.isEmpty) {
              return const SizedBox.shrink();
            }
            final now = DateTime.now();
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const SectionLabel('Recent'),
                RowGroup(
                  children: [
                    for (final (run, at) in recent)
                      AppListRow(
                        leading: RunStateGlyph(run: run, size: 20),
                        title: runWords(run).headline,
                        subtitle: [
                          ?runWords(run).detail,
                          friendlyDate(at, now),
                        ].join(' · '),
                      ),
                  ],
                ),
              ],
            );
          },
        ),
        if (external != null) ...[
          const SizedBox(height: AppSpacing.md),
          Text(
            'What this app says about its actions never makes them run '
            'without asking. Only your choice here does.',
            style: AithraType.bodySmall.copyWith(color: c.textTertiary),
          ),
        ],
      ],
    );
  }
}

class _Access {
  const _Access(this.granted, this.special, {required this.assistant});

  /// Each runtime permission of the app, and whether it is granted.
  final Map<String, bool> granted;

  /// Each settings-screen access of the app, and whether Aithra holds it.
  final Map<SpecialAccess, bool> special;

  /// Whether Aithra is the phone's assistant.
  final bool assistant;
}

class _PermissionRow extends StatelessWidget {
  const _PermissionRow({
    required this.title,
    required this.granted,
    required this.onAllow,
    this.detail,
  });

  final String title;

  /// Android's name for the access, shown so the user finds it there.
  final String? detail;
  final bool granted;
  final Future<void> Function() onAllow;

  @override
  Widget build(BuildContext context) {
    final c = SuiteColors.of(context);
    return AppListRow(
      title: title,
      subtitle: [granted ? 'Allowed' : 'Not allowed', ?detail].join(' · '),
      trailing: granted
          ? Icon(Icons.check_rounded, color: c.positive, size: 20)
          : TextButton(
              onPressed: () => unawaited(onAllow()),
              child: const Text('Allow'),
            ),
    );
  }
}

/// An action's mode as a quiet menu: the current choice, tap to change.
class _ModeMenu extends StatelessWidget {
  const _ModeMenu({required this.mode, required this.onChanged});

  final ActionMode mode;
  final ValueChanged<ActionMode> onChanged;

  @override
  Widget build(BuildContext context) {
    final c = SuiteColors.of(context);
    return PopupMenuButton<ActionMode>(
      initialValue: mode,
      onSelected: onChanged,
      itemBuilder: (_) => [
        for (final m in ActionMode.values)
          PopupMenuItem(value: m, child: Text(m.label)),
      ],
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            mode.label,
            style: AithraType.label.copyWith(
              color: mode == ActionMode.off ? c.textTertiary : c.textSecondary,
            ),
          ),
          Icon(Icons.arrow_drop_down_rounded, color: c.textTertiary),
        ],
      ),
    );
  }
}
