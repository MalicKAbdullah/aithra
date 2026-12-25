import 'package:core_update/core_update.dart';
import 'package:flutter/foundation.dart';

import 'data/settings_store.dart';

/// The newer Aithra release, if GitHub has one, for the main screen to offer.
/// The only thing sent is the request for the latest release; it carries
/// nothing about the user.
class UpdateWatcher extends ChangeNotifier {
  UpdateWatcher({
    required IUpdateService service,
    required SettingsStore settings,
  }) : _service = service,
       _settings = settings;

  final IUpdateService _service;
  final SettingsStore _settings;

  UpdateInfo? _found;
  bool _checked = false;
  String? _dismissedVersion;

  /// The release to offer: null when checking is switched off, no newer
  /// release was found, or the user chose "Remind later" for this one.
  UpdateInfo? get offered {
    final found = _found;
    if (!_settings.checkForUpdates || found == null) return null;
    return found.version == _dismissedVersion ? null : found;
  }

  /// Whether [offered] is the last word for now: the check on open is
  /// switched off or has answered.
  bool get settled => !_settings.checkForUpdates || _checked;

  /// The automatic check when the app opens. It stays silent unless a newer
  /// release exists: only [checkNow] reports why a check failed.
  Future<void> checkOnOpen() async {
    if (!_settings.checkForUpdates) return;
    _record(await _service.check());
  }

  /// The manual "Check now", whatever the switch says. Returns what the
  /// check found, for the caller to tell the user.
  Future<UpdateCheck> checkNow() async {
    final result = await _service.check();
    _record(result);
    return result;
  }

  /// Switches the check on open on or off; switching it on checks at once.
  Future<void> setCheckOnOpen(bool on) async {
    await _settings.update((s) => s.checkForUpdates = on);
    notifyListeners();
    if (on) await checkOnOpen();
  }

  /// Downloads the release and hands it to Android's installer.
  Future<bool> install(UpdateInfo info) => _service.openDownload(info);

  /// Hides [offered] until a newer release comes out.
  void dismiss() {
    _dismissedVersion = _found?.version;
    notifyListeners();
  }

  void _record(UpdateCheck result) {
    _checked = true;
    if (result case UpdateAvailable(:final info)) _found = info;
    notifyListeners();
  }
}
