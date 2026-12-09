import 'dart:convert';
import 'dart:async';

import 'package:flutter/services.dart';

import '../chat/context_builder.dart';
import '../engine/engine_service.dart';
import '../engine/run_metrics.dart';
import '../models/catalog.dart';
import '../platform/native.dart';
import 'correctness.dart';

/// Decode budget of a speed run. Prefill is the fixed [speedPrompt].
const int speedDecodeTokens = 128;
const int probeMaxTokens = 24;

/// The outcome of trying one backend for one model.
class BackendResult {
  const BackendResult({
    required this.backendId,
    this.loadMs,
    this.loadPeakRssMb,
    this.speed,
    this.answers = const [],
    this.lengthAnswer,
    this.error,
  });

  factory BackendResult.fromJson(Map<String, Object?> j) => BackendResult(
    backendId: j['backend']! as String,
    loadMs: (j['loadMs'] as num?)?.toDouble(),
    loadPeakRssMb: (j['loadPeakRssMb'] as num?)?.toDouble(),
    speed: j['speed'] == null
        ? null
        : RunMetrics.fromMap(Map<String, Object?>.from(j['speed']! as Map)),
    answers: [for (final a in j['answers']! as List) a as String],
    lengthAnswer: j['lengthAnswer'] as String?,
    error: j['error'] as String?,
  );

  final String backendId;
  final double? loadMs;
  final double? loadPeakRssMb;
  final RunMetrics? speed;

  /// Raw replies to [probes], in order.
  final List<String> answers;

  /// Raw reply to [lengthProbe], at the length chats send; null when the
  /// backend did not load.
  final String? lengthAnswer;

  final String? error;

  /// Probes passed, [lengthProbe] among them.
  int get correct {
    var n = 0;
    for (var i = 0; i < answers.length && i < probes.length; i++) {
      if (probes[i].passes(answers[i])) n++;
    }
    if (lengthAnswer case final a? when lengthProbe.passes(a)) n++;
    return n;
  }

  bool get allCorrect => error == null && correct == probes.length + 1;

  /// This result with [answer] as its reply to [lengthProbe], as the
  /// context measurement got it at a size the model really loads with.
  BackendResult withLengthAnswer(String answer) => BackendResult(
    backendId: backendId,
    loadMs: loadMs,
    loadPeakRssMb: loadPeakRssMb,
    speed: speed,
    answers: answers,
    lengthAnswer: answer,
    error: error,
  );

  double? get peakRssMb {
    final values = [loadPeakRssMb, speed?.peakRssMb].whereType<double>();
    return values.isEmpty ? null : values.reduce((a, b) => a > b ? a : b);
  }

  Map<String, Object?> toJson() => {
    'backend': backendId,
    'loadMs': loadMs,
    'loadPeakRssMb': loadPeakRssMb,
    'speed': speed?.toJson(),
    'answers': answers,
    'lengthAnswer': lengthAnswer,
    'error': error,
  };
}

/// Calibration of one model file on this phone.
class Calibration {
  const Calibration({
    required this.modelId,
    required this.fileSize,
    required this.results,
    required this.chosenBackend,
    required this.finishedAt,
  });

  factory Calibration.fromJson(Map<String, Object?> j) => Calibration(
    modelId: j['modelId']! as String,
    fileSize: j['fileSize']! as int,
    results: [
      for (final r in j['results']! as List)
        BackendResult.fromJson(Map<String, Object?>.from(r as Map)),
    ],
    chosenBackend: j['chosen'] as String?,
    finishedAt: DateTime.fromMillisecondsSinceEpoch(j['finishedAt']! as int),
  );

  final String modelId;

  /// Re-calibrate when the file changes.
  final int fileSize;
  final List<BackendResult> results;

  /// Null when no backend could load the model.
  final String? chosenBackend;
  final DateTime finishedAt;

  /// This calibration once [backendId] answered [lengthProbe] with
  /// [answer] at a larger size, with the backend picked again from that.
  Calibration withLengthAnswer(String backendId, String answer) =>
      _with(backendId, (r) => r.withLengthAnswer(answer));

  Calibration _with(
    String backendId,
    BackendResult Function(BackendResult) change,
  ) {
    final updated = [
      for (final r in results) r.backendId == backendId ? change(r) : r,
    ];
    return Calibration(
      modelId: modelId,
      fileSize: fileSize,
      results: updated,
      chosenBackend: pickBackend(updated),
      finishedAt: finishedAt,
    );
  }

  bool get chosenIsCorrect =>
      results.any((r) => r.backendId == chosenBackend && r.allCorrect);

  Map<String, Object?> toJson() => {
    'modelId': modelId,
    'fileSize': fileSize,
    'results': [for (final r in results) r.toJson()],
    'chosen': chosenBackend,
    'finishedAt': finishedAt.millisecondsSinceEpoch,
  };
}

