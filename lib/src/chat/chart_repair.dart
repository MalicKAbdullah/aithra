import '../platform/native.dart';
import 'chart_spec.dart';
import 'markdown.dart';
import 'prompts.dart';

/// A closed ```plot or ```chart fence in a reply that cannot be drawn.
class BrokenChart {
  const BrokenChart(this.language, this.source, this.reason);

  final String language;
  final String source;

  /// The parser's message saying why the spec cannot be drawn.
  final String reason;
}

/// Asks the model to fix chart specs it wrote wrongly. The parser reads
/// only well-defined syntax, so what it rejects is repaired by the model
/// that meant it, and the result is accepted only if it then parses.
abstract final class ChartRepair {
  /// The closed chart fences in [content] that fail to parse, in order.
  static List<BrokenChart> broken(String content) => [
    for (final b in parseMarkdown(content))
      if (b is MdCode && b.closed && ChartSpec.languages.contains(b.language))
        if (_reason(b.language, b.code) case final reason?)
          BrokenChart(b.language, b.code, reason),
  ];

  static String? _reason(String language, String source) {
    try {
      ChartSpec.parse(language, source);
      return null;
    } on FormatException catch (e) {
      return e.message;
    }
  }

  static List<EngineTurn> prompt(BrokenChart chart) => [
    EngineTurn(
      'user',
      'This ```${chart.language} block could not be drawn.\n\n'
          'Problem: ${chart.reason}\n\n'
          'Block:\n${chart.source}\n\n'
          '$chartFormat\n\n'
          'Reply with the corrected spec only: one JSON object, no fence '
          'and no other text.',
    ),
  ];

  /// The corrected spec in a model [reply], or null when it still cannot be
  /// drawn. A reply that wrapped the spec in a fence anyway is unwrapped.
  static String? corrected(String language, String reply) {
    final fenced = parseMarkdown(reply).whereType<MdCode>().firstOrNull;
    final source = (fenced?.code ?? reply).trim();
    return _reason(language, source) == null ? source : null;
  }
}
