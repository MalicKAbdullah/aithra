import '../../tool.dart';
import 'clock.dart';

/// The alarms Aithra set (its ledger), and the next alarm on the phone,
/// the one alarm Android shows other apps (AlarmManager.getNextAlarmClock).
class ListAlarms extends Tool {
  const ListAlarms();

  @override
  String get name => 'list_alarms';
  @override
  String get description =>
      'List the alarms you set, and the next alarm on the phone.';
  @override
  String get title => 'Your alarms';
  @override
  String verb(Map<String, Object?> a) => 'Check';
  @override
  String get blurb => 'See the alarms Aithra set.';
  @override
  ToolRisk get risk => ToolRisk.readOnly;
  @override
  Map<String, Object?> get inputSchema => objectSchema({});

  @override
  String summary(Map<String, Object?> a) => 'Alarms Aithra set';

  @override
  Future<ToolResult> run(
    ToolEnv env,
    Map<String, Object?> a,
    RunContext context,
  ) async {
    final r = await env.device('ledger.list', {'kind': 'alarm'});
    final items = [
      for (final i in r.data['items']! as List)
        Map<String, Object?>.from(i as Map),
    ];
    final next = await env.device('clock.next', {});
    final at = next.data['at'] as int?;
    final nextText = at == null
        ? 'No alarm is set on the phone.'
        : 'The next alarm on the phone rings '
              '${cardDayTime(DateTime.fromMillisecondsSinceEpoch(at))}.';
    return ToolResult.ok(
      '${items.isEmpty ? 'You have set no alarms that are still on.' : 'Alarms you set: ${items.map(alarmText).join('; ')}.'} '
      '$nextText Alarms set in the clock app itself are not visible to you.',
      Outcome(
        OutcomeKind.read,
        switch (items.length) {
          0 => 'No alarms set by Aithra',
          1 => '1 alarm set by Aithra',
          final n => '$n alarms set by Aithra',
        },
        detail: items.isEmpty ? null : items.map(alarmText).join(', '),
      ),
    );
  }
}
