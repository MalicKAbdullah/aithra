import '../chat/context_builder.dart';
import '../engine/engine_service.dart';
import '../engine/run_metrics.dart';
import '../models/catalog.dart';
import '../platform/native.dart';
import 'context_cost.dart';
import 'correctness.dart';

/// Measures what context costs [spec] on one backend (see ContextCost):
/// loads it with the size the engine picks and answers the longest prompt
/// the app sends at that size, then does the same at the largest size that
/// is safe to try (probeContext). Each load is cold, and the peak counts the
/// load and the answer both.
class ContextMeter {
  ContextMeter(this._engine);

  final EngineService _engine;

  NativeBridge get _native => _engine.native;

  Future<ContextCost> measure(
    ModelSpec spec,
    String path,
    BackendOption backend, {
    required int fileSize,
    required int appBuild,
    required double tokensPerByte,
    required int limit,
  }) async {
    final low = spec.contextTokens;
    final prompt = probePrompt(
      speedPassage,
      tokens: low - replyHeadroom(low),
      tokensPerByte: tokensPerByte,
    );
    await _engine.release();
    final baseline = await _owned();
    final lowPeak = await _peak(spec, path, backend, prompt);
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
    final cost = ContextCost(
      modelId: spec.id,
      fileSize: fileSize,
      backendId: backend.id,
      appBuild: appBuild,
      measuredAt: DateTime.now(),
      lowTokens: low,
      lowPeakBytes: lowPeak,
      highTokens: high,
      highPeakBytes: highPeak,
      budgetBytes: budget,
    );
    logStage(
      'aithra.context',
      'measured ${spec.id}/${backend.id}: $low tokens peak ${_mb(lowPeak)} MB, '
          '$high tokens peak ${_mb(highPeak)} MB, '
          '${cost.bytesPerToken?.round()} bytes a token, budget ${_mb(budget)} '
          'MB from $baseline bytes owned before load; chosen '
          '${cost.contextTokens(limit: limit)} of $limit',
    );
    return cost;
  }

  Future<int> _owned() async =>
      (await _native.memoryBudget())['ownedBytes']! as int;

  /// Peak owned bytes over loading [spec] fresh and answering [prompt].
  Future<int> _peak(
    ModelSpec spec,
    String path,
    BackendOption backend,
    String prompt,
  ) async {
    await _engine.release();
    final load = (await _engine.ensureLoaded(spec, path, backend))!;
    final g = _engine.generate(
      [EngineTurn('user', prompt)],
      maxTokens: 1,
      temperature: 0,
    );
    await g.text.drain<void>();
    final run = await g.done;
    final peakMb = [
      load.peakOwnedMb!,
      run.peakOwnedMb!,
    ].reduce((a, b) => a > b ? a : b);
    return (peakMb * 1024 * 1024).round();
  }

  static String _mb(int bytes) => (bytes / (1024 * 1024)).round().toString();
}
