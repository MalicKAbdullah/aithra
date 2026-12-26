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

/// A speed run in which the prompt took [ratio] tokens a byte.
RunMetrics _speed({double decodeMs = 8000, double ratio = 0.2}) => RunMetrics(
  prefillMs: 2000,
  promptTokens: (utf8.encode(speedPrompt).length * ratio).round(),
  decodeTokens: 128,
  decodeMs: decodeMs,
);

/// An engine whose context probes end only when the test says so, with the
/// answer it gives, and that records every load's context.
class _Engine extends NativeBridge with FakeReplies {
  _Engine() : this._(StreamController<Object?>.broadcast(sync: true));

  _Engine._(this._events)
    : super(channel: const MethodChannel('fake'), events: _events.stream);

  final StreamController<Object?> _events;

  final List<int> loads = [];

  /// The prompt of every reply asked for, probes included.
  final List<String> prompts = [];
  final List<String> backends = [];

  /// A backend that loads with no more context than [brokenAbove].
  String? broken;
  int brokenAbove = 0;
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
  DateTime? diedAt;

  /// Whether Android reports no heat and no Battery Saver.
  bool cool = true;

  /// What writing 128 tokens takes on each backend in the runs here.
  Map<String, double> decodeMs = {};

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
  Future<DateTime?> lastDeath() async => diedAt;

