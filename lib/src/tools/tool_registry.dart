import 'dart:convert';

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

/// The tools the user allows, as offered in one reply: every one can be
/// called, and [offered] are those whose declarations the model is given
/// this turn. A call to one the model knows only by name is checked the
/// same way; when its arguments are wrong, the error carries the tool's
/// full signature so the model can call it right.
class ToolRegistry {
  ToolRegistry._(this._entries, this.offered) {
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
    final registry = ToolRegistry._(entries, const []);
    return registry.withOffered(registry.tools);
  }

  final Map<String, _Entry> _entries;

  /// Every tool the user allows, in the providers' order.
  late final List<Tool> tools;

  /// The tools declared to the model this turn.
  final List<Tool> offered;

  /// The same tools with [offered] declared.
  ToolRegistry withOffered(List<Tool> offered) =>
      ToolRegistry._(_entries, List.unmodifiable(offered));

  bool get isEmpty => tools.isEmpty;

  Tool? byName(String name) {
    final e = _entries[name];
    return e == null || e.mode == ActionMode.off ? null : e.tool;
  }

  ActionMode modeOf(String name) => _entries[name]!.mode;

  /// The app a tool belongs to, whether or not it is switched on.
  ToolProvider? providerOf(String name) => _entries[name]?.provider;

  List<Map<String, Object?>> declarations() => [
    for (final t in offered) t.declaration(),
  ];

  /// The declarations as the JSON the native engine takes.
  String declarationsJson() => jsonEncode(declarations());

  /// A one-line signature per tool for text prompts.
  static String signature(Tool t) {
    final props = (t.inputSchema['properties']! as Map).cast<String, Map>();
    final required = (t.inputSchema['required']! as List).cast<String>();
    String type(Map p) {
      final options = (p['enum'] as List?)?.cast<String>();
      if (options != null) return options.join('|');
      switch (p['format']) {
        case 'local-datetime':
          return 'YYYY-MM-DDTHH:MM';
        case 'local-date':
          return 'YYYY-MM-DD';
        case 'local-time':
          return 'HH:MM';
        case 'duration':
          return 'ISO 8601 duration';
      }
      if (p['type'] == 'array') {
        final items = p['items']! as Map;
        if (items['type'] == 'object') {
          final fields = (items['properties']! as Map).cast<String, Map>();
          return 'list of {${[for (final f in fields.entries) '${f.key}: ${type(f.value)}'].join(', ')}}';
        }
        final options = (items['enum'] as List?)?.join('|');
        return 'list of ${options ?? 'strings'}';
      }
      return '${p['type']}';
    }

    final args = [
      for (final e in props.entries)
        '${e.key}${required.contains(e.key) ? '' : '?'}: ${type(e.value)}',
    ];
    return '${t.name}(${args.join(', ')})';
  }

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
    return ToolInvalid(
      offered.contains(tool)
          ? error
          : '$error It takes ${signature(tool)}: ${tool.description}',
    );
  }
}

typedef _Entry = ({ToolProvider provider, Tool tool, ActionMode mode});
