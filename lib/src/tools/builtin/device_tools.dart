import '../tool.dart';

abstract class _DeviceOp extends Tool {
  const _DeviceOp();

  String get op;

  Map<String, Object?> opArgs(Map<String, Object?> a) => a;

  @override
  Future<ToolResult> run(ToolEnv env, Map<String, Object?> a) =>
      env.device(op, opArgs(a));
}

class Flashlight extends _DeviceOp {
  const Flashlight();

  @override
  String get name => 'flashlight';
  @override
  String get description => "Turn the phone's flashlight on or off.";
  @override
  String get title => 'Flashlight';

  @override
  String get blurb => 'Turn the flashlight on or off.';
  @override
  ToolRisk get risk => ToolRisk.confirm;
  @override
  String get op => 'flashlight';
  @override
  Map<String, Object?> get inputSchema => objectSchema(
    {'on': boolProp('true for on, false for off.')},
    required: ['on'],
  );

  @override
  String summary(Map<String, Object?> a) =>
      (a['on']! as bool) ? 'Turn it on' : 'Turn it off';
}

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
  String get blurb =>
      'Open a settings panel, such as Wi-Fi, Bluetooth or volume.';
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
    _ => 'Internet connectivity',
  };

  @override
  Future<ToolResult> run(ToolEnv env, Map<String, Object?> a) =>
      env.startIntent({
        'action': switch (a['panel']) {
          'wifi' => 'android.settings.panel.action.WIFI',
          'bluetooth' => 'android.settings.BLUETOOTH_SETTINGS',
          'volume' => 'android.settings.panel.action.VOLUME',
          _ => 'android.settings.panel.action.INTERNET_CONNECTIVITY',
        },
      });
}

class OpenApp extends Tool {
  const OpenApp(this.labels);

  /// The launchable apps of this phone.
  final List<String> labels;

  @override
  String get name => 'open_app';
  @override
  String get description => 'Open an app installed on the phone.';
  @override
  String get title => 'Open an app';

  @override
  String get blurb => 'Open an app on your phone by name.';
  @override
  ToolRisk get risk => ToolRisk.confirm;
  @override
  Map<String, Object?> get inputSchema => objectSchema(
    {'app': stringProp("The app's name.", options: labels)},
    required: ['app'],
  );

  @override
  String summary(Map<String, Object?> a) => '${a['app']}';

  @override
  Future<ToolResult> run(ToolEnv env, Map<String, Object?> a) =>
      env.device('app.open', {'label': a['app']});
}

class Navigate extends Tool {
  const Navigate();

  @override
  String get name => 'navigate';
  @override
  String get description =>
      'Show a place or start directions to it in the maps app.';
  @override
  String get title => 'Maps';

  @override
  String get blurb => 'Get directions or find a place in your maps app.';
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
  Future<ToolResult> run(ToolEnv env, Map<String, Object?> a) =>
      env.startIntent({
        'action': 'android.intent.action.VIEW',
        'uri': 'geo:0,0?q=${Uri.encodeComponent(a['place']! as String)}',
      });
}

class MediaControl extends _DeviceOp {
  const MediaControl();

  @override
  String get name => 'media_control';
  @override
  String get description =>
      'Play, pause or skip the media playing on the phone.';
  @override
  String get title => 'Media';

  @override
  String get blurb => "Play, pause or skip what's playing.";
  @override
  ToolRisk get risk => ToolRisk.confirm;
  @override
  String get op => 'media.key';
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
}

class SetVolume extends _DeviceOp {
  const SetVolume();

  @override
  String get name => 'set_volume';
  @override
  String get description => 'Set the media volume as a percentage of maximum.';
  @override
  String get title => 'Volume';

  @override
  String get blurb => 'Set the media, ring or alarm volume.';
  @override
  ToolRisk get risk => ToolRisk.confirm;
  @override
  String get op => 'volume.set';
  @override
  Map<String, Object?> get inputSchema => objectSchema(
    {'percent': intProp('0 to 100.', min: 0, max: 100)},
    required: ['percent'],
  );

