import '../../tool.dart';
import 'reminders.dart';

class CancelReminder extends Tool {
  const CancelReminder();

  @override
  String get name => 'cancel_reminder';
  @override
  String get description => 'Cancel a reminder.';
  @override
  String get title => 'Cancel a reminder';
  @override
  String verb(Map<String, Object?> a) => 'Cancel reminder';
  @override
  String get blurb => 'Remove a reminder.';
  @override
  ToolRisk get risk => ToolRisk.confirm;
  @override
  Map<String, Object?> get inputSchema =>
      objectSchema(whichReminder, required: ['which']);

  @override
  Future<Resolution> resolve(ToolEnv env, Map<String, Object?> args) =>
      settleReminder(env, args, (_, args) => Resolved(args));

  @override
  String summary(Map<String, Object?> a) => '${a['which']}';

  @override
  Future<ToolResult> run(
    ToolEnv env,
    Map<String, Object?> a,
    RunContext context,
  ) async {
    final id = a['id']! as String;
    final r = await env.device('reminder.cancel', {'id': id});
    if (!r.ok) {
      return ToolResult.failed(
        'The reminder "${a['which']}" is no longer set.',
        const Failure('That reminder isn’t set'),
      );
    }
    final removed = Map<String, Object?>.from(r.data['removed']! as Map);
    final at = DateTime.fromMillisecondsSinceEpoch(removed['at']! as int);
    return ToolResult.ok(
      'Cancelled: ${reminderLine(removed)}.',
      Outcome(
        OutcomeKind.completed,
        'Reminder cancelled',
        detail: '${removed['text']} · ${cardDayTime(at)}',
        undo: at.isAfter(env.now())
            ? DeviceUndo('reminder.set', {
                'id': id,
                'at': removed['at'],
                'text': removed['text'],
              })
            : null,
      ),
    );
  }
}
