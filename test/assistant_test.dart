import 'dart:async';
import 'dart:convert';

import 'package:aithra/src/assistant.dart';
import 'package:aithra/src/calibration/calibration.dart';
import 'package:aithra/src/calibration/correctness.dart';
import 'package:aithra/src/data/settings_store.dart';
import 'package:aithra/src/data/vault.dart';
import 'package:aithra/src/engine/engine_service.dart';
import 'package:aithra/src/engine/run_metrics.dart';
import 'package:aithra/src/models/catalog.dart';
import 'package:aithra/src/models/model_manager.dart';
import 'package:aithra/src/platform/native.dart';
import 'package:aithra/src/ui/widgets/composer.dart';
import 'package:aithra/src/ui/widgets/composer_attach.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_replies.dart';

class _MemVault extends Vault {
  _MemVault() : super('/dev/null', Uint8List(32));
  final Map<String, Object?> docs = {};

  @override
  Future<Object?> read(String name) async => docs[name];

  @override
  Future<void> write(String name, Object? value) async =>
      docs[name] = jsonDecode(jsonEncode(value));
}

final _e2b = catalog.firstWhere((m) => m.id == 'gemma4-e2b-fast');

/// An engine that records every load.
class _Engine extends NativeBridge with FakeReplies {
  _Engine._(this._events)
    : super(channel: const MethodChannel('fake'), events: _events.stream);
  _Engine() : this._(StreamController.broadcast());

  final StreamController<Map<String, Object?>> _events;
  void send(Map<String, Object?> event) => _events.add(event);

  final List<int> loads = [];
  final List<String> backends = [];

  final List<String> embedderHolds = [];

  /// Whether the embedding model is on the phone.
  bool embedder = false;

  @override
  Future<void> holdEmbedder(String modelPath) async =>
      embedderHolds.add('hold $modelPath');

  @override
  Future<void> unholdEmbedder() async => embedderHolds.add('unhold');

  @override
  Future<Map<String, Object?>> deviceInfo() async => {
    ...await super.deviceInfo(),
    'runtimeVersions': {'litertlm': '0.19.1', 'llamacpp': 'b11935'},
  };

  @override
  Future<List<Map<String, Object?>>> listModelFiles() async => [
    if (embedder)
      {
        'path': '/models/${embeddingModel.fileName}',
        'name': embeddingModel.fileName,
        'size': embeddingModel.sizeBytes,
      },
    {
      'path': '/models/${_e2b.fileName}',
      'name': _e2b.fileName,
      'size': _e2b.sizeBytes,
      // A bundle whose context is chosen at load, up to 32k.
      'info': {
        'maxContextTokens': 4096,
        'dynamicContext': true,
        'kvTokens': 32768,
        'kvBytesPerToken': 6144,
        'thinks': false,
        'drafts': true,
      },
    },
  ];

  @override
  Future<List<Map<String, Object?>>> queryDownloads() async => [];

  @override
  Future<Map<String, Object?>> storageInfo() async => {'freeBytes': 1 << 40};

  @override
  Future<Map<String, Object?>> load({
    required String runtime,
    required String path,
    required String backend,
    required int? threads,
    required bool vision,
    required int? maxTokens,
    required int contextSize,
    required bool drafts,
  }) async {
    loads.add(contextSize);
    log.add(vision ? 'load with photos' : 'load');
    backends.add(backend);
    return {
      'contextSize': contextSize,
      'loadMs': 1.0,
      'peakRssMb': 1.0,
      'peakOwnedMb': 1000.0 + contextSize / 100,
      'cacheWrittenMb': 0.0,
    };
  }

  final photo = Completer<Uint8List?>();

  @override
  Future<Uint8List?> pickImage() => photo.future;

  /// Loads and requests, in order.
  final log = <String>[];

