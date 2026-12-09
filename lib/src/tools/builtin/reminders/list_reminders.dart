import '../../tool.dart';
import 'reminders.dart';

class ListReminders extends Tool {
  const ListReminders();

  @override
  String get name => 'list_reminders';
  @override
  String get description => 'List upcoming reminders with their ids.';
  @override
  String get title => 'Your reminders';
  @override
  String verb(Map<String, Object?> a) => 'Check';
  @override
  String get blurb => 'See your upcoming reminders.';
  @override
  ToolRisk get risk => ToolRisk.readOnly;
  @override
  Map<String, Object?> get inputSchema => objectSchema({});

  @override
  String summary(Map<String, Object?> a) => 'Upcoming';

  @override
  Future<ToolResult> run(
    ToolEnv env,
    Map<String, Object?> a,
    RunContext context,
  ) async {
    final items = await listReminders(env);
    return ToolResult.ok(
      items.isEmpty
          ? 'No reminders are set.'
          : items.map(reminderLine).join('\n'),
      Outcome(
        OutcomeKind.read,
        switch (items.length) {
          0 => 'No reminders',
          1 => '1 reminder',
          final n => '$n reminders',
        },
        detail: items.isEmpty ? null : items.map((r) => r['text']).join(', '),
      ),
    );
  }
}