/// The fastest backend that answered every probe correctly, the one at the
/// length chats send among them. When none did, the one with the most
/// correct answers (ties: fastest), so the app still works and Settings →
/// Performance shows the warning. Null when nothing loaded.
String? pickBackend(List<BackendResult> results) {
  final loaded = results.where((r) => r.error == null).toList();
  if (loaded.isEmpty) return null;
  double speed(BackendResult r) => r.speed?.decodeTps ?? 0;
  loaded.sort((a, b) {
    final byCorrect = b.correct.compareTo(a.correct);
    return byCorrect != 0 ? byCorrect : speed(b).compareTo(speed(a));
  });
  return loaded.first.backendId;
}

/// Progress callback: (backends finished, backends total, current label).
typedef CalibrationProgress = void Function(int done, int total, String label);

/// Android took the model's memory back during a calibration step, or the
/// app left the screen, so the step's outcome says nothing about the
/// backend.
class _Interrupted implements Exception {}

/// Tries every candidate backend of a model: load, answer the probes with
/// greedy decoding, then a fixed-size speed run.
///
/// Calibration is housekeeping unless a reply waits for it: with Aithra
/// off screen and no reply in progress, the backend being tried stops and
/// is tried again from its load once the app is back, since a process
/// Android may freeze measures nothing.
class CalibrationRunner {
  CalibrationRunner(this._engine);

  final EngineService _engine;
  Generation? _running;

  /// The calibration, or null when Android interrupted it; an interrupted
  /// run is not a verdict and is run again later.
  Future<Calibration?> run(
    ModelSpec spec,
    String path,
    int fileSize, {
    required double tokensPerByte,
    required CalibrationProgress onProgress,
  }) async {
    final results = <BackendResult>[];
    final hidden = _engine.hidden.listen((_) {
      if (!_engine.replying) unawaited(_running?.cancel());
    });
    try {
      for (final backend in spec.backends) {
        onProgress(results.length, spec.backends.length, backend.label);
        while (true) {
          await _engine.whenAttended();
          final releases = _engine.releases;
          final pauses = _engine.pauses;
          bool paused() => _engine.pauses != pauses && !_engine.replying;
          try {
            final result = await _tryBackend(
              spec,
              path,
              backend,
              paused,
              tokensPerByte,
            );
            if (_engine.releases != releases) return null;
            if (paused()) continue;
            results.add(result);
            break;
          } on _Interrupted {
            if (_engine.releases != releases || !paused()) return null;
          }
        }
      }
    } finally {
      await hidden.cancel();
    }
    onProgress(results.length, spec.backends.length, '');
    return Calibration(
      modelId: spec.id,
      fileSize: fileSize,
      results: results,
      chosenBackend: pickBackend(results),
      finishedAt: DateTime.now(),
    );
  }

  Future<BackendResult> _tryBackend(
    ModelSpec spec,
    String path,
    BackendOption backend,
    bool Function() paused,
    double tokensPerByte,
  ) async {
    LoadResult? load;
    // A load cannot be stopped; a pause during it is noticed before the
    // next generation.
    Generation start(Generation g) {
      if (paused()) {
        unawaited(g.cancel());
      }
      return _running = g;
    }

    try {
      // Unload first so every backend's load time is measured cold.
      await _engine.release();
      load = await _engine.ensureLoaded(spec, path, backend);
      final answers = <String>[];
      for (final probe in probes) {
        final g = start(
          _engine.generate(
            [EngineTurn('user', probe.prompt)],
            maxTokens: probeMaxTokens,
            temperature: 0,
          ),
        );
        final text = await g.text.join();
        await g.done;
        if (g.cancelled) throw _Interrupted();
        answers.add(text);
      }
      final speedRun = start(
        _engine.generate(
          const [EngineTurn('user', speedPrompt)],
          maxTokens: speedDecodeTokens,
          temperature: 0,
          ignoreEos: true,
        ),
      );
      await speedRun.text.drain<void>();
      final speed = await speedRun.done;
      if (speedRun.cancelled) throw _Interrupted();
      // The longest prompt the app sends at the size the model loads with,
      // sized with the tokens per byte the speed run just measured.
      final ratio = switch (speed.promptTokens) {
        final tokens? => tokens / utf8.encode(speedPrompt).length,
        null => tokensPerByte,
      };
      final low = spec.contextTokens;
      final long = start(
        _engine.generate(
          [
            EngineTurn(
              'user',
              lengthProbePrompt(
                tokens: low - replyHeadroom(low),
                tokensPerByte: ratio,
              ),
            ),
          ],
          maxTokens: probeMaxTokens,
          temperature: 0,
        ),
      );
      final lengthAnswer = await long.text.join();
      await long.done;
      if (long.cancelled) throw _Interrupted();
      return BackendResult(
        backendId: backend.id,
        loadMs: load?.loadMs,
        loadPeakRssMb: load?.peakRssMb,
        speed: speed,
        answers: answers,
        lengthAnswer: lengthAnswer,
      );
    } on _Interrupted {
      rethrow;
    } catch (e) {
      return BackendResult(
        backendId: backend.id,
        loadMs: load?.loadMs,
        error: e is PlatformException ? (e.message ?? e.code) : '$e',
      );
    }
  }
}
