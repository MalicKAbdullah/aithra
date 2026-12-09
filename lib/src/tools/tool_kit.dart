import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../data/settings_store.dart';
import '../platform/native.dart';
import 'builtin_providers.dart';
import 'external_provider.dart';
import 'modes.dart';
import 'plan.dart';
import 'tool.dart';
import 'tool_protocol.dart';
import 'tool_registry.dart';
import 'tool_selector.dart';

/// Unit vectors from the embedding model, cached by text: tool
/// descriptions and app names are embedded once per model file.
class EmbeddingCache {
  final Map<String, Float32List> _docs = {};
  String? _path;

  Future<Map<String, Float32List>> docs(
    NativeBridge native,
    String path,
    List<String> texts,
  ) async {
    if (_path != path) {
      _docs.clear();
      _path = path;
    }
    final missing = {
      for (final t in texts)
        if (!_docs.containsKey(t)) t,
    }.toList();
    if (missing.isNotEmpty) {
      final vectors = await native.embed(path, missing, query: false);
      for (final (i, t) in missing.indexed) {
        _docs[t] = vectors[i];
      }
    }
    return {for (final t in texts) t: _docs[t]!};
  }
}

double _dot(Float32List a, Float32List b) {
  var s = 0.0;
  for (var i = 0; i < a.length; i++) {
    s += a[i] * b[i];
  }
  return s;
}

/// The phone as tools see it, over the native bridge.
class DeviceToolEnv implements ToolEnv {
  DeviceToolEnv(this._native, this._embedder, this._vectors);

  final NativeBridge _native;
  final String? Function() _embedder;
  final EmbeddingCache _vectors;
  List<String>? _labels;
  int _nextCall = 0;

  @override
  Future<Launch> startIntent(Map<String, Object?> intent) async {
    final m = await _native.toolIntent(intent);
    return switch (m['launched']! as String) {
      'ok' => Launched(switch (m['handler']) {
        final Map h => AppRef.fromJson(Map<String, Object?>.from(h)),
        _ => null,
      }),
      'none' => const NoHandler(),
      _ => Refused(m['message']! as String),
    };
  }

  @override
  Future<AppRef?> resolve(Map<String, Object?> intent) async =>
      switch (await _native.toolResolve(intent)) {
        final Map<String, Object?> h => AppRef.fromJson(h),
        null => null,
      };

  @override
  Future<DeviceReply> device(String op, Map<String, Object?> args) async =>
      DeviceReply.fromMap(await _native.toolDevice(op, args));

  @override
  Future<String> callProvider(
    String package,
    String tool,
    Map<String, Object?> arguments, {
    required void Function(Progress) onProgress,
  }) async {
    final id = _nextCall++;
    final progress = _native
        .eventsOf('toolProgress')
        .where((e) => e['callId'] == id)
        .listen(
          (e) => onProgress(
            Progress(
              e['progress']! as num,
              total: e['total'] as num?,
              message: e['message'] as String?,
            ),
          ),
        );
    try {
      return await _native.toolProviderCall(
        package,
        tool,
        jsonEncode(arguments),
        callId: id,
      );
    } finally {
      await progress.cancel();
    }
  }

  @override
  Future<bool> permission(String permission) =>
      _native.toolPermission(permission);

  @override
  Future<bool> granted(String permission) => _native.toolGranted(permission);

  @override
  Future<List<String>> appLabels() async =>
      _labels ??= await _native.toolApps();

  /// Candidates scoring beyond what the embedding model gives unrelated
  /// texts on this phone (the memory feature's calibration), most related
  /// first.
  @override
  Future<List<String>> related(String query, List<String> candidates) async {
    final path = _embedder();
    if (path == null || candidates.isEmpty) return const [];
    final calibration = await _native.relatedness(path);
    if (calibration == null) return const [];
    final docs = await _vectors.docs(_native, path, candidates);
    final q = (await _native.embed(path, [query], query: true)).single;
    final threshold = calibration.query.threshold(candidates.length);
    final scored = [for (final c in candidates) (c, _dot(q, docs[c]!))]
      ..sort((a, b) => b.$2.compareTo(a.$2));
    return [
      for (final (c, s) in scored)
        if (s > threshold) c,
    ];
  }

