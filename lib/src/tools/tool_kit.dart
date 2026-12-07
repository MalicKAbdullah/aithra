import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../data/settings_store.dart';
import '../platform/native.dart';
import 'builtin_providers.dart';
import 'external_provider.dart';
import 'tool.dart';
import 'tool_registry.dart';

/// The phone as tools see it, over the native bridge.
class DeviceToolEnv implements ToolEnv {
  DeviceToolEnv(this._native);

  final NativeBridge _native;

  ToolResult _result(Map<String, Object?> m) => m['ok']! as bool
      ? ToolResult.ok(m['text']! as String)
      : ToolResult.failed(m['text']! as String);

  @override
  Future<ToolResult> startIntent(Map<String, Object?> intent) async =>
      _result(await _native.toolIntent(intent));

  @override
  Future<ToolResult> device(String op, Map<String, Object?> args) async =>
      _result(await _native.toolDevice(op, args));

  @override
  Future<ToolResult> callProvider(
    String package,
    String tool,
    Map<String, Object?> arguments,
  ) async => parseCallResult(
    await _native.toolProviderCall(package, tool, jsonEncode(arguments)),
  );

  @override
  Future<bool> permission(String permission) =>
      _native.toolPermission(permission);

  @override
  DateTime now() => DateTime.now();
}

/// A provider app found on the phone, with its icon, for Settings.
class ProviderApp {
  ProviderApp(this.provider, this.icon);

  final ExternalProvider provider;
  final Uint8List icon;
}

/// Assembles the tools offered in a reply from the built-in providers and
/// the third-party ones the user switched on, minus the tools switched off.
/// What costs something on the phone (the app list, provider manifests) is
/// read once and kept: a provider's manifest is read, in parallel with the
/// others, when the user switches it on, and again only when its app is
/// updated, installed or removed, so a reply does not wait on a provider
/// app starting up.
class ToolKit {
  ToolKit(this._native, this._settings) : env = DeviceToolEnv(_native) {
    _enabledSeen = {..._settings.enabledProviders};
    _settings.addListener(_settingsChanged);
    if (_enabledSeen.isNotEmpty) _prefetch();
  }

  final NativeBridge _native;
  final SettingsStore _settings;
  final ToolEnv env;

  List<String>? _appLabels;
  late Set<String> _enabledSeen;

  /// The installed provider apps as last listed: `package|updated`.
  List<String>? _installed;

  /// Manifests read so far, by package, with the app's update time they
  /// were read at.
  final Map<String, ({int updated, ProviderApp app})> _manifests = {};

  /// The switched-on providers that are installed, by package.
  final Map<String, ProviderApp> _enabled = {};
  Future<void>? _refreshing;

  Future<List<String>> _labels() async =>
      _appLabels ??= await _native.toolApps();

  /// Ends the provider calls still waiting for an answer (the user pressed
  /// Stop); they fail.
  Future<void> cancelCalls() => _native.toolProviderCancel();

  /// Every provider, built-in first, for Settings → Actions. Rereads the
  /// installed provider apps.
  Future<List<ToolProvider>> allProviders() async => [
    ...builtInProviders(appLabels: await _labels()),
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
    final now = _settings.enabledProviders;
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
    final wanted = {..._settings.enabledProviders};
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

  bool toolEnabled(ToolProvider p, Tool t) => p.builtIn
      ? !_settings.disabledTools.contains(t.name)
      : _settings.enabledProviders.contains(p.id) &&
            !_settings.disabledTools.contains(t.name);

  /// The tools to offer now, or null when Actions is off or none is on.
  Future<ToolRegistry?> registry() async {
    if (!_settings.actionsEnabled) return null;
    if (_settings.enabledProviders.isNotEmpty) {
      // A listing of the installed apps is cheap; a provider's manifest is
      // read only when its app changed.
      final installed = await _native.toolProviderPackages();
      if (!listEquals(installed, _installed)) unawaited(_refresh());
      await _refreshing;
    }
    final registry = ToolRegistry.of([
      ...builtInProviders(appLabels: await _labels()),
      for (final a in _enabled.values) a.provider,
    ], enabled: toolEnabled);
    return registry.isEmpty ? null : registry;
  }
}
