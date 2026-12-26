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

/// Whether a backend's output can be trusted at the length chats send, best
/// last.
enum Exactness {
  /// It answered a check wrongly.
  wrong,

  /// It computes with reduced precision and has not been asked to copy
  /// [copyCodes].
  unproven,

  exact,
}

/// Tokens per byte of [speedPassage], from a finished run on [speedPrompt];
/// both engines count the prompt of every run they finish. The check at length
/// is sized with this and not with the highest ratio chats have shown, which
/// would make it shorter than a chat and let a backend pass that fails there.
double passageTokensPerByte(RunMetrics speed) =>
    speed.promptTokens! / utf8.encode(speedPrompt).length;

/// How long a whole reply takes: reading [speedPrompt], about 500 tokens, and
/// writing [speedDecodeTokens], at the speeds of [run].
double replyMs(RunMetrics run) =>
    run.prefillMs! + run.decodeMs! / run.decodeTokens! * speedDecodeTokens;

/// A speed run at the context the model really loads with on a backend. A
/// larger context slows each backend down by its own share.
class SizedRun {
  const SizedRun({required this.contextTokens, required this.speed});

  factory SizedRun.fromJson(Map<String, Object?> j) => SizedRun(
    contextTokens: j['contextTokens']! as int,
    speed: RunMetrics.fromMap(Map<String, Object?>.from(j['speed']! as Map)),
  );

  final int contextTokens;
  final RunMetrics speed;

  Map<String, Object?> toJson() => {
    'contextTokens': contextTokens,
    'speed': speed.toJson(),
  };
}

/// What a backend is asked at the length chats send, by its precision.
class LengthCheck {
  const LengthCheck._(this.prompt, this.maxTokens, this.passes);

  factory LengthCheck.of(BackendOption backend) => backend.fullPrecision
      ? LengthCheck._(lengthProbePrompt, probeMaxTokens, lengthProbe.passes)
      : const LengthCheck._(copyPrompt, copyMaxTokens, copiedExactly);

  final String Function({required int tokens, required double tokensPerByte})
  prompt;
  final int maxTokens;
  final bool Function(String answer) passes;
}

