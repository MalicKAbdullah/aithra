import 'dart:convert';
import 'dart:typed_data';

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
/// read the first time it is needed and kept for the run.
class ToolKit {
  ToolKit(this._native, this._settings) : env = DeviceToolEnv(_native);

  final NativeBridge _native;
  final SettingsStore _settings;
  final ToolEnv env;

  List<String>? _appLabels;
  final Map<String, ProviderApp> _external = {};

  Future<List<String>> _labels() async => _appLabels ??= await _native.toolApps();

  /// Every provider, built-in first, for Settings → Actions. Rereads the
  /// installed provider apps.
  Future<List<ToolProvider>> allProviders() async => [
    ...builtInProviders(appLabels: await _labels()),
    for (final a in await discoverProviders()) a.provider,
  ];

  /// The installed provider apps and their manifests.
  Future<List<ProviderApp>> discoverProviders() async {
    _external.clear();
    for (final found in await _native.toolProviders()) {
      final package = found['package']! as String;
      final label = found['label']! as String;
      try {
        _external[package] = ProviderApp(
          ExternalProvider.fromManifest(
            package: package,
            label: label,
            manifestJson: await _native.toolProviderTools(package),
          ),
          found['icon']! as Uint8List,
        );
      } on Exception catch (e) {
        _external[package] = ProviderApp(
          ExternalProvider(
            package: package,
            label: label,
            tools: const [],
            problems: ['$e'],
          ),
          found['icon']! as Uint8List,
        );
      }
    }
    return _external.values.toList();
  }

  bool toolEnabled(ToolProvider p, Tool t) => p.builtIn
      ? !_settings.disabledTools.contains(t.name)
      : _settings.enabledProviders.contains(p.id) &&
            !_settings.disabledTools.contains(t.name);

  /// The tools to offer now, or null when Actions is off or none is on.
  Future<ToolRegistry?> registry() async {
    if (!_settings.actionsEnabled) return null;
    if (_external.isEmpty && _settings.enabledProviders.isNotEmpty) {
      await discoverProviders();
    }
    final registry = ToolRegistry.of([
      ...builtInProviders(appLabels: await _labels()),
      for (final a in _external.values) a.provider,
    ], enabled: toolEnabled);
    return registry.isEmpty ? null : registry;
  }
}