  @override
  DateTime now() => DateTime.now();
}

/// A provider app found on the phone, with its icon, for Linked apps.
class ProviderApp {
  ProviderApp(this.provider, this.icon);

  final ExternalProvider provider;
  final Uint8List icon;
}

/// What the model is offered of the allowed tools this turn.
class ToolOffer {
  const ToolOffer({
    required this.registry,
    required this.declarations,
    required this.instructions,
    required this.declarationTokens,
    required this.instructionTokens,
  });

  /// Every allowed tool, with the offered ones declared.
  final ToolRegistry registry;

  /// The native engine's declarations JSON; null for the text protocol.
  final String? declarations;

  /// What goes in the system prompt: the text protocol's instructions, or
  /// the catalog line beside native declarations (empty when everything is
  /// declared).
  final String instructions;
  final int declarationTokens;
  final int instructionTokens;

  int get tokens => declarationTokens + instructionTokens;
}

/// Assembles the tools offered in a reply from the built-in apps and the
/// third-party ones the user switched on, in the modes the user chose.
/// What costs something on the phone (the app list, provider manifests,
/// handler apps, icons, embeddings, token counts) is read once and kept: a
/// provider's manifest is read, in parallel with the others, when the user
/// switches it on, and again only when its app is updated, installed or
/// removed, so a reply does not wait on a provider app starting up.
class ToolKit {
  ToolKit(this._native, this._settings, {required String? Function() embedder})
    : _embedder = embedder {
    env = DeviceToolEnv(_native, embedder, _vectors);
    _enabledSeen = {..._settings.linkedProviders};
    _settings.addListener(_settingsChanged);
    if (_enabledSeen.isNotEmpty) _prefetch();
  }

  final NativeBridge _native;
  final SettingsStore _settings;
  final String? Function() _embedder;
  final EmbeddingCache _vectors = EmbeddingCache();
  late final ToolEnv env;

  late Set<String> _enabledSeen;

  /// The installed provider apps as last listed: `package|updated`.
  List<String>? _installed;

  /// Manifests read so far, by package, with the app's update time they
  /// were read at.
  final Map<String, ({int updated, ProviderApp app})> _manifests = {};

  /// The switched-on providers that are installed, by package.
  final Map<String, ProviderApp> _enabled = {};
  Future<void>? _refreshing;

  /// Token costs of tool texts, by model id then text: measured once per
  /// model.
  final Map<String, Map<String, int>> _costs = {};

  final Map<String, Future<AppRef?>> _handlers = {};
  final Map<String, Future<Uint8List?>> _icons = {};
  final Map<String, Uint8List?> _iconsRead = {};

  /// Ends the provider calls still waiting for an answer (the user pressed
  /// Stop); they fail.
  Future<void> cancelCalls() => _native.toolProviderCancel();

  ModeChoices get modes => _settings.modes;

  /// Every app, built-in first, for Linked apps. Rereads the installed
  /// provider apps.
  Future<List<ToolProvider>> allProviders() async => [
    ...builtInProviders,
    for (final a in await discoverProviders()) a.provider,
  ];

  /// The installed provider apps and their manifests, read afresh.
  Future<List<ProviderApp>> discoverProviders() async {
    final found = await _native.toolProviders();
    return Future.wait([for (final f in found) _app(f, reread: true)]);
  }

  static List<String> _stamps(List<Map<String, Object?>> found) =>
      [for (final f in found) '${f['package']}|${f['updated']}']..sort();

