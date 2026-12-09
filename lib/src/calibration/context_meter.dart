import 'dart:async';

import '../chat/context_builder.dart';
import '../engine/engine_service.dart';
import '../engine/run_metrics.dart';
import '../models/catalog.dart';
import '../platform/native.dart';
import 'calibration.dart';
import 'context_cost.dart';
import 'correctness.dart';

/// What measuring one backend's context found.
sealed class ContextMeasure {}

/// The backend answers prompts of real length correctly; [cost] says what
/// context costs it.
class Measured extends ContextMeasure {
  Measured(this.cost);
  final ContextCost cost;
}

/// The backend answered [lengthProbe] wrongly ([answer]) with a prompt that
/// filled the context it would load with: its output is not to be used at
/// the length chats send.
class WrongAtLength extends ContextMeasure {
  WrongAtLength(this.answer);
  final String answer;
}

/// Measures what context costs [spec] on one backend (see ContextCost):
/// loads it with the size the engine picks and answers the longest prompt
/// the app sends at that size, then does the same at the largest size that
/// is safe to try (probeContext). Each load is cold, and the peak counts the
/// load and the answer both. Then it loads the context those two predict
/// and asks [lengthProbe] with the prompt filling it, since the model will
/// answer prompts that long there. It runs while the app is idle and gives
/// way to a reply at once ([cancel]).
class ContextMeter {
  ContextMeter(this._engine);

  final EngineService _engine;

  NativeBridge get _native => _engine.native;

  bool _cancelled = false;
  Generation? _running;

  /// Stops the measurement: a running probe is cancelled, nothing further
  /// is loaded and [measure] gives null.
  void cancel() {
    _cancelled = true;
    if (_running case final g?) unawaited(g.cancel());
  }

  /// What was found, or null when [cancel] stopped it.
  Future<ContextMeasure?> measure(
    ModelSpec spec,
    String path,
    BackendOption backend, {
    required int fileSize,
    required String runtimeVersion,
    required double tokensPerByte,
    required int limit,
  }) async {
    final low = spec.contextTokens;
    String filling(int tokens) => lengthProbePrompt(
      tokens: tokens - replyHeadroom(tokens),
      tokensPerByte: tokensPerByte,
    );
    final prompt = filling(low);
    await _engine.release();
    final baseline = await _owned();
    final lowRun = await _peak(spec, path, backend, prompt);
    if (lowRun == null) return null;
    final (lowPeak, _) = lowRun;
    final budget = (await _native.memoryBudget())['budgetBytes']! as int;
    final high = probeContext(
      lowTokens: low,
      lowPeakBytes: lowPeak,
      baselineBytes: baseline,
      budgetBytes: budget,
      limit: limit,
    );
    final highRun = high == low
        ? lowRun
        : await _peak(spec.withContext(high), path, backend, prompt);
    if (highRun == null) return null;
    final (highPeak, _) = highRun;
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
    final chosen = cost.contextTokens(limit: limit);
    final checkRun = await _peak(
      spec.withContext(chosen),
      path,
      backend,
      filling(chosen),
    );
    if (checkRun == null) return null;
    final (_, answer) = checkRun;
    if (!lengthProbe.passes(answer)) {
      logStage(
        'aithra.context',
        'wrong at length ${spec.id}/${backend.id}: $chosen tokens answered '
            '"${answer.trim()}"',
      );
      return WrongAtLength(answer);
    }
    logStage(
      'aithra.context',
      'measured ${spec.id}/${backend.id}: $low tokens peak ${_mb(lowPeak)} MB, '
          '$high tokens peak ${_mb(highPeak)} MB, '
          '${cost.bytesPerToken?.round()} bytes a token, budget ${_mb(budget)} '
          'MB from $baseline bytes owned before load; chosen '
          '$chosen of $limit, answering correctly there',
    );
    return Measured(cost);
  }

  Future<int> _owned() async =>
      (await _native.memoryBudget())['ownedBytes']! as int;

  /// Peak owned bytes over loading [spec] fresh and answering [prompt],
  /// with the answer; null when cancelled.
  Future<(int, String)?> _peak(
    ModelSpec spec,
    String path,
    BackendOption backend,
    String prompt,
  ) async {
    if (_cancelled) return null;
    await _engine.release();
    if (_cancelled) return null;
    final load = (await _engine.ensureLoaded(spec, path, backend))!;
    if (_cancelled) return null;
    final g = _running = _engine.generate(
      [EngineTurn('user', prompt)],
      maxTokens: probeMaxTokens,
      temperature: 0,
    );
    final answer = await g.text.join();
    final run = await g.done;
    _running = null;
    if (_cancelled || g.cancelled) return null;
    final peakMb = [
      load.peakOwnedMb!,
      run.peakOwnedMb!,
    ].reduce((a, b) => a > b ? a : b);
    return ((peakMb * 1024 * 1024).round(), answer);
  }

  static String _mb(int bytes) => (bytes / (1024 * 1024)).round().toString();
}
