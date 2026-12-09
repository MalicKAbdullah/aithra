import '../../tool.dart';
import 'reminders.dart';

class UpdateReminder extends Tool {
  const UpdateReminder();

  @override
  String get name => 'update_reminder';
  @override
  String get description => 'Change the time or text of a reminder by its id.';
  @override
  String get title => 'Change a reminder';
  @override
  String verb(Map<String, Object?> a) => 'Change reminder';
  @override
  String get blurb => 'Move or reword a reminder.';
  @override
  ToolRisk get risk => ToolRisk.confirm;
  @override
  Map<String, Object?> get inputSchema => objectSchema(
    {
      'id': stringProp('Reminder id, from list_reminders or set_reminder.'),
      'text': stringProp('New text.'),
      'at': dateTimeProp('New time.'),
      'in': durationProp('Or: how long from now.'),
    },
    required: ['id'],
  );

  @override
  String summary(Map<String, Object?> a) => [
    if (a['text'] case final String t) t,
    if (a['at'] case final String at) cardDayTime(localTime(at)),
    if (a['in'] case final String after) 'in $after',
  ].join(' · ');

  @override
  Future<Resolution> resolve(ToolEnv env, Map<String, Object?> args) async {
    if (args.length == 1) {
      return const Unresolved('Say what to change: text, at or in.');
    }
    return checkReminderTime(args, env.now(), needed: false);
  }

  @override
  Future<ToolResult> run(
    ToolEnv env,
    Map<String, Object?> a,
    RunContext context,
  ) async {
    final id = a['id']! as String;
    final old = (await listReminders(
      env,
    )).where((r) => r['id'] == id).firstOrNull;
    if (old == null) {
      return ToolResult.failed(
        'No reminder has id $id. Find it with list_reminders.',
        const Failure('That reminder isn’t set'),
      );
    }
    final when =
        reminderTime(a, env.now()) ??
        DateTime.fromMillisecondsSinceEpoch(old['at']! as int);
    final text = a['text'] ?? old['text'];
    final r = await env.device('reminder.set', {
      'id': id,
      'at': when.millisecondsSinceEpoch,
      'text': text,
    });
    if (!r.ok) return reminderBlocked(r);
    return ToolResult.ok(
      'Reminder $id is now "$text" at ${cardDayTime(when)}.',
      Outcome(
        OutcomeKind.completed,
        'Reminder changed',
        detail: '$text · ${cardDayTime(when)}',
        undo: DeviceUndo('reminder.set', {
          'id': id,
          'at': old['at'],
          'text': old['text'],
        }),
      ),
    );
  }
}
