import 'dart:async';

import '../chat/context_builder.dart';
import '../engine/engine_service.dart';
import '../engine/run_metrics.dart';
import '../models/catalog.dart';
import '../platform/native.dart';
import 'calibration.dart';
import 'context_cost.dart';
import 'correctness.dart';

/// Measures one backend at the size it can load with on this phone. Every
/// load is cold. It runs while the app is idle and gives way to a reply at
/// once ([cancel]).
class ContextMeter {
  ContextMeter(this._engine);

  final EngineService _engine;

  NativeBridge get _native => _engine.native;

  bool _cancelled = false;
  Generation? _running;

  /// Stops the measurement: a running probe is cancelled, nothing further
  /// is loaded, and what was asked for gives null.
  void cancel() {
    _cancelled = true;
    if (_running case final g?) unawaited(g.cancel());
  }

  /// What context costs [spec] on [backend] (see ContextCost): its peak over
  /// the load and the longest prompt the app sends at the size the engine
  /// picks, and again at the largest size that is safe to try
  /// (probeContext). Null when [cancel] stopped it.
  Future<ContextCost?> cost(
    ModelSpec spec,
    String path,
    BackendOption backend, {
    required int fileSize,
    required String runtimeVersion,
    required double tokensPerByte,
    required int limit,
  }) async {
    final low = spec.contextTokens;
    final prompt = _filling(low, backend, tokensPerByte);
    await _engine.release();
    final baseline = await _owned();
    final lowPeak = await _peak(spec, path, backend, prompt);
    if (lowPeak == null) return null;
    final budget = (await _native.memoryBudget())['budgetBytes']! as int;
    final high = probeContext(
      lowTokens: low,
      lowPeakBytes: lowPeak,
      baselineBytes: baseline,
      budgetBytes: budget,
      limit: limit,
    );
    final highPeak = high == low
        ? lowPeak
        : await _peak(spec.withContext(high), path, backend, prompt);
    if (highPeak == null) return null;
    final cost = ContextCost(
      modelId: spec.id,
      fileSize: fileSize,
      backendId: backend.id,
      runtimeVersion: runtimeVersion,
      measuredAt: DateTime.now(),
      lowTokens: low,
      lowPeakBytes: lowPeak,
      highTokens: high,
      highPeakBytes: highPeak,
      budgetBytes: budget,
      checkedLimit: limit,
    );
    logStage(
      'aithra.context',
      'cost ${spec.id}/${backend.id}: $low tokens peak ${_mb(lowPeak)} MB, '
          '$high tokens peak ${_mb(highPeak)} MB, '
          '${cost.bytesPerToken?.round()} bytes a token, budget ${_mb(budget)} '
          'MB from $baseline bytes owned before load; holds '
          '${cost.contextTokens(limit: limit)} of $limit',
    );
    return cost;
  }

  /// How fast [spec] replies at its context, and its answer to the
  /// [LengthCheck] with the prompt filling that context, since chats send
  /// prompts that long. Null when [cancel] stopped it.
  Future<({SizedRun run, String answer})?> atSize(
    ModelSpec spec,
    String path,
    BackendOption backend, {
    required double tokensPerByte,
  }) async {
    final load = await _load(spec, path, backend);
    if (load == null) return null;
    // Before the long read, which heats the phone.
    final timed = await _ask(
      speedPrompt,
      maxTokens: speedDecodeTokens,
      ignoreEos: true,
    );
    if (timed == null) return null;
    final tokens = spec.contextTokens;
    final checked = await _ask(
      _filling(tokens, backend, tokensPerByte),
      maxTokens: LengthCheck.of(backend).maxTokens,
    );
    if (checked == null) return null;
    final (_, speed) = timed;
    final (answer, long) = checked;
    final peak = _highest([load, speed.peakOwnedMb!, long.peakOwnedMb!]);
    logStage(
      'aithra.context',
      'at size ${spec.id}/${backend.id}: $tokens tokens, reads '
          '${speed.prefillTps?.toStringAsFixed(0)} tok/s, writes '
          '${speed.decodeTps?.toStringAsFixed(1)} tok/s, reply '
          '${(replyMs(speed) / 1000).toStringAsFixed(1)} s, peak '
          '${peak.round()} MB, check of ${long.promptTokens} tokens '
          '${LengthCheck.of(backend).passes(answer) ? 'passed' : 'failed'}: '
          '"${answer.trim().replaceAll('\n', ' ')}"',
    );
    return (run: SizedRun(contextTokens: tokens, speed: speed), answer: answer);
  }

  static String _filling(int tokens, BackendOption backend, double ratio) =>
      LengthCheck.of(
        backend,
      ).prompt(tokens: tokens - replyHeadroom(tokens), tokensPerByte: ratio);

  Future<int> _owned() async =>
      (await _native.memoryBudget())['ownedBytes']! as int;

  /// Peak owned bytes over loading [spec] fresh and answering [prompt]; null
  /// when cancelled.
  Future<int?> _peak(
    ModelSpec spec,
    String path,
    BackendOption backend,
    String prompt,
  ) async {
    final load = await _load(spec, path, backend);
    if (load == null) return null;
    final ran = await _ask(prompt, maxTokens: probeMaxTokens);
    if (ran == null) return null;
    return (_highest([load, ran.$2.peakOwnedMb!]) * 1024 * 1024).round();
  }

  /// Loads [spec] fresh; its peak in MB, or null when cancelled.
  Future<double?> _load(
    ModelSpec spec,
    String path,
    BackendOption backend,
  ) async {
    if (_cancelled) return null;
    await _engine.release();
    if (_cancelled) return null;
    final load = (await _engine.ensureLoaded(spec, path, backend))!;
    return _cancelled ? null : load.peakOwnedMb!;
  }

  Future<(String, RunMetrics)?> _ask(
    String prompt, {
    required int maxTokens,
    bool ignoreEos = false,
  }) async {
    final g = _running = _engine.generate(
      [EngineTurn('user', prompt)],
      maxTokens: maxTokens,
      temperature: 0,
      ignoreEos: ignoreEos,
    );
    final answer = await g.text.join();
    final run = await g.done;
    _running = null;
    return _cancelled || g.cancelled ? null : (answer, run);
  }

  static double _highest(List<double> mb) => mb.reduce((a, b) => a > b ? a : b);

  static String _mb(int bytes) => (bytes / (1024 * 1024)).round().toString();
}
