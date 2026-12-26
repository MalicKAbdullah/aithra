import 'dart:async';
import 'dart:convert';

import 'package:aithra/src/assistant.dart';
import 'package:aithra/src/calibration/calibration.dart';
import 'package:aithra/src/calibration/context_cost.dart';
import 'package:aithra/src/calibration/correctness.dart';
import 'package:aithra/src/chat/context_builder.dart';
import 'package:aithra/src/data/settings_store.dart';
import 'package:aithra/src/data/vault.dart';
import 'package:aithra/src/engine/engine_service.dart';
import 'package:aithra/src/engine/run_metrics.dart';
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

/// An engine whose measurements end only when the test says so, and that
/// records every load.
class _Engine extends NativeBridge with FakeReplies {
  _Engine()
    : super(channel: const MethodChannel('fake'), events: const Stream.empty());

  final List<int> loads = [];
  final List<String> backends = [];

  /// The pieces of every measurement asked for.
  final List<List<String>> asked = [];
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
    backends.add(backend);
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
  Future<Map<String, Object?>> measure({
    required int requestId,
    required List<String> pieces,
    required int maxTokens,
    required bool ignoreEos,
  }) {
    asked.add(pieces);
    final done = Completer<Map<String, Object?>>();
    probes.add((requestId, done));
    return done.future;
  }

  /// Ends the oldest running probe.
  void finishProbe() => probes.removeAt(0).$2.complete({
    'toolCalls': const <Object?>[],
    'unreadableCalls': const <Object?>[],
    'cancelled': false,
    'stopped': false,
    'peakOwnedMb': 1100.0,
  });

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

  test('warm-up measures and loads the size it finds', () async {
    final (assistant, native, settings) = await _start();
    assistant.warmUp();
    await _settle();
    expect(assistant.calibrating!.givesWay, isTrue);
    native.finishProbe();
    await _settle();
    native.finishProbe();
    await _settle();
    final cost = settings.contextCosts[_e2b.id]!;
    expect(cost.runtimeVersion, '0.19.1');
    final chosen = cost.contextTokens(limit: 32768);
    expect(native.loads, [4096, cost.highTokens, chosen]);
    expect(chosen, greaterThan(4096));
    expect(native.probes, isEmpty);
  });

  test('a measurement reads a full prompt in pieces a reply can wait for, '
      'however dense the chats before it were', () async {
    final (assistant, native, settings) = await _start();
    await settings.putTokensPerByte(_e2b.id, 0.8);
    assistant.warmUp();
    await _settle();
    final pieces = [
      for (final piece in native.asked.single)
        utf8.encode(piece).length * _ratio,
    ];
    expect(
      pieces.reduce((a, b) => a + b),
      closeTo(4096 - replyHeadroom(4096), 500),
    );
    expect(pieces, everyElement(lessThan(1024 + 500)));
    expect(pieces.take(pieces.length - 1), everyElement(greaterThan(1024)));
  });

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
          _tried('gpu_fp32', decodeMs: 10000).toJson(),
          _tried('cpu', decodeMs: 8000).toJson(),
        ],
      });
      settings.contextCosts[_e2b.id] = ContextCost.fromJson({
        ..._cost(runtime: '0.19.1').toJson(),
        'backend': 'gpu',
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

    test('loads the GPU only with the context it copied them at', () async {
      final (assistant, native) = await started(copied: copyCodes.join('\n'));
      final (spec, backend) = (await assistant.prepare())!;
      expect(backend.id, 'gpu');
      expect(spec.contextTokens, 4096);
      assistant.warmUp();
      await _settle();
      expect(native.asked, isEmpty);
      expect(native.loads, [4096]);
    });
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
