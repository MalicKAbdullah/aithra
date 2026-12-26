import 'package:flutter/foundation.dart';

import '../calibration/calibration.dart';
import '../calibration/context_cost.dart';
import '../tools/modes.dart';
import 'prompt_shortcut.dart';
import 'vault.dart';

/// App preferences and per-model calibrations, persisted encrypted.
class SettingsStore extends ChangeNotifier {
  SettingsStore(this._vault);

  final Vault _vault;

  bool onboarded = false;
  String? selectedModelId;

  /// Read each reply aloud as it is written.
  bool speakReplies = false;
  bool perfOverlay = false;

  /// Custom instructions: what the user wants Aithra to know about them and
  /// how it should respond. Both go into every chat's system prompt.
  String aboutUser = '';
  String replyStyle = '';

  /// Direct mode (frank answers, see prompts.dart) for new chats, voice
  /// mode and the Ask sheet.
  bool directDefault = false;

  /// New chats search the user's library folders.
  bool libraryDefault = false;

  /// The one-time explanation of Direct mode has been shown.
  bool directIntroSeen = false;

  /// Whether Aithra keeps and uses long-term memories about the user.
  bool memoryEnabled = true;

  /// A quiet line of measured speed under each finished reply.
  bool showSpeed = true;

  /// Ask GitHub for a newer release when the app opens. The only network
  /// call besides model downloads.
  bool checkForUpdates = true;

  /// Whether Aithra acts on the phone: the model is offered tools (Linked
  /// apps). Off until the user turns it on.
  bool get actionsEnabled => _actOnPhone == true;
  set actionsEnabled(bool on) => _actOnPhone = on;

  /// Where the user set the switch; null, and not stored, until they do. The
  /// key `actionsEnabled` in a settings file is no choice of theirs: it was
  /// saved with every other setting.
  bool? _actOnPhone;
  static const _actOnPhoneKey = 'actOnPhone';

  /// Built-in apps' actions run as soon as the model calls them, without a
  /// tap on the card (see ModeChoices). Handing over to another app stays
  /// honest: a call opens the dialer and a text opens Messages, where the
  /// user still presses call or send.
  bool autoRun = true;

  /// The mode the user chose per linked app (ToolProvider.id); an app not
  /// listed has its default.
  Map<String, ActionMode> appModes = {};

  /// The mode the user chose per action (Tool.name), over its app's.
  Map<String, ActionMode> toolModes = {};

  ModeChoices get modes =>
      ModeChoices(autoRun: autoRun, apps: appModes, tools: toolModes);

  /// The third-party apps the user switched on.
  Set<String> get linkedProviders => {
    for (final e in appModes.entries)
      if (e.key.startsWith('ext:') && e.value != ActionMode.off) e.key,
  };

  /// Voice mode shows what was heard and the reply; off, only the orb.
  bool voiceTranscript = true;

  /// The language replies are read aloud in (BCP 47), or null to read each
  /// reply in the language it is written in.
  String? ttsLanguage;

  /// The voice replies are read in (`NativeBridge.ttsVoices`), or null for
  /// the engine's default voice of the language.
  String? ttsVoice;

  /// TextToSpeech rate; 1 is normal.
  double ttsRate = 1;

  /// The chips on a new chat and in the Ask Aithra sheet, in order.
  List<PromptShortcut> promptShortcuts = defaultPromptShortcuts;

  final Map<String, Calibration> calibrations = {};

  /// What context costs each model (by id) on this phone, measured.
  final Map<(String, String), ContextCost> contextCosts = {};

  /// The idle measurement under way, by model and backend. One found at
  /// start ended together with the app.
  ({String modelId, String backendId, DateTime startedAt})? measuring;

  /// When a measurement last ended the app: that says nothing about what the
  /// other backends hold.
  DateTime? measuringDeath;

  /// Highest prompt tokens per UTF-8 byte each model (by id) has shown in a
  /// chat, for runtimes without a tokenizer. Stored under
  /// [_tokensPerByteKey]: only ratios measured on prompts made entirely of
  /// counted text are kept there.
  final Map<String, double> tokensPerByte = {};
  static const _tokensPerByteKey = 'textTokensPerByte';

