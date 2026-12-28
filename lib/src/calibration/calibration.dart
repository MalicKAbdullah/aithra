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

  BackendOption get _backend => BackendOption.byId(backendId);

  /// Its reply to its [LengthCheck], or null when it made none.
  String? get _atLength => _backend.fullPrecision ? lengthAnswer : copied;

  /// Questions a backend is asked: [probes] and the one at length.
  static int get checks => probes.length + 1;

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

/// The backend that finished a whole reply soonest ([replyMs]) among those
/// whose output is exact. When none is, an unproven one, and then the one
/// with the most correct answers, so the app still works and Settings →
/// Performance shows the warning. Null when nothing loaded.
String? pickBackend(List<BackendResult> results) {
  final loaded = results.where((r) => r.error == null).toList();
  if (loaded.isEmpty) return null;
  loaded.sort((a, b) {
    final byExactness = b.exactness.index.compareTo(a.exactness.index);
    if (byExactness != 0) return byExactness;
    final byCorrect = b.correct.compareTo(a.correct);
    if (byCorrect != 0) return byCorrect;
    return replyMs(a.speed!).compareTo(replyMs(b.speed!));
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
      // With everything a chat can need: a backend whose photo part cannot
      // load would fail at the first photo.
      load = await _engine.ensureLoaded(spec, path, backend, photos: true);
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
