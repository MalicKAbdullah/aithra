import 'dart:convert';

import 'tool.dart';

/// A provider app found on the phone: its package, its name and the tools
/// its manifest lists. Tools of other apps always need confirmation.
class ExternalProvider extends ToolProvider {
  ExternalProvider({
    required this.package,
    required this.label,
    required this.tools,
    this.problems = const [],
  });

  /// Reads the answer of a provider's `tools/list`: `{"tools":[{"name",
  /// "description","inputSchema"}]}`, the shape of MCP's. A tool the
  /// schema subset cannot express is left out and named in [problems].
  factory ExternalProvider.fromManifest({
    required String package,
    required String label,
    required String manifestJson,
  }) {
    final tools = <Tool>[];
    final problems = <String>[];
    final root = jsonDecode(manifestJson);
    final list = root is Map ? root['tools'] : null;
    if (list is! List) {
      return ExternalProvider(
        package: package,
        label: label,
        tools: const [],
        problems: ['The manifest has no "tools" list.'],
      );
    }
    final prefix = package.replaceAll(RegExp(r'[^A-Za-z0-9]'), '_');
    for (final entry in list) {
      final e = entry is Map ? Map<String, Object?>.from(entry) : null;
      final name = e?['name'];
      final description = e?['description'];
      final schema = e?['inputSchema'];
      if (name is! String ||
          !RegExp(r'^[A-Za-z0-9_]+$').hasMatch(name) ||
          description is! String) {
        problems.add(
          'A tool needs a "name" (letters, digits, _) and a '
          '"description".',
        );
        continue;
      }
      final unsupported = schema is Map ? _unsupported(schema) : 'inputSchema';
      if (unsupported != null) {
        problems.add('$name: unsupported $unsupported.');
        continue;
      }
      tools.add(
        ExternalTool(
          package: package,
          providerLabel: label,
          remoteName: name,
          name: '${prefix}__$name',
          description: description,
          inputSchema: {
            'type': 'object',
            'properties': Map<String, Object?>.from(
              (schema! as Map)['properties'] as Map? ?? const {},
            ),
            'required': [
              for (final r
                  in ((schema as Map)['required'] as List? ?? const []))
                r as String,
            ],
          },
        ),
      );
    }
    return ExternalProvider(
      package: package,
      label: label,
      tools: tools,
      problems: problems,
    );
  }

  final String package;
  final String label;
  final List<String> problems;

  @override
  final List<Tool> tools;

  @override
  String get id => 'ext:$package';
  @override
  String get title => label;
  @override
  String get description => 'Tools provided by the app $package.';
  @override
  bool get builtIn => false;
}

/// Why a JSON Schema property set is outside the supported subset, or null.
String? _unsupported(Map schema) {
  final props = schema['properties'];
  if (props != null && props is! Map) return 'properties';
  for (final e in ((props as Map?) ?? const {}).entries) {
    final p = e.value;
    if (p is! Map) return 'property ${e.key}';
    final type = p['type'];
    if (!const [
      'string',
      'integer',
      'number',
      'boolean',
      'array',
    ].contains(type)) {
      return 'type of ${e.key}';
    }
    if (type == 'array') {
      final items = p['items'];
      if (items is! Map || items['type'] != 'string') {
        return 'items of ${e.key}';
      }
    }
  }
  return null;
}

class ExternalTool extends Tool {
  const ExternalTool({
    required this.package,
    required this.providerLabel,
    required this.remoteName,
    required this.name,
    required this.description,
    required this.inputSchema,
  });

  final String package;
  final String providerLabel;

  /// The name the provider knows the tool by.
  final String remoteName;

  @override
  final String name;
  @override
  final String description;
  @override
  final Map<String, Object?> inputSchema;

  @override
  String get title => '$providerLabel: $remoteName';

  /// The provider app writes its tools' descriptions for people and
  /// models alike.
  @override
  String get blurb => description;
  @override
  ToolRisk get risk => ToolRisk.confirm;

  @override
  String summary(Map<String, Object?> args) =>
      args.isEmpty ? remoteName : jsonEncode(args);

  @override
  Future<ToolResult> run(ToolEnv env, Map<String, Object?> args) =>
      env.callProvider(package, remoteName, args);
}

/// Reads a provider's `tools/call` answer, `{"content":[{"type":"text",
/// "text":...}],"isError":false}`, into a result.
ToolResult parseCallResult(String json) {
  final root = jsonDecode(json);
  if (root is! Map || root['content'] is! List) {
    return const ToolResult.failed(
      'The provider answered without a "content" list.',
    );
  }
  final text = [
    for (final c in root['content'] as List)
      if (c is Map && c['type'] == 'text') '${c['text']}',
  ].join('\n');
  return root['isError'] == true
      ? ToolResult.failed(text)
      : ToolResult.ok(text);
}
