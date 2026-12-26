import 'dart:async';
import 'dart:convert';

import 'package:aithra/src/assistant.dart';
import 'package:aithra/src/calibration/calibration.dart';
import 'package:aithra/src/calibration/context_cost.dart';
import 'package:aithra/src/data/settings_store.dart';
import 'package:aithra/src/data/vault.dart';
import 'package:aithra/src/engine/engine_service.dart';
import 'package:aithra/src/models/catalog.dart';
import 'package:aithra/src/models/model_manager.dart';
import 'package:aithra/src/platform/native.dart';
import 'package:flutter/services.dart';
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

ModelSpec get _e2b => catalog.firstWhere((m) => m.id == 'gemma4-e2b');

/// An engine whose context probes end only when the test says so, with the
/// answer it gives, and that records every load's context.
class _Engine extends NativeBridge with FakeReplies {
  _Engine() : this._(StreamController<Object?>.broadcast(sync: true));

  _Engine._(this._events)
    : super(channel: const MethodChannel('fake'), events: _events.stream);

  final StreamController<Object?> _events;

  final List<int> loads = [];
  final List<String> embedderHolds = [];

  /// Whether the embedding model is on the phone.
  bool embedder = false;

  @override
  Future<void> holdEmbedder(String modelPath) async =>
      embedderHolds.add('hold $modelPath');

  @override
  Future<void> unholdEmbedder() async => embedderHolds.add('unhold');
  final List<(int, Completer<Map<String, Object?>>)> probes = [];
  DateTime? killedAt;

  @override
  Future<Map<String, Object?>> deviceInfo() async => {
    ...await super.deviceInfo(),
    'runtimeVersions': {'litertlm': '0.19.1', 'llamacpp': 'b11935'},
  };

  @override
  Future<Map<String, Object?>> memoryBudget() async => {
    'budgetBytes': 3000 * 1024 * 1024,
    'ownedBytes': 100 * 1024 * 1024,
  };

  @override
  Future<DateTime?> lastLowMemoryKill() async => killedAt;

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
  }) async {
    loads.add(contextSize);
    return {
      'contextSize': contextSize,
      'loadMs': 1.0,
      'peakRssMb': 1.0,
      'peakOwnedMb': 1000.0 + contextSize / 100,
      'cacheWrittenMb': 0.0,
    };
  }

  @override
  Future<void> unload() async {}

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
    bool background = false,
    bool thinking = false,
    bool holdOpening = false,
    String? tools,
  }) {
    final done = Completer<Map<String, Object?>>();
    probes.add((requestId, done));
    return done.future;
  }

  /// Ends the oldest running probe with [answer].
  void finishProbe([String answer = '1874']) {
    final (id, done) = probes.removeAt(0);
    _events.add({'type': 'token', 'requestId': id, 'text': answer});
    done.complete({
      'toolCalls': const <Object?>[],
      'unreadableCalls': const <Object?>[],
      'cancelled': false,
      'stopped': false,
      'peakOwnedMb': 1100.0,
    });
  }

  @override
  Future<void> cancel(int requestId) async {
    final i = probes.indexWhere((p) => p.$1 == requestId);
    if (i < 0) return;
    probes.removeAt(i).$2.complete({
      'toolCalls': const <Object?>[],
      'unreadableCalls': const <Object?>[],
      'cancelled': true,
      'stopped': false,
    });
  }
}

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
      results: const [],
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

