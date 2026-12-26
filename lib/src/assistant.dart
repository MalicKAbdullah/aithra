import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'calibration/calibration.dart';
import 'calibration/context_cost.dart';
import 'calibration/context_meter.dart';
import 'calibration/correctness.dart';
import 'chat/context_builder.dart';
import 'data/settings_store.dart';
import 'engine/engine_service.dart';
import 'models/catalog.dart';
import 'models/download_state.dart';
import 'platform/native.dart' show EngineTurn;
import 'models/model_manager.dart';

/// Calibration progress for the UI.
class CalibrationStatus {
  const CalibrationStatus(
    this.model,
    this.done,
    this.total,
    this.label, {
    this.givesWay = false,
  });

  final ModelSpec model;
  final int done;
  final int total;
  final String label;

  /// Whether a reply may start meanwhile, which stops it.
  final bool givesWay;
}

/// Decides which model and backend answer the user, tunes new models to the
/// phone (auto-calibration), and keeps the engine warm: loaded in the
/// background after first frame, released after a long time in background.
/// What context the phone can hold is measured during warm-up, never while
/// a reply waits.
class Assistant extends ChangeNotifier with WidgetsBindingObserver {
  Assistant({
    required this.engine,
    required this.models,
    required this.settings,
    this.tunes = true,
  }) {
    models.addListener(_onModelsChanged);
    WidgetsBinding.instance.addObserver(this);
  }

  final EngineService engine;
  final ModelManager models;
  final SettingsStore settings;

  /// Whether a model without a calibration is tuned on its own. The Ask
  /// sheet does not: tuning takes minutes and belongs to the app.
  final bool tunes;

  static const Duration releaseAfter = Duration(minutes: 5);

  CalibrationStatus? calibrating;
  Future<void>? _calibration;
  Timer? _releaseTimer;

  /// The selected model if it is on the phone, else the first one that is.
  ModelSpec? get activeModel {
    final selected = models.byId(settings.selectedModelId);
    if (selected != null && models.availability(selected) is Ready) {
      return selected;
    }
    final ready = models.readyModels;
    return ready.isEmpty ? null : ready.first;
  }

  /// A calibration that still matches the model file on disk.
  Calibration? calibrationFor(ModelSpec spec) {
    final c = settings.calibrations[spec.id];
    return c != null && c.fileSize == models.sizeOf(spec) ? c : null;
  }

  /// The highest prompt tokens per UTF-8 byte measured for [spec], in
  /// calibration's speed run or in any chat turn since; null when none was.
  double? measuredRatio(ModelSpec spec) {
    final seen = [
      ?settings.tokensPerByte[spec.id],
      for (final r in [...?calibrationFor(spec)?.results])
        if (r.speed?.promptTokens case final tokens?)
          tokens / utf8.encode(speedPrompt).length,
    ];
    return seen.isEmpty ? null : seen.reduce((a, b) => a > b ? a : b);
  }

  /// Prompt tokens per UTF-8 byte for [spec] on a runtime without a
  /// tokenizer: the measured ratio, or the byte bound before anything was
  /// measured.
  double tokensPerByte(ModelSpec spec) =>
      measuredRatio(spec) ?? byteBoundTokensPerByte;

  /// Whether a prompt-tokens-per-byte ratio was measured for [spec], in
  /// calibration or a chat, rather than assumed.
  bool hasMeasuredRatio(ModelSpec spec) => measuredRatio(spec) != null;

  /// Measures [spec]'s tokens per byte on [prompt], the system message about
  /// to be used, with a one-token greedy run, so the first reply plans its
  /// context on a real count instead of the byte bound.
  Future<void> measureRatio(ModelSpec spec, String prompt) async {
    const probe = 'Hi';
    final turns = [
      EngineTurn('system', prompt),
      const EngineTurn('user', probe),
    ];
    final g = engine.generate(turns, maxTokens: 1, temperature: 0);
    await g.text.drain<void>();
    final m = await g.done;
    final tokens = m.promptTokens;
    if (tokens != null) {
      final bytes = utf8.encode(prompt).length + utf8.encode(probe).length;
      await observeTokensPerByte(spec, tokens / bytes);
    }
  }

  /// Records the ratio a chat turn showed when it is the highest so far.
  Future<void> observeTokensPerByte(ModelSpec spec, double ratio) {
    final seen = measuredRatio(spec);
    return seen == null || ratio > seen
        ? settings.putTokensPerByte(spec.id, ratio)
        : Future.value();
  }

  BackendOption? backendFor(ModelSpec spec) {
    final id = calibrationFor(spec)?.chosenBackend;
    return id == null ? null : BackendOption.byId(id);
  }

