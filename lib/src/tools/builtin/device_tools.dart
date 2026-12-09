import '../tool.dart';

/// A device operation's failure as the card says it.
ToolResult _failed(DeviceReply r, String headline) =>
    ToolResult.failed(r.text, Failure(headline, retry: true));

class Flashlight extends Tool {
  const Flashlight();

  @override
  String get name => 'flashlight';
  @override
  String get description => "Turn the phone's flashlight on or off.";
  @override
  String get title => 'Flashlight';
  @override
  String verb(Map<String, Object?> a) => summary(a);
  @override
  String get blurb => 'Turn the flashlight on or off.';
  @override
  ToolRisk get risk => ToolRisk.confirm;
  @override
  Map<String, Object?> get inputSchema => objectSchema(
    {'on': boolProp('true for on, false for off.')},
    required: ['on'],
  );

  @override
  String summary(Map<String, Object?> a) =>
      (a['on']! as bool) ? 'Turn on' : 'Turn off';

  @override
  Future<ToolResult> run(
    ToolEnv env,
    Map<String, Object?> a,
    RunContext context,
  ) async {
    final on = a['on']! as bool;
    final r = await env.device('flashlight', {'on': on});
    if (!r.ok) {
      return r.problem == 'no_flash'
          ? ToolResult.failed(
              r.text,
              const Failure('This phone has no flashlight.'),
            )
          : _failed(r, 'Couldn’t change the flashlight.');
    }
    // Undo puts back the state Android reported before the change; with
    // none reported, or no change, there is nothing to put back.
    final was = r.data['was'] as bool?;
    return ToolResult.ok(
      r.text,
      Outcome(
        OutcomeKind.completed,
        on ? 'Flashlight on' : 'Flashlight off',
        undo: was == null || was == on
            ? null
            : DeviceUndo('flashlight', {'on': was}),
      ),
    );
  }
}

class SetVolume extends Tool {
  const SetVolume();

  @override
  String get name => 'set_volume';
  @override
  String get description => 'Set the media volume as a percentage of maximum.';
  @override
  String get title => 'Set the volume';
  @override
  String verb(Map<String, Object?> a) => 'Set volume';
  @override
  String get blurb => 'Set the media volume.';
  @override
  ToolRisk get risk => ToolRisk.confirm;
  @override
  Map<String, Object?> get inputSchema => objectSchema(
    {'percent': intProp('0 to 100.', min: 0, max: 100)},
    required: ['percent'],
  );

  @override
  String summary(Map<String, Object?> a) => '${a['percent']}%';

  @override
  Future<ToolResult> run(
    ToolEnv env,
    Map<String, Object?> a,
    RunContext context,
  ) async {
    final r = await env.device('volume.set', {'percent': a['percent']});
    if (!r.ok) return _failed(r, 'Couldn’t change the volume.');
    return ToolResult.ok(
      r.text,
      Outcome(
        OutcomeKind.completed,
        'Volume ${a['percent']}%',
        undo: DeviceUndo('volume.restore', {'index': r.data['previous']}),
      ),
    );
  }
}

class MediaControl extends Tool {
  const MediaControl();

  @override
  String get name => 'media_control';
  @override
  String get description =>
      'Play, pause or skip the media playing on the phone.';
  @override
  String get title => 'Control what’s playing';
  @override
  String verb(Map<String, Object?> a) => summary(a);
  @override
  String get blurb => "Play, pause or skip what's playing.";
  @override
  ToolRisk get risk => ToolRisk.confirm;
  @override
  Map<String, Object?> get inputSchema => objectSchema(
    {
      'command': stringProp(
        'What to do.',
        options: ['play_pause', 'next', 'previous'],
      ),
    },
    required: ['command'],
  );

  @override
  String summary(Map<String, Object?> a) => switch (a['command']) {
    'play_pause' => 'Play or pause',
    'next' => 'Next track',
    _ => 'Previous track',
  };

  @override
  Future<ToolResult> run(
    ToolEnv env,
    Map<String, Object?> a,
    RunContext context,
  ) async {
    final r = await env.device('media.key', {'command': a['command']});
    if (!r.ok) return _failed(r, 'Couldn’t reach what’s playing.');
    // Android takes the key without saying whether a player acted on it.
    return ToolResult.ok(
      r.text,
      Outcome(
        OutcomeKind.handedOff,
        summary(a),
        detail: 'Sent to what’s playing',
      ),
    );
  }
}

class DeviceStatus extends Tool {
  const DeviceStatus();

  @override
  String get name => 'device_status';
  @override
  String get description =>
      'Battery level and charging, power saver, and free storage.';
  @override
  String get title => 'Check the phone';
  @override
  String verb(Map<String, Object?> a) => 'Check';
  @override
  String get blurb => 'Check the battery, charging and storage.';
  @override
  ToolRisk get risk => ToolRisk.readOnly;
  @override
  Map<String, Object?> get inputSchema => objectSchema({});

