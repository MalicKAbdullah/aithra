import '../../../chat/expr.dart';
import '../../tool.dart';

class Calculate extends Tool {
  const Calculate();

  @override
  String get name => 'calculate';
  @override
  String get description =>
      'Work out arithmetic exactly: + - * / ^, parentheses, pi, e, sqrt, '
      'sin, cos, ln, log, abs. For unit conversions write the factors out.';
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