ContextCost _cost({required String runtime, DateTime? at}) => ContextCost(
  modelId: _e2b.id,
  fileSize: _e2b.sizeBytes,
  backendId: 'cpu',
  runtimeVersion: runtime,
  measuredAt: at ?? DateTime(2026, 12, 9),
  lowTokens: 4096,
  lowPeakBytes: 1000 * 1024 * 1024,
  highTokens: 16384,
  highPeakBytes: 1500 * 1024 * 1024,
  budgetBytes: 3000 * 1024 * 1024,
  checkedLimit: 32768,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'a reply before any measurement loads the engine size at once',
    () async {
      final (assistant, native, settings) = await _start();
      final prepared = await assistant.prepare();
      expect(prepared!.$1.contextTokens, 4096);
      expect(native.loads, [4096]);
      expect(native.probes, isEmpty);
      expect(settings.contextCosts, isEmpty);
    },
  );

  test('warm-up measures, checks the answer at the chosen size and keeps '
      'it loaded', () async {
    final (assistant, native, settings) = await _start();
    assistant.warmUp();
    await _settle();
    native.finishProbe();
    await _settle();
    native.finishProbe();
    await _settle();
    native.finishProbe();
    await _settle();
    final cost = settings.contextCosts[_e2b.id]!;
    expect(cost.runtimeVersion, '0.19.1');
    final chosen = cost.contextTokens(limit: 32768);
    // The size checked stays loaded for the first reply.
    expect(native.loads.last, chosen);
    expect(native.probes, isEmpty);
  });

  test('a backend that answers wrongly at the chosen size is not used: '
      'another is picked and measured', () async {
    final (assistant, native, settings) = await _start();
    BackendResult tried(String id) => BackendResult(
      backendId: id,
      answers: const ['42', 'Paris', '72'],
      lengthAnswer: '1874',
    );
    settings.calibrations[_e2b.id] = Calibration(
      modelId: _e2b.id,
      fileSize: _e2b.sizeBytes,
      chosenBackend: 'gpu',
      finishedAt: DateTime(2026),
      results: [tried('gpu'), tried('cpu')],
    );
    assistant.warmUp();
    await _settle();
    native.finishProbe();
    await _settle();
    native.finishProbe();
    await _settle();
    native.finishProbe('You reveling 2-19-09');
    await _settle();
    expect(settings.contextCosts, isEmpty);
    final calibration = settings.calibrations[_e2b.id]!;
    expect(calibration.chosenBackend, 'cpu');
    expect(assistant.backendFor(_e2b)!.id, calibration.chosenBackend);
    expect(native.probes, hasLength(1));
  });

  test('a reply cancels a measurement in progress and keeps nothing', () async {
    final (assistant, native, settings) = await _start();
    assistant.warmUp();
    await _settle();
    expect(native.probes, hasLength(1));
    final prepared = await assistant.prepare();
    expect(prepared!.$1.contextTokens, 4096);
    expect(native.probes, isEmpty);
    expect(settings.contextCosts, isEmpty);
  });

  test('a measurement from another runtime version is taken again in '
      'warm-up, not in the reply', () async {
    final (assistant, native, settings) = await _start();
    settings.contextCosts[_e2b.id] = _cost(runtime: '0.18.0');
    await assistant.prepare();
    expect(native.loads, [4096]);
    expect(native.probes, isEmpty);
    assistant.warmUp();
    await _settle();
    expect(native.probes, hasLength(1));
  });

  test('an app update with the same runtime keeps the measurement', () async {
    final (assistant, native, settings) = await _start();
    final cost = settings.contextCosts[_e2b.id] = _cost(runtime: '0.19.1');
    await assistant.prepare();
    expect(native.loads, [cost.contextTokens(limit: 32768)]);
    assistant.warmUp();
    await _settle();
    expect(native.probes, isEmpty);
  });

  test(
    'a low-memory kill after the measurement measures again in warm-up',
    () async {
      final (assistant, native, settings) = await _start();
      settings.contextCosts[_e2b.id] = _cost(
        runtime: '0.19.1',
        at: DateTime(2026, 12, 1),
      );
      native.killedAt = DateTime(2026, 12, 2);
      await assistant.prepare();
      expect(native.loads, [4096]);
      expect(native.probes, isEmpty);
      assistant.warmUp();
      await _settle();
      expect(native.probes, hasLength(1));
    },
  );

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

  test('a stored cost without its runtime version is not loaded', () async {
    final vault = _MemVault();
    await vault.write('settings', {
      'contextCosts': [
        {..._cost(runtime: 'x').toJson()}..remove('runtime'),
      ],
    });
    final settings = SettingsStore(vault);
    await settings.load();
    expect(settings.contextCosts, isEmpty);
  });
}