  @override
  String summary(Map<String, Object?> a) => 'Battery and storage';

  @override
  Future<ToolResult> run(
    ToolEnv env,
    Map<String, Object?> a,
    RunContext context,
  ) async {
    final r = await env.device('device.status', {});
    if (!r.ok) return _failed(r, 'Couldn’t read the battery.');
    final d = r.data;
    return ToolResult.ok(
      r.text,
      Outcome(
        OutcomeKind.read,
        'Battery ${d['battery']}%',
        detail: [
          if (d['charging']! as bool) 'Charging',
          if (d['saver']! as bool) 'Power saver on',
          '${(d['freeGb']! as num).toStringAsFixed(1)} GB free',
        ].join(' · '),
      ),
    );
  }
}

class CopyToClipboard extends Tool {
  const CopyToClipboard();

  @override
  String get name => 'copy_to_clipboard';
  @override
  String get description => "Copy text to the phone's clipboard.";
  @override
  String get title => 'Copy';
  @override
  String verb(Map<String, Object?> a) => 'Copy';
  @override
  String get blurb => 'Copy text to the clipboard.';
  @override
  ToolRisk get risk => ToolRisk.confirm;
  @override
  Map<String, Object?> get inputSchema => objectSchema(
    {'text': stringProp('The text to copy.')},
    required: ['text'],
  );

  @override
  String summary(Map<String, Object?> a) => '${a['text']}';

  @override
  Future<ToolResult> run(
    ToolEnv env,
    Map<String, Object?> a,
    RunContext context,
  ) async {
    final r = await env.device('clipboard.copy', {'text': a['text']});
    if (!r.ok) return _failed(r, 'Couldn’t copy.');
    return ToolResult.ok(
      r.text,
      Outcome(OutcomeKind.completed, 'Copied', detail: summary(a)),
    );
  }
}

class DoNotDisturb extends Tool {
  const DoNotDisturb();

  @override
  String get name => 'do_not_disturb';
  @override
  String get description => 'Turn Do Not Disturb on or off.';
  @override
  String get title => 'Do Not Disturb';
  @override
  String verb(Map<String, Object?> a) => summary(a);
  @override
  String get blurb => 'Turn Do Not Disturb on or off.';
  @override
  ToolRisk get risk => ToolRisk.confirm;
  @override
  Map<String, Object?> get inputSchema => objectSchema(
    {'on': boolProp('true for on, false for off.')},
    required: ['on'],
  );

  @override
  String summary(Map<String, Object?> a) =>
      (a['on']! as bool) ? 'Turn on' : 'Turn off';

  @override
  Future<ToolResult> run(
    ToolEnv env,
    Map<String, Object?> a,
    RunContext context,
  ) async {
    final on = a['on']! as bool;
    final r = await env.device('dnd.set', {'on': on});
    if (!r.ok) {
      return r.problem == 'dnd_access'
          ? ToolResult.failed(
              r.text,
              const Failure(
                'Aithra isn’t allowed to change Do Not Disturb.',
                fix: IntentFix('Allow', dndAccessSettings),
                retry: true,
              ),
            )
          : _failed(r, 'Couldn’t change Do Not Disturb.');
    }
    return ToolResult.ok(
      r.text,
      Outcome(
        OutcomeKind.completed,
        on ? 'Do Not Disturb on' : 'Do Not Disturb off',
        undo: DeviceUndo('dnd.restore', {'filter': r.data['previous']}),
      ),
    );
  }
}

/// Where the user allows Aithra to change Do Not Disturb.
const dndAccessSettings = {
  'action': 'android.settings.NOTIFICATION_POLICY_ACCESS_SETTINGS',
};

class OpenSettings extends Tool {
  const OpenSettings();

  static const panels = ['wifi', 'bluetooth', 'volume', 'internet'];

  @override
  String get name => 'open_settings';
  @override
  String get description =>
      'Open a settings panel: Wi-Fi, Bluetooth, volume, or internet '
      'connectivity.';
  @override
  String get title => 'Open settings';
  @override
  String verb(Map<String, Object?> a) => 'Open';
  @override
  String get blurb => 'Open a settings panel, such as Wi-Fi or Bluetooth.';
  @override
  ToolRisk get risk => ToolRisk.confirm;
  @override
  Map<String, Object?> get inputSchema => objectSchema(
    {'panel': stringProp('Which panel.', options: panels)},
    required: ['panel'],
  );

  @override
  String summary(Map<String, Object?> a) => switch (a['panel']) {
    'wifi' => 'Wi-Fi',
    'bluetooth' => 'Bluetooth',
    'volume' => 'Volume',
    _ => 'Internet',
  };