  Future<void> load() async {
    final j = await _vault.read('settings') as Map<String, Object?>?;
    if (j == null) return;
    onboarded = j['onboarded'] as bool? ?? false;
    selectedModelId = j['selectedModel'] as String?;
    speakReplies = j['speakReplies'] as bool? ?? false;
    perfOverlay = j['perfOverlay'] as bool? ?? false;
    aboutUser = j['aboutUser'] as String? ?? '';
    replyStyle = j['replyStyle'] as String? ?? '';
    directDefault = j['directDefault'] as bool? ?? false;
    libraryDefault = j['libraryDefault'] as bool? ?? false;
    directIntroSeen = j['directIntroSeen'] as bool? ?? false;
    memoryEnabled = j['memoryEnabled'] as bool? ?? true;
    voiceTranscript = j['voiceTranscript'] as bool? ?? true;
    showSpeed = j['showSpeed'] as bool? ?? true;
    _actOnPhone = j[_actOnPhoneKey] as bool?;
    checkForUpdates = j['checkForUpdates'] as bool? ?? true;
    autoRun = j['autoRun'] as bool? ?? true;
    final (apps, tools) = readModes(j);
    appModes = apps;
    toolModes = tools;
    ttsLanguage = j['ttsLanguage'] as String?;
    ttsVoice = j['ttsVoice'] as String?;
    ttsRate = (j['ttsRate'] as num? ?? 1).toDouble();
    if (j['promptShortcuts'] case final List<Object?> list) {
      promptShortcuts = [
        for (final p in list)
          PromptShortcut.fromJson(Map<String, Object?>.from(p! as Map)),
      ];
    }
    for (final c in (j['calibrations'] as List? ?? const [])) {
      final stored = Map<String, Object?>.from(c as Map);
      // A calibration whose backends never answered a prompt of real length
      // may have picked one that corrupts it, so the model is tuned again.
      final checked = (stored['results']! as List).every(
        (r) => (r as Map)['error'] != null || r.containsKey('lengthAnswer'),
      );
      if (!checked) continue;
      final cal = Calibration.fromJson(stored);
      calibrations[cal.modelId] = cal;
    }
    for (final c in (j['contextCosts'] as List? ?? const [])) {
      final stored = Map<String, Object?>.from(c as Map);
      // A cost stored without its engine runtime version cannot be matched
      // to the runtime that loads the model, so it is measured again.
      if (!stored.containsKey('runtime')) continue;
      // Nor can one whose sizes were never checked for correct output.
      if (!stored.containsKey('checkedLimit')) continue;
      final cost = ContextCost.fromJson(stored);
      contextCosts[(cost.modelId, cost.backendId)] = cost;
    }
    if (j['measuring'] case final Map<Object?, Object?> m) {
      measuring = (
        modelId: m['model']! as String,
        backendId: m['backend']! as String,
        startedAt: DateTime.fromMillisecondsSinceEpoch(m['startedAt']! as int),
      );
    }
    if (j['measuringDeath'] case final int at) {
      measuringDeath = DateTime.fromMillisecondsSinceEpoch(at);
    }
    for (final e in (j[_tokensPerByteKey] as Map? ?? const {}).entries) {
      tokensPerByte[e.key as String] = (e.value as num).toDouble();
    }
    notifyListeners();
  }

  Future<void> _save() async {
    notifyListeners();
    await _vault.write('settings', {
      'onboarded': onboarded,
      'selectedModel': selectedModelId,
      'speakReplies': speakReplies,
      'perfOverlay': perfOverlay,
      'aboutUser': aboutUser,
      'replyStyle': replyStyle,
      'directDefault': directDefault,
      'libraryDefault': libraryDefault,
      'directIntroSeen': directIntroSeen,
      'memoryEnabled': memoryEnabled,
      'voiceTranscript': voiceTranscript,
      'showSpeed': showSpeed,
      _actOnPhoneKey: ?_actOnPhone,
      'checkForUpdates': checkForUpdates,
      'autoRun': autoRun,
      'appModes': {for (final e in appModes.entries) e.key: e.value.name},
      'toolModes': {for (final e in toolModes.entries) e.key: e.value.name},
      'ttsLanguage': ttsLanguage,
      'ttsVoice': ttsVoice,
      'ttsRate': ttsRate,
      'promptShortcuts': [for (final p in promptShortcuts) p.toJson()],
      'calibrations': [for (final c in calibrations.values) c.toJson()],
      'contextCosts': [for (final c in contextCosts.values) c.toJson()],
      if (measuring case final m?)
        'measuring': {
          'model': m.modelId,
          'backend': m.backendId,
          'startedAt': m.startedAt.millisecondsSinceEpoch,
        },
      'measuringDeath': ?measuringDeath?.millisecondsSinceEpoch,
      _tokensPerByteKey: tokensPerByte,
    });
  }

  Future<void> update(void Function(SettingsStore s) change) {
    change(this);
    return _save();
  }

  Future<void> putTokensPerByte(String modelId, double ratio) {
    tokensPerByte[modelId] = ratio;
    return _save();
  }

  Future<void> putContextCost(ContextCost c) {
    contextCosts[(c.modelId, c.backendId)] = c;
    return _save();
  }

  Future<void> dropContextCost(String modelId, String backendId) {
    contextCosts.remove((modelId, backendId));
    return _save();
  }

  Future<void> putCalibration(Calibration c) {
    calibrations[c.modelId] = c;
    return _save();
  }
}

/// The per-app and per-action modes stored in [j]. A store written as a
/// per-tool off list (`disabledTools`) and a list of switched-on provider
/// apps (`enabledProviders`) reads as the same choices: each listed tool
/// Off, each listed app on and asking first.
(Map<String, ActionMode>, Map<String, ActionMode>) readModes(
  Map<String, Object?> j,
) {
  if (j['appModes'] case final Map apps) {
    return (
      {
        for (final e in apps.entries)
          e.key as String: ActionMode.values.byName(e.value as String),
      },
      {
        for (final e in (j['toolModes']! as Map).entries)
          e.key as String: ActionMode.values.byName(e.value as String),
      },
    );
  }
  return (
    {
      for (final id in (j['enabledProviders'] as List? ?? const []))
        id as String: ActionMode.ask,
    },
    {
      for (final name in (j['disabledTools'] as List? ?? const []))
        name as String: ActionMode.off,
    },
  );
}