  Future<ProviderApp> _app(
    Map<String, Object?> found, {
    bool reread = false,
  }) async {
    final package = found['package']! as String;
    final updated = found['updated']! as int;
    final known = _manifests[package];
    if (!reread && known != null && known.updated == updated) return known.app;
    final label = found['label']! as String;
    final icon = found['icon']! as Uint8List;
    ProviderApp app;
    try {
      app = ProviderApp(
        ExternalProvider.fromManifest(
          package: package,
          label: label,
          manifestJson: await _native.toolProviderTools(package),
        ),
        icon,
      );
    } on Exception catch (e) {
      app = ProviderApp(
        ExternalProvider(
          package: package,
          label: label,
          tools: const [],
          problems: ['$e'],
        ),
        icon,
      );
    }
    _manifests[package] = (updated: updated, app: app);
    return app;
  }

  /// Reads the manifests ahead of the next reply; a failure shows when a
  /// reply asks for the registry.
  void _prefetch() => unawaited(_refresh().catchError((Object _) {}));

  void _settingsChanged() {
    final now = _settings.linkedProviders;
    if (now.length == _enabledSeen.length && now.containsAll(_enabledSeen)) {
      return;
    }
    _enabledSeen = {...now};
    _prefetch();
  }

  /// Reads the manifests of the switched-on providers that are not read yet,
  /// all at once. Runs after any refresh already going.
  Future<void> _refresh() => _refreshing = (_refreshing ?? Future<void>.value())
      .catchError((Object _) {})
      .then((_) => _read());

  Future<void> _read() async {
    // Unset until the listing is read, so a failed read is tried again.
    _installed = null;
    final wanted = {..._settings.linkedProviders};
    final found = await _native.toolProviders();
    final apps = await Future.wait([
      for (final f in found)
        if (wanted.contains('ext:${f['package']}')) _app(f),
    ]);
    _enabled
      ..clear()
      ..addAll({for (final a in apps) a.provider.package: a});
    _installed = _stamps(found);
  }

  /// Every allowed tool in its mode, or null when acting is off or no app
  /// is on.
  Future<ToolRegistry?> registry() async {
    if (!_settings.actionsEnabled) return null;
    if (_settings.linkedProviders.isNotEmpty) {
      // A listing of the installed apps is cheap; a provider's manifest is
      // read only when its app changed.
      final installed = await _native.toolProviderPackages();
      if (!listEquals(installed, _installed)) unawaited(_refresh());
      await _refreshing;
    }
    final modes = this.modes;
    final registry = ToolRegistry.of(
      [
        const PlanProvider(),
        ...builtInProviders,
        for (final a in _enabled.values) a.provider,
      ],
      mode: (p, t) =>
          p.id == PlanProvider.providerId ? ActionMode.auto : modes.tool(p, t),
    );
    // A plan alone is nothing to act with.
    return registry.tools.any((t) => t.name != PlanTool.toolName)
        ? registry
        : null;
  }

  /// The tools for one turn, as many declared as fit [budget] tokens and
  /// the rest named (see selectTools), chosen by how related each is to
  /// [request] when an embedding model is downloaded. [keep] names the
  /// tools the conversation's previous turn declared, so its prefix can
  /// stay the same. [costs] counts texts
  /// with model [modelId]'s tokenizer. Null when acting is off, or not even
  /// a tool's name fits.
  Future<ToolOffer?> offer({
    required bool native,
    required int budget,
    required String modelId,
    required String request,
    required Future<List<int>> Function(List<String> texts) costs,
    Set<String> keep = const {},
  }) async {
    final registry = await this.registry();
    if (registry == null || budget <= 0) return null;
    final known = _costs[modelId] ??= {};
    Future<List<int>> cost(List<String> texts) async {
      final missing = {
        for (final t in texts)
          if (!known.containsKey(t)) t,
      }.toList();
      if (missing.isNotEmpty) {
        for (final (i, n) in (await costs(missing)).indexed) {
          known[missing[i]] = n;
        }
      }
      return [for (final t in texts) known[t]!];
    }

    String unitText(Tool t) =>
        native ? jsonEncode(t.declaration()) : toolLine(t);
    Future<int> measure(List<Tool> offered, List<String> named) async {
      final texts = native
          ? [
              if (offered.isNotEmpty)
                jsonEncode([for (final t in offered) t.declaration()]),
              if (named.isNotEmpty) catalogLine(named),
            ]
          : [toolInstructions(offered, named)];
      return (await cost(texts)).fold<int>(0, (a, b) => a + b);
    }

    // Ranking embeds the request; when every tool fits it decides nothing.
    final fits = await measure(registry.tools, const []) <= budget;
    final selection = await selectTools(
      canonical: registry.tools,
      ranked: fits ? registry.tools : await _rank(registry.tools, request),
      budget: budget,
      measure: measure,
      unit: (tools) => cost([for (final t in tools) unitText(t)]),
      keep: keep,
      pinned: const {PlanTool.toolName},
    );
    if (selection == null) return null;
    final offered = registry.withOffered(selection.offered);
    if (native) {
      final line = catalogLine(selection.named);
      return ToolOffer(
        registry: offered,
        declarations: selection.offered.isEmpty
            ? null
            : offered.declarationsJson(),
        instructions: line,
        declarationTokens: selection.offered.isEmpty
            ? 0
            : (await cost([offered.declarationsJson()])).single,
        instructionTokens: line.isEmpty ? 0 : (await cost([line])).single,
      );
    }
    return ToolOffer(
      registry: offered,
      declarations: null,
      instructions: toolInstructions(selection.offered, selection.named),
      declarationTokens: 0,
      instructionTokens: selection.tokens,
    );
  }