  @override
  Future<ToolResult> run(
    ToolEnv env,
    Map<String, Object?> a,
    RunContext context,
  ) async => launchResult(
    await env.startIntent({
      'action': switch (a['panel']) {
        'wifi' => 'android.settings.panel.action.WIFI',
        'bluetooth' => 'android.settings.BLUETOOTH_SETTINGS',
        'volume' => 'android.settings.panel.action.VOLUME',
        _ => 'android.settings.panel.action.INTERNET_CONNECTIVITY',
      },
    }),
    outcome: (app) => Outcome(
      OutcomeKind.handedOff,
      'Opened ${summary(a)} settings',
      handler: app,
    ),
    model: (_) => 'The ${summary(a)} settings are open.',
  );
}

class OpenApp extends Tool {
  const OpenApp();

  @override
  String get name => 'open_app';
  @override
  String get description => 'Open an app installed on the phone, by name.';
  @override
  String get title => 'Open an app';
  @override
  String verb(Map<String, Object?> a) => 'Open';
  @override
  String get blurb => 'Open an app on your phone by name.';
  @override
  ToolRisk get risk => ToolRisk.confirm;
  @override
  Map<String, Object?> get inputSchema =>
      objectSchema({'app': stringProp("The app's name.")}, required: ['app']);

  @override
  String summary(Map<String, Object?> a) => '${a['app']}';

  /// The installed app the name means: the label it equals, ignoring
  /// case. Without one, the model hears which installed apps the embedding
  /// model finds related, so it can pick one or tell the user.
  @override
  Future<({Map<String, Object?>? args, String? error})> resolve(
    ToolEnv env,
    Map<String, Object?> args,
  ) async {
    final asked = (args['app']! as String).trim();
    final labels = await env.appLabels();
    final key = asked.toLowerCase();
    for (final l in labels) {
      if (l.toLowerCase() == key) return (args: {'app': l}, error: null);
    }
    final related = await env.related(asked, labels);
    return (
      args: null,
      error: related.isEmpty
          ? 'No app named "$asked" is installed on this phone.'
          : 'No app is named exactly "$asked". Installed apps with related '
                'names: ${related.join(', ')}. Call open_app again with one '
                'of them only if it is what the user meant.',
    );
  }

  @override
  Future<ToolResult> run(
    ToolEnv env,
    Map<String, Object?> a,
    RunContext context,
  ) async {
    final label = a['app']! as String;
    final r = await env.device('app.open', {'label': label});
    if (!r.ok) {
      return ToolResult.failed(r.text, Failure('Couldn’t open $label.'));
    }
    return ToolResult.ok(
      'Opened $label.',
      Outcome(
        OutcomeKind.completed,
        'Opened $label',
        handler: AppRef(r.data['package']! as String, label),
      ),
    );
  }
}

class Navigate extends Tool {
  const Navigate();

  @override
  String get name => 'navigate';
  @override
  String get description =>
      'Show a place or start directions to it in the maps app.';
  @override
  String get title => 'Find a place';
  @override
  String verb(Map<String, Object?> a) => 'Open map';
  @override
  String get blurb => 'Find a place or get directions in your maps app.';
  @override
  ToolRisk get risk => ToolRisk.confirm;
  @override
  Map<String, Object?> get inputSchema => objectSchema(
    {'place': stringProp('A place name or an address.')},
    required: ['place'],
  );

  @override
  String summary(Map<String, Object?> a) => '${a['place']}';

  @override
  Future<ToolResult> run(
    ToolEnv env,
    Map<String, Object?> a,
    RunContext context,
  ) async => launchResult(
    await env.startIntent({
      'action': 'android.intent.action.VIEW',
      'uri': 'geo:0,0?q=${Uri.encodeComponent(a['place']! as String)}',
    }),
    outcome: (app) => Outcome(
      OutcomeKind.handedOff,
      'Opened${inApp(app)}',
      detail: summary(a),
      handler: app,
    ),
    model: (app) =>
        '${app?.label ?? 'The maps app'} is open on "${a['place']}".',
  );
}

class ShareText extends Tool {
  const ShareText();

  @override
  String get name => 'share_text';
  @override
  String get description =>
      'Open the share sheet with some text, to send to another app.';
  @override
  String get title => 'Share';
  @override
  String verb(Map<String, Object?> a) => 'Share';
  @override
  String get blurb => 'Send text to another app through the share sheet.';
  @override
  ToolRisk get risk => ToolRisk.confirm;
  @override
  Map<String, Object?> get inputSchema => objectSchema(
    {'text': stringProp('The text to share.')},
    required: ['text'],
  );

