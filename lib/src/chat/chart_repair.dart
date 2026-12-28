import 'dart:convert';

import '../platform/native.dart';
import '../tools/tool_protocol.dart';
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
        ?check(b.language, b.code),
  ];

  /// Why [source] cannot be drawn, or null when it can.
  static BrokenChart? check(String language, String source) {
    try {
      ChartSpec.parse(language, source);
      return null;
    } on FormatException catch (e) {
      return BrokenChart(language, source, e.message);
    }
  }

  /// The reply [text] with every chart among [calls] as a fence in it, and
  /// the other calls. A model that has tools may write a chart as a call to
  /// one named after the fence; it is the same spec.
  static ({String text, List<RawCall> calls}) fenced(
    String text,
    List<RawCall> calls,
  ) {
    bool isChart(RawCall c) => ChartSpec.languages.contains(c.name);
    if (!calls.any(isChart)) return (text: text, calls: calls);
    return (
      text: [
        if (text.trim().isNotEmpty) text,
        for (final c in calls)
          if (isChart(c))
            '```${c.name}\n${c.written ?? jsonEncode(c.arguments)}\n```',
      ].join('\n\n'),
      calls: [
        for (final c in calls)
          if (!isChart(c)) c,
      ],
    );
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

  /// The spec in a model [reply], without the fence it may have put around
  /// it anyway.
  static String specIn(String reply) {
    final fenced = parseMarkdown(reply).whereType<MdCode>().firstOrNull;
    return (fenced?.code ?? reply).trim();
  }
}