  @override
  String summary(Map<String, Object?> a) => '${a['percent']}%';
}

class DoNotDisturb extends _DeviceOp {
  const DoNotDisturb();

  @override
  String get name => 'do_not_disturb';
  @override
  String get description =>
      'Turn Do Not Disturb on or off. The first use needs the user to '
      'allow it in settings.';
  @override
  String get title => 'Do Not Disturb';

  @override
  String get blurb => 'Turn Do Not Disturb on or off.';
  @override
  ToolRisk get risk => ToolRisk.confirm;
  @override
  String get op => 'dnd.set';
  @override
  Map<String, Object?> get inputSchema => objectSchema(
    {'on': boolProp('true for on, false for off.')},
    required: ['on'],
  );

  @override
  String summary(Map<String, Object?> a) =>
      (a['on']! as bool) ? 'Turn it on' : 'Turn it off';
}

class DeviceStatus extends _DeviceOp {
  const DeviceStatus();

  @override
  String get name => 'device_status';
  @override
  String get description =>
      'Battery level and charging, power saver, and free storage.';
  @override
  String get title => 'Device status';

  @override
  String get blurb => 'Check the battery, charging and storage.';
  @override
  ToolRisk get risk => ToolRisk.readOnly;
  @override
  String get op => 'device.status';
  @override
  Map<String, Object?> get inputSchema => objectSchema({});

  @override
  String summary(Map<String, Object?> a) => 'Now';
}

class CopyToClipboard extends _DeviceOp {
  const CopyToClipboard();

  @override
  String get name => 'copy_to_clipboard';
  @override
  String get description => "Copy text to the phone's clipboard.";
  @override
  String get title => 'Copy';

  @override
  String get blurb => 'Copy text to the clipboard.';
  @override
  ToolRisk get risk => ToolRisk.confirm;
  @override
  String get op => 'clipboard.copy';
  @override
  Map<String, Object?> get inputSchema => objectSchema(
    {'text': stringProp('The text to copy.')},
    required: ['text'],
  );

  @override
  String summary(Map<String, Object?> a) => '${a['text']}';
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
  Future<ToolResult> run(ToolEnv env, Map<String, Object?> a) =>
      env.startIntent({
        'action': 'android.intent.action.SEND',
        'type': 'text/plain',
        'extras': {'android.intent.extra.TEXT': a['text']},
        'chooser': true,
      });
}

class SaveNote extends _DeviceOp {
  const SaveNote();

  @override
  String get name => 'save_note';
  @override
  String get description => 'Save text as a file in a place the user picks.';
  @override
  String get title => 'Save a note';

  @override
  String get blurb => 'Save text as a file in a folder you choose.';
  @override
  ToolRisk get risk => ToolRisk.confirm;
  @override
  String get op => 'note.save';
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
}

class DeviceProvider extends ToolProvider {
  const DeviceProvider();

  @override
  String get id => 'device';
  @override
  String get title => 'Phone controls';
  @override
  String get description =>
      'Flashlight, settings panels, volume, Do Not Disturb, media keys, '
      'battery, clipboard, sharing, maps and saving notes.';
  @override
  bool get builtIn => true;
  @override
  List<Tool> get tools => const [
    Flashlight(),
    OpenSettings(),
    Navigate(),
    MediaControl(),
    SetVolume(),
    DoNotDisturb(),
    DeviceStatus(),
    CopyToClipboard(),
    ShareText(),
    SaveNote(),
  ];
}

/// Opens apps by name; the labels are the phone's launchable apps, so the
/// provider is built per phone.
class AppsProvider extends ToolProvider {
  const AppsProvider(this.labels);

  final List<String> labels;

  @override
  String get id => 'apps';
  @override
  String get title => 'Open apps';
  @override
  String get description => 'Open any installed app by name.';
  @override
  bool get builtIn => true;
  @override
  List<Tool> get tools => labels.isEmpty ? const [] : [OpenApp(labels)];
}
