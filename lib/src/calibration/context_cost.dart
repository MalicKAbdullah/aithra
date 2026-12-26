import 'dart:convert';

import '../models/device_fit.dart';

/// What context costs one model on one backend on this phone, measured:
/// the memory the process owned at its peak (see ProcessMemory.kt) while
/// answering the same prompt loaded at two context sizes. The slope between
/// the two is what each token of context adds, cache and working memory
/// both; a model's cache tensors alone undercount it several times over.
class ContextCost {
  const ContextCost({
    required this.modelId,
    required this.fileSize,
    required this.backendId,
    required this.runtimeVersion,
    required this.measuredAt,
    required this.lowTokens,
    required this.lowPeakBytes,
    required this.highTokens,
    required this.highPeakBytes,
    required this.budgetBytes,
    required this.checkedLimit,
  });

  /// The cost of a backend that holds no more than [tokens] here: loading it
  /// with more failed, or ended the app.
  factory ContextCost.held({
    required String modelId,
    required int fileSize,
    required String backendId,
    required String runtimeVersion,
    required int tokens,
  }) => ContextCost(
    modelId: modelId,
    fileSize: fileSize,
    backendId: backendId,
    runtimeVersion: runtimeVersion,
    measuredAt: DateTime.now(),
    lowTokens: tokens,
    lowPeakBytes: 0,
    highTokens: tokens,
    highPeakBytes: 0,
    budgetBytes: 0,
    checkedLimit: tokens,
  );

  factory ContextCost.fromJson(Map<String, Object?> j) => ContextCost(
    modelId: j['modelId']! as String,
    fileSize: j['fileSize']! as int,
    backendId: j['backend']! as String,
    runtimeVersion: j['runtime']! as String,
    measuredAt: DateTime.fromMillisecondsSinceEpoch(j['measuredAt']! as int),
    lowTokens: j['lowTokens']! as int,
    lowPeakBytes: j['lowPeakBytes']! as int,
    highTokens: j['highTokens']! as int,
    highPeakBytes: j['highPeakBytes']! as int,
    budgetBytes: j['budgetBytes']! as int,
    checkedLimit: j['checkedLimit']! as int,
  );

  final String modelId;

  /// The model file, backend and engine runtime version it was measured
  /// with: a change of any changes what a context costs. An app update that
  /// keeps all three keeps the measurement.
  final int fileSize;
  final String backendId;
  final String runtimeVersion;
  final DateTime measuredAt;

  final int lowTokens;
  final int lowPeakBytes;

  /// Equal to [lowTokens] when the phone had no room to try a larger size.
  final int highTokens;
  final int highPeakBytes;

  /// What the process could hold when it was measured (see
  /// ProcessMemory.budget).
  final int budgetBytes;

  /// The file's context limit when it was measured: the model's output was
  /// checked at the context chosen under it, and a larger limit would
  /// choose a size whose output nobody checked.
  final int checkedLimit;

  /// What one more token of context costs; null when only one size could be
  /// tried.
  double? get bytesPerToken => highTokens == lowTokens
      ? null
      : (highPeakBytes - lowPeakBytes) / (highTokens - lowTokens);

  /// The context the model loads with on this phone: the largest whose
  /// predicted peak fits [budgetBytes], held to the file's [limit] and to
  /// [checkedLimit].
  int contextTokens({required int limit}) => chooseContext(
    lowTokens: lowTokens,
    lowPeakBytes: lowPeakBytes,
    highTokens: highTokens,
    highPeakBytes: highPeakBytes,
    budgetBytes: budgetBytes,
    limit: limit < checkedLimit ? limit : checkedLimit,
  );

  bool measures({
    required int fileSize,
    required String backendId,
    required String runtimeVersion,
  }) =>
      this.fileSize == fileSize &&
      this.backendId == backendId &&
      this.runtimeVersion == runtimeVersion;

  Map<String, Object?> toJson() => {
    'modelId': modelId,
    'fileSize': fileSize,
    'backend': backendId,
    'runtime': runtimeVersion,
    'measuredAt': measuredAt.millisecondsSinceEpoch,
    'lowTokens': lowTokens,
    'lowPeakBytes': lowPeakBytes,
    'highTokens': highTokens,
    'highPeakBytes': highPeakBytes,
    'budgetBytes': budgetBytes,
    'checkedLimit': checkedLimit,
  };
}

/// The largest context, in [contextStep]s and at most [limit], whose peak
/// on the line through the two measured points fits [budgetBytes]. With one
/// point measured, that size. A cost that did not grow between the two
/// points gives [limit]. Below [lowTokens] when even that size no longer
/// fits, but never below one step: the engine needs a context to load.
int chooseContext({
  required int lowTokens,
  required int lowPeakBytes,
  required int highTokens,
  required int highPeakBytes,
  required int budgetBytes,
  required int limit,
}) {
  if (highTokens == lowTokens) return lowTokens;
  final perToken = (highPeakBytes - lowPeakBytes) / (highTokens - lowTokens);
  final fits = perToken <= 0
      ? limit
      : lowTokens + ((budgetBytes - lowPeakBytes) / perToken).floor();
  final held = fits < limit ? fits : limit;
  final stepped = held - held % contextStep;
  return stepped < contextStep ? contextStep : stepped;
}

/// The larger context to measure after [lowTokens], which peaked at
/// [lowPeakBytes] with [baselineBytes] owned before the model loaded: as
/// large as fits [budgetBytes] even if all the memory the load and answer
/// took grew with context, which overstates the real cost and so cannot
/// overshoot. Held to [limit] and in [contextStep]s; [lowTokens] when no
/// larger size is safe to try.
int probeContext({
  required int lowTokens,
  required int lowPeakBytes,
  required int baselineBytes,
  required int budgetBytes,
  required int limit,
}) {
  final grown = lowPeakBytes - baselineBytes;
  if (grown <= 0) return lowTokens;
  final perToken = grown / lowTokens;
  final fits = lowTokens + ((budgetBytes - lowPeakBytes) / perToken).floor();
  final held = fits < limit ? fits : limit;
  final stepped = held - held % contextStep;
  return stepped > lowTokens ? stepped : lowTokens;
}

/// A prompt of about [tokens] tokens at [tokensPerByte] (the highest ratio
/// measured, so it is not longer): [passage] repeated. The context is
/// measured with the longest prompt the app sends at the smaller size, so
/// prefill runs its largest chunks, whose working memory grows with the
/// context.
String probePrompt(
  String passage, {
  required int tokens,
  required double tokensPerByte,
}) =>
    '$passage\n' *
    probePassages(passage, tokens: tokens, tokensPerByte: tokensPerByte);

/// How many lines of [passage] make about [tokens] tokens.
int probePassages(
  String passage, {
  required int tokens,
  required double tokensPerByte,
}) => (tokens / tokensPerByte) ~/ utf8.encode('$passage\n').length;
