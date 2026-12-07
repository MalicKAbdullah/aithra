import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../assistant.dart';
import '../docs/doc_preparer.dart';
import '../docs/documents.dart';
import '../models/catalog.dart';
import '../platform/native.dart';

/// Keeps the library's index current: finds new, changed and removed files
/// in each folder, then reads each pending file through the attachment
/// pipeline (native extraction and storage, then [DocPreparer] for scanned
/// pages and embeddings). It works only while housekeeping is allowed (app
/// on screen, no reply running), one file at a time, and carries on from
/// what is stored: native code records every file's state, so an
/// interrupted run resumes at the next pending file and a file already
/// indexed is never read again.
class LibraryIndexer extends ChangeNotifier {
  LibraryIndexer({
    required NativeBridge native,
    required Assistant assistant,
    required DocPreparer preparer,
  }) : _native = native,
       _assistant = assistant,
       _preparer = preparer;

  final NativeBridge _native;
  final Assistant _assistant;
  final DocPreparer _preparer;

  /// How many folders the library has; known once the first run has asked.
  int get folderCount => _folderCount;
  int _folderCount = 0;

  /// Whether a run is in progress.
  bool get running => _running;
  bool _running = false;

  /// The file being read, while one is.
  String? get current => _current;
  String? _current;

  /// Why the last run stopped early, by folder id.
  final Map<String, String> scanFailures = {};

  /// Folders whose listing is waiting for its turn or in progress.
  final Set<String> scanning = {};

  final Set<String> _toScan = {};
  final Set<String> _retryFailed = {};
  bool _lastCallFailed = false;
  bool _hadEmbedder = false;
  bool _again = false;

  /// Library files read since the app started.
  int get indexedThisRun => _indexed;
  int _indexed = 0;

  /// Starts a run unless one is going; a request made during a run makes it
  /// look again before it ends. With [scanAll] every folder is listed first
  /// (the app was closed meanwhile; files may have changed).
  Future<void> kick({bool scanAll = false}) async {
    if (scanAll) {
      final ids = await _folderIds();
      _folderCount = ids.length;
      _toScan.addAll(ids);
      notifyListeners();
    }
    if (_running) {
      _again = true;
      return;
    }
    _running = true;
    notifyListeners();
    try {
      do {
        _again = false;
        await _run();
      } while (_again);
    } finally {
      _running = false;
      _current = null;
      notifyListeners();
    }
  }

  /// The embedding model arrived: documents waiting for it can be embedded.
  void embedderMayHaveArrived() {
    final has = _assistant.models.pathOf(embeddingModel) != null;
    final arrived = has && !_hadEmbedder;
    _hadEmbedder = has;
    if (arrived) unawaited(kick());
  }

  /// Lists [folderId] again, and with [retryFailed] tries the files that
  /// failed once more.
  Future<void> rescan(String folderId, {bool retryFailed = false}) {
    _toScan.add(folderId);
    if (retryFailed) _retryFailed.add(folderId);
    return kick();
  }

  /// Asks for a folder and starts indexing it; false when none was picked.
  Future<bool> addFolder() async {
    final id = await _native.pickLibraryFolder();
    if (id == null) return false;
    _folderCount = (await _folderIds()).length;
    _toScan.add(id);
    unawaited(kick());
    return true;
  }

  Future<void> removeFolder(String folderId) async {
    _toScan.remove(folderId);
    await _native.removeLibraryFolder(folderId);
    _folderCount = (await _folderIds()).length;
    notifyListeners();
  }

  Future<List<String>> _folderIds() async => [
    for (final f in await _native.libraryFolders()) f['id']! as String,
  ];

  Future<void> _run() async {
    final engine = _assistant.engine;
    _hadEmbedder = _assistant.models.pathOf(embeddingModel) != null;
    while (true) {
      await engine.whenHousekeepingAllowed();
      if (_toScan.isNotEmpty) {
        final id = _toScan.first;
        scanning.add(id);
        notifyListeners();
        try {
          await _native.scanLibraryFolder(
            id,
            retryFailed: _retryFailed.remove(id),
          );
          scanFailures.remove(id);
        } on PlatformException catch (e) {
          scanFailures[id] = e.message ?? e.code;
        } finally {
          _toScan.remove(id);
          scanning.remove(id);
          notifyListeners();
        }
        continue;
      }
      final Map<String, Object?>? next;
      try {
        next = await _native.indexNextLibraryFile();
      } on PlatformException {
        // Native marks a file it cannot read as failed before it answers
        // (see LibraryStore.index), so the run goes on with the next one.
        // Failing again straight away means no file was marked: the store
        // itself is failing, and going on would meet the same file forever.
        if (_lastCallFailed) rethrow;
        _lastCallFailed = true;
        continue;
      }
      _lastCallFailed = false;
      if (next == null) break;
      _current = next['name']! as String;
      notifyListeners();
      if (next['document'] case final Map<Object?, Object?> row) {
        _indexed++;
        await _prepare(DocInfo.fromMap(Map<String, Object?>.from(row)));
      }
    }
    await _prepareStored();
  }

  /// Reads scanned pages and embeds passages of [doc] (see [DocPreparer]).
  Future<void> _prepare(DocInfo doc) async {
    _preparer.prepare(doc);
    await _preparer.idle;
    notifyListeners();
  }

  /// Gets documents indexed in an earlier run, but left without their
  /// embeddings or page readings (the app closed, or the model was not on
  /// the phone yet), ready. Moves on past a document the preparer could not
  /// finish.
  Future<void> _prepareStored() async {
    var cursor = 0;
    while (true) {
      final next = await _native.nextUnpreparedLibraryDocument(
        cursor,
        withPassages: _assistant.models.pathOf(embeddingModel) != null,
      );
      if (next == null) return;
      cursor = next['cursor']! as int;
      _current = null;
      await _prepare(
        DocInfo.fromMap(
          Map<String, Object?>.from(next['document']! as Map<Object?, Object?>),
        ),
      );
    }
  }
}
