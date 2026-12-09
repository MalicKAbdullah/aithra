import '../../tool.dart';
import 'copy_to_clipboard.dart';
import 'device_status.dart';
import 'flashlight.dart';
import 'set_brightness.dart';
import 'set_ringer.dart';
import 'set_volume.dart';

class DeviceProvider extends ToolProvider {
  const DeviceProvider();

  @override
  String get id => 'device';
  @override
  String get title => 'Phone controls';
  @override
  String get description => 'Volume, ringer, brightness, flashlight, battery';
  @override
  bool get builtIn => true;
  @override
  List<Tool> get tools => const [
    SetVolume(),
    SetRinger(),
    SetBrightness(),
    Flashlight(),
    DeviceStatus(),
    CopyToClipboard(),
  ];
  @override
  List<SpecialAccess> get access => const [writeSettingsAccess, dndAccess];
}

/// "Modify system settings" (Settings.System.canWrite), which screen
/// brightness needs.
const writeSettingsAccess = SpecialAccess(
  'write_settings',
  'Modify system settings',
  'Changes screen brightness',
  {
    'action': 'android.settings.action.MANAGE_WRITE_SETTINGS',
    'uri': 'package:dev.abdullah.aithra',
  },
);

/// "Do Not Disturb access" (NotificationManager
/// .isNotificationPolicyAccessGranted), which Do Not Disturb and a silent
/// ringer need.
const dndAccess = SpecialAccess(
  'dnd',
  'Do Not Disturb access',
  'Turns Do Not Disturb and silent mode on and off',
  {'action': 'android.settings.NOTIFICATION_POLICY_ACCESS_SETTINGS'},
);

/// A device operation's failure as the card says it.
ToolResult deviceFailed(DeviceReply r, String headline) =>
    ToolResult.failed(r.text, Failure(headline, retry: true));

/// The card's failure when Android needs Do Not Disturb access first.
ToolResult needsDnd(DeviceReply r, String headline) => ToolResult.failed(
  r.text,
  Failure(headline, fix: IntentFix('Allow', dndAccess.settings), retry: true),
);
