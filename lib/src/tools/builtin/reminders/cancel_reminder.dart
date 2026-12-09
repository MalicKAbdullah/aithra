import '../../tool.dart';
import 'reminders.dart';

class CancelReminder extends Tool {
  const CancelReminder();

  @override
  String get name => 'cancel_reminder';
  @override
  String get description => 'Cancel a reminder by its id.';
  @override
  String get title => 'Cancel a reminder';
  @override
  String verb(Map<String, Object?> a) => 'Cancel reminder';
  @override
  String get blurb => 'Remove a reminder.';
  @override
  ToolRisk get risk => ToolRisk.confirm;
  @override
  Map<String, Object?> get inputSchema => objectSchema(
    {'id': stringProp('Reminder id, from list_reminders or set_reminder.')},
    required: ['id'],
  );

  @override
  String summary(Map<String, Object?> a) => 'Reminder ${a['id']}';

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
        'No reminder has id $id. Find it with list_reminders.',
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
