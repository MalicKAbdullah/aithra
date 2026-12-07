import 'dart:convert';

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

/// The tools of every enabled provider, as offered in one reply.
class ToolRegistry {
  ToolRegistry(Iterable<Tool> tools) : tools = List.unmodifiable(tools) {
    final seen = <String>{};
    for (final t in this.tools) {
      assert(seen.add(t.name), 'Two tools are named ${t.name}');
    }
  }

  /// The tools of [providers] the user has switched on: [enabled] decides
  /// per tool name.
  factory ToolRegistry.of(
    Iterable<ToolProvider> providers, {
    required bool Function(ToolProvider provider, Tool tool) enabled,
  }) => ToolRegistry([
    for (final p in providers)
      for (final t in p.tools)
        if (enabled(p, t)) t,
  ]);

  final List<Tool> tools;

  bool get isEmpty => tools.isEmpty;

  Tool? byName(String name) {
    for (final t in tools) {
      if (t.name == name) return t;
    }
    return null;
  }

  List<Map<String, Object?>> declarations() => [
    for (final t in tools) t.declaration(),
  ];

  /// The declarations as the JSON the native engine takes.
  String declarationsJson() => jsonEncode(declarations());

  /// A one-line signature per tool for text prompts.
  String signature(Tool t) {
    final props = (t.inputSchema['properties']! as Map).cast<String, Map>();
    final required = (t.inputSchema['required']! as List).cast<String>();
    String type(Map p) {
      final options = (p['enum'] as List?)?.cast<String>();
      if (options != null) return options.join('|');
      if (p['format'] == 'local-datetime') return 'YYYY-MM-DDTHH:MM';
      if (p['type'] == 'array') {
        final items = ((p['items'] as Map)['enum'] as List?)?.join('|');
        return 'list of ${items ?? 'strings'}';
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
    final tool = byName(name);
    if (tool == null) {
      return ToolInvalid(
        'Unknown tool "$name". Available tools: '
        '${tools.map((t) => t.name).join(', ')}.',
      );
    }
    final out = <String, Object?>{};
    final error = checkArguments(name, tool.inputSchema, args, out);
    return error == null ? ToolValid(tool, out) : ToolInvalid(error);
  }
}
