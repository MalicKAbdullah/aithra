import '../../tool.dart';
import 'reminders.dart';

class UpdateReminder extends Tool {
  const UpdateReminder();

  @override
  String get name => 'update_reminder';
  @override
  String get description => 'Change the time or text of a reminder.';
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
      ...whichReminder,
      'text': stringProp('New text, only to reword it.'),
      ...reminderTimeProps,
    },
    required: ['which'],
  );

  @override
  String summary(Map<String, Object?> a) =>
      [if (a['text'] case final String t) t, ?reminderTimeText(a)].join(' · ');

  @override
  Future<Resolution> resolve(ToolEnv env, Map<String, Object?> args) async {
    final timed = reminderTimeProps.keys.any((k) => args[k] != null);
    if (!timed && args['text'] == null) {
      return const Unresolved('Say what to change: the text or the time.');
    }
    return settleReminder(
      env,
      args,
      (reminder, args) => timed
          ? settleReminderTime(
              args,
              env.now(),
              current: DateTime.fromMillisecondsSinceEpoch(
                reminder['at']! as int,
              ),
            )
          : Resolved(args),
    );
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
        'The reminder "${a['which']}" is no longer set.',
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
      'The reminder is now "$text" at ${cardDayTime(when)}.',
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