  void _onModelsChanged() {
    if (!models.loaded) return;
    final m = activeModel;
    if (tunes &&
        m != null &&
        calibrationFor(m) == null &&
        _calibration == null) {
      unawaited(calibrate(m));
    }
    notifyListeners();
  }

  /// Runs calibration for [spec] in the background and remembers the result.
  Future<void> calibrate(ModelSpec spec) {
    final existing = _calibration;
    if (existing != null) return existing;
    final path = models.pathOf(spec);
    if (path == null) return Future.value();
    final run = () async {
      try {
        final result = await CalibrationRunner(engine).run(
          spec,
          path,
          models.sizeOf(spec),
          onProgress: (done, total, label) {
            calibrating = CalibrationStatus(spec, done, total, label);
            notifyListeners();
          },
        );
        if (result != null) await settings.putCalibration(result);
      } finally {
        calibrating = null;
        _calibration = null;
        notifyListeners();
      }
      // The tuned model's context is measured next, in the idle slot.
      warmUp();
    }();
    _calibration = run;
    return run;
  }

  /// How the loaded model's context was sized, for the reply log:
  /// `measured` (ContextCost), `engine` (the size the engine picks, before
  /// a measurement exists) or `file` (the file allows no other).
  String contextSizing = 'engine';

  Map<String, String>? _runtimes;
  DateTime? _lastKill;
  bool _killRead = false;

  /// The version of the engine runtime that loads [spec].
  Future<String> _runtimeVersion(ModelSpec spec) async {
    final runtimes = _runtimes ??= Map<String, String>.from(
      (await engine.native.deviceInfo())['runtimeVersions']! as Map,
    );
    return runtimes[spec.runtime.name]!;
  }

  Future<DateTime?> _lowMemoryKill() async {
    if (!_killRead) {
      _lastKill = await engine.native.lastLowMemoryKill();
      _killRead = true;
    }
    return _lastKill;
  }

  /// The stored cost of [spec] on [backend] while it still holds: measured
  /// with this file, backend and engine runtime version, and the app has
  /// not been killed for low memory since.
  Future<ContextCost?> _costFor(ModelSpec spec, BackendOption backend) async {
    final cost = settings.contextCosts[(spec.id, backend.id)];
    if (cost == null) return null;
    final killed = await _lowMemoryKill();
    final holds =
        cost.measures(
          fileSize: models.sizeOf(spec),
          backendId: backend.id,
          runtimeVersion: await _runtimeVersion(spec),
        ) &&
        (killed == null ||
            killed == settings.measuringDeath ||
            killed.isBefore(cost.measuredAt));
    return holds ? cost : null;
  }

  /// The backend of [spec] to measure next at the size it loads with, or null
  /// when all that may answer were. Each is measured once for a model file;
  /// only the one in use again, when the size it can hold is in doubt.
  Future<BackendOption?> _nextToMeasure(ModelSpec spec) async {
    final calibration = calibrationFor(spec);
    if (!tunes || calibration == null) return null;
    for (final r in calibration.contenders) {
      final backend = BackendOption.byId(r.backendId);
      final run = r.sized;
      if (run == null) return backend;
      if (!spec.sizable || r.backendId != calibration.chosenBackend) continue;
      final cost = await _costFor(spec, backend);
      final tokens = cost?.contextTokens(limit: spec.contextLimit!);
      if (tokens != run.contextTokens) return backend;
    }
    return null;
  }

  /// [spec] with the context this phone measured it can hold on
  /// [backend], or as the engine picks it while there is no measurement.
  Future<ModelSpec> _sized(ModelSpec spec, BackendOption backend) async {
    if (!spec.sizable) {
      contextSizing = 'file';
      return spec;
    }
    final cost = await _costFor(spec, backend);
    if (cost == null) {
      contextSizing = 'engine';
      return spec;
    }
    contextSizing = 'measured';
    return spec.withContext(cost.contextTokens(limit: spec.contextLimit!));
  }

  /// The context measurement in progress, which a reply cancels.
  ContextMeter? _meter;

  /// Counts the times warm-up left the model loaded with nothing running:
  /// the moments to prepare work ahead of the next reply.
  final ValueNotifier<int> warm = ValueNotifier(0);

  /// Whether the model is loaded and nothing (a reply, tuning, a context
  /// measurement) is using the engine.
  bool get idle =>
      engine.lastLoad != null &&
      !engine.replying &&
      _calibration == null &&
      _meter == null;

  /// [BackendResult.checkTokensPerByte] of [backend], which loaded and ran
  /// in [spec]'s calibration, or it would not be asked anything again.
  double _checkRatio(ModelSpec spec, BackendOption backend) => calibrationFor(
    spec,
  )!.results.firstWhere((r) => r.backendId == backend.id).checkTokensPerByte!;

