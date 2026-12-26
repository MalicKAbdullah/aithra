import 'package:aithra/src/calibration/calibration.dart';
import 'package:aithra/src/calibration/correctness.dart';
import 'package:aithra/src/calibration/report.dart';
import 'dart:async';
import 'dart:convert';

import 'package:aithra/src/engine/engine_service.dart';
import 'package:aithra/src/engine/run_metrics.dart';
import 'package:aithra/src/models/catalog.dart';
import 'package:aithra/src/platform/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_replies.dart';

BackendResult result(
  String id,
  List<String> answers, {
  double? decodeTps,
  String? error,
  String? lengthAnswer = '1874',
  String? copied,
}) => BackendResult(
  backendId: id,
  loadMs: 3200,
  loadPeakRssMb: 1900,
  answers: answers,
  lengthAnswer: error == null ? lengthAnswer : null,
  copied: copied,
  error: error,
  speed: decodeTps == null
      ? null
      : RunMetrics(
          promptTokens: 500,
          prefillMs: 1000,
          ttftMs: 1100,
          decodeTokens: 128,
          decodeMs: 128 / decodeTps * 1000,
          peakRssMb: 2100,
        ),
);

/// Loads instantly; every generation reports [cancelled].
class CancellingEngine extends NativeBridge with FakeReplies {
  CancellingEngine()
    : super(
        channel: const MethodChannel('fake'),
        events: StreamController<Object?>.broadcast().stream,
      );

  bool cancelled = true;

  @override
  Future<Map<String, Object?>> load({
    required String runtime,
    required String path,
    required String backend,
    required int? threads,
    required bool vision,
    required int? maxTokens,
    required int contextSize,
  }) async => {
    'contextSize': 4096,
    'loadMs': 1.0,
    'peakRssMb': 1.0,
    'peakOwnedMb': 1.0,
    'cacheWrittenMb': 0.0,
  };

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
  }) async => {
    'toolCalls': const <Object?>[],
    'unreadableCalls': const <Object?>[],
    'cancelled': cancelled,
    'stopped': false,
    'promptTokens': 10,
    'prefillMs': 1.0,
    'decodeTokens': 1,
    'decodeMs': 1.0,
  };

  @override
  Future<void> unload() async {}
}

/// Loads instantly and answers every generation, except that the app
/// leaves the screen during the first one, which the runner's cancel ends.
class LeavingEngine extends NativeBridge with FakeReplies {
  LeavingEngine._(this._events)
    : super(channel: const MethodChannel('fake'), events: _events.stream);
  factory LeavingEngine() => LeavingEngine._(StreamController.broadcast());

  final StreamController<Object?> _events;
  final List<String> loads = [];
  Completer<Map<String, Object?>>? _first;

  void setVisible(bool visible) =>
      _events.add({'type': 'visibility', 'visible': visible});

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
    return {
      'contextSize': 4096,
      'loadMs': 1.0,
      'peakRssMb': 1.0,
      'peakOwnedMb': 1.0,
      'cacheWrittenMb': 0.0,
    };
  }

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
    if (_first == null) {
      _first = Completer();
      setVisible(false);
      return _first!.future;
    }
    return {
      'toolCalls': const <Object?>[],
      'unreadableCalls': const <Object?>[],
      'cancelled': false,
      'promptTokens': 10,
      'prefillMs': 1.0,
      'decodeTokens': 1,
      'decodeMs': 1.0,
    };
  }

  @override
  Future<void> cancel(int requestId) async {
    final first = _first!;
    if (!first.isCompleted) {
      first.complete({
        'toolCalls': const <Object?>[],
        'unreadableCalls': const <Object?>[],
        'cancelled': true,
      });
    }
  }

  @override
  Future<void> unload() async {}
}

const right = ['42', 'Paris.', 'The answer is 72'];
const wrong = ['<pad><pad>', 'Paris', '7 2'];