  @override
  Future<bool> unthrottled() async => cool;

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
    if (backend == broken && contextSize > brokenAbove) {
      throw PlatformException(code: 'load', message: 'x');
    }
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
    prompts.add(turns.last.text);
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
      'promptTokens': 500,
      'prefillMs': 2000.0,
      'decodeTokens': 128,
      'decodeMs': decodeMs[backends.last] ?? 8000.0,
    });
  }

  /// Lets the backend being measured write its timed reply, then give
  /// [answer] to the check.
  Future<void> finishAtSize([String answer = '1874']) async {
    expect(prompts.last, speedPrompt);
    finishProbe();
    await _settle();
    finishProbe(answer);
    await _settle();
  }

  /// Lets both loads that find what context costs finish.
  Future<void> finishCost() async {
    for (var i = 0; i < 2; i++) {
      finishProbe();
      await _settle();
    }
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
      results: [
        BackendResult(
          backendId: 'cpu',
          answers: const ['42', 'Paris', '72'],
          lengthAnswer: '1874',
          speed: _speed(),
        ),
      ],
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

const _cpu = ('gemma4-e2b', 'cpu');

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
    await native.finishCost();
    expect(settings.contextCosts, isEmpty);
    await native.finishAtSize();
    final cost = settings.contextCosts[_cpu]!;
    expect(cost.runtimeVersion, '0.19.1');
    final chosen = cost.contextTokens(limit: 32768);
    // The size checked stays loaded for the first reply.
    expect(native.loads, [4096, greaterThan(4096), chosen]);
    final run = settings.calibrations[_e2b.id]!.results.single.sized!;
    expect(run.contextTokens, chosen);
    expect(run.speed.decodeMs, 8000);
    expect(native.probes, isEmpty);
  });

  test('a backend that answers wrongly at the chosen size is not used: '
      'another is picked and measured', () async {
    final (assistant, native, settings) = await _start();
    BackendResult tried(String id) => BackendResult(
      backendId: id,
      answers: const ['42', 'Paris', '72'],
      lengthAnswer: id == 'cpu' ? '1874' : null,
      copied: id == 'cpu' ? null : copyCodes.join('\n'),
      speed: _speed(decodeMs: id == 'cpu' ? 8000 : 6000),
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
    await native.finishCost();
    await native.finishAtSize('You reveling 2-19-09');
    expect(settings.contextCosts, isEmpty);
    final calibration = settings.calibrations[_e2b.id]!;
    expect(calibration.chosenBackend, 'cpu');
    expect(assistant.backendFor(_e2b)!.id, calibration.chosenBackend);
    expect(native.probes, hasLength(1));
  });

  group('a phone whose GPU was picked before it had to copy codes', () {
    Future<(Assistant, _Engine, SettingsStore)> started({
      String chosen = 'gpu',
    }) async {
      final (assistant, native, settings) = await _start();
      Map<String, Object?> tried(String id, double ms) => BackendResult(
        backendId: id,
        answers: const ['42', 'Paris', '72'],
        lengthAnswer: '1874',
        speed: _speed(decodeMs: ms),
      ).toJson()..remove('copied');
      settings.calibrations[_e2b.id] = Calibration.fromJson({
        'modelId': _e2b.id,
        'fileSize': _e2b.sizeBytes,
        'chosen': chosen,
        'finishedAt': 0,
        'results': [
          tried('gpu', chosen == 'gpu' ? 6000 : 9000),
          tried('gpu_fp32', 10000),
          tried('cpu', 8000),
        ],
      });
      for (final id in ['gpu', 'gpu_fp32', 'cpu']) {
        settings.contextCosts[(_e2b.id, id)] = ContextCost.fromJson({
          ..._cost(runtime: '0.19.1').toJson(),
          'backend': id,
        });
      }
      return (assistant, native, settings);
    }

    final codes = copyCodes.join('\n');

    test('replies at once on an exact backend', () async {
      final (assistant, native, _) = await started();
      final prepared = await assistant.prepare();
      expect(prepared!.$2.id, 'cpu');
      expect(native.probes, isEmpty);
    });

    test('goes back to the GPU once it copied the codes and still replies '
        'soonest at the size each backend loads with', () async {
      final (assistant, native, settings) = await started();
      final size = settings.contextCosts[_cpu]!.contextTokens(limit: 32768);
      native.decodeMs = {'gpu': 6000, 'gpu_fp32': 9000, 'cpu': 8000};
      assistant.warmUp();
      await _settle();
      expect(assistant.calibrating!.givesWay, isTrue);
      await native.finishAtSize(codes);
      expect(assistant.backendFor(_e2b)!.id, 'cpu');
      await native.finishAtSize();
      await native.finishAtSize();
      expect(native.backends, ['gpu', 'cpu', 'gpu_fp32', 'gpu']);
      expect(native.loads, everyElement(size));
      expect(assistant.backendFor(_e2b)!.id, 'gpu');
      expect(assistant.calibrating, isNull);
      assistant.warmUp();
      await _settle();
      expect(native.backends, hasLength(4));
    });

    test('is asked at the length of a chat, however dense the chats before '
        'it were', () async {
      final (assistant, native, settings) = await started();
      await settings.putTokensPerByte(_e2b.id, 0.8);
      assistant.warmUp();
      await _settle();
      native.finishProbe();
      await _settle();
      final size = native.loads.single;
      expect(
        utf8.encode(native.prompts.last).length * 0.2,
        closeTo(size - replyHeadroom(size), 500),
      );
    });

    test('stays off a GPU that copies them wrongly', () async {
      final (assistant, native, _) = await started();
      native.decodeMs = {'gpu': 100, 'gpu_fp32': 9000, 'cpu': 8000};
      assistant.warmUp();
      await _settle();
      await native.finishAtSize('175175');
      await native.finishAtSize();
      await native.finishAtSize();
      expect(assistant.backendFor(_e2b)!.id, 'cpu');
    });

    test('asks again after a reply stopped the check', () async {
      final (assistant, native, _) = await started();
      assistant.warmUp();
      await _settle();
      expect((await assistant.prepare())!.$2.id, 'cpu');
      expect(native.probes, isEmpty);
      assistant.warmUp();
      await _settle();
      expect(native.backends, ['gpu', 'cpu', 'gpu']);
    });
  });

  group('the ranking at the size each backend loads with', () {
    /// A phone that replies on the CPU, with a full-precision GPU beside it.
    Future<(Assistant, _Engine, SettingsStore)> started() async {
      final (assistant, native, settings) = await _start();
      BackendResult tried(String id, double ms) => BackendResult(
        backendId: id,
        answers: const ['42', 'Paris', '72'],
        lengthAnswer: '1874',
        speed: _speed(decodeMs: ms),
      );
      settings.calibrations[_e2b.id] = Calibration(
        modelId: _e2b.id,
        fileSize: _e2b.sizeBytes,
        chosenBackend: 'cpu',
        finishedAt: DateTime(2026),
        results: [tried('gpu_fp32', 9000), tried('cpu', 8000)],
      );
      settings.contextCosts[_cpu] = _cost(runtime: '0.19.1');
      return (assistant, native, settings);
    }

    test('changes the backend only when every one was measured', () async {
      final (assistant, native, _) = await started();
      native.decodeMs = {'cpu': 14000, 'gpu_fp32': 9500};
      assistant.warmUp();
      await _settle();
      await native.finishAtSize();
      expect(assistant.backendFor(_e2b)!.id, 'cpu');
      await native.finishCost();
      expect(assistant.backendFor(_e2b)!.id, 'cpu');
      await native.finishAtSize();
      expect(assistant.backendFor(_e2b)!.id, 'gpu_fp32');
    });

    test('waits for a phone that is warm or saves battery', () async {
      final (assistant, native, _) = await started();
      native.cool = false;
      assistant.warmUp();
      await _settle();
      expect(native.probes, isEmpty);
      expect((await assistant.prepare())!.$2.id, 'cpu');
    });

    test('does not time a phone that its own measurement warmed, and goes '
        'on where it stopped', () async {
      final (assistant, native, _) = await started();
      assistant.warmUp();
      await _settle();
      await native.finishAtSize();
      native.finishProbe();
      await _settle();
      native.cool = false;
      native.finishProbe();
      await _settle();
      expect(native.probes, isEmpty);
      native.cool = true;
      assistant.warmUp();
      await _settle();
      expect(native.backends.last, 'gpu_fp32');
      expect(native.prompts.last, speedPrompt);
    });

    test('tries a backend that failed with more context at the size it was '
        'tuned with, and drops it when it fails there too', () async {
      final (assistant, native, settings) = await started();
      native
        ..broken = 'gpu_fp32'
        ..brokenAbove = 4096;
      assistant.warmUp();
      await _settle();
      await native.finishAtSize();
      native.finishProbe();
      await _settle();
      await native.finishAtSize();
      BackendResult gpu() => settings.calibrations[_e2b.id]!.results.first;
      expect(gpu().sized!.contextTokens, 4096);
      expect(gpu().error, isNull);

      final (second, other, stored) = await started();
      other.broken = 'gpu_fp32';
      second.warmUp();
      await _settle();
      await other.finishAtSize();
      final calibration = stored.calibrations[_e2b.id]!;
      expect(calibration.results.first.error, 'x');
      expect(calibration.chosenBackend, 'cpu');
      expect(other.probes, isEmpty);
    });

    Future<(Assistant, _Engine, SettingsStore)> cutShort(
      DateTime? diedAt,
    ) async {
      final (assistant, native, settings) = await started();
      settings.measuring = (
        modelId: _e2b.id,
        backendId: 'gpu_fp32',
        startedAt: DateTime(2026, 12, 26, 10),
      );
      native
        ..diedAt = diedAt
        ..killedAt = diedAt;
      return (assistant, native, settings);
    }

    test('holds a backend that ended the app to the size it was tuned with, '
        'and nothing else', () async {
      final (assistant, native, settings) = await cutShort(
        DateTime(2026, 12, 26, 10, 1),
      );
      final size = settings.contextCosts[_cpu]!.contextTokens(limit: 32768);
      expect((await assistant.prepare())!.$1.contextTokens, size);
      expect(settings.measuring, isNull);
      assistant.warmUp();
      await _settle();
      await native.finishAtSize();
      expect(native.backends.last, 'gpu_fp32');
      expect(native.loads.last, 4096);
      expect(native.prompts.last, speedPrompt);
    });

    test(
      'blames no backend when the user or an update closed the app',
      () async {
        for (final died in [null, DateTime(2026, 12, 25)]) {
          final (assistant, _, settings) = await cutShort(died);
          await assistant.prepare();
          expect(settings.measuring, isNull);
          expect(settings.contextCosts.keys, [_cpu]);
          expect(
            settings.calibrations[_e2b.id]!.results.map((r) => r.error),
            everyElement(isNull),
          );
        }
      },
    );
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
    settings.contextCosts[_cpu] = _cost(runtime: '0.18.0');
    await assistant.prepare();
    expect(native.loads, [4096]);
    expect(native.probes, isEmpty);
    assistant.warmUp();
    await _settle();
    expect(native.probes, hasLength(1));
  });

  test('an app update with the same runtime keeps the measurement', () async {
    final (assistant, native, settings) = await _start();
    final cost = settings.contextCosts[_cpu] = _cost(runtime: '0.19.1');
    final size = cost.contextTokens(limit: 32768);
    settings.calibrations[_e2b.id] = settings.calibrations[_e2b.id]!.measured(
      'cpu',
      '1874',
      SizedRun(contextTokens: size, speed: _speed()),
    );
    await assistant.prepare();
    expect(native.loads, [size]);
    assistant.warmUp();
    await _settle();
    expect(native.probes, isEmpty);
  });

  test(
    'a low-memory kill after the measurement measures again in warm-up',
    () async {
      final (assistant, native, settings) = await _start();
      settings.contextCosts[_cpu] = _cost(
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
