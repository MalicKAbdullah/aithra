import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'calibration/calibration.dart';
import 'calibration/correctness.dart';
import 'calibration/photo_check.dart';
import 'chat/context_builder.dart';
import 'data/settings_store.dart';
import 'engine/engine_service.dart';
import 'models/catalog.dart';
import 'models/device_fit.dart';
import 'models/download_state.dart';
import 'models/phone_files.dart';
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

  /// What leaving the app does to it (see CalibrationRunner).
  static const String ifLeft =
      'If you leave Aithra, this test starts again when you come back.';
}

/// Decides which model and backend answer the user, tunes new models to the
/// phone (auto-calibration), and keeps the engine warm: loaded after the
/// first frame and again whenever the user comes back, as native code frees
/// it once they have left (Replies.kt).
class Assistant extends ChangeNotifier with WidgetsBindingObserver {
  Assistant({
    required this.engine,
    required this.models,
    required this.settings,
    this.tunes = true,
  }) {
    models.addListener(_onModelsChanged);
    WidgetsBinding.instance.addObserver(this);
    _hidden = engine.hidden.listen((_) => _embedderHeld = false);
  }

  final EngineService engine;
  final ModelManager models;
  final SettingsStore settings;

  /// Whether a model without a calibration is tuned on its own. The Ask
  /// sheet does not: tuning takes minutes and belongs to the app.
  final bool tunes;

  late final StreamSubscription<void> _hidden;

  CalibrationStatus? calibrating;
  Future<void>? _calibration;

  /// The selected model if it is on the phone, else the first one that is.
  ModelSpec? get activeModel {
    final selected = models.byId(settings.selectedModelId);
    if (selected != null && models.availability(selected) is Ready) {
      return selected;
    }
    final ready = models.readyModels;
    return ready.isEmpty ? null : ready.first;
  }

  /// Which catalog files are for this phone; null until its GPU is known.
  PhoneFiles? get files => switch (models.gpu) {
    final gpu? => PhoneFiles(gpu: gpu, failed: (m) => loadFailure(m) != null),
    null => null,
  };

  /// The model to offer first on this phone; null until its memory is known,
  /// and when none fits it.
  ModelSpec? get recommended =>
      switch ((files, models.totalRamMb, models.availRamMb)) {
        (final files?, final total?, final free?) => recommendFor(
          files.chat,
          totalRamMb: total,
          availRamMb: free,
        ),
        _ => null,
      };

