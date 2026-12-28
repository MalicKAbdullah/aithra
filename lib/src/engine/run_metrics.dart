import 'package:flutter/foundation.dart';

/// Writes one stage timing to logcat: Flutter sends print output there in
/// every build mode, so `adb logcat -s flutter` measures a release build.
void logStage(String tag, String message) => debugPrint('$tag $message');

/// Counts and timings of one generation, as reported by the engine.
/// A null field was not reported, and is shown as "—", never estimated.
class RunMetrics {
  const RunMetrics({
    this.promptTokens,
    this.prefillMs,
    this.ttftMs,
    this.decodeTokens,
    this.decodeMs,
    this.contextTokens,
    this.peakRssMb,
    this.peakOwnedMb,
    this.note,
    this.reusedTokens,
    this.contextFull,
    this.direct,
    this.backend,
    this.claimsAction,
  });

  factory RunMetrics.fromMap(Map<String, Object?> m) => RunMetrics(
    promptTokens: m['promptTokens'] as int?,
    prefillMs: (m['prefillMs'] as num?)?.toDouble(),
    ttftMs: (m['ttftMs'] as num?)?.toDouble(),
    decodeTokens: m['decodeTokens'] as int?,
    decodeMs: (m['decodeMs'] as num?)?.toDouble(),
    contextTokens: m['contextTokens'] as int?,
    peakRssMb: (m['peakRssMb'] as num?)?.toDouble(),
    peakOwnedMb: (m['peakOwnedMb'] as num?)?.toDouble(),
    note: m['note'] as String?,
    reusedTokens: m['reusedTokens'] as int?,
    contextFull: m['contextFull'] as bool?,
    direct: m['direct'] as bool?,
    backend: m['backend'] as String?,
    claimsAction: m['claimsAction'] as bool?,
  );

  /// Prompt tokens prefilled by this run; [reusedTokens] more were already
  /// in the engine's kept state for this chat.
  final int? promptTokens;
  final double? prefillMs;
  final double? ttftMs;
  final int? decodeTokens;
  final double? decodeMs;

  /// Tokens the conversation occupies in the KV cache after this run.
  final int? contextTokens;
  final double? peakRssMb;

  /// Peak of the memory the process owned (see ProcessMemory.kt): what the
  /// low-memory killer weighs, unlike the mapped weights in [peakRssMb].
  final double? peakOwnedMb;
  final String? note;

  /// Prompt tokens the engine kept from the previous turn and did not
  /// prefill again; 0 when it prefilled the whole prompt.
  final int? reusedTokens;

  /// The reply ended because the context filled up, not because the model
  /// finished it; null for replies written before the engine reported it
  /// (v0.2.0 and earlier), which are told apart by [legacyReplyCap].
  final bool? contextFull;

  /// Whether the chat was in Direct mode when this reply was written; null
  /// for replies that predate the mode.
  final bool? direct;

  /// The id of the backend (see BackendOption) the model ran on; null for
  /// replies written before it was recorded.
  final String? backend;

  /// Whether the reply says that something was done on the phone although it
  /// ran no action; null for replies nobody judged, which were written by a
  /// version that did not tell the model whether it can act.
  final bool? claimsAction;

  /// The metrics of a chat's reply. The model was told whether it can act, so
  /// the reply claims nothing.
  RunMetrics withRun({required bool direct, required String? backend}) =>
      _with(direct: direct, backend: backend, claimsAction: false);

  /// What is stored for a reply whose run was not measured. As in
  /// [withRun], it claims nothing.
  static const RunMetrics unmeasured = RunMetrics(claimsAction: false);

  /// The same metrics with another verdict, null for none.
  RunMetrics judged({required bool? claimsAction}) =>
      _with(direct: direct, backend: backend, claimsAction: claimsAction);

  RunMetrics _with({
    required bool? direct,
    required String? backend,
    required bool? claimsAction,
  }) => RunMetrics(
    promptTokens: promptTokens,
    prefillMs: prefillMs,
    ttftMs: ttftMs,
    decodeTokens: decodeTokens,
    decodeMs: decodeMs,
    contextTokens: contextTokens,
    peakRssMb: peakRssMb,
    peakOwnedMb: peakOwnedMb,
    note: note,
    reusedTokens: reusedTokens,
    contextFull: contextFull,
    direct: direct,
    backend: backend,
    claimsAction: claimsAction,
  );

  double? get prefillTps => tokensPerSecond(promptTokens, prefillMs);
  double? get decodeTps => tokensPerSecond(decodeTokens, decodeMs);

  Map<String, Object?> toJson() => {
    'promptTokens': promptTokens,
    'prefillMs': prefillMs,
    'ttftMs': ttftMs,
    'decodeTokens': decodeTokens,
    'decodeMs': decodeMs,
    'contextTokens': contextTokens,
    'peakRssMb': peakRssMb,
    'peakOwnedMb': peakOwnedMb,
    'note': note,
    'reusedTokens': reusedTokens,
    'contextFull': contextFull,
    'direct': direct,
    'backend': backend,
    'claimsAction': claimsAction,
  };
}

/// The reply-length cap releases before v0.3.0 stopped at. A stored reply
/// with no `contextFull` that decoded this many tokens was cut off by it.
const int legacyReplyCap = 1024;

/// Tokens per second, or null when either input is missing or zero.
double? tokensPerSecond(int? tokens, double? ms) {
  if (tokens == null || ms == null || tokens <= 0 || ms <= 0) return null;
  return tokens / (ms / 1000);
}