  /// Costs whose size was not yet checked, kept for the next try when a reply
  /// or a warm phone came between.
  final Map<(String, String), ContextCost> _unchecked = {};

  /// Measures [backend] at the size it loads [spec] with (ContextMeter) and
  /// keeps its speed, its exactness and that size in [spec]'s calibration,
  /// which picks again from them. False when a reply, Android or heat stopped
  /// it.
  Future<bool> _measure(
    ModelSpec spec,
    String path,
    BackendOption backend,
  ) async {
    calibrating = CalibrationStatus(spec, 0, 1, backend.label, givesWay: true);
    notifyListeners();
    final releases = engine.releases;
    final meter = _meter = ContextMeter(engine);
    final key = (spec.id, backend.id);
    await settings.update(
      (s) => s.measuring = (
        modelId: spec.id,
        backendId: backend.id,
        startedAt: DateTime.now(),
      ),
    );
    try {
      var sized = spec;
      ContextCost? cost;
      if (spec.sizable) {
        cost = await _costFor(spec, backend) ?? _unchecked[key];
        cost ??= await meter.cost(
          spec,
          path,
          backend,
          fileSize: models.sizeOf(spec),
          runtimeVersion: await _runtimeVersion(spec),
          tokensPerByte: _checkRatio(spec, backend),
          limit: spec.contextLimit!,
        );
        if (cost == null || engine.releases != releases) return false;
        _unchecked[key] = cost;
        sized = spec.withContext(cost.contextTokens(limit: spec.contextLimit!));
        if (!await engine.native.unthrottled()) return false;
      }
      final found = await meter.atSize(
        sized,
        path,
        backend,
        tokensPerByte: _checkRatio(spec, backend),
      );
      if (found == null || engine.releases != releases) return false;
      _unchecked.remove(key);
      // A size is kept once the output there was checked.
      if (cost != null && LengthCheck.of(backend).passes(found.answer)) {
        await settings.putContextCost(cost);
      }
      await settings.putCalibration(
        calibrationFor(spec)!.measured(backend.id, found.answer, found.run),
      );
      return true;
    } on PlatformException catch (e) {
      if (engine.releases != releases) return false;
      await _holdsLess(spec, backend, e.message ?? e.code);
      return true;
    } finally {
      _meter = null;
      await settings.update((s) => s.measuring = null);
    }
  }

  /// Records that [backend] failed for [reason] while it was measured. It is
  /// next tried at the size it was tuned with, and when it fails there too it
  /// does not run [spec] on this phone.
  Future<void> _holdsLess(
    ModelSpec spec,
    BackendOption backend,
    String reason,
  ) async {
    _unchecked.remove((spec.id, backend.id));
    final cost = await _costFor(spec, backend);
    final smallest =
        !spec.sizable ||
        cost?.contextTokens(limit: spec.contextLimit!) == spec.contextTokens;
    if (smallest) {
      await settings.putCalibration(
        calibrationFor(spec)!.withError(backend.id, reason),
      );
    } else {
      await settings.putContextCost(
        ContextCost.held(
          modelId: spec.id,
          fileSize: models.sizeOf(spec),
          backendId: backend.id,
          runtimeVersion: await _runtimeVersion(spec),
          tokens: spec.contextTokens,
        ),
      );
    }
  }

  /// Settles a measurement of [spec] that ended together with the app. Only
  /// a crash or a low-memory kill counts against the backend.
  Future<void> _settleDeath(ModelSpec spec) async {
    final test = settings.measuring;
    if (_meter != null || test == null || test.modelId != spec.id) return;
    final died = await engine.native.lastDeath();
    final itsOwn = died != null && !died.isBefore(test.startedAt);
    await settings.update((s) {
      s.measuring = null;
      if (itsOwn) s.measuringDeath = died;
    });
    if (itsOwn && calibrationFor(spec) != null) {
      await _holdsLess(
        spec,
        BackendOption.byId(test.backendId),
        'Aithra closed while testing it',
      );
    }
  }

  /// Runs [_measure] in the tuning slot, which must be free.
  Future<bool> _measureInSlot(ModelSpec spec, BackendOption backend) {
    final run = () async {
      try {
        return await _measure(spec, models.pathOf(spec)!, backend);
      } finally {
        calibrating = null;
        _calibration = null;
        notifyListeners();
      }
    }();
    _calibration = run;
    return run;
  }

  /// How often a phone too warm to measure, or in Battery Saver, is looked
  /// at again.
  static const Duration _recheck = Duration(minutes: 1);
  Timer? _recheckTimer;

  /// Why no backend of [spec] could run it on this phone, from its stored
  /// calibration; null when one could or it has not been tuned.
  String? loadFailure(ModelSpec spec) {
    final c = calibrationFor(spec);
    if (c == null || c.chosenBackend != null) return null;
    // No chosen backend means every backend tried reported an error.
    return c.results.map((r) => r.error).nonNulls.first;
  }

