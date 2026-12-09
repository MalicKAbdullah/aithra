import 'builtin/calendar_tools.dart';
import 'builtin/clock_tools.dart';
import 'builtin/communication_tools.dart';
import 'builtin/device_tools.dart';
import 'builtin/info_tools.dart';
import 'plan.dart';
import 'tool.dart';

/// Every app Aithra acts through that ships with it, in the order Linked
/// apps lists them. Adding a tool is one file and one line in the provider
/// of the app it acts through.
const List<ToolProvider> builtInProviders = [
  ClockProvider(),
  CalendarProvider(),
  PhoneProvider(),
  MessagesProvider(),
  ContactsProvider(),
  DndProvider(),
  EmailProvider(),
  MapsProvider(),
  AppsProvider(),
  DeviceProvider(),
  SettingsProvider(),
  ShareProvider(),
  FilesProvider(),
  InfoProvider(),
];

/// Aithra's own planning tool. It is no app the user links, so Linked apps
/// does not list it; it is offered whenever actions are.
class PlanProvider extends ToolProvider {
  const PlanProvider();

  static const providerId = 'plan';

  @override
  String get id => providerId;
  @override
  String get title => 'Plan';
  @override
  String get description => 'Plans requests that take several steps';
  @override
  bool get builtIn => true;
  @override
  List<Tool> get tools => const [PlanTool()];
}

/// The built-in app [name]'s tool belongs to, or null for a tool of
/// another app.
ToolProvider? builtInProviderOf(String name) {
  for (final p in [...builtInProviders, const PlanProvider()]) {
    if (p.tools.any((t) => t.name == name)) return p;
  }
  return null;
}