void main() {
  group('probes', () {
    test('accept correct answers in common forms', () {
      expect(probes[0].passes('42'), isTrue);
      expect(probes[0].passes('17 + 25 = 42.'), isTrue);
      expect(probes[1].passes('PARIS'), isTrue);
      expect(probes[2].passes('<think>9*8</think>72'), isTrue);
    });

    test('the length probe needs the year, not digits near it', () {
      expect(lengthProbe.passes('1874'), isTrue);
      expect(lengthProbe.passes('It was built in 1874.'), isTrue);
      expect(lengthProbe.passes('1310'), isFalse);
      expect(lengthProbe.passes('18744'), isFalse);
    });

    test('the codes stand once each, from the start of the prompt to its '
        'end', () {
      final prompt = copyPrompt(tokens: 6000, tokensPerByte: 0.22);
      final at = [for (final c in copyCodes) prompt.indexOf(c)];
      for (final (i, code) in copyCodes.indexed) {
        expect(code.allMatches(prompt), hasLength(1));
        if (i > 0) expect(at[i], greaterThan(at[i - 1]));
      }
      final longest = speedPassage.length + 60;
      expect(at.first, lessThan(longest));
      expect(prompt.length - at.last, lessThan(longest * 2));
      expect(utf8.encode(prompt).length * 0.22, closeTo(6000, 500));
    });

    test('codes are copied only when every digit of each is right', () {
      expect(copiedExactly(copyCodes.join('\n')), isTrue);
      expect(copiedExactly('1: ${copyCodes.join(', ')}.'), isTrue);
      expect(copiedExactly(copyCodes.skip(1).join('\n')), isFalse);
      expect(
        copiedExactly('28034064\n${copyCodes.skip(1).join('\n')}'),
        isFalse,
      );
      expect(copiedExactly('175175\n6\n9\n2'), isFalse);
    });

    test('reject wrong or garbled answers', () {
      expect(probes[0].passes('142'), isFalse);
      expect(probes[0].passes('4 2'), isFalse);
      expect(probes[1].passes('Lyon'), isFalse);
      expect(probes[2].passes('<think>72'), isFalse);
    });
  });

  group('pickBackend', () {
    test('the whole reply counts, not writing alone', () {
      BackendResult ran(String id, double prefillMs, double decodeMs) =>
          BackendResult(
            backendId: id,
            answers: right,
            lengthAnswer: '1874',
            speed: RunMetrics(
              promptTokens: 500,
              prefillMs: prefillMs,
              decodeTokens: 128,
              decodeMs: decodeMs,
            ),
          );
      expect(
        pickBackend([ran('cpu', 5000, 7000), ran('gpu_fp32', 1500, 9000)]),
        'gpu_fp32',
      );
    });

    test('fastest correct backend wins', () {
      expect(
        pickBackend([
          result('gpu', wrong, decodeTps: 14),
          result('gpu_fp32', right, decodeTps: 13),
          result('cpu', right, decodeTps: 6),
        ]),
        'gpu_fp32',
      );
    });

    test('with no fully correct backend, most correct then fastest', () {
      expect(
        pickBackend([
          result('gpu', wrong, decodeTps: 14),
          result('cpu', const ['42', 'Paris', 'no'], decodeTps: 6),
        ]),
        'cpu',
      );
    });

    test('a faster backend that corrupts a prompt of real length loses to '
        'a correct one', () {
      expect(
        pickBackend([
          result('gpu', right, decodeTps: 14, copied: '28034063\n86397'),
          result('gpu_fp32', right, decodeTps: 9),
          result('cpu', right, decodeTps: 6),
        ]),
        'gpu_fp32',
      );
    });

    test('a wrong answer at a larger size picks the backend again', () {
      final c = Calibration(
        modelId: 'gemma4-e2b',
        fileSize: 10,
        results: [
          result('gpu', right, decodeTps: 14, copied: copyCodes.join('\n')),
          result('cpu', right, decodeTps: 6),
        ],
        chosenBackend: 'gpu',
        finishedAt: DateTime(2026, 12, 9),
      );
      final again = c.measured(
        'gpu',
        'You reveling 2-19-09',
        SizedRun(contextTokens: 15104, speed: c.results.first.speed!),
      );
      expect(again.chosenBackend, 'cpu');
      expect(again.results.first.exactness, Exactness.wrong);
    });

    test('failed loads are never chosen', () {
      expect(
        pickBackend([
          result('npu', const [], error: 'dispatch library missing'),
          result('tensor', const [], error: 'unsupported'),
        ]),
        isNull,
      );
    });
  });

  group('a calibration from before the codes', () {
    Map<String, Object?> stored(String chosen, Map<String, double> speeds) => {
      'modelId': 'gemma4-e2b',
      'fileSize': 10,
      'chosen': chosen,
      'finishedAt': 0,
      'results': [
        for (final MapEntry(:key, :value) in speeds.entries)
          result(key, right, decodeTps: value).toJson()..remove('copied'),
      ],
    };

    test('does not keep a chat on reduced precision', () {
      final c = Calibration.fromJson(
        stored('gpu', {'gpu': 20, 'gpu_fp32': 13, 'cpu': 9}),
      );
      expect(c.chosenBackend, 'gpu_fp32');
      expect(c.chosenExactness, Exactness.exact);
      expect(c.contenders.first.backendId, 'gpu');
    });

    test('leaves full precision as it is', () {
      final c = Calibration.fromJson(
        stored('cpu', {'gpu': 15.3, 'gpu_fp32': 13.3, 'cpu': 19}),
      );
      expect(c.chosenBackend, 'cpu');
    });

    test('keeps a model running that has no exact backend', () {
      final c = Calibration.fromJson(stored('npu', {'npu': 20}));
      expect(c.chosenBackend, 'npu');
      expect(c.chosenExactness, Exactness.unproven);
    });
  });

  test('calibration round-trips through JSON', () {
    final c = Calibration(
      modelId: 'gemma4-e2b',
      fileSize: 10,
      results: [
        result('gpu', right, decodeTps: 12, copied: copyCodes.join('\n')),
        result('cpu', const [], error: 'x'),
      ],
      chosenBackend: 'gpu',
      finishedAt: DateTime(2026, 11, 13),
    );
    final back = Calibration.fromJson(c.toJson());
    expect(back.chosenBackend, 'gpu');
    expect(back.chosenExactness, Exactness.exact);
    expect(back.results[0].speed!.decodeTps, closeTo(12, 0.001));
    expect(back.results[1].error, 'x');
  });

  test('report has device facts, a row per backend and raw answers', () {
    final report = calibrationReport(
      device: const DeviceFacts({
        'manufacturer': 'Google',
        'model': 'Pixel 8',
        'androidRelease': '17',
        'sdkInt': 37,
        'socManufacturer': 'Google',
        'socModel': 'Tensor G3',
        'totalRamMb': 7680,
        'appVersion': '0.1.0',
        'appBuild': 1,
        'runtimeVersions': {'litertlm': '0.20.1', 'llamacpp': 'b11935'},
      }),
      calibrations: [
        Calibration(
          modelId: 'gemma4-e2b',
          fileSize: 1,
          results: [
            result('gpu', wrong, decodeTps: 14),
            result('gpu_fp32', right, decodeTps: 13),
            result('npu', const [], error: 'no NPU'),
          ],
          chosenBackend: 'gpu_fp32',
          finishedAt: DateTime(2026),
        ),
      ],
      modelName: (_) => 'Gemma 4 E2B',
      dbSelfTest: {
        'messages': 10000,
        'insertMs': 900,
        'pageMs': 1.2,
        'searchMs': 3.4,
        'recallMs': 5.6,
      },
    );
    expect(report, contains('Aithra 0.1.0 (1)'));
    expect(
      report,
      contains(
        'Google Pixel 8 · Android 17 (SDK 37) · SoC Google Tensor G3 · RAM 7.5 GB',
      ),
    );
    expect(
      report,
      contains(
        '| Gemma 4 E2B | GPU | 3.20 | 1.10 | 500.0 (500) | 14.0 (128) | 2100 | ✗ 1/4 |  |',
      ),
    );
    expect(
      report,
      contains(
        '| Gemma 4 E2B | GPU (FP32) | 3.20 | 1.10 | 500.0 (500) | 13.0 (128) | 2100 | ✓ 4/4 | ★ |',
      ),
    );
    expect(report, contains('- Gemma 4 E2B / NPU: no NPU'));
    expect(report, contains('42 → "<pad><pad>"'));
    expect(report, contains('search 3.4 ms'));
    expect(report, contains('- Engines: LiteRT-LM 0.20.1, llama.cpp b11935'));
  });

  group('calibration run', () {
    test('an interrupted run gives no verdict', () async {
      final runner = CalibrationRunner(EngineService(CancellingEngine()));
      final result = await runner.run(
        catalog.first,
        '/m',
        1,
        onProgress: (_, _, _) {},
      );
      expect(result, isNull);
    });

    test('leaving the app pauses the run, which tries the interrupted '
        'backend again from its load once the app is back', () async {
      final engine = LeavingEngine();
      final spec = catalog.first;
      final run = CalibrationRunner(
        EngineService(engine),
      ).run(spec, '/m', 1, onProgress: (_, _, _) {});
      await pumpEventQueue();
      expect(engine.loads, [spec.backends.first.nativeId]);
      engine.setVisible(true);
      final result = await run;
      expect(result!.results, hasLength(spec.backends.length));
      expect(engine.loads, [
        spec.backends.first.nativeId,
        for (final b in spec.backends) b.nativeId,
      ]);
    });

    test('a run that completes gives one result per backend', () async {
      final engine = CancellingEngine()..cancelled = false;
      final spec = catalog.first;
      final result = await CalibrationRunner(
        EngineService(engine),
      ).run(spec, '/m', 1, onProgress: (_, _, _) {});
      expect(result!.results, hasLength(spec.backends.length));
    });
  });
}
