import 'builtin/calendar_tools.dart';
import 'builtin/clock_tools.dart';
import 'builtin/communication_tools.dart';
import 'builtin/device_tools.dart';
import 'builtin/info_tools.dart';
import 'tool.dart';

/// Every provider that ships with Aithra. Adding a tool is one file and
/// one line here (or in the provider that groups it).
List<ToolProvider> builtInProviders({required List<String> appLabels}) => [
  const InfoProvider(),
  const ClockProvider(),
  const CalendarProvider(),
  const CommunicationProvider(),
  const DeviceProvider(),
  AppsProvider(appLabels),
];
