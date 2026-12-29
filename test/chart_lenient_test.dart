import 'dart:math' as math;

import 'package:aithra/src/chat/chart_repair.dart';
import 'package:aithra/src/chat/chart_spec.dart';
import 'package:aithra/src/chat/expr.dart';
import 'package:aithra/src/tools/tool_protocol.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('small-model plot specs that parse', () {
    PlotSpec plot(String json) => ChartSpec.parse('plot', json) as PlotSpec;

    test('math notation: superscripts, unicode minus and times', () {
      expect(compileExpr('x² + 1')(3), 10);
      expect(compileExpr('x³')(2), 8);
      expect(compileExpr('x¹⁰')(2), 1024);
      expect(compileExpr('x⁻²')(2), 0.25);
      expect(compileExpr('2×x − π')(1), closeTo(2 - math.pi, 1e-12));
      expect(compileExpr('5 − x')(2), 3);
    });

    test('JSON5 leniency: comments, trailing commas, bare keys, quotes', () {
      expect(plot('{"fn":["x",],"x":[-5,5,],}').xMax, 5);
      expect(plot('{\n // the curve\n "fn":"x" /* inline */\n}').sources, [
        'x',
      ]);
      expect(plot('{fn:"x",x:[-1,1]}').xMin, -1);
      expect(plot("{'fn':'2x'}").sources, ['2x']);
    });

    test('more than six functions or series draw', () {
      expect(
        plot('{"fn":["x","2x","3x","4x","5x","6x","7x"]}').functions,
        hasLength(7),
      );
      final many =
          ChartSpec.parse(
                'chart',
                '{"type":"line","labels":["a"],"series":['
                    '${List.filled(9, '{"data":[1]}').join(',')}]}',
              )
              as DataChart;
      expect(many.series, hasLength(9));
    });
  });

  group('what is left to the model to repair', () {
    String reason(String language, String source) {
      try {
        ChartSpec.parse(language, source);
      } on FormatException catch (e) {
        return e.message;
      }
      fail('should not parse: $source');
    }

    test('values and shapes that would need guessing are rejected, with '
        'the reason', () {
      expect(
        reason(
          'chart',
          '{"type":"bar","labels":["a"],"series":[{"data":["1,200"]}]}',
        ),
        contains('not a number'),
      );
      expect(
        reason('chart', '{"type":"bar","data":{"A":1}}'),
        contains('series'),
      );
      expect(
        reason(
          'chart',
          '{"type":"bar","labels":["A","B","C"],"series":[{"data":[1,2]}]}',
        ),
        contains('2 values for 3 labels'),
      );
      expect(
        reason('chart', '{"type":"bar chart","series":[]}'),
        contains('type'),
      );
      expect(reason('plot', '{"fn":"|x|"}'), contains('Cannot read'));
      expect(
        reason('chart', 'import matplotlib.pyplot as plt'),
        contains('JSON'),
      );
    });
  });

  group('ChartRepair', () {
    const bad =
        '{"type":"bar","labels":["A","B"],"series":[{"data":["1,200","45%"]}]}';
    const good =
        '{"type":"bar","labels":["A","B"],"series":[{"data":[1200,45]}]}';

    test('finds closed fences that do not parse and skips drawable ones', () {
      final found = ChartRepair.broken(
        'Here:\n```chart\n$bad\n```\nand\n```plot\n{"fn":"x"}\n```\n'
        '```chart\n$bad',
      );
      expect(found, hasLength(1));
      expect(found.single.language, 'chart');
      expect(found.single.source, bad);
      expect(found.single.reason, contains('not a number'));
    });

    test('the request carries the bad spec, the reason and the format', () {
      final chart = ChartRepair.broken('```chart\n$bad\n```').single;
      final text = ChartRepair.prompt(
        chart,
        question: 'Chart my costs',
      ).single.text;
      expect(text, contains('Chart my costs'));
      expect(text, contains(bad));
      expect(text, contains(chart.reason));
      expect(text, contains('"type" is bar (categories), column'));
    });

    test('accepts a corrected spec, bare or fenced, and nothing else', () {
      expect(ChartRepair.specIn(good), good);
      expect(ChartRepair.specIn('```json\n$good\n```'), good);
      expect(ChartRepair.check('chart', good), isNull);
      expect(ChartRepair.check('chart', bad), isNotNull);
      expect(ChartRepair.check('chart', 'Sorry, I cannot.'), isNotNull);
    });
  });

  group('a chart written as a call', () {
    test('is a fence in the reply, and no call', () {
      final (:text, :calls) = ChartRepair.fenced('Here it is.', [
        const RawCall('chart', {
          'type': 'bar',
          'labels': ['Q1', 'Q2'],
          'series': [
            {
              'name': 'Sales',
              'data': [3, 5],
            },
          ],
        }),
        const RawCall('remember', {
          'facts': ['Sells tea'],
        }),
      ]);
      expect(text, startsWith('Here it is.\n\n```chart\n{'));
      expect(ChartRepair.broken(text), isEmpty);
      expect(calls.single.name, 'remember');
    });

    test('that the engine could not read is told why, as any other', () {
      final (:text, :calls) = ChartRepair.fenced('', [
        unreadableCall('<|tool_call>call:chart{type:bar,data:[1'),
      ]);
      expect(calls, isEmpty);
      expect(ChartRepair.broken(text).single.source, '{type:bar,data:[1');
    });
  });
}
