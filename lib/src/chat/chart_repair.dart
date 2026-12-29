import 'dart:convert';

import '../platform/native.dart';
import '../tools/tool_protocol.dart';
import 'chart_spec.dart';
import 'markdown.dart';
import 'prompts.dart';

/// A closed ```plot or ```chart fence in a reply that cannot be drawn, or
/// that may be drawn wrong ([points]).
class BrokenChart {
  const BrokenChart(
    this.language,
    this.source,
    this.reason, {
    this.line,
    this.points = false,
  });

  final String language;
  final String source;

  /// The parser's message saying why the spec cannot be drawn.
  final String reason;

  /// Whether it can be drawn, as a line through points at numbers. For a
  /// formula the model works such points out itself, and gets them wrong.
  final bool points;

  /// The line of the reply its fence opens on.
  final int? line;
}

/// Asks the model to fix chart specs it wrote wrongly. The parser reads
/// only well-defined syntax, so what it rejects is repaired by the model
/// that meant it, and the result is accepted only if it then parses.
abstract final class ChartRepair {
  /// The closed chart fences in [content] that fail to parse, in order. An
  /// empty one, or data without a number, is left out: there is nothing to
  /// repair it from, and a model asked to would make its numbers up.
  static List<BrokenChart> broken(String content) => [
    for (final b in parseMarkdown(content))
      if (b is MdCode &&
          b.closed &&
          ChartSpec.languages.contains(b.language) &&
          b.code.trim().isNotEmpty &&
          (b.language == 'plot' || b.code.contains(_digit)))
        ?check(b.language, b.code, line: b.line),
  ];

  static final _digit = RegExp(r'\p{Nd}', unicode: true);

  /// [content] with the block [chart] holding [spec]. Blocks are replaced
  /// from the last to the first, so that the lines of the others stand.
  static String replaced(String content, BrokenChart chart, String spec) {
    final lines = content.split('\n');
    final open = chart.line!;
    final indent = lines[open].length - lines[open].trimLeft().length;
    final pad = ' ' * indent;
    final fence = RegExp('`{3,}|~{3,}').firstMatch(lines[open])![0]!;
    // A spec that begins on the opening line has one line fewer below it.
    final below =
        chart.source.split('\n').length - (lines[open].contains('{') ? 1 : 0);
    lines.replaceRange(open + 1, open + 1 + below, [
      for (final l in spec.split('\n')) '$pad$l',
    ]);
    lines[open] = '$pad$fence${languageFor(spec, chart)}';
    return lines.join('\n');
  }

  /// The charts in [content] that are a line through points at numbers.
  static List<BrokenChart> points(String content) => [
    for (final b in parseMarkdown(content))
      if (b is MdCode &&
          b.closed &&
          b.language == 'chart' &&
          _throughNumbers(b.code))
        BrokenChart(
          b.language,
          b.code,
          'A formula must be given as "fn", not as points',
          line: b.line,
          points: true,
        ),
  ];

  static bool _throughNumbers(String source) {
    try {
      final chart = ChartSpec.parse('chart', source);
      return chart is DataChart &&
          chart.type == ChartType.line &&
          chart.labels.every((l) => num.tryParse(l) != null);
    } on FormatException {
      return false;
    }
  }

  /// Why [source] cannot be drawn, or null when it can.
  static BrokenChart? check(String language, String source, {int? line}) {
    try {
      ChartSpec.parse(language, source);
      return null;
    } on FormatException catch (e) {
      return BrokenChart(language, source, e.message, line: line);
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

  /// The request to correct [chart], drawn for [question]: what the block
  /// left out is often there.
  static List<EngineTurn> prompt(
    BrokenChart chart, {
    required String question,
  }) => [
    EngineTurn(
      'user',
      'The user asked: $question\n\n'
          'This ```${chart.language} block in the answer '
          '${chart.points ? 'may be wrong' : 'could not be drawn'}.\n\n'
          'Problem: ${chart.reason}\n\n'
          'Block:\n${chart.source}\n\n'
          '$chartFormat\n\n'
          'If the user asked for a formula, use "fn" with that formula, not '
          'points. If they gave the numbers, keep them. '
          'Reply with the corrected spec only: one JSON object, no fence '
          'and no other text.',
    ),
  ];

  /// The fence language for the corrected [spec] of [chart]: a formula first
  /// written as points comes back as a formula.
  static String languageFor(String spec, BrokenChart chart) =>
      ChartSpec.languageOf(spec, closed: true) ?? chart.language;

  /// The spec in a model [reply], without the fence it may have put around
  /// it anyway.
  static String specIn(String reply) {
    final fenced = parseMarkdown(reply).whereType<MdCode>().firstOrNull;
    return (fenced?.code ?? reply).trim();
  }
}
