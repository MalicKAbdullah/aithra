import 'builtin/apps/apps.dart';
import 'builtin/calendar/calendar.dart';
import 'builtin/camera/camera.dart';
import 'builtin/clock/clock.dart';
import 'builtin/contacts/contacts.dart';
import 'builtin/device/device.dart';
import 'builtin/dnd/dnd.dart';
import 'builtin/email/email.dart';
import 'builtin/files/files.dart';
import 'builtin/info/info.dart';
import 'builtin/maps/maps.dart';
import 'builtin/media/media.dart';
import 'builtin/messages/messages.dart';
import 'builtin/phone/phone.dart';
import 'builtin/reminders/reminders.dart';
import 'builtin/settings/settings.dart';
import 'builtin/share/share.dart';
import 'plan.dart';
import 'tool.dart';

/// Every app Aithra acts through that ships with it, in the order Linked
/// apps lists them. Adding a tool is one file and one line in the provider
/// of the app it acts through.
const List<ToolProvider> builtInProviders = [
  ClockProvider(),
  CalendarProvider(),
  RemindersProvider(),
  ContactsProvider(),
  PhoneProvider(),
  MessagesProvider(),
  EmailProvider(),
  MediaProvider(),
  DeviceProvider(),
  DndProvider(),
  SettingsProvider(),
  MapsProvider(),
  CameraProvider(),
  AppsProvider(),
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
