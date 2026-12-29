import 'package:aithra/src/chat/chart_repair.dart';
import 'package:aithra/src/chat/chart_spec.dart';
import 'package:aithra/src/chat/markdown.dart';
import 'package:flutter_test/flutter_test.dart';

/// The charts [reply] draws; it fails when one cannot be drawn.
List<ChartSpec> drawn(String reply) => [
  for (final b in parseMarkdown(reply))
    if (b is MdCode && ChartSpec.languages.contains(b.language))
      ChartSpec.parse(b.language, b.code),
];

void main() {
  // Each reply is one Gemma 4 wrote.
  group('a reply that says it drew a chart draws it', () {
    DataChart chart(String reply) => drawn(reply).single as DataChart;

    test('when the fence is called json', () {
      final c = chart(
        '```json\n{"type":"bar","title":"Groceries","labels":["January",'
        '"February"],"series":[{"name":"Spending","data":[220,180]}]}\n```\n'
        'This bar chart shows your spending.',
      );
      expect(c.labels, ['January', 'February']);
      expect(c.series.single.values.map((v) => v.$2), [220, 180]);
    });

    test('when the spec begins on the opening line', () {
      for (final open in ['plot ', 'plot holds ', 'plot']) {
        final p =
            drawn(
                  '```$open{"fn":["x^2 - 3"],"x":[-4, 4]}\n```\nThe curve.',
                ).single
                as PlotSpec;
        expect((p.xMin, p.xMax), (-4, 4), reason: open);
        expect(p.functions.single(2), 1);
      }
    });

    test('when each part of a pie is a series of its own', () {
      final c = chart(
        '```json\n{\n"type": "pie",\n"series": [\n{"name": "Rent",'
        '"data": 900},\n{"name": "Food","data": 400}\n]\n}\n```',
      );
      expect(c.type, ChartType.pie);
      expect(c.labels, ['Rent', 'Food']);
      expect(c.series.single.values.map((v) => v.$2), [900, 400]);
    });

    test('when its data is a list on each axis', () {
      final c = chart(
        '```chart\n{"type":"line","data":[{"x":["Monday","Tuesday"],'
        '"y":[71.2,70.9]}]}\n```',
      );
      expect(c.labels, ['Monday', 'Tuesday']);
      expect(c.series.single.values.map((v) => v.$2), [71.2, 70.9]);
    });

    test('when each value is a list, or the axes stand alone', () {
      final pie = chart(
        '```json\n{"type":"pie","series":[{"name":"Rent","data":[900]},'
        '{"name":"Food","data":[400]}]}\n```',
      );
      expect(pie.labels, ['Rent', 'Food']);
      final line = chart(
        '```plot\n{"type":"line","title":"Weight","x":["Monday","Tuesday"],'
        '"y":[71.2,70.9]}\n```',
      );
      expect(line.labels, ['Monday', 'Tuesday']);
      expect(line.title, 'Weight');
      expect(line.series.single.name, isEmpty);
    });

    test('when its data is points or datasets', () {
      final points = chart(
        '```chart\n{"type":"line","data":[{"x":"Mon","y":3},'
        '{"x":"Tue","y":5}]}\n```',
      );
      expect(points.labels, ['Mon', 'Tue']);
      final sets = chart(
        '```json\n{"type":"bar","data":{"labels":["Q1","Q2"],"datasets":['
        '{"label":"2024","data":[10,12]},{"label":"2025","data":[14,15]}]}}'
        '\n```',
      );
      expect(sets.series.map((s) => s.name), ['2024', '2025']);
      final bare = chart(
        '```chart\n{"type":"pie","labels":["Rent","Food"],'
        '"datasets":[{"data":[900,400]}]}\n```',
      );
      expect(bare.labels, ['Rent', 'Food']);
    });
  });

  group('says the same in other words', () {
    void reads(String name, String json, {List<double>? values}) =>
        test(name, () {
          final c = ChartSpec.parse('chart', json) as DataChart;
          expect(c.labels, ['Mon', 'Tue']);
          expect(c.series.single.values.map((v) => v.$2), values ?? [3, 5]);
        });
    reads(
      'slices',
      '{"type":"pie","slices":[{"label":"Mon","value":3},'
          '{"label":"Tue","value":5}]}',
    );
    reads(
      'a label with data',
      '{"type":"line","data":[{"label":"Mon","data":[3]},'
          '{"label":"Tue","data":5}]}',
    );
    reads(
      'an object for each axis',
      '{"type":"line","data":[{"x":["Mon","Tue"]},{"y":[3,5]}]}',
    );
    reads(
      'points in a series',
      '{"type":"line","series":[{"name":"W","data":[{"x":"Mon","y":3},'
          '{"x":"Tue","y":5}]}]}',
    );
    test('a formula with a chart type is a formula', () {
      const source = '{"type":"line","title":"y","fn":["x^2"],"x":[-4,4]}';
      expect(ChartSpec.languageOf(source, closed: true), 'plot');
    });
  });

  test('only a line through points at numbers may be a formula', () {
    String line(String x) =>
        '```chart\n{"type":"line","data":[{"x":$x,"y":[13,-3,13]}]}\n```';
    expect(ChartRepair.points(line('[-4,0,4]')).single.points, isTrue);
    expect(ChartRepair.points(line('["Mon","Tue","Wed"]')), isEmpty);
    expect(
      ChartRepair.points(
        '```chart\n{"type":"bar","labels":[2024,2025],'
        '"series":[{"data":[3,5]}]}\n```',
      ),
      isEmpty,
    );
  });

  test('points that cannot be drawn may come back as the formula', () {
    const reply = '```chart\n{"type":"line","data":[{"x":[-2,2],}\n```\nDone.';
    final broken = ChartRepair.broken(reply).single;
    const formula = '{"fn":["x^3"],"x":[-2,2]}';
    final language = ChartRepair.languageFor(formula, broken);
    expect(ChartRepair.check(language, formula), isNull);
    expect(
      ChartRepair.replaced(reply, broken, formula),
      '```plot\n$formula\n```\nDone.',
    );
  });

  test('other JSON stays code, and lists of unlike lengths go to repair', () {
    for (final code in [
      '{"name":"Ana","type":"user"}',
      '[1, 2]',
      '{"type":"object","data":[]}',
    ]) {
      final b = parseMarkdown('```json\n$code\n```').single as MdCode;
      expect(b.language, 'json', reason: code);
    }
    expect(
      ChartRepair.broken(
        '```json\n{"type":"line","data":[{"x":["a","b"],"y":[1]}]}\n```',
      ).single.language,
      'chart',
    );
  });

  test('a block named after a kind of chart goes to repair', () {
    final broken = ChartRepair.broken('```pie\nRent: 62%\nFood: 40%\n```');
    expect(broken.single.language, 'chart');
  });

  test('a chart being written under the name json is one from its start', () {
    final b = parseMarkdown('```json\n{"type":"bar","tit').single as MdCode;
    expect((b.language, b.closed), ('chart', false));
  });

  test('a repaired spec takes the place of one on the opening line', () {
    const reply = 'Here:\n```plot {"fn":["|x|"]}\n```\nThe curve.';
    final broken = ChartRepair.broken(reply).single;
    expect(
      ChartRepair.replaced(reply, broken, '{"fn":["abs(x)"]}'),
      'Here:\n```plot\n{"fn":["abs(x)"]}\n```\nThe curve.',
    );
  });
}
