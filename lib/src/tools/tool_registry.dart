import 'modes.dart';
import 'schema.dart';
import 'tool.dart';

/// The outcome of checking a call against the registry.
sealed class ToolCheck {
  const ToolCheck();
}

class ToolValid extends ToolCheck {
  const ToolValid(this.tool, this.args);
  final Tool tool;
  final Map<String, Object?> args;
}

/// Why a call cannot run; it goes back to the model as the tool's result
/// so the model can correct the call.
class ToolInvalid extends ToolCheck {
  const ToolInvalid(this.error);
  final String error;
}

/// The call names a tool of an app the user switched off.
class ToolOff extends ToolCheck {
  const ToolOff(this.provider);
  final ToolProvider provider;
}

/// The tools the user allows, each in the mode they chose.
class ToolRegistry {
  ToolRegistry._(this._entries) {
    tools = [
      for (final e in _entries.values)
        if (e.mode != ActionMode.off) e.tool,
    ];
  }

  /// The tools of [providers], each in the mode the user chose.
  factory ToolRegistry.of(
    Iterable<ToolProvider> providers, {
    required ActionMode Function(ToolProvider provider, Tool tool) mode,
  }) {
    final entries = <String, _Entry>{};
    for (final p in providers) {
      for (final t in p.tools) {
        assert(!entries.containsKey(t.name), 'Two tools are named ${t.name}');
        entries[t.name] = (provider: p, tool: t, mode: mode(p, t));
      }
    }
    return ToolRegistry._(entries);
  }

  final Map<String, _Entry> _entries;

  /// Every tool the user allows, in the providers' order.
  late final List<Tool> tools;

  bool get isEmpty => tools.isEmpty;

  Tool? byName(String name) {
    final e = _entries[name];
    return e == null || e.mode == ActionMode.off ? null : e.tool;
  }

  ActionMode modeOf(String name) => _entries[name]!.mode;

  /// The app [id] ([ToolProvider.id]), whether or not it is switched on.
  ToolProvider? provider(String id) {
    for (final e in _entries.values) {
      if (e.provider.id == id) return e.provider;
    }
    return null;
  }

  /// The app a tool belongs to, whether or not it is switched on.
  ToolProvider? providerOf(String name) => _entries[name]?.provider;

  /// Checks [name] and [args] against the tool's schema.
  ToolCheck check(String name, Object? args) {
    final entry = _entries[name];
    if (entry == null) {
      return ToolInvalid(
        'Unknown tool "$name". Available tools: '
        '${tools.map((t) => t.name).join(', ')}.',
      );
    }
    if (entry.mode == ActionMode.off) return ToolOff(entry.provider);
    final tool = entry.tool;
    final out = <String, Object?>{};
    final error = checkArguments(name, tool.inputSchema, args, out);
    if (error == null) return ToolValid(tool, out);
    return ToolInvalid(error);
  }
}

typedef _Entry = ({ToolProvider provider, Tool tool, ActionMode mode});
