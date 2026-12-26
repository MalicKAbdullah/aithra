// A fake phone and helpers shared by the tool tests.
import 'package:aithra/src/tools/builtin_providers.dart';
import 'package:aithra/src/tools/modes.dart';
import 'package:aithra/src/tools/tool.dart';
import 'package:aithra/src/tools/tool_registry.dart';
import 'package:aithra/src/tools/tool_run.dart';
import 'package:flutter_test/flutter_test.dart';

const clockApp = AppRef('com.google.android.deskclock', 'Clock');
const calendarApp = AppRef('com.google.android.calendar', 'Calendar');

/// A phone that records what tools ask of it and answers as configured.
class FakeEnv implements ToolEnv {
  final List<Map<String, Object?>> intents = [];
  final List<(String, Map<String, Object?>)> devices = [];
  final List<String> asked = [];
  final List<(String, String, Map<String, Object?>)> providerCalls = [];

  bool grant = true;
  Launch launch = const Launched(clockApp);
  AppRef? resolves = clockApp;
  Map<String, DeviceReply> replies = {};
  List<String> labels = ['Maps', 'Notes', 'Google Keep'];
  List<String> relatedLabels = [];
  String providerAnswer = '{"content":[{"type":"text","text":"ok"}]}';

  @override
  Future<Launch> startIntent(Map<String, Object?> intent) async {
    intents.add(intent);
    return launch;
  }

  @override
  Future<AppRef?> resolve(Map<String, Object?> intent) async => resolves;

  @override
  Future<DeviceReply> device(String op, Map<String, Object?> args) async {
    devices.add((op, args));
    return replies[op] ?? const DeviceReply(true, 'done');
  }

  @override
  Future<String> callProvider(
    String package,
    String tool,
    Map<String, Object?> arguments, {
    required void Function(Progress) onProgress,
  }) async {
    providerCalls.add((package, tool, arguments));
    return providerAnswer;
  }

  @override
  Future<bool> permission(String permission) async {
    asked.add(permission);
    return grant;
  }

  @override
  Future<bool> granted(String permission) async => grant;

  @override
  Future<List<String>> appLabels() async => labels;

  @override
  Future<List<String>> related(String query, List<String> candidates) async =>
      relatedLabels;

  DateTime time = DateTime(2026, 3, 14, 9, 30);

  @override
  DateTime now() => time;
}

ToolRegistry registry({
  ActionMode Function(ToolProvider, Tool)? mode,
  List<ToolProvider> extra = const [],
}) => ToolRegistry.of([
  const PlanProvider(),
  ...builtInProviders,
  ...extra,
], mode: mode ?? (_, _) => ActionMode.ask);

RunContext context({bool tapped = true}) =>
    RunContext(tapped: tapped, status: (_) {});

Future<ToolRun> runIt(ToolRunner runner, String name, Object? args) async {
  final run = await runner.propose(name, args);
  expect(run.state, RunState.pending, reason: run.result);
  return runner.execute(run, tapped: true, update: (_) {});
}
