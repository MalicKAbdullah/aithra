import '../../tool.dart';

class GetDateTime extends Tool {
  const GetDateTime();

  @override
  String get name => 'get_datetime';
  @override
  String get description =>
      "The current local date, time and weekday and the phone's time zone.";
  @override
  String get title => 'Date and time';
  @override
  String verb(Map<String, Object?> a) => 'Check';

  @override
  String get blurb => 'Tell the date, time and time zone.';
  @override
  ToolRisk get risk => ToolRisk.readOnly;
  @override
  Map<String, Object?> get inputSchema => objectSchema({});

  @override
  String summary(Map<String, Object?> a) => 'Now';

  @override
  Future<ToolResult> run(
    ToolEnv env,
    Map<String, Object?> a,
    RunContext context,
  ) async {
    final now = env.now();
    final zone = await env.device('timezone', {});
    const days = [
      'Monday',
      'Tuesday',
      'Wednesday',
      'Thursday',
      'Friday',
      'Saturday',
      'Sunday',
    ];
    final offset = now.timeZoneOffset;
    final sign = offset.isNegative ? '-' : '+';
    final o = offset.abs();
    final utc = 'UTC$sign${two(o.inHours)}:${two(o.inMinutes % 60)}';
    return ToolResult.ok(
      '${dayAndTime(now)} ${days[now.weekday - 1]}, time zone ${zone.text} '
      '($utc)',
      Outcome(
        OutcomeKind.read,
        cardDayTime(now),
        detail: '${zone.text} · $utc',
      ),
    );
  }
}
