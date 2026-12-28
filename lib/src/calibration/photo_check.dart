import 'dart:async';

import 'package:flutter/services.dart';

import '../engine/engine_service.dart';
import '../models/catalog.dart';
import '../platform/native.dart' show EngineTurn;
import 'correctness.dart';

/// Whether the GPU reads photos for a model that writes on the CPU, as
/// [PhotoCheck] found it on this phone.
class PhotoVerdict {
  const PhotoVerdict({
    required this.modelId,
    required this.fileSize,
    required this.runtimeVersion,
    required this.systemBuild,
    required this.begunAt,
    this.onGpu,
  });

  factory PhotoVerdict.fromJson(Map<String, Object?> j) => PhotoVerdict(
    modelId: j['modelId']! as String,
    fileSize: j['fileSize']! as int,
    runtimeVersion: j['runtime']! as String,
    systemBuild: j['system']! as String,
    begunAt: DateTime.fromMillisecondsSinceEpoch(j['begunAt']! as int),
    onGpu: j['onGpu'] as bool?,
  );

  final String modelId;

  /// The model file, engine runtime and Android build it was found with. A
  /// system update can replace the GPU driver, so each of them voids it.
  final int fileSize;
  final String runtimeVersion;
  final String systemBuild;

  /// When the check began.
  final DateTime begunAt;

  /// Null while the check runs. It is stored so before the first picture is
  /// read, because a graphics driver can take the whole app down with it: a
  /// start that finds it still null knows the check never came to an end.
  final bool? onGpu;

  PhotoVerdict ended({required bool onGpu}) => PhotoVerdict(
    modelId: modelId,
    fileSize: fileSize,
    runtimeVersion: runtimeVersion,
    systemBuild: systemBuild,
    begunAt: begunAt,
    onGpu: onGpu,
  );

  bool holds({
    required int fileSize,
    required String runtimeVersion,
    required String systemBuild,
  }) =>
      this.fileSize == fileSize &&
      this.runtimeVersion == runtimeVersion &&
      this.systemBuild == systemBuild;

  Map<String, Object?> toJson() => {
    'modelId': modelId,
    'fileSize': fileSize,
    'runtime': runtimeVersion,
    'system': systemBuild,
    'begunAt': begunAt.millisecondsSinceEpoch,
    'onGpu': onGpu,
  };
}

/// Reads one picture of numbers with the photo part of a model on the CPU,
/// then on the GPU, while the model writes on the CPU.
class PhotoCheck {
  PhotoCheck(this._engine);

  final EngineService _engine;
  bool _cancelled = false;
  Generation? _running;

  /// Stops the check, and what was asked for gives null.
  void cancel() {
    _cancelled = true;
    if (_running case final g?) unawaited(g.cancel());
  }

  /// Whether the GPU copied every digit of [copyCodes], both times it was
  /// asked, and began to answer sooner than the CPU. Null when [cancel]
  /// stopped it. Throws a [PlatformException] when not even the CPU could
  /// read the picture.
  Future<bool?> gpuReadsBetter(ModelSpec spec, String path) async {
    final picture = (await rootBundle.load(
      'assets/locker_codes.jpg',
    )).buffer.asUint8List();
    final cpu = await _read(spec, path, BackendOption.cpu, picture);
    if (cpu == null) return null;
    try {
      // The first picture also waits for the driver to build its programs,
      // which later loads take from the cache, so the second one is timed.
      final first = await _read(
        spec,
        path,
        BackendOption.cpuGpuPhotos,
        picture,
      );
      if (first == null) return null;
      if (!copiedExactly(first.answer)) return false;
      final again = (await _read(
        spec,
        path,
        BackendOption.cpuGpuPhotos,
        picture,
      ));
      if (again == null) return null;
      return copiedExactly(again.answer) && again.firstWord < cpu.firstWord;
    } on PlatformException {
      // The GPU cannot run this part of the model.
      return _cancelled ? null : false;
    }
  }

  Future<({String answer, Duration firstWord})?> _read(
    ModelSpec spec,
    String path,
    BackendOption backend,
    Uint8List picture,
  ) async {
    if (_cancelled) return null;
    await _engine.ensureLoaded(spec, path, backend, photos: true);
    if (_cancelled) return null;
    final clock = Stopwatch()..start();
    final g = _running = _engine.generate(
      [
        EngineTurn('user', copyPicturePrompt, [picture]),
      ],
      maxTokens: copyMaxTokens,
      temperature: 0,
    );
    Duration? firstWord;
    final answer = StringBuffer();
    await for (final text in g.text) {
      firstWord ??= clock.elapsed;
      answer.write(text);
    }
    await g.done;
    _running = null;
    if (_cancelled || g.cancelled) return null;
    return (answer: '$answer', firstWord: firstWord ?? clock.elapsed);
  }
}
