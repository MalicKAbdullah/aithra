// What the model wrote in a run of the drawing eval, as it must be read.
import 'package:aithra/src/chat/chart_repair.dart';
import 'package:aithra/src/chat/chart_spec.dart';
import 'package:aithra/src/chat/markdown.dart';
import 'package:aithra/src/chat/visual_spec.dart';
import 'package:flutter_test/flutter_test.dart';

const _v02 = r'''
```chart
{"type":"pie","title":"Money Spending Breakdown","data":[{"label":"Rent","value":820},{"label":"Groceries","value":398},{"label":"Transport","value":146},{"label":"Eating Out","value":118},{"label":"Phone","value":35}]}
```
Your money is allocated to rent, groceries, transport, eating out, and phone.''';

const _v07 = r'''
```timeline
Date | Event
------- | --------
Tuesday 2026-12-08 | Book the van
Friday | Pack
Saturday | Get keys
Sunday | Move
```
Here is your week laid out.''';

const _x02 = r'''
```chart
{"type":"pie","title":"Expenses Breakdown","labels":["Rent","Food","Travel"],"series":[{"name":"Expense","data":[900,400,150]}]}
```
The pie chart shows the distribution of the specified expenses.''';

const _x04 = r'''
```timeline
Date | Event
--- | ---
Egg | A butterfly egg is laid on a host plant.
Larva | The egg hatches into a larva, commonly known as a caterpillar.
Pupa | The caterpillar forms a chrysalis and transforms into a pupa.
Adult | The butterfly emerges from the chrysalis and flies away to reproduce.
```
The life cycle of a butterfly involves four main stages: egg, larva (caterpillar), pupa (chrysalis), and adult.''';

const _x05 = r'''
```timeline
Monday | design
Wednesday | build
Friday | release
```
This timeline outlines the schedule for the project phases.''';

const _x06 = r'''
```decision
Is the lamp plugged in? Yes: Check the outlet. No: Plug it in.
Is the power switch on? Yes: Check the switch. No: Turn the switch on.
Is the light bulb intact? Yes: Replace the bulb. No: Replace the bulb.
```
The lamp will not turn on if any of the preceding conditions are not met.''';

const _tyre = r'''
```steps
Loosen the lug nuts
Raise the vehicle
Remove the wheel
Place the spare tire on the axle
Hand-tighten the lug nuts
Lower the vehicle
Remove the spare tire and put the flat tire back on
Tighten the lug nuts with the correct torque
Drive slowly to a service station
```
This is the procedure for changing a flat tyre.''';

const _butterfly = r'''
```steps
Egg
Larva (Caterpillar)
Pupa (Chrysalis)
Adult Butterfly
```
The life cycle of a butterfly involves four main stages: egg, larva (caterpillar), pupa (chrysalis), and adult butterfly.''';

MdCode _block(String reply) => parseMarkdown(reply).whereType<MdCode>().single;

Visual _visual(String reply) {
  final b = _block(reply);
  return Visual.parse(b.language, b.code, title: b.title);
}

DataChart _chart(String reply) =>
    ChartSpec.parse('chart', _block(reply).code) as DataChart;

void main() {
  test('data as label and value objects is a chart', () {
    final c = _chart(_v02);
    expect(c.labels, ['Rent', 'Groceries', 'Transport', 'Eating Out', 'Phone']);
    expect(
      [for (final v in c.series.single.values) v.$2],
      [820, 398, 146, 118, 35],
    );
    expect(_chart(_x02).labels, ['Rent', 'Food', 'Travel']);
  });

  test('a table inside a block gives its rows as entries', () {
    for (final (reply, first) in [
      (_v07, 'Tuesday 2026-12-08'),
      (_x04, 'Egg'),
    ]) {
      final t = _visual(reply) as Timeline;
      expect(t.title, '');
      expect(t.events, hasLength(4));
      expect(t.events.first.date, first);
      expect(t.text, isNot(contains('---')));
    }
  });

  test('the first line of a block is an entry', () {
    final t = _visual(_x05) as Timeline;
    expect(t.title, '');
    expect(
      [for (final e in t.events) e.date],
      ['Monday', 'Wednesday', 'Friday'],
    );
    expect(t.text, startsWith('Monday: design'));
  });

  test('several questions under "decision" are a plain list', () {
    final b = _block(_x06);
    expect(Visual.languages, contains(b.language));
    expect(() => Visual.parse(b.language, b.code), throwsFormatException);
    expect(
      () => Visual.parse('decide', '${b.code}\n${b.code}'),
      throwsFormatException,
    );
    expect(Visual.readable(b.code), hasLength(3));
  });

  test('a block without a title keeps its first step', () {
    final s = _visual(_tyre) as Steps;
    expect(s.title, '');
    expect(s.steps, hasLength(9));
    expect(s.steps.first.$1, 'Loosen the lug nuts');
    final c = _visual(_butterfly) as Steps;
    expect(c.steps.first.$1, 'Egg');
  });

  test('a repaired spec takes the place of its own block', () {
    const block = '```chart\n{"a":1}\n```';
    const reply = 'A\n\n$block\n\nB\n\n$block\nC';
    var text = reply;
    for (final (i, broken) in ChartRepair.broken(reply).reversed.indexed) {
      text = ChartRepair.replaced(text, broken, '{"n":$i}');
    }
    expect(
      text,
      'A\n\n```chart\n{"n":1}\n```\n\nB\n\n```chart\n{"n":0}\n```\nC',
    );
  });

  test('a block without numbers is not sent for repair', () {
    expect(ChartRepair.broken('```chart\n```'), isEmpty);
    expect(ChartRepair.broken('```chart {"type":"bar"}\n```'), isEmpty);
  });

  test('a chart that cannot be drawn still shows its numbers', () {
    final (title, lines) = DataChart.numbersIn(
      '{"title":"T","labels":["a","b"],"values":[1,2]}',
    );
    expect(title, 'T');
    expect(lines, ['a: 1', 'b: 2']);
    expect(
      DataChart.numbersIn('{"slices":[{"label":"Rent","value":900}]}').$2,
      ['Rent: 900'],
    );
    expect(DataChart.numbersIn('{"type":"bar"}').$2, isEmpty);
    expect(DataChart.numbersIn('{"type":').$2, isEmpty);
  });
}
