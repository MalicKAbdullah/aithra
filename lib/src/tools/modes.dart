import 'tool.dart';

/// Whether an action runs on its own, waits for the user's tap, or is not
/// offered at all.
enum ActionMode {
  auto('Auto'),
  ask('Ask first'),
  off('Off');

  const ActionMode(this.label);
  final String label;

  static ActionMode? parse(String? name) =>
      name == null ? null : ActionMode.values.byName(name);
}

/// The user's choices in Linked apps: [autoRun] for built-in apps, and
/// what they set per app and per action.
///
/// A built-in app runs its actions on its own under [autoRun] and asks
/// first without it; read-only actions never need asking. An app from
/// another developer is off until the user switches it on, and then asks
/// first: what it says about its own tools never makes them run on their
/// own, only the user's choice does. A choice for an app applies to all its
/// actions; a choice for one action overrides it.
class ModeChoices {
  const ModeChoices({
    required this.autoRun,
    required this.apps,
    required this.tools,
  });

  final bool autoRun;
  final Map<String, ActionMode> apps;
  final Map<String, ActionMode> tools;

  /// The app's own mode: what the user chose, or its default.
  ActionMode app(ToolProvider p) =>
      apps[p.id] ??
      (!p.builtIn
          ? ActionMode.off
          : autoRun
          ? ActionMode.auto
          : ActionMode.ask);

  /// Whether the user set [p]'s mode themselves.
  bool chosen(ToolProvider p) => apps.containsKey(p.id);

  ActionMode tool(ToolProvider p, Tool t) {
    final app = this.app(p);
    if (app == ActionMode.off) return ActionMode.off;
    if (tools[t.name] case final own?) return own;
    if (t.risk == ToolRisk.readOnly && p.builtIn && !chosen(p)) {
      return ActionMode.auto;
    }
    return app;
  }
}