  @override
  String summary(Map<String, Object?> a) => '${a['text']}';

  @override
  Future<ToolResult> run(
    ToolEnv env,
    Map<String, Object?> a,
    RunContext context,
  ) async => launchResult(
    await env.startIntent({
      'action': 'android.intent.action.SEND',
      'type': 'text/plain',
      'extras': {'android.intent.extra.TEXT': a['text']},
      'chooser': true,
    }),
    outcome: (_) => Outcome(
      OutcomeKind.awaitingUser,
      'Choose where to share',
      detail: summary(a),
    ),
    model: (_) =>
        'The share sheet is open; the user picks an app. Nothing is sent '
        'yet.',
  );
}

class SaveNote extends Tool {
  const SaveNote();

  @override
  String get name => 'save_note';
  @override
  String get description => 'Save text as a file in a place the user picks.';
  @override
  String get title => 'Save as a file';
  @override
  String verb(Map<String, Object?> a) => 'Save';
  @override
  String get blurb => 'Save text as a file in a folder you choose.';
  @override
  ToolRisk get risk => ToolRisk.confirm;
  @override
  Map<String, Object?> get inputSchema => objectSchema(
    {
      'file_name': stringProp('File name, for example shopping.txt.'),
      'text': stringProp('The text to save.'),
    },
    required: ['file_name', 'text'],
  );

  @override
  String summary(Map<String, Object?> a) => '${a['file_name']}';

  @override
  Future<ToolResult> run(
    ToolEnv env,
    Map<String, Object?> a,
    RunContext context,
  ) async {
    final r = await env.device('note.save', a);
    if (!r.ok) {
      return ToolResult.failed(
        r.text,
        Failure(
          r.problem == 'cancelled' ? 'Not saved' : 'Couldn’t save the file.',
          retry: true,
        ),
      );
    }
    return ToolResult.ok(
      r.text,
      Outcome(OutcomeKind.completed, 'Saved ${a['file_name']}'),
    );
  }
}

class DeviceProvider extends ToolProvider {
  const DeviceProvider();

  @override
  String get id => 'device';
  @override
  String get title => 'Phone controls';
  @override
  String get description => 'Flashlight, volume, media, battery, clipboard';
  @override
  bool get builtIn => true;
  @override
  List<Tool> get tools => const [
    Flashlight(),
    SetVolume(),
    MediaControl(),
    DeviceStatus(),
    CopyToClipboard(),
  ];
}

class DndProvider extends ToolProvider {
  const DndProvider();

  @override
  String get id => 'dnd';
  @override
  String get title => 'Do Not Disturb';
  @override
  String get description => 'Silence the phone';
  @override
  bool get builtIn => true;
  @override
  List<Tool> get tools => const [DoNotDisturb()];
}

class SettingsProvider extends ToolProvider {
  const SettingsProvider();

  @override
  String get id => 'settings';
  @override
  String get title => 'Settings';
  @override
  String get description => 'Wi-Fi, Bluetooth and more';
  @override
  bool get builtIn => true;
  @override
  List<Tool> get tools => const [OpenSettings()];
  @override
  Map<String, Object?> get handlerIntent => const {
    'action': 'android.settings.SETTINGS',
  };
}

class MapsProvider extends ToolProvider {
  const MapsProvider();

  @override
  String get id => 'maps';
  @override
  String get title => 'Maps';
  @override
  String get description => 'Places and directions';
  @override
  bool get builtIn => true;
  @override
  List<Tool> get tools => const [Navigate()];
  @override
  Map<String, Object?> get handlerIntent => const {
    'action': 'android.intent.action.VIEW',
    'uri': 'geo:0,0?q=0',
  };
}

class AppsProvider extends ToolProvider {
  const AppsProvider();

  @override
  String get id => 'apps';
  @override
  String get title => 'Apps';
  @override
  String get description => 'Open any app by name';
  @override
  bool get builtIn => true;
  @override
  List<Tool> get tools => const [OpenApp()];
}

class ShareProvider extends ToolProvider {
  const ShareProvider();

  @override
  String get id => 'share';
  @override
  String get title => 'Share';
  @override
  String get description => 'Send text to another app';
  @override
  bool get builtIn => true;
  @override
  List<Tool> get tools => const [ShareText()];
}

class FilesProvider extends ToolProvider {
  const FilesProvider();

  @override
  String get id => 'files';
  @override
  String get title => 'Files';
  @override
  String get description => 'Save text as a file';
  @override
  bool get builtIn => true;
  @override
  List<Tool> get tools => const [SaveNote()];
  @override
  Map<String, Object?> get handlerIntent => const {
    'action': 'android.intent.action.CREATE_DOCUMENT',
    'type': 'text/plain',
    'categories': ['android.intent.category.OPENABLE'],
  };
}
