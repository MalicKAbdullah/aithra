import '../../tool.dart';

/// Android lets no app switch Wi-Fi, Bluetooth, mobile data, NFC or
/// location itself; it shows the setting for the user to switch, as a
/// panel over the app where one exists (Settings.Panel) and as a settings
/// screen otherwise (Settings.ACTION_*).
class OpenSettings extends Tool {
  const OpenSettings();

  static const screens = {
    'wifi': ('Wi-Fi', 'android.settings.panel.action.WIFI'),
    'internet': (
      'Internet',
      'android.settings.panel.action.INTERNET_CONNECTIVITY',
    ),
    'bluetooth': ('Bluetooth', 'android.settings.BLUETOOTH_SETTINGS'),
    'nfc': ('NFC', 'android.settings.panel.action.NFC'),
    'volume': ('Volume', 'android.settings.panel.action.VOLUME'),
    'display': ('Display', 'android.settings.DISPLAY_SETTINGS'),
    'battery_saver': (
      'Battery saver',
      'android.settings.BATTERY_SAVER_SETTINGS',
    ),
    'location': ('Location', 'android.settings.LOCATION_SOURCE_SETTINGS'),
  };

  @override
  String get name => 'open_settings';
  @override
  String get description =>
      'Open a setting the user switches: Wi-Fi, internet, Bluetooth, NFC, '
      'volume, display, battery saver or location.';
  @override
  String get title => 'Open settings';
  @override
  String verb(Map<String, Object?> a) => 'Open';
  @override
  String get blurb => 'Open a setting, such as Wi-Fi or Bluetooth.';
  @override
  ToolRisk get risk => ToolRisk.confirm;
  @override
  Map<String, Object?> get inputSchema => objectSchema(
    {'panel': stringProp('Which.', options: screens.keys.toList())},
    required: ['panel'],
  );

  @override
  String summary(Map<String, Object?> a) => screens[a['panel']]!.$1;

  @override
  Future<ToolResult> run(
    ToolEnv env,
    Map<String, Object?> a,
    RunContext context,
  ) async => launchResult(
    await env.startIntent({'action': screens[a['panel']]!.$2}),
    outcome: (app) => Outcome(
      OutcomeKind.awaitingUser,
      '${summary(a)} settings open',
      detail: 'Switch it there',
      handler: app,
    ),
    model: (_) =>
        'The ${summary(a)} settings are open for the user to change; '
        'Android lets no app change them itself.',
  );
}
