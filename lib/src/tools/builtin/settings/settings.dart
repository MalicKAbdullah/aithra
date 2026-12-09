import '../../tool.dart';
import 'open_settings.dart';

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
