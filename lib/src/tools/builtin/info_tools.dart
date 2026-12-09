import '../../chat/expr.dart';
import '../tool.dart';

class Calculate extends Tool {
  const Calculate();

  @override
  String get name => 'calculate';
  @override
  String get description =>
      'Evaluate an arithmetic expression and return the number. Use +, -, '
      '*, /, ^, parentheses, pi, e and functions such as sqrt, sin, cos, '
      'ln, log, abs. Also for unit conversions: write the factors out.';
  @override
  String get title => 'Calculate';
  @override
  String verb(Map<String, Object?> a) => 'Calculate';

  @override
  String get blurb => 'Work out sums and conversions exactly.';
  @override
  ToolRisk get risk => ToolRisk.readOnly;
  @override
  Map<String, Object?> get inputSchema => objectSchema(
    {'expression': stringProp('The expression, for example (3+4)*2.5.')},
    required: ['expression'],
  );

  @override
  String summary(Map<String, Object?> a) => '${a['expression']}';

  @override
  Future<ToolResult> run(
    ToolEnv env,
    Map<String, Object?> a,
    RunContext context,
  ) async {
    final expression = a['expression']! as String;
    final double value;
    try {
      value = compileExpr(expression, variable: false)(0);
    } on FormatException catch (e) {
      return ToolResult.failed(
        e.message,
        const Failure('Couldn’t work that out.'),
      );
    }
    if (!value.isFinite) {
      return const ToolResult.failed(
        'The result is not a finite number.',
        Failure('The result isn’t a finite number.'),
      );
    }
    final text = formatNumber(value);
    return ToolResult.ok(
      text,
      Outcome(OutcomeKind.read, '$expression = $text'),
    );
  }
}

/// A number without a trailing `.0`, and without float noise past the 15
/// digits a double holds.
String formatNumber(double v) {
  if (v == v.truncateToDouble() && v.abs() < 1e15) return v.toInt().toString();
  return double.parse(v.toStringAsPrecision(15)).toString();
}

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

class InfoProvider extends ToolProvider {
  const InfoProvider();

  @override
  String get id => 'info';
  @override
  String get title => 'Math and time';
  @override
  String get description => 'Exact sums, the date and time';
  @override
  bool get builtIn => true;
  @override
  List<Tool> get tools => const [Calculate(), GetDateTime()];
}
