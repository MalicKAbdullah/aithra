import 'dart:async';

import 'package:aithra/src/assistant.dart';
import 'package:aithra/src/data/settings_store.dart';
import 'package:aithra/src/data/vault.dart';
import 'package:aithra/src/docs/doc_preparer.dart';
import 'package:aithra/src/engine/engine_service.dart';
import 'package:aithra/src/library/library_indexer.dart';
import 'package:aithra/src/models/model_manager.dart';
import 'package:aithra/src/platform/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_replies.dart';

class _MemVault extends Vault {
  _MemVault() : super('/dev/null', Uint8List(32));

  @override
  Future<Object?> read(String name) async => null;

  @override
  Future<void> write(String name, Object? value) async {}
}

/// Native answers to "index the next file" from a script: a map is a file
/// that was read, null ends the queue, an exception is a failed call.
class _Library extends NativeBridge with FakeReplies {
  _Library(this.script)
    : super(
        channel: const MethodChannel('fake'),
        events: const Stream<Object?>.empty(),
      );

  @override
  Future<List<Map<String, Object?>>> listModelFiles() async => [];

  @override
  Future<List<Map<String, Object?>>> queryDownloads() async => [];

  @override
  Future<Map<String, Object?>> storageInfo() async => {'freeBytes': 1 << 34};

  final List<Object?> script;
  int calls = 0;

  @override
  Future<Map<String, Object?>?> indexNextLibraryFile() async {
    calls++;
    if (script.isEmpty) return null;
    final next = script.removeAt(0);
    if (next is Exception) throw next;
    return next as Map<String, Object?>?;
  }

  @override
  Future<Map<String, Object?>?> nextUnpreparedLibraryDocument(
    int cursor, {
    required bool withPassages,
  }) async => null;
}

Future<(_Library, LibraryIndexer)> _start(List<Object?> script) async {
  final native = _Library(script);
  final settings = SettingsStore(_MemVault())..onboarded = true;
  final engine = EngineService(native);
  final models = ModelManager(native, runsLlama: true);
  await models.refresh();
  final assistant = Assistant(
    engine: engine,
    models: models,
    settings: settings,
  );
  final indexer = LibraryIndexer(
    native: native,
    assistant: assistant,
    preparer: DocPreparer(native: native, assistant: assistant),
  );
  return (native, indexer);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a file native could not read does not end the run', () async {
    final (native, indexer) = await _start([
      PlatformException(code: 'unreadable', message: 'Too large'),
      {'name': 'b.txt', 'document': null},
      null,
    ]);
    await indexer.kick();
    expect(native.calls, 3);
    expect(indexer.running, isFalse);
  });

  test('a store that keeps failing ends the run instead of looping', () async {
    final (native, indexer) = await _start([
      PlatformException(code: 'db', message: 'disk'),
      PlatformException(code: 'db', message: 'disk'),
    ]);
    await expectLater(indexer.kick(), throwsA(isA<PlatformException>()));
    expect(native.calls, 2);
  });
}
