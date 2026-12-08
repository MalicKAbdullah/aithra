import 'dart:async';

import 'package:flutter/foundation.dart';

import '../platform/native.dart';
import 'catalog.dart';
import 'device_fit.dart';
import 'download_state.dart';
import 'import_candidate.dart';

/// Model files on the phone and their downloads. Downloads run in Android's
/// DownloadManager, so they continue with the app closed; this class only
/// polls their progress while one is active.
class ModelManager extends ChangeNotifier {
  ModelManager(this._native, {required this.runsLlama}) {
    _native.eventsOf('import').listen((e) {
      final total = e['total']! as int;
      importProgress = total > 0 ? (e['copied']! as int) / total : null;
      notifyListeners();
    });
  }

  final NativeBridge _native;

  /// False on CPUs without the Arm instructions llama.cpp is built for.
  final bool runsLlama;
  List<LocalFile> _files = const [];
  List<DownloadRecord> _downloads = const [];
  Timer? _poll;
  int freeBytes = 0;
  bool loaded = false;

  /// Non-null while a model file is being imported (0..1).
  double? importProgress;
  bool importing = false;

  ModelAvailability availability(ModelSpec spec) =>
      spec.runtime == Runtime.llamacpp && !runsLlama
      ? const Unsupported(
          "This phone's processor lacks the instructions llama.cpp needs",
        )
      : availabilityOf(spec, _files, _downloads);

  /// Imported model files: those in `imported/`, and model files from
  /// before imports had their own folder that are not catalog files. A file
  /// that cannot be read is left out (see [unreadable]).
  Iterable<LocalFile> get _importedFiles => _files.where(
    (f) =>
        f.name.startsWith('imported/') ||
        (!catalog.any((m) => m.fileName == f.name) &&
            f.name != embeddingModel.fileName &&
            (f.name.endsWith('.litertlm') || f.name.endsWith('.gguf'))),
  );

  List<ModelSpec> get importedModels => [
    for (final f in _importedFiles)
      if (f.problem == null)
        ModelSpec.imported(
          f.name,
          f.size,
          meta: f.meta,
          facts: f.info,
          availRamMb: availRamMb,
        ),
  ];

  /// Imported files that cannot be used, with why.
  List<({String name, String problem})> get unreadable => [
    for (final f in _importedFiles)
      if (f.problem case final p?) (name: f.name, problem: p),
  ];

  LocalFile? unreadableFile(String name) =>
      _files.where((f) => f.name == name).firstOrNull;

  /// The catalog as the files on the phone describe it: a downloaded
  /// bundle's real context, sampler settings and thinking support.
  List<ModelSpec> get catalogModels => [
    for (final m in catalog)
      if (_files.where((f) => f.name == m.fileName).firstOrNull?.info
          case final facts?)
        m.withFacts(facts, availRamMb: availRamMb)
      else
        m,
  ];

  List<ModelSpec> get allModels => [...catalogModels, ...importedModels];

  ModelSpec? byId(String? id) =>
      id == null ? null : allModels.where((m) => m.id == id).firstOrNull;

  List<ModelSpec> get readyModels => [
    for (final m in allModels)
      if (availability(m) is Ready) m,
  ];

  String? pathOf(ModelSpec spec) => switch (availability(spec)) {
    Ready(:final path) => path,
    _ => null,
  };

  /// Whether [spec]'s file is on the phone, whatever its state.
  bool onDisk(ModelSpec spec) => _files.any((f) => f.name == spec.fileName);

  int sizeOf(ModelSpec spec) =>
      _files.where((f) => f.name == spec.fileName).firstOrNull?.size ??
      spec.sizeBytes;

  int get usedBytes => _files.fold(0, (sum, f) => sum + f.size);

  Future<void> refresh() async {
    final results = await Future.wait([
      _native.listModelFiles(),
      _native.queryDownloads(),
      _native.storageInfo(),
    ]);
    _files = [
      for (final m in results[0] as List<Map<String, Object?>>)
        LocalFile.fromMap(m),
    ];
    _downloads = [
      for (final m in results[1] as List<Map<String, Object?>>)
        DownloadRecord.fromMap(m),
    ];
    freeBytes = (results[2] as Map<String, Object?>)['freeBytes']! as int;
    loaded = true;
    notifyListeners();
    final active = _downloads.any((d) => d.isActive);
    if (active && _poll == null) {
      _poll = Timer.periodic(
        const Duration(milliseconds: 800),
        (_) => refresh(),
      );
    } else if (!active) {
      _poll?.cancel();
      _poll = null;
    }
  }

  final Set<String> _starting = {};

  /// A download of [spec] is being started (the button stays disabled).
  bool starting(ModelSpec spec) => _starting.contains(spec.id);

  /// Starts downloading [spec]; a second call while one runs returns it.
  /// Throws when it cannot start (not enough free space).
  Future<void> download(ModelSpec spec) async {
    if (!_starting.add(spec.id)) return;
    notifyListeners();
    try {
      await _start(spec);
    } finally {
      _starting.remove(spec.id);
      notifyListeners();
    }
  }

  Future<void> _start(ModelSpec spec) async {
    await _native.startDownload(
      url: spec.url,
      fileName: spec.fileName,
      title: 'Aithra · ${spec.name}',
      size: spec.sizeBytes,
      sha256: spec.sha256!,
    );
    await refresh();
  }

  Future<void> cancelDownload(ModelSpec spec) async {
    final a = availability(spec);
    if (a is Downloading) await _native.removeDownload(a.downloadId);
    await refresh();
  }

  Future<void> delete(ModelSpec spec) async {
    for (final d in _downloads.where((d) => d.fileName == spec.fileName)) {
      await _native.removeDownload(d.id);
    }
    for (final f in _files.where((f) => f.name == spec.fileName)) {
      await _native.deleteFile(f.path);
    }
    await refresh();
  }

  /// The phone's RAM and the memory free as of the last [loadDevice].
  int? totalRamMb;
  int? availRamMb;

  /// The model to offer first on this phone; null until [loadDevice] knows
  /// its memory, and when no catalog model fits it.
  ModelSpec? get recommended => switch ((totalRamMb, availRamMb)) {
    (final total?, final free?) => recommendFor(
      totalRamMb: total,
      availRamMb: free,
    ),
    _ => null,
  };

  /// Reads the phone's RAM and what is free now; with [again], also when it
  /// has been read before (free memory moves).
  Future<void> loadDevice({bool again = false}) async {
    if (totalRamMb != null && !again) return;
    final info = await _native.deviceInfo();
    totalRamMb = info['totalRamMb']! as int;
    availRamMb = info['availRamMb']! as int;
    notifyListeners();
  }

  /// Lets the user pick a model file and says what it is, without copying
  /// it; null when the picker was dismissed. See [ImportCandidate].
  Future<ImportCandidate?> pick() async {
    await loadDevice();
    final m = await _native.pickModelFile();
    return m == null ? null : ImportCandidate.from(m, totalRamMb!, availRamMb!);
  }

  /// Copies the file [pick] chose and returns the imported model.
  Future<ModelSpec?> import(ImportCandidate candidate) async {
    importing = true;
    importProgress = null;
    notifyListeners();
    try {
      final path = await _native.importPickedModel();
      await refresh();
      final name = path.split('/').last;
      return allModels.where((m) => m.fileName == name).firstOrNull;
    } finally {
      importing = false;
      importProgress = null;
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }
}