/// The outcome of trying one backend for one model.
class BackendResult {
  const BackendResult({
    required this.backendId,
    this.loadMs,
    this.loadPeakRssMb,
    this.speed,
    this.answers = const [],
    this.lengthAnswer,
    this.copied,
    this.sized,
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
    copied: j['copied'] as String?,
    sized: switch (j['sized']) {
      final Map<Object?, Object?> run => SizedRun.fromJson(Map.from(run)),
      _ => null,
    },
    error: j['error'] as String?,
  );

  final String backendId;
  final double? loadMs;
  final double? loadPeakRssMb;
  final RunMetrics? speed;

  /// Raw replies to [probes], in order.
  final List<String> answers;

  /// Raw reply to [lengthProbe], at the length chats send; null when the
  /// backend did not load or was asked for [copied] instead.
  final String? lengthAnswer;

  /// Raw reply of a backend of reduced precision to [copyPrompt], at the
  /// length chats send; null when it was not asked. Full precision is not
  /// asked: a small model may be unable to copy the codes, which says
  /// nothing about the backend.
  final String? copied;

  final String? error;

  /// Its speed at the context it loads with; null until that was measured.
  final SizedRun? sized;

  BackendOption get _backend => BackendOption.byId(backendId);

  /// Its reply to its [LengthCheck], or null when it made none.
  String? get _atLength => _backend.fullPrecision ? lengthAnswer : copied;

  /// Questions a backend is asked: [probes] and the one at length.
  static int get checks => probes.length + 1;

  /// Tokens per byte of the text the check at length repeats; null when the
  /// backend did not get through its speed run.
  double? get checkTokensPerByte => switch (speed) {
    final speed? => passageTokensPerByte(speed),
    null => null,
  };

  /// Checks passed, of [checks].
  int get correct {
    var n = 0;
    for (var i = 0; i < answers.length && i < probes.length; i++) {
      if (probes[i].passes(answers[i])) n++;
    }
    if (_atLength case final a? when LengthCheck.of(_backend).passes(a)) n++;
    return n;
  }

  Exactness get exactness {
    if (error != null) return Exactness.wrong;
    if (correct == checks) return Exactness.exact;
    final unasked = !_backend.fullPrecision && copied == null;
    return unasked && correct == probes.length
        ? Exactness.unproven
        : Exactness.wrong;
  }

  /// This result with [answer] as its reply to the check at length, and
  /// [sized] as its speed, both at the size the model really loads with.
  BackendResult measured(String answer, SizedRun sized) => BackendResult(
    backendId: backendId,
    loadMs: loadMs,
    loadPeakRssMb: loadPeakRssMb,
    speed: speed,
    answers: answers,
    lengthAnswer: _backend.fullPrecision ? answer : null,
    copied: _backend.fullPrecision ? null : answer,
    sized: sized,
    error: error,
  );

  /// This result as a backend that no longer loads, for [reason].
  BackendResult withError(String reason) => BackendResult(
    backendId: backendId,
    loadMs: loadMs,
    loadPeakRssMb: loadPeakRssMb,
    speed: speed,
    answers: answers,
    lengthAnswer: lengthAnswer,
    copied: copied,
    sized: sized,
    error: reason,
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
    'copied': copied,
    'sized': sized?.toJson(),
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

  factory Calibration.fromJson(Map<String, Object?> j) {
    final results = [
      for (final r in j['results']! as List)
        BackendResult.fromJson(Map<String, Object?>.from(r as Map)),
    ];
    final chosen = j['chosen'] as String?;
    // A choice made before the backend had to copy codes is no proof that
    // its output is exact, so it does not stand against one that is.
    final unproven = results.any(
      (r) => r.backendId == chosen && r.exactness == Exactness.unproven,
    );
    return Calibration(
      modelId: j['modelId']! as String,
      fileSize: j['fileSize']! as int,
      results: results,
      chosenBackend: unproven ? pickBackend(results) : chosen,
      finishedAt: DateTime.fromMillisecondsSinceEpoch(j['finishedAt']! as int),
    );
  }

  final String modelId;

  /// Re-calibrate when the file changes.
  final int fileSize;
  final List<BackendResult> results;

  /// Null when no backend could load the model.
  final String? chosenBackend;
  final DateTime finishedAt;

  /// The backends that may answer, the one that finished a reply soonest in
  /// tuning first.
  List<BackendResult> get contenders =>
      results.where((r) => r.exactness != Exactness.wrong).toList()
        ..sort((a, b) => replyMs(a.speed!).compareTo(replyMs(b.speed!)));

  /// This calibration with [backendId] marked as failing for [reason].
  Calibration withError(String backendId, String reason) =>
      _with(backendId, (r) => r.withError(reason));

  /// This calibration once [backendId] gave [answer] to the check at length
  /// and ran at the speed of [sized], both at the size it loads with.
  Calibration measured(String backendId, String answer, SizedRun sized) =>
      _with(backendId, (r) => r.measured(answer, sized));

  Calibration _with(
    String backendId,
    BackendResult Function(BackendResult) change,
  ) {
    final next = _having([
      for (final r in results) r.backendId == backendId ? change(r) : r,
    ], chosenBackend);
    // Speeds at different sizes do not compare, so an exact backend in use
    // stays until every one that may answer ran at its own.
    final settled =
        next.chosenExactness != Exactness.exact ||
        next.contenders.every((r) => r.sized != null);
    return settled ? _having(next.results, pickBackend(next.results)) : next;
  }

  Calibration _having(List<BackendResult> results, String? chosenBackend) =>
      Calibration(
        modelId: modelId,
        fileSize: fileSize,
        results: results,
        chosenBackend: chosenBackend,
        finishedAt: finishedAt,
      );

  /// How far the backend in use can be trusted; null when none loaded.
  Exactness? get chosenExactness =>
      results.where((r) => r.backendId == chosenBackend).firstOrNull?.exactness;

  Map<String, Object?> toJson() => {
    'modelId': modelId,
    'fileSize': fileSize,
    'results': [for (final r in results) r.toJson()],
    'chosen': chosenBackend,
    'finishedAt': finishedAt.millisecondsSinceEpoch,
  };
}

/// The backend that finishes a whole reply soonest ([replyMs]) among those
/// whose output is exact, at the size each loads with once all of them ran
/// there. When none is exact, an unproven one, and then the one with the most
/// correct answers, so the app still works and Settings → Performance shows
/// the warning. Null when nothing loaded.
String? pickBackend(List<BackendResult> results) {
  final loaded = results.where((r) => r.error == null).toList();
  if (loaded.isEmpty) return null;
  int standing(BackendResult r) =>
      r.exactness.index * (BackendResult.checks + 1) + r.correct;
  final best = loaded.map(standing).reduce((a, b) => a > b ? a : b);
  final equals = loaded.where((r) => standing(r) == best).toList();
  final sized = equals.every((r) => r.sized != null);
  double wait(BackendResult r) => replyMs(sized ? r.sized!.speed : r.speed!);
  equals.sort((a, b) => wait(a).compareTo(wait(b)));
  return equals.first.backendId;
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
            final result = await _tryBackend(spec, path, backend, paused);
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
      final low = spec.contextTokens;
      final atLength = LengthCheck.of(backend);
      final long = start(
        _engine.generate(
          [
            EngineTurn(
              'user',
              atLength.prompt(
                tokens: low - replyHeadroom(low),
                tokensPerByte: passageTokensPerByte(speed),
              ),
            ),
          ],
          maxTokens: atLength.maxTokens,
          temperature: 0,
        ),
      );
      final answer = await long.text.join();
      await long.done;
      if (long.cancelled) throw _Interrupted();
      return BackendResult(
        backendId: backend.id,
        loadMs: load?.loadMs,
        loadPeakRssMb: load?.peakRssMb,
        speed: speed,
        answers: answers,
        lengthAnswer: backend.fullPrecision ? answer : null,
        copied: backend.fullPrecision ? null : answer,
        // Without a choice of size, the one just run is the one it loads with.
        sized: spec.sizable
            ? null
            : SizedRun(contextTokens: spec.contextTokens, speed: speed),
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