  /// [tools] most related to [request] first, by the embedding model; in
  /// their own order without one. The plan tool leads, since any request
  /// may need a plan and the model alone decides.
  Future<List<Tool>> _rank(List<Tool> tools, String request) async {
    final path = _embedder();
    final pinned = {PlanTool.toolName};
    if (path == null || request.trim().isEmpty) {
      return rankTools(tools, const {}, pinned: pinned);
    }
    String doc(Tool t) => '${t.title}. ${t.description} ${t.blurb}';
    final docs = await _vectors.docs(_native, path, [
      for (final t in tools) doc(t),
    ]);
    final q = (await _native.embed(path, [request], query: true)).single;
    return rankTools(tools, {
      for (final t in tools) t.name: _dot(q, docs[doc(t)]!),
    }, pinned: pinned);
  }

  /// The installed app that answers [p]'s handler intent, for its real
  /// name and icon; null when Aithra acts itself or no app answers.
  Future<AppRef?> handlerOf(ToolProvider p) {
    final intent = p.handlerIntent;
    if (intent == null) return Future.value();
    return _handlers[jsonEncode(intent)] ??= env.resolve(intent);
  }

  /// The app behind linked app [appId] (a [ToolProvider.id]): the real
  /// app for its cards' heading, or null when Aithra acts itself.
  Future<AppRef?> handlerFor(String? appId) {
    if (appId == null) return Future.value();
    if (appId.startsWith('ext:')) {
      return handlerOf(
        ExternalProvider(
          package: appId.substring(4),
          label: '',
          tools: const [],
        ),
      );
    }
    for (final p in builtInProviders) {
      if (p.id == appId) return handlerOf(p);
    }
    return Future.value();
  }

  /// A linked app's name when no installed app answers for it.
  String titleFor(String? appId) {
    if (appId == null) return 'Action';
    if (appId.startsWith('ext:')) {
      final package = appId.substring(4);
      return _enabled[package]?.provider.label ??
          _manifests[package]?.app.provider.label ??
          package;
    }
    for (final p in [...builtInProviders, const PlanProvider()]) {
      if (p.id == appId) return p.title;
    }
    return appId;
  }

  /// Forgets the handler apps, after the user may have changed defaults.
  void rereadHandlers() => _handlers.clear();

  /// An app's launcher icon as PNG, once read; null when it has none.
  Uint8List? iconNow(String package) => _iconsRead[package];

  Future<Uint8List?> icon(String package) =>
      _icons[package] ??= _native.toolIcon(package).then((png) {
        _iconsRead[package] = png;
        return png;
      });

  /// Opens a result or a fix's screen.
  Future<bool> open(Map<String, Object?> intent) async =>
      await env.startIntent(intent) is Launched;
}
