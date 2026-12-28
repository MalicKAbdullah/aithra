import 'dart:async';

import 'package:flutter/foundation.dart';

import '../assistant.dart';
import '../data/settings_store.dart';
import 'catalog.dart';
import 'download_state.dart';
import 'model_manager.dart';

/// Where a change of model file stands. All but the user's yes is read from
/// the files on the phone, so an interrupted change goes on where it was.
sealed class SwitchStage {
  const SwitchStage();
}

/// The user has not agreed yet. [missingBytes] is how much storage must be
/// freed first; 0 when there is enough.
class SwitchOffered extends SwitchStage {
  const SwitchOffered({required this.neededBytes, required this.missingBytes});

  final int neededBytes;
  final int missingBytes;
}

class SwitchDownloading extends SwitchStage {
  const SwitchDownloading(this.download);

  final Downloading download;
}

class SwitchFailed extends SwitchStage {
  const SwitchFailed(this.message);

  final String message;
}

/// The new file is complete, and is tuned and checked before it is used.
class SwitchChecking extends SwitchStage {
  const SwitchChecking();
}

/// The new file cannot run here, so the old one stays.
class SwitchImpossible extends SwitchStage {
  const SwitchImpossible(this.reason);

  final String reason;
}

/// Changes a model file on the phone for another, only once the user agrees:
/// one that replaces it ([ModelSpec.replacedBy]), or, where the file does not
/// run on this phone, the one for such phones ([ModelSpec.otherwise]). The old file answers
/// until the new one is complete, matches its checksum and has passed its
/// tuning, and is then deleted; chats, memories and settings are not part of
/// a model and stay.
class ModelSwitch extends ChangeNotifier {
  ModelSwitch({
    required this.models,
    required this.assistant,
    required this.settings,
  }) {
    models.addListener(_changed);
    assistant.addListener(_changed);
    _changed();
  }

  final ModelManager models;
  final Assistant assistant;
  final SettingsStore settings;

  /// The file on the phone that another takes the place of; null when there
  /// is none. One that works comes first: a file that failed its check can be
  /// beside it until the change that brought it ends.
  ModelSpec? get from {
    final ready = models.catalogModels.where(
      (m) => models.availability(m) is Ready,
    );
    return ready.where((m) => m.replacedBy != null).firstOrNull ??
        ready
            .where((m) => m.otherwise != null && !assistant.files!.runs(m))
            .firstOrNull;
  }

  /// What takes the place of [from].
  ModelSpec? get to {
    final files = assistant.files;
    // Which file is for this phone is not known yet.
    if (files == null) return null;
    final from = this.from;
    final newer = from == null ? null : models.byId(from.replacedBy) ?? from;
    return newer == null ? null : models.byId(files.pick(newer).id);
  }

  /// Whether [from] does not run here, so the change is a repair and not an
  /// improvement.
  bool get repairs => from?.replacedBy == null;

  SwitchStage? get stage {
    final to = this.to;
    if (to == null) return null;
    if (assistant.loadFailure(to) case final reason?) {
      return SwitchImpossible(reason);
    }
    return switch (models.availability(to)) {
      Downloading() && final download => SwitchDownloading(download),
      DownloadFailed(:final message) => SwitchFailed(message),
      Ready() => const SwitchChecking(),
      NotDownloaded() || Unsupported() => _offer(to),
    };
  }

  SwitchOffered _offer(ModelSpec to) {
    final needed = to.sizeBytes + to.cacheBytes;
    final missing = needed - models.freeBytes;
    return SwitchOffered(
      neededBytes: needed,
      missingBytes: missing > 0 ? missing : 0,
    );
  }

  /// Whether the chat screen points to the offer: until the user opens it.
  bool get unseen =>
      stage is SwitchOffered && settings.switchOfferSeen != to?.id;

  Future<void> markSeen() async {
    final id = to?.id;
    if (id == null || settings.switchOfferSeen == id) return;
    await settings.update((s) => s.switchOfferSeen = id);
    notifyListeners();
  }

  /// Starts the change, or its download again after a failure. Throws when
  /// the download cannot start.
  Future<void> start() async {
    final to = this.to!;
    // Written down, as a model in use by being the only one would give way to
    // the new file the moment that is complete.
    final inUse = assistant.activeModel?.id;
    await settings.update(
      (s) => s
        ..selectedModelId = inUse
        ..switchingTo = to.id,
    );
    await models.download(to);
  }

  /// Ends a download in progress; the old file goes on as before.
  Future<void> cancel() async {
    await settings.update((s) => s.switchingTo = null);
    await models.cancelDownload(to!);
  }

  bool _finishing = false;

  void _changed() {
    notifyListeners();
    // [from] needs to know which files run here; [assistant] tells when it does.
    if (_finishing || !models.loaded || assistant.files == null) return;
    // The file agreed to, which is no longer [to] once it failed its check.
    final to = models.byId(settings.switchingTo);
    final from = this.from;
    if (to == null || from == null || models.availability(to) is! Ready) {
      return;
    }
    // Another model's tuning is under way; its end is announced here.
    if (assistant.calibrating != null) return;
    _finishing = true;
    unawaited(_finish(from, to).whenComplete(() => _finishing = false));
  }

  Future<void> _finish(ModelSpec from, ModelSpec to) async {
    while (assistant.calibrationFor(to) == null) {
      // Tuning takes the engine, so it never begins under a reply.
      await assistant.engine.whenHousekeepingAllowed();
      if (!models.onDisk(to) || !models.onDisk(from)) return;
      // Android interrupting it leaves no result, and it is run again.
      await assistant.calibrate(to, use: assistant.activeModel?.id == from.id);
    }
    if (assistant.backendFor(to) == null) {
      await settings.update((s) => s.switchingTo = null);
      await models.delete(to);
      return;
    }
    await models.delete(from);
    await settings.update((s) => s.switchingTo = null);
  }

  @override
  void dispose() {
    models.removeListener(_changed);
    assistant.removeListener(_changed);
    super.dispose();
  }
}
