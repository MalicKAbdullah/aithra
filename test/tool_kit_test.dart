import 'dart:async';
import 'dart:convert';

import 'package:aithra/src/data/settings_store.dart';
import 'package:aithra/src/data/vault.dart';
import 'package:aithra/src/platform/native.dart';
import 'package:aithra/src/tools/modes.dart';
import 'package:aithra/src/tools/tool_kit.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

class _MemVault extends Vault {
  _MemVault() : super('/dev/null', Uint8List(32));
  final Map<String, Object?> docs = {};

  @override
  Future<Object?> read(String name) async => docs[name];

  @override
  Future<void> write(String name, Object? value) async =>
      docs[name] = jsonDecode(jsonEncode(value));
}

/// Two installed provider apps; reading a manifest waits on [gate].
class _Phone extends NativeBridge {
  _Phone()
    : super(
        channel: const MethodChannel('fake'),
        events: const Stream<Object?>.empty(),
      );

  var updated = 1;
  final apps = ['com.a', 'com.b'];
  final List<String> manifestReads = [];
  int inFlight = 0;
  int mostInFlight = 0;
  Completer<void>? gate;

  @override
  Future<List<String>> toolApps() async => ['Maps'];

  @override
  Future<List<Map<String, Object?>>> toolProviders() async => [
    for (final a in apps)
      {'package': a, 'label': a, 'updated': updated, 'icon': Uint8List(0)},
  ];

  @override
  Future<List<String>> toolProviderPackages() async => [
    for (final a in apps) '$a|$updated',
  ];

  @override
  Future<String> toolProviderTools(String package) async {
    manifestReads.add(package);
    mostInFlight = ++inFlight > mostInFlight ? inFlight : mostInFlight;
    await gate?.future;
    inFlight--;
    return jsonEncode({
      'tools': [
        {
          'name': 'ping',
          'description': 'Ping',
          'inputSchema': {'type': 'object', 'properties': {}},
        },
      ],
    });
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('provider manifests', () {
    test('only switched-on providers are read, once, all at once', () async {
      final phone = _Phone()..gate = Completer<void>();
      final settings = SettingsStore(_MemVault())
        ..actionsEnabled = true
        ..appModes.addAll({
          'ext:com.a': ActionMode.ask,
          'ext:com.b': ActionMode.ask,
        });
      final kit = ToolKit(phone, settings, embedder: () => null);
      // Read ahead of any reply, so the gate holds both reads at once.
      await pumpEventQueue();
      expect(phone.mostInFlight, 2);
      phone.gate!.complete();
      final registry = (await kit.registry())!;
      expect(registry.byName('com_a__ping'), isNotNull);
      await kit.registry();
      expect(phone.manifestReads, ['com.a', 'com.b']);
    });

    test('a provider that is off is never bound', () async {
      final phone = _Phone();
      final settings = SettingsStore(_MemVault())
        ..actionsEnabled = true
        ..appModes['ext:com.a'] = ActionMode.ask;
      final kit = ToolKit(phone, settings, embedder: () => null);
      final registry = (await kit.registry())!;
      expect(registry.byName('com_b__ping'), isNull);
      expect(phone.manifestReads, ['com.a']);
    });

    test('switching one on reads it; an updated app is read again', () async {
      final phone = _Phone();
      final settings = SettingsStore(_MemVault())
        ..actionsEnabled = true
        ..appModes['ext:com.a'] = ActionMode.ask;
      final kit = ToolKit(phone, settings, embedder: () => null);
      await kit.registry();
      await settings.update((s) => s.appModes['ext:com.b'] = ActionMode.ask);
      final registry = (await kit.registry())!;
      expect(registry.byName('com_b__ping'), isNotNull);
      expect(phone.manifestReads, ['com.a', 'com.b']);
      phone.updated = 2;
      await kit.registry();
      expect(phone.manifestReads, ['com.a', 'com.b', 'com.a', 'com.b']);
    });
  });
}
