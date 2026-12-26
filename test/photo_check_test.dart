import 'dart:async';
import 'dart:convert';

import 'package:aithra/src/assistant.dart';
import 'package:aithra/src/calibration/calibration.dart';
import 'package:aithra/src/calibration/context_cost.dart';
import 'package:aithra/src/calibration/correctness.dart';
import 'package:aithra/src/calibration/photo_check.dart';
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

/// An engine that reads the picture as [onCpu] and [onGpu] say.
class _Engine extends NativeBridge with FakeReplies {
  _Engine._(this._sink)
    : super(channel: const MethodChannel('fake'), events: _sink.stream);
  factory _Engine() => _Engine._(StreamController.broadcast());

  final StreamController<Object?> _sink;
  final List<String> loads = [];
  final List<int> cancelled = [];
  String system = 'build 1';

  (String, Duration)? onCpu = (copyCodes.join('\n'), _slow);

  /// Whether the model loads with the GPU reading photos.
  bool gpuLoads = true;

  /// Null when the GPU cannot run the part that reads photos.
  (String, Duration)? onGpu = (copyCodes.join('\n'), Duration.zero);

  /// Holds the first picture until the test lets it go.
  Completer<void>? held;

  static const _slow = Duration(milliseconds: 60);

  @override
  Future<Map<String, Object?>> deviceInfo() async => {
    ...await super.deviceInfo(),
    'systemBuild': system,
    'runtimeVersions': {'litertlm': '0.20.1', 'llamacpp': 'b11935'},
  };

  @override
  Future<DateTime?> lastLowMemoryKill() async => null;

  /// How the run of the app before this one came to its end.
  bool closed = true;

  @override
  Future<bool> closedCleanly(DateTime since) async => closed;

  @override
  Future<List<Map<String, Object?>>> listModelFiles() async => [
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
    loads.add(backend);
    if (backend == 'cpu_gpu_photos' && !gpuLoads) {
      throw PlatformException(code: 'engine');
    }
    return {
      'contextSize': contextSize,
      'loadMs': 1.0,
      'peakRssMb': 1.0,
      'peakOwnedMb': 1.0,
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
  }) async {
    expect(turns.single.images, hasLength(1));
    if (held case final h?) await h.future;
    final (answer, wait) = switch (loads.last) {
      'cpu' => onCpu ?? (throw PlatformException(code: 'engine')),
      _ => onGpu ?? (throw PlatformException(code: 'engine')),
    };
    await Future<void>.delayed(wait);
    _sink.add({'type': 'token', 'requestId': requestId, 'text': answer});
    await pumpEventQueue();
    return {
      'toolCalls': const <Object?>[],
      'unreadableCalls': const <Object?>[],
      'cancelled': cancelled.contains(requestId),
      'stopped': false,
    };
  }

  @override
  Future<void> cancel(int requestId) async => cancelled.add(requestId);
}

BackendResult _tried(String id, {String? error}) => BackendResult(
  backendId: id,
  answers: const ['42', 'Paris', '72'],
  lengthAnswer: '1874',
  error: error,
  speed: const RunMetrics(
    promptTokens: 500,
    prefillMs: 2000,
    decodeTokens: 128,
    decodeMs: 8000,
  ),
);

/// An assistant whose model writes on [chosen], with its context measured on
/// both ways of loading it, so that only photos are left to check.
Future<(Assistant, _Engine, SettingsStore)> _start({
  String chosen = 'cpu',
  String? gpuError,
}) async {
  final native = _Engine();
  final settings = SettingsStore(_MemVault())
    ..selectedModelId = _e2b.id
    ..calibrations[_e2b.id] = Calibration(
      modelId: _e2b.id,
      fileSize: _e2b.sizeBytes,
      chosenBackend: chosen,
      finishedAt: DateTime(2026),
      results: [
        _tried('gpu_fp32', error: gpuError),
        _tried('cpu'),
      ],
    );
  final models = ModelManager(native, runsLlama: true);
  await models.refresh();
  return (
    Assistant(
      engine: EngineService(native),
      models: models,
      settings: settings,
    ),
    native,
    settings,
  );
}

ContextCost _cost(String backend) => ContextCost(
  modelId: _e2b.id,
  fileSize: _e2b.sizeBytes,
  backendId: backend,
  runtimeVersion: '0.20.1',
  measuredAt: DateTime(2026, 12, 9),
  lowTokens: 4096,
  lowPeakBytes: 1000,
  highTokens: 8192,
  highPeakBytes: 1500,
  budgetBytes: 1500,
  checkedLimit: 32768,
);