  @override
  Future<Map<String, Object?>> generate({
    required int requestId,
    required List<EngineTurn> turns,
    required int? maxTokens,
    required double temperature,
    required int topK,
    required double topP,
    required bool ignoreEos,
    bool keepContext = false,
    bool reuse = true,
    bool background = false,
    bool thinking = false,
    bool holdOpening = false,
    String? tools,
    String? schema,
  }) async {
    log.add('reply');
    return {
      'toolCalls': const <Object?>[],
      'unreadableCalls': const <Object?>[],
      'cancelled': false,
    };
  }

  @override
  Future<void> unload() async => log.add('unload');
}

/// A backend that passed what 0.10.0 asked, writing 128 tokens in [decodeMs].
BackendResult _tried(String id, {required double decodeMs, String? copied}) =>
    BackendResult(
      backendId: id,
      answers: const ['42', 'Paris', '72'],
      lengthAnswer: '1874',
      copied: copied,
      speed: RunMetrics(
        promptTokens: (utf8.encode(speedPrompt).length * _ratio).round(),
        prefillMs: 2000,
        decodeTokens: 128,
        decodeMs: decodeMs,
      ),
    );

/// Tokens a byte of the speed run's text.
const _ratio = 0.2;

Future<void> _settle() async {
  for (var i = 0; i < 20; i++) {
    await pumpEventQueue();
  }
}