  /// A calibration that still matches the model file on disk and chose among
  /// the backends the model may run on.
  Calibration? calibrationFor(ModelSpec spec) {
    final c = settings.calibrations[spec.id];
    if (c == null || c.fileSize != models.sizeOf(spec)) return null;
    final chosen = c.chosenBackend;
    return chosen == null || spec.backends.any((b) => b.id == chosen)
        ? c
        : null;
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
  /// With [use], a model it finds a backend for becomes the one in use before
  /// any model is loaded again.
  Future<void> calibrate(ModelSpec spec, {bool use = false}) {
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
        if (use && result?.chosenBackend != null) {
          await settings.update((s) => s.selectedModelId = spec.id);
        }
      } finally {
        calibrating = null;
        _calibration = null;
        notifyListeners();
      }
      warmUp();
    }();
    _calibration = run;
    return run;
  }

  Map<String, Object?>? _device;

  Future<Map<String, Object?>> _deviceInfo() async =>
      _device ??= await engine.native.deviceInfo();

  /// The version of the engine runtime that loads [spec].
  Future<String> _runtimeVersion(ModelSpec spec) async =>
      ((await _deviceInfo())['runtimeVersions']! as Map)[spec.runtime.name]!
          as String;

  /// Whether the GPU may read [spec]'s photos while it writes on [backend]:
  /// only where a GPU ran the whole model when it was tuned, as each such
  /// load sets up the part that reads them too.
  bool _photosMayMove(ModelSpec spec, BackendOption backend) =>
      backend == BackendOption.cpu &&
      spec.vision &&
      calibrationFor(spec)!.results.any(
        (r) =>
            r.error == null &&
            (r.backendId == BackendOption.gpu.id ||
                r.backendId == BackendOption.gpuFp32.id),
      );

  /// What [PhotoCheck] found for [spec] while it still holds. A check that
  /// an earlier run of the app began and never ended is settled here: unless
  /// that run was closed in an ordinary way, the check took it down, and the
  /// GPU does not get another go.
  Future<PhotoVerdict?> _photoVerdict(ModelSpec spec) async {
    final verdict = settings.photoVerdicts[spec.id];
    if (verdict == null) return null;
    final holds = verdict.holds(
      fileSize: models.sizeOf(spec),
      runtimeVersion: await _runtimeVersion(spec),
      systemBuild: (await _deviceInfo())['systemBuild']! as String,
    );
    if (!holds || _photos != null) return null;
    if (verdict.onGpu != null) return verdict;
    // The Ask sheet lives beside the app, whose check may be running now.
    if (!tunes) return null;
    if (await engine.native.closedCleanly(verdict.begunAt)) return null;
    final settled = verdict.ended(onGpu: false);
    await settings.putPhotoVerdict(settled);
    return settled;
  }

  /// How [spec], tuned to run on [backend], is loaded: with its photos read
  /// by the GPU where that proved exact and sooner.
  Future<BackendOption> _loadedAs(
    ModelSpec spec,
    BackendOption backend,
  ) async =>
      _photosMayMove(spec, backend) &&
          (await _photoVerdict(spec))?.onGpu == true
      ? BackendOption.cpuGpuPhotos
      : backend;

  /// The photo check in progress, which a reply cancels.
  PhotoCheck? _photos;

  /// Finds out who reads [spec]'s photos and keeps it, unless a reply
  /// stopped it or Android took the model back meanwhile.
  Future<void> _checkPhotos(ModelSpec spec, String path) async {
    calibrating = CalibrationStatus(spec, 0, 1, 'photos', givesWay: true);
    notifyListeners();
    final releases = engine.releases;
    final check = _photos = PhotoCheck(engine);
    final begun = PhotoVerdict(
      modelId: spec.id,
      fileSize: models.sizeOf(spec),
      runtimeVersion: await _runtimeVersion(spec),
      systemBuild: (await _deviceInfo())['systemBuild']! as String,
      begunAt: DateTime.now(),
    );
    try {
      await settings.putPhotoVerdict(begun);
      final onGpu = await check.gpuReadsBetter(spec, path);
      if (onGpu == null || engine.releases != releases) {
        await settings.dropPhotoVerdict(spec.id);
      } else {
        await settings.putPhotoVerdict(begun.ended(onGpu: onGpu));
      }
    } on PlatformException {
      // Not even the CPU read the picture, which says nothing about the GPU.
      // The model loads as it was tuned, and a later start asks again.
      await settings.dropPhotoVerdict(spec.id);
    } finally {
      _photos = null;
    }
  }

  /// Counts the times warm-up left the model loaded with nothing running:
  /// the moments to prepare work ahead of the next reply.
  final ValueNotifier<int> warm = ValueNotifier(0);

  /// Whether the model is loaded and nothing (a reply, tuning, the photo
  /// check) is using the engine.
  bool get idle =>
      engine.status == EngineStatus.ready &&
      !engine.replying &&
      _calibration == null &&
      _photos == null;

  /// Runs [work] in the tuning slot, which a reply waits for or stops.
  Future<void> _inSlot(Future<void> Function() work) {
    final existing = _calibration;
    if (existing != null) return existing;
    final run = () async {
      try {
        await work();
      } finally {
        calibrating = null;
        _calibration = null;
        notifyListeners();
      }
    }();
    _calibration = run;
    return run;
  }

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
  /// throws when the model cannot run here.
  Future<(ModelSpec, BackendOption)?> prepare({bool photos = false}) async {
    _photos?.cancel();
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
    final tuned = backendFor(spec);
    if (tuned == null) {
      throw StateError(
        '${spec.name} cannot run on this phone: ${loadFailure(spec)}. '
        'You can tune it again in Models.',
      );
    }
    final backend = await _loadedAs(spec, tuned);
    await engine.ensureLoaded(spec, path, backend, photos: photos);
    return (spec, backend);
  }

  /// Loads the model ahead of the first message, ignoring failures (they
  /// surface when the user sends). First finds out whether the GPU should
  /// read photos ([PhotoCheck]); a reply that arrives meanwhile cancels that
  /// (see [prepare]) and the next warm-up runs it again.
  ///
  /// While a photo is on screen or being picked ([photoChats]), the part that
  /// reads them comes too: loading it while the user picks and writes keeps
  /// the reply from waiting for it.
  void warmUp() {
    final spec = activeModel;
    if (spec == null || _calibration != null || engine.replying) return;
    if (backendFor(spec) == null) return;
    unawaited(
      () async {
        final path = models.pathOf(spec)!;
        final tuned = backendFor(spec)!;
        bool free() => _calibration == null && !engine.replying;
        if (tunes &&
            _photosMayMove(spec, tuned) &&
            await _photoVerdict(spec) == null &&
            free()) {
          await _inSlot(() => _checkPhotos(spec, path));
        }
        if (!engine.replying) {
          await prepare(photos: photoChats.isNotEmpty);
          warm.value++;
        }
      }().then((_) {}, onError: (_) {}),
    );
  }

  /// What needs the part that reads photos now: the open chats that show a
  /// photo or are about to be sent one, and a photo being picked.
  final Set<Object> photoChats = {};

  bool _embedderHeld = false;

  /// Whether a message is being written.
  bool _writing = false;

  /// Keeps the embedding model loaded while the user writes a message, so
  /// the reply's lookups (recall, memories, tools, documents) do not wait
  /// for it to load. Without the model on the phone there is nothing to
  /// hold.
  void holdEmbedder() {
    _writing = true;
    final path = models.pathOf(embeddingModel);
    if (path == null || _embedderHeld) return;
    _embedderHeld = true;
    // A model that cannot load reports it when a lookup uses it.
    unawaited(engine.native.holdEmbedder(path).then((_) {}, onError: (_) {}));
  }

  /// Ends [holdEmbedder]: the model is freed after its idle time.
  void unholdEmbedder() {
    _writing = false;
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
      _photos?.cancel();
    } else if (state == AppLifecycleState.resumed) {
      unawaited(models.refresh());
      warmUp();
      if (_writing) holdEmbedder();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    models.removeListener(_onModelsChanged);
    unawaited(_hidden.cancel());
    super.dispose();
  }
}
