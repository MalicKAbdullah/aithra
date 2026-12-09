import 'dart:convert';

import 'tool.dart';

/// A provider app found on the phone: its package, its name and the tools
/// its manifest lists. Its tools are off until the user switches the app
/// on, and then ask first unless the user chooses otherwise.
class ExternalProvider extends ToolProvider {
  ExternalProvider({
    required this.package,
    required this.label,
    required this.tools,
    this.problems = const [],
  });

  /// Reads the answer of a provider's `tools/list`: `{"tools":[{"name",
  /// "description","inputSchema","annotations"?,"summary"?}]}`, the shape
  /// of MCP's. A tool the schema subset cannot express is left out and
  /// named in [problems].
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
    // Undo may name any tool of the same provider.
    final siblings = <String>{};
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
      siblings.add(name);
      final annotations = e!['annotations'];
      final summary = e['summary'];
      tools.add(
        ExternalTool(
          package: package,
          providerLabel: label,
          remoteName: name,
          name: '${prefix}__$name',
          description: description,
          annotations: ToolAnnotations.fromJson(
            annotations is Map ? Map<String, Object?>.from(annotations) : null,
          ),
          summaryTemplate: summary is String ? summary : null,
          siblings: siblings,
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
  String get description =>
      '${tools.length} '
      '${tools.length == 1 ? 'action' : 'actions'}';
  @override
  bool get builtIn => false;
  @override
  Map<String, Object?> get handlerIntent => {
    'action': 'android.intent.action.MAIN',
    'categories': ['android.intent.category.LAUNCHER'],
    'package': package,
  };
}

/// MCP tool annotations a provider may give. They shape the card's
/// wording; they never decide whether a tool runs without the user's tap.
class ToolAnnotations {
  const ToolAnnotations({
    this.title,
    this.readOnly = false,
    this.destructive = false,
  });

  /// MCP's defaults hold for what the provider leaves out: a tool is not
  /// read-only, and may be destructive only when it says so here (the
  /// card's wording errs toward calm, the mode toward asking).
  factory ToolAnnotations.fromJson(Map<String, Object?>? j) => j == null
      ? const ToolAnnotations()
      : ToolAnnotations(
          title: j['title'] is String ? j['title']! as String : null,
          readOnly: j['readOnlyHint'] == true,
          destructive: j['destructiveHint'] == true,
        );

  final String? title;
  final bool readOnly;
  final bool destructive;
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
  ExternalTool({
    required this.package,
    required this.providerLabel,
    required this.remoteName,
    required this.name,
    required this.description,
    required this.inputSchema,
    required this.annotations,
    required this.summaryTemplate,
    required this.siblings,
  });

  final String package;
  final String providerLabel;

  /// The name the provider knows the tool by.
  final String remoteName;
  final ToolAnnotations annotations;

  /// The names of every tool its provider offers.
  final Set<String> siblings;

  /// The provider's wording of a call, such as "Add {amount} to
  /// {category}", filled from the arguments.
  final String? summaryTemplate;

  @override
  final String name;
  @override
  final String description;
  @override
  final Map<String, Object?> inputSchema;

  /// The provider's own title for the tool, else the name it gave it.
  @override
  String get title => annotations.title ?? remoteName;
  @override
  String verb(Map<String, Object?> a) => title;

  /// The provider app writes its tools' descriptions for people and
  /// models alike.
  @override
  String get blurb => description;

  /// Hints cannot be trusted with what runs unasked, so every provider
  /// tool counts as one that changes something.
  @override
  ToolRisk get risk => ToolRisk.confirm;

  /// The provider's template with each `{argument}` filled. A template
  /// naming an argument the call leaves out cannot be filled, and then
  /// the arguments are listed by name.
  @override
  String summary(Map<String, Object?> args) {
    final template = summaryTemplate;
    if (template != null) {
      var complete = true;
      final filled = template.replaceAllMapped(RegExp(r'\{(\w+)\}'), (m) {
        final v = args[m[1]];
        if (v == null) complete = false;
        return '$v';
      });
      if (complete) return filled;
    }
    return [
      for (final e in args.entries) '${e.key}: ${_plain(e.value)}',
    ].join(' · ');
  }

  static String _plain(Object? v) => v is List ? v.join(', ') : '$v';

  @override
  Future<ToolResult> run(
    ToolEnv env,
    Map<String, Object?> args,
    RunContext context,
  ) async {
    context.status('Asking $providerLabel…');
    final json = await env.callProvider(
      package,
      remoteName,
      args,
      onProgress: (p) => context.status(
        p.message ??
            (p.total == null
                ? 'Working…'
                : '${(100 * p.progress / p.total!).round()}%'),
      ),
    );
    return parseCallResult(
      json,
      app: AppRef(package, providerLabel),
      known: siblings,
    );
  }
}

/// Reads a provider's `tools/call` answer, `{"content":[{"type":"text",
/// "text":...}],"isError":false,"_meta":{"card":{...}}}`, into a result.
/// `_meta.card` gives the card's `headline`, `detail`, a `view` (an intent
/// URI into the provider app, `intent:` scheme) and an `undo` (`{name,
/// arguments}`, a tool of the same provider); without it the card says
/// the work was done in the app and shows the text the provider returned.
ToolResult parseCallResult(
  String json, {
  required AppRef app,
  required Set<String> known,
}) {
  final root = jsonDecode(json);
  if (root is! Map || root['content'] is! List) {
    return const ToolResult.failed(
      'The provider answered without a "content" list.',
      Failure('The app gave an answer Aithra can’t read.', retry: true),
    );
  }
  final text = [
    for (final c in root['content'] as List)
      if (c is Map && c['type'] == 'text') '${c['text']}',
  ].join('\n');
  if (root['isError'] == true) {
    return ToolResult.failed(
      text,
      Failure(
        text.isEmpty ? '${app.label} couldn’t do it.' : text,
        retry: true,
      ),
    );
  }
  final meta = root['_meta'];
  final card = meta is Map ? meta['card'] : null;
  if (card is! Map) {
    return ToolResult.ok(
      text,
      Outcome(
        OutcomeKind.completed,
        'Done in ${app.label}',
        detail: text.isEmpty ? null : text,
        handler: app,
      ),
    );
  }
  final view = card['view'];
  final undo = card['undo'];
  return ToolResult.ok(
    text,
    Outcome(
      OutcomeKind.completed,
      card['headline'] is String
          ? card['headline']! as String
          : 'Done in ${app.label}',
      detail: card['detail'] is String ? card['detail'] as String : null,
      handler: app,
      view: view is String
          ? ViewSpec({'intentUri': view, 'package': app.package}, app)
          : null,
      undo:
          undo is Map &&
              undo['name'] is String &&
              known.contains(undo['name']) &&
              (undo['arguments'] == null || undo['arguments'] is Map)
          ? ProviderUndo(
              app.package,
              undo['name']! as String,
              Map<String, Object?>.from(
                (undo['arguments'] ?? const <String, Object?>{}) as Map,
              ),
            )
          : null,
    ),
  );
}