Future<(Assistant, _Engine, SettingsStore)> _start({
  bool embedder = false,
}) async {
  final native = _Engine()..embedder = embedder;
  final settings = SettingsStore(_MemVault())
    ..selectedModelId = _e2b.id
    ..calibrations[_e2b.id] = Calibration(
      modelId: _e2b.id,
      fileSize: _e2b.sizeBytes,
      chosenBackend: 'cpu',
      finishedAt: DateTime(2026),
      results: [_tried('cpu', decodeMs: 8000)],
    );
  final models = ModelManager(native, runsLlama: true);
  await models.refresh();
  final assistant = Assistant(
    engine: EngineService(native),
    models: models,
    settings: settings,
  );
  return (assistant, native, settings);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('a phone whose half-precision GPU replies soonest', () {
    Future<(Assistant, _Engine)> started({String? copied}) async {
      final (assistant, native, settings) = await _start();
      settings.calibrations[_e2b.id] = Calibration.fromJson({
        'modelId': _e2b.id,
        'fileSize': _e2b.sizeBytes,
        'chosen': 'gpu',
        'finishedAt': 0,
        'results': [
          _tried('gpu', decodeMs: 6000, copied: copied).toJson(),
          _tried('cpu', decodeMs: 8000).toJson(),
        ],
      });
      return (assistant, native);
    }

    test('replies on an exact backend while the GPU never copied the '
        'codes', () async {
      final (assistant, native) = await started();
      expect((await assistant.prepare())!.$2.id, 'cpu');
      assistant.warmUp();
      await _settle();
      expect(native.backends.toSet(), {'cpu'});
    });

    test('replies on the GPU once it has copied them', () async {
      final (assistant, native) = await started(copied: copyCodes.join('\n'));
      final (spec, backend) = (await assistant.prepare())!;
      expect(backend.id, 'gpu');
      expect(spec.contextTokens, 4096);
      assistant.warmUp();
      await _settle();
      expect(native.loads, [4096]);
    });
  });

  test('a choice made on a backend the model may no longer run on does not '
      'stand', () async {
    final (assistant, _, settings) = await _start();
    settings.calibrations[_e2b.id] = Calibration(
      modelId: _e2b.id,
      fileSize: _e2b.sizeBytes,
      chosenBackend: 'gpu_fp32',
      finishedAt: DateTime(2026),
      results: [_tried('gpu_fp32', decodeMs: 8000)],
    );
    expect(assistant.calibrationFor(_e2b), isNull);
  });

  group('the part of the model that reads photos', () {
    Future<(Assistant, _Engine)> opened() async {
      final (assistant, native, _) = await _start();
      assistant.warmUp();
      await _settle();
      return (assistant, native);
    }

    test('does not hold up the start', () async {
      final (_, native) = await opened();
      expect(native.log, ['load']);
    });

    test('comes when a photo is being chosen, and stays', () async {
      final (assistant, native) = await opened();
      assistant.photoChats.add('picker');
      assistant.warmUp();
      await _settle();
      assistant.photoChats.clear();
      assistant.warmUp();
      await _settle();
      expect(native.log, ['load', 'load with photos']);
    });

    test('is there for any request with a photo, asked for or not', () async {
      final (assistant, native) = await opened();
      Future<void> ask(EngineTurn turn) async {
        final reply = assistant.engine.generate([turn]);
        await reply.text.drain<void>();
        await reply.done;
      }

      await ask(EngineTurn('user', 'Hello'));
      await ask(EngineTurn('user', 'What is this?', [Uint8List(1)]));
      expect(native.log, ['load', 'reply', 'load with photos', 'reply']);
    });
  });

  test('coming back loads the model again, with the part a photo on screen '
      'needs', () async {
    final (assistant, native, _) = await _start(embedder: true);
    assistant.warmUp();
    await _settle();
    assistant.holdEmbedder();
    await _settle();
    for (final photo in [false, true]) {
      if (photo) assistant.photoChats.add(photo);
      native.log.clear();
      native.embedderHolds.clear();
      assistant.didChangeAppLifecycleState(AppLifecycleState.paused);
      native
        ..send({'type': 'visibility', 'visible': false})
        ..send({'type': 'engine', 'kind': 'unloaded'});
      await _settle();
      expect(assistant.idle, isFalse);
      assistant.warmUp();
      await _settle();
      expect(native.log, isEmpty, reason: 'nothing loads out of sight');
      native.send({'type': 'visibility', 'visible': true});
      assistant.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await _settle();
      expect(native.log, [photo ? 'load with photos' : 'load']);
      expect(native.embedderHolds, hasLength(1));
    }
  });

  test('a message being written and the photo picked for it outlast a model '
      'freed behind the picker, which comes back once, with photos', () async {
    final (assistant, native, _) = await _start();
    assistant.warmUp();
    await _settle();
    final composer = ComposerController()..text.text = 'What is this?';
    final picked = addPhoto(composer, native, assistant, camera: false);
    await _settle();
    // Android 12: the picker counts as having left.
    assistant.didChangeAppLifecycleState(AppLifecycleState.paused);
    native
      ..send({'type': 'visibility', 'visible': false})
      ..send({'type': 'engine', 'kind': 'unloaded'});
    await _settle();
    native.log.clear();
    native.send({'type': 'visibility', 'visible': true});
    assistant.didChangeAppLifecycleState(AppLifecycleState.resumed);
    native.photo.complete(Uint8List(1));
    await picked;
    await _settle();
    expect(composer.text.text, 'What is this?');
    expect(composer.images.value, hasLength(1));
    expect(native.log, ['load with photos']);
    composer.dispose();
  });

  test('a picker over the app does not let go of the model', () async {
    final (assistant, native, _) = await _start();
    assistant.warmUp();
    await _settle();
    assistant.didChangeAppLifecycleState(AppLifecycleState.paused);
    await _settle();
    assistant.didChangeAppLifecycleState(AppLifecycleState.resumed);
    await _settle();
    expect(native.log, ['load']);
  });

  group('the embedding model while a message is written', () {
    test('is held once and let go once', () async {
      final (assistant, native, _) = await _start(embedder: true);
      assistant
        ..holdEmbedder()
        ..holdEmbedder()
        ..unholdEmbedder()
        ..unholdEmbedder();
      await _settle();
      expect(native.embedderHolds, [
        'hold /models/${embeddingModel.fileName}',
        'unhold',
      ]);
    });

    test('is not asked for when it is not on the phone', () async {
      final (assistant, native, _) = await _start();
      assistant
        ..holdEmbedder()
        ..unholdEmbedder();
      await _settle();
      expect(native.embedderHolds, isEmpty);
    });
  });
}