/// Warms up until the check has a verdict; the backend of the last load.
Future<String> _checked(
  Assistant assistant,
  _Engine native,
  SettingsStore settings,
  String expected,
) async {
  settings.contextCosts[_e2b.id] = _cost(expected);
  final warm = Completer<void>();
  assistant.warm.addListener(warm.complete);
  assistant.warmUp();
  await warm.future;
  return native.loads.last;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'the GPU reads photos where it copies every digit and is sooner',
    () async {
      final (assistant, native, settings) = await _start();
      expect(
        await _checked(assistant, native, settings, 'cpu_gpu_photos'),
        'cpu_gpu_photos',
      );
      expect(settings.photoVerdicts[_e2b.id]!.onGpu, isTrue);
      expect(assistant.backendFor(_e2b), BackendOption.cpu);
    },
  );

  test('one wrong digit leaves photos on the CPU', () async {
    final (assistant, native, settings) = await _start();
    native.onGpu = (
      [...copyCodes.take(4), '25826789'].join('\n'),
      Duration.zero,
    );
    expect(await _checked(assistant, native, settings, 'cpu'), 'cpu');
    expect(settings.photoVerdicts[_e2b.id]!.onGpu, isFalse);
  });

  test('a GPU that is slower leaves photos on the CPU', () async {
    final (assistant, native, settings) = await _start();
    native.onGpu = (copyCodes.join('\n'), const Duration(milliseconds: 400));
    expect(await _checked(assistant, native, settings, 'cpu'), 'cpu');
  });

  test('a GPU that cannot read photos leaves them on the CPU', () async {
    final (assistant, native, settings) = await _start();
    native.onGpu = null;
    expect(await _checked(assistant, native, settings, 'cpu'), 'cpu');
    expect(settings.photoVerdicts[_e2b.id]!.onGpu, isFalse);
  });

  test('a GPU that fails to load leaves a working model on the CPU', () async {
    final (assistant, native, settings) = await _start();
    native.gpuLoads = false;
    expect(await _checked(assistant, native, settings, 'cpu'), 'cpu');
    expect(settings.photoVerdicts[_e2b.id]!.onGpu, isFalse);
    expect((await assistant.prepare())!.$2, BackendOption.cpu);
    expect(assistant.engine.status, EngineStatus.ready);
  });

  test('a picture the CPU cannot read leaves a working model and no '
      'verdict', () async {
    final (assistant, native, settings) = await _start();
    native.onCpu = null;
    expect(await _checked(assistant, native, settings, 'cpu'), 'cpu');
    expect(settings.photoVerdicts, isEmpty);
    expect(native.loads, everyElement('cpu'));
    expect((await assistant.prepare())!.$2, BackendOption.cpu);
    expect(assistant.engine.status, EngineStatus.ready);
  });

  group('a check that never ended', () {
    Future<(Assistant, _Engine, SettingsStore)> restarted({
      required bool closed,
    }) async {
      final (assistant, native, settings) = await _start();
      native.closed = closed;
      settings.photoVerdicts[_e2b.id] = PhotoVerdict(
        modelId: _e2b.id,
        fileSize: _e2b.sizeBytes,
        runtimeVersion: '0.20.1',
        systemBuild: 'build 1',
        begunAt: DateTime(2026, 12, 27),
      );
      return (assistant, native, settings);
    }

    test('is on record before the first picture is read', () async {
      final (assistant, native, settings) = await _start();
      native.held = Completer();
      assistant.warmUp();
      await pumpEventQueue();
      expect(settings.photoVerdicts[_e2b.id]!.onGpu, isNull);
      native.held!.complete();
    });

    test('and took the app down is not run again', () async {
      final (assistant, native, settings) = await restarted(closed: false);
      expect(await _checked(assistant, native, settings, 'cpu'), 'cpu');
      expect(native.loads, ['cpu']);
      expect(settings.photoVerdicts[_e2b.id]!.onGpu, isFalse);
    });

    test('is not run by a reply that comes first either', () async {
      final (assistant, native, _) = await restarted(closed: false);
      expect((await assistant.prepare())!.$2, BackendOption.cpu);
      expect(native.loads, ['cpu']);
    });

    test('because the app was closed runs again', () async {
      final (assistant, native, settings) = await restarted(closed: true);
      expect(
        await _checked(assistant, native, settings, 'cpu_gpu_photos'),
        'cpu_gpu_photos',
      );
    });
  });

  test('a phone whose GPU never ran the model is not asked', () async {
    final (assistant, native, settings) = await _start(gpuError: 'no GPU');
    expect(await _checked(assistant, native, settings, 'cpu'), 'cpu');
    expect(native.loads, ['cpu']);
    expect(settings.photoVerdicts, isEmpty);
  });

  test('a model that writes on the GPU is not asked', () async {
    final (assistant, native, settings) = await _start(chosen: 'gpu_fp32');
    await _checked(assistant, native, settings, 'gpu_fp32');
    expect(native.loads, ['gpu_fp32']);
  });

  test(
    'a verdict is kept, and asked for again after a system update',
    () async {
      final (assistant, native, settings) = await _start();
      await _checked(assistant, native, settings, 'cpu_gpu_photos');
      final stored = SettingsStore(_MemVault());
      await stored.update(
        (s) => s.photoVerdicts.addAll(settings.photoVerdicts),
      );
      final verdict = stored.photoVerdicts[_e2b.id]!;
      expect(verdict.toJson(), settings.photoVerdicts[_e2b.id]!.toJson());
      bool holds(String build) => verdict.holds(
        fileSize: _e2b.sizeBytes,
        runtimeVersion: '0.20.1',
        systemBuild: build,
      );
      expect(holds('build 1'), isTrue);
      expect(holds('build 2'), isFalse);
    },
  );

  test('a reply stops the check, which keeps nothing', () async {
    final (assistant, native, settings) = await _start();
    settings.contextCosts[_e2b.id] = _cost('cpu');
    native.held = Completer();
    assistant.warmUp();
    await pumpEventQueue();
    expect(assistant.calibrating!.givesWay, isTrue);
    final ready = assistant.prepare();
    await pumpEventQueue();
    native.held!.complete();
    expect((await ready)!.$2, BackendOption.cpu);
    expect(settings.photoVerdicts, isEmpty);
    expect(native.loads, everyElement('cpu'));
  });
}
