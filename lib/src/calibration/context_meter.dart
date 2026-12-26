import 'dart:async';
import 'dart:convert';

import '../chat/context_builder.dart';
import '../engine/engine_service.dart';
import '../engine/run_metrics.dart';
import '../models/catalog.dart';
import '../platform/native.dart';
import 'calibration.dart';
import 'context_cost.dart';
import 'correctness.dart';

/// Measures what context costs a model on one backend. Every load is cold.
/// It runs while the app is idle and gives way to a reply ([cancel]).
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
    final prompt = _filling(low, tokensPerByte);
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

  /// The longest prompt the app sends with [tokens] of context, in the pieces
  /// it is read in. The engine finishes a piece before it lets a reply in, so
  /// they are short, but all except the last are over 1,024 tokens: LiteRT-LM
  /// reads that many at once in a chat, and only then takes the memory a chat
  /// takes. Half precision answers nothing after a prompt read this way, so
  /// the answer is no verdict on the backend.
  static List<String> _filling(int tokens, double tokensPerByte) {
    final prompt = probePrompt(
      speedPassage,
      tokens: tokens - replyHeadroom(tokens),
      tokensPerByte: tokensPerByte,
    );
    final pieces = <String>[];
    var piece = '';
    for (final line in prompt.split(_lineEnd)) {
      piece += line;
      if (utf8.encode(piece).length * tokensPerByte > _readAtOnce) {
        pieces.add(piece);
        piece = '';
      }
    }
    return [...pieces, if (piece.isNotEmpty) piece];
  }

  static final RegExp _lineEnd = RegExp(r'(?<=\n)');
  static const int _readAtOnce = 1024;

  Future<int> _owned() async =>
      (await _native.memoryBudget())['ownedBytes']! as int;

  /// Peak owned bytes over loading [spec] fresh and reading [prompt]; null
  /// when cancelled.
  Future<int?> _peak(
    ModelSpec spec,
    String path,
    BackendOption backend,
    List<String> prompt,
  ) async {
    if (_cancelled) return null;
    await _engine.release();
    if (_cancelled) return null;
    final load = (await _engine.ensureLoaded(spec, path, backend))!;
    if (_cancelled) return null;
    final g = _running = _engine.measure(prompt, maxTokens: probeMaxTokens);
    await g.text.drain<void>();
    final run = await g.done;
    _running = null;
    if (_cancelled || g.cancelled) return null;
    final peakMb = [
      load.peakOwnedMb!,
      run.peakOwnedMb!,
    ].reduce((a, b) => a > b ? a : b);
    return (peakMb * 1024 * 1024).round();
  }

  static String _mb(int bytes) => (bytes / (1024 * 1024)).round().toString();
}