  /// Loads the active model on its chosen backend, tuning it first when it
  /// has not been tuned. Returns null when there is no model on the phone;
  /// throws when the model cannot run here. A context measurement in
  /// progress is cancelled: the model loads with the measured context when
  /// one exists and as the engine picks it otherwise.
  Future<(ModelSpec, BackendOption)?> prepare() async {
    _meter?.cancel();
    if (_calibration != null) await _calibration;
    final spec = activeModel;
    if (spec == null) return null;
    final path = models.pathOf(spec)!;
    if (calibrationFor(spec) == null) await calibrate(spec);
    if (calibrationFor(spec) == null) {
      throw StateError(
        'Tuning ${spec.name} for this phone was interrupted. Try again.',
      );
    }
    await _settleDeath(spec);
    final backend = backendFor(spec);
    if (backend == null) {
      throw StateError(
        '${spec.name} cannot run on this phone: ${loadFailure(spec)}. '
        'You can tune it again in Models.',
      );
    }
    final sized = await _sized(spec, backend);
    if (engine.isLoaded(spec, backend) &&
        engine.lastLoad?.spec.contextTokens != sized.contextTokens) {
      await engine.release();
    }
    try {
      await engine.ensureLoaded(sized, path, backend);
    } catch (_) {
      // A measured size that no longer loads is measured again.
      if (contextSizing == 'measured') {
        await settings.dropContextCost(spec.id, backend.id);
      }
      rethrow;
    }
    return (sized, backend);
  }

  /// Loads the model ahead of the first message, ignoring failures (they
  /// surface when the user sends). First measures the backends that need it
  /// ([_nextToMeasure]) while the phone is neither warm nor in Battery Saver;
  /// a reply that arrives meanwhile cancels it (see [prepare]) and the next
  /// warm-up runs it again.
  void warmUp() {
    _recheckTimer?.cancel();
    final spec = activeModel;
    if (spec == null || _calibration != null || engine.replying) return;
    if (backendFor(spec) == null) return;
    unawaited(
      () async {
        await _settleDeath(spec);
        while (_calibration == null && !engine.replying) {
          final next = await _nextToMeasure(spec);
          if (next == null) break;
          final ready = await engine.native.unthrottled();
          if (_calibration != null || engine.replying) break;
          if (!ready || !await _measureInSlot(spec, next)) {
            _recheckLater();
            break;
          }
        }
        // Loads at the size just measured, or as the engine picks it.
        if (!engine.replying) {
          await prepare();
          warm.value++;
        }
      }().then((_) {}, onError: (_) {}),
    );
  }

  /// Measures what is left once the phone allows it, as long as the app
  /// stays in front.
  void _recheckLater() {
    _recheckTimer?.cancel();
    _recheckTimer = Timer(_recheck, () async {
      if (engine.replying || await engine.native.unthrottled()) {
        warmUp();
      } else {
        _recheckLater();
      }
    });
  }

  bool _embedderHeld = false;

  /// Keeps the embedding model loaded while the user writes a message, so
  /// the reply's lookups (recall, memories, tools, documents) do not wait
  /// for it to load. Without the model on the phone there is nothing to
  /// hold.
  void holdEmbedder() {
    final path = models.pathOf(embeddingModel);
    if (path == null || _embedderHeld) return;
    _embedderHeld = true;
    // A model that cannot load reports it when a lookup uses it.
    unawaited(engine.native.holdEmbedder(path).then((_) {}, onError: (_) {}));
  }

  /// Ends [holdEmbedder]: the model is freed after its idle time.
  void unholdEmbedder() {
    if (!_embedderHeld) return;
    _embedderHeld = false;
    unawaited(engine.native.unholdEmbedder());
  }

  Future<void> select(ModelSpec spec) async {
    await settings.update((s) => s.selectedModelId = spec.id);
    if (calibrationFor(spec) == null) {
      unawaited(calibrate(spec));
    } else {
      warmUp();
    }
    notifyListeners();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      // A process Android may freeze measures nothing.
      _meter?.cancel();
      _recheckTimer?.cancel();
      _releaseTimer?.cancel();
      _releaseTimer = Timer(releaseAfter, () {
        if (_calibration == null) unawaited(engine.release());
      });
    } else if (state == AppLifecycleState.resumed) {
      _releaseTimer?.cancel();
      unawaited(models.refresh());
      // A frozen process runs its overdue release timer on thaw, possibly
      // just before this event; loading again now has the model back
      // before the user's next message.
      warmUp();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    models.removeListener(_onModelsChanged);
    _recheckTimer?.cancel();
    super.dispose();
  }
}
