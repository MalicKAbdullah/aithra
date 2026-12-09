import '../../tool.dart';
import 'reminders.dart';

class SetReminder extends Tool {
  const SetReminder();

  @override
  String get name => 'set_reminder';
  @override
  String get description => 'Remind the user of something with a notification.';
  @override
  String get title => 'Set a reminder';
  @override
  String verb(Map<String, Object?> a) => 'Set reminder';
  @override
  String get blurb => 'Get a notification at the time you choose.';
  @override
  ToolRisk get risk => ToolRisk.confirm;
  @override
  String? get permission => postNotifications;
  @override
  Map<String, Object?> get inputSchema => objectSchema(
    {
      'text': stringProp('What to remind of.'),
      'at': dateTimeProp('When.'),
      'in': durationProp('Or: how long from now.'),
    },
    required: ['text'],
  );

  @override
  String summary(Map<String, Object?> a) => [
    '${a['text']}',
    if (a['at'] case final String at) cardDayTime(localTime(at)),
    if (a['in'] case final String after) 'in $after',
  ].join(' · ');

  @override
  Future<Resolution> resolve(ToolEnv env, Map<String, Object?> args) async =>
      checkReminderTime(args, env.now(), needed: true);

  @override
  Future<ToolResult> run(
    ToolEnv env,
    Map<String, Object?> a,
    RunContext context,
  ) async {
    final when = reminderTime(a, env.now())!;
    final r = await env.device('reminder.set', {
      'at': when.millisecondsSinceEpoch,
      'text': a['text'],
    });
    if (!r.ok) return reminderBlocked(r);
    final id = r.data['id']! as String;
    return ToolResult.ok(
      'Reminder "${a['text']}" set for ${cardDayTime(when)} (id $id).',
      Outcome(
        OutcomeKind.completed,
        'Reminder set',
        detail: '${a['text']} · ${cardDayTime(when)}',
        undo: DeviceUndo('reminder.cancel', {'id': id}),
      ),
    );
  }
}
