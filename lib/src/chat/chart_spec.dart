import 'dart:math' as math;

import 'expr.dart';
import 'json5.dart';

/// What a ```plot or ```chart fence in a reply asks Aithra to draw.
sealed class ChartSpec {
  const ChartSpec({required this.title});

  final String title;

  /// Fence languages that hold a spec.
  static const languages = {'plot', 'chart'};

  /// The fence language of the spec that [source] holds, or null when it is
  /// other code. Until it is [closed], only its first key tells.
  static String? languageOf(String source, {required bool closed}) {
    final opening = _opensChart.hasMatch(source)
        ? 'chart'
        : _opensPlot.hasMatch(source)
        ? 'plot'
        : null;
    if (!closed || !source.trimLeft().startsWith('{')) return opening;
    final Object? json;
    try {
      json = parseJson5(source);
    } on FormatException {
      return opening;
    }
    return switch (json) {
      {'fn': String() || List<Object?>()} => 'plot',
      {'type': final String type}
          when ChartType.values.any((t) => t.name == type) &&
              const [
                'series',
                'data',
                'slices',
                'datasets',
                'y',
              ].any(json.containsKey) =>
        'chart',
      _ => opening,
    };
  }

  static final _opensChart = RegExp(
    '^\\s*\\{\\s*["\']?type["\']?\\s*:\\s*'
    '["\'](?:${ChartType.values.map((t) => t.name).join('|')})["\']',
  );
  static final _opensPlot = RegExp('^\\s*\\{\\s*["\']?fn["\']?\\s*:');

  /// Reads the JSON in a [language] fence. Throws a [FormatException] that
  /// says what is wrong when the spec cannot be drawn.
  static ChartSpec parse(String language, String source) {
    final Object? json;
    try {
      json = parseJson5(source);
    } on FormatException catch (e) {
      throw FormatException('The spec is not valid JSON: ${e.message}');
    }
    if (json is! Map<String, Object?>) {
      throw const FormatException('The spec must be a JSON object');
    }
    return language == 'plot' ? PlotSpec._from(json) : DataChart._from(json);
  }
}

/// Graphs of functions of x: `{"fn": ["sin(x)", "x^2/4"], "x": [-6.28, 6.28]}`.
class PlotSpec extends ChartSpec {
  PlotSpec({
    required super.title,
    required this.functions,
    required this.sources,
    required this.xMin,
    required this.xMax,
    this.yMin,
    this.yMax,
  });

  factory PlotSpec._from(Map<String, Object?> json) {
    final fn = json['fn'];
    final sources = switch (fn) {
      final String s => [s],
      final List<Object?> l when l.isNotEmpty && l.every((e) => e is String) =>
        l.cast<String>(),
      _ => throw const FormatException(
        '"fn" must be a formula or a list of them',
      ),
    };
    final functions = <Fx>[];
    for (final s in sources) {
      final body = s.replaceFirst(RegExp(r'^\s*(y|f\(x\))\s*='), '');
      try {
        functions.add(compileExpr(body));
      } on FormatException catch (e) {
        throw FormatException('Cannot read "$s": ${e.message}');
      }
    }
    final (xMin, xMax) = _range(json['x'], 'x') ?? (-10.0, 10.0);
    final y = _range(json['y'], 'y');
    return PlotSpec(
      title: _string(json['title']),
      functions: functions,
      sources: sources,
      xMin: xMin,
      xMax: xMax,
      yMin: y?.$1,
      yMax: y?.$2,
    );
  }

  final List<Fx> functions;

  /// The formulas as written, which name each curve.
  final List<String> sources;
  final double xMin;
  final double xMax;
  final double? yMin;
  final double? yMax;
}

/// [bar] is rows, one per category; [column] is upright, for labels that run
/// in order such as months. The data cannot say which its labels are, so the
/// model does.
enum ChartType { bar, column, line, pie, scatter }

class Series {
  const Series(this.name, this.values);
  final String name;

  /// Bar, line and pie values, one per label; scatter points as (x, y).
  final List<(double, double)> values;
}

/// Charts of data: `{"type": "bar", "labels": [...], "series": [...]}`.
class DataChart extends ChartSpec {
  const DataChart({
    required super.title,
    required this.type,
    required this.labels,
    required this.series,
    this.subtitle = '',
    this.unit = '',
  });

  factory DataChart._from(Map<String, Object?> written) {
    final json = _paired(written);
    final type = ChartType.values
        .where((t) => t.name == json['type'])
        .firstOrNull;
    if (type == null) {
      throw const FormatException(
        '"type" must be bar, column, line, pie or scatter',
      );
    }
    final rawLabels = json['labels'] ?? const <Object?>[];
    if (rawLabels is! List<Object?>) {
      throw const FormatException('"labels" must be a list');
    }
    final labels = [for (final l in rawLabels) '${l ?? ''}'];
    final rawSeries = json['series'];
    if (rawSeries is! List<Object?> || rawSeries.isEmpty) {
      throw const FormatException('"series" must be a non-empty list');
    }
    final series = <Series>[];
    for (final (i, s) in rawSeries.indexed) {
      if (s is! Map<String, Object?>) {
        throw const FormatException('Each series must be an object');
      }
      final data = s['data'];
      if (data is! List<Object?> || data.isEmpty) {
        throw FormatException('Series ${i + 1} has no "data"');
      }
      final values = <(double, double)>[];
      for (final (j, d) in data.indexed) {
        if (type == ChartType.scatter) {
          if (d is List<Object?> && d.length == 2 && d.every((v) => v is num)) {
            values.add(((d[0]! as num).toDouble(), (d[1]! as num).toDouble()));
            continue;
          }
          throw FormatException('Scatter points must be [x, y] pairs');
        }
        if (d is! num || !d.isFinite) {
          throw FormatException(
            'Series ${i + 1} has a value that is not a number',
          );
        }
        values.add((j.toDouble(), d.toDouble()));
      }
      if (type != ChartType.scatter && values.length != labels.length) {
        throw FormatException(
          'Series ${i + 1} has ${values.length} values for '
          '${labels.length} labels',
        );
      }
      series.add(Series(_string(s['name']), values));
    }
    if (type == ChartType.pie) {
      if (series.length != 1) {
        throw const FormatException('A pie chart takes one series');
      }
      if (series.single.values.any((v) => v.$2 < 0) ||
          series.single.values.every((v) => v.$2 == 0)) {
        throw const FormatException('Pie values must be positive');
      }
    }
    return DataChart(
      title: _string(json['title']),
      type: type,
      subtitle: _string(json['subtitle']),
      unit: _string(json['unit']),
      labels: labels,
      series: series,
    );
  }

  /// [json] in the form with labels and series, when it says the same in one
  /// of the other layouts charts are written in:
  /// - `"data": [{"label": "Rent", "value": 900}, …]`, a name and a number
  ///   each ([_point]), also under `series` or `slices`
  /// - `"data": [{"x": ["Mon", …], "y": [71, …]}]`, a list on each axis, also
  ///   without `data` or with an object for each axis
  /// - `"data": {"labels": […], "datasets": [{"label": …, "data": […]}]}`,
  ///   also without `data`
  /// - `"series": [{"name": …, "data": [{"x": "Mon", "y": 71}, …]}]`
  static Map<String, Object?> _paired(Map<String, Object?> json) {
    if (json['type'] == ChartType.scatter.name) return json;
    final data = switch (json) {
      {'series': final Object series} => series,
      {'data': final Object data} => data,
      {'slices': final Object slices} => slices,
      {'datasets': _} => json,
      {'y': _} => [json],
      _ => null,
    };
    if (data case {
      'labels': final List<Object?> labels,
      'datasets': final List<Object?> sets,
    }) {
      final series = _all(sets, const ['data']);
      if (series == null) return json;
      return {
        ...json,
        'labels': labels,
        'series': [
          for (final s in series) {'name': s['label'], 'data': s['data']},
        ],
      };
    }
    if (data is! List<Object?>) return json;
    if (json['labels'] == null) {
      if (_points(data) case final points?) {
        return {
          ...json,
          'labels': [for (final (name, _) in points) name],
          'series': [
            {
              'data': [for (final (_, value) in points) value],
            },
          ],
        };
      }
    }
    if (json['series'] != null) return _named(json, data);
    final axes = _all(data, const ['x', 'y']) ?? _axes(data);
    final labels = axes?.first['x'];
    if (axes == null ||
        labels is! List<Object?> ||
        !axes.every(
          (p) => p['x'] is List<Object?> && _same(p['x']! as List, labels),
        )) {
      return json;
    }
    return {
      ...json,
      'labels': labels,
      'series': [
        for (final p in axes) {'name': p['name'], 'data': p['y']},
      ],
    };
  }

  /// [json] whose [series] hold points with a name each, the same names in
  /// every series, with those names as its labels.
  static Map<String, Object?> _named(
    Map<String, Object?> json,
    List<Object?> series,
  ) {
    final sets = _all(series, const ['data']);
    final points = [
      for (final s in sets ?? const <Map<String, Object?>>[])
        if (s['data'] case final List<Object?> data) ?_points(data),
    ];
    if (sets == null || points.length != sets.length) return json;
    final labels = [for (final (name, _) in points.first) name];
    if (!points.every((p) => _same([for (final (n, _) in p) n], labels))) {
      return json;
    }
    return {
      ...json,
      'labels': labels,
      'series': [
        for (final (i, s) in sets.indexed)
          {
            'name': s['name'],
            'data': [for (final (_, value) in points[i]) value],
          },
      ],
    };
  }

  /// [list] as points, when each of it is one.
  static List<(Object, num)>? _points(List<Object?> list) {
    final points = [for (final o in list) ?_point(o)];
    return points.isNotEmpty && points.length == list.length ? points : null;
  }

  /// The name and the number in [o]: `{"label": "Rent", "value": 900}`, by
  /// any of the keys the two are written under, the number also as `[900]`.
  static (Object, num)? _point(Object? o) {
    if (o is! Map<String, Object?>) return null;
    final name = o['label'] ?? o['name'] ?? o['x'];
    final value = o['value'] ?? o['data'] ?? o['y'];
    return switch ((name, value)) {
      (final String n, final num v) => (n, v),
      (final num n, final num v) => (n, v),
      (final String n, [final num v]) => (n, v),
      _ => null,
    };
  }

  /// The one object that the parts in [list] make up, when no key is in two
  /// of them and there is an `x` and a `y`.
  static List<Map<String, Object?>>? _axes(List<Object?> list) {
    final whole = <String, Object?>{};
    for (final part in list) {
      if (part is! Map<String, Object?> || part.keys.any(whole.containsKey)) {
        return null;
      }
      whole.addAll(part);
    }
    return _all([whole], const ['x', 'y']);
  }

  /// [list] as the objects it holds, when each has all of [keys].
  static List<Map<String, Object?>>? _all(
    List<Object?> list,
    List<String> keys,
  ) {
    final objects = list.whereType<Map<String, Object?>>().toList();
    return list.isNotEmpty &&
            objects.length == list.length &&
            objects.every((o) => keys.every(o.containsKey))
        ? objects
        : null;
  }

  static bool _same(List<Object?> a, List<Object?> b) =>
      a.length == b.length && a.indexed.every((e) => e.$2 == b[e.$1]);

  /// The title and the numbers, a line each, of a chart that cannot be drawn;
  /// no lines when it holds none or is not JSON.
  static (String, List<String>) numbersIn(String source) {
    final Object? json;
    try {
      json = parseJson5(source);
    } on FormatException {
      return ('', const []);
    }
    final lines = <String>[];
    void read(String name, Object? v, List<Object?>? labels) {
      switch (v) {
        case num():
          lines.add(name.isEmpty ? '$v' : '$name: $v');
        case List<Object?>() when v.every((e) => e is num):
          if (labels != null && labels.length == v.length) {
            for (final (i, n) in v.indexed) {
              lines.add('${labels[i]}: $n');
            }
          } else if (v.isNotEmpty) {
            lines.add('$name: ${v.join(', ')}');
          }
        case List<Object?>():
          for (final e in v) {
            read(name, e, labels);
          }
        case Map<String, Object?>():
          final words = [
            for (final e in v.values)
              if (e is String) e,
          ];
          final numbers = [
            for (final e in v.values)
              if (e is num) e,
          ];
          if (words.isNotEmpty && numbers.isNotEmpty) {
            lines.add('${words.join(' ')}: ${numbers.join(', ')}');
            return;
          }
          final own = v['labels'];
          for (final e in v.entries) {
            read(e.key, e.value, own is List<Object?> ? own : labels);
          }
      }
    }

    read('', json, null);
    return (json is Map<String, Object?> ? _string(json['title']) : '', lines);
  }

  final ChartType type;
  final String subtitle;

  /// What the values are counted in, such as "$" or "h"; may be empty.
  final String unit;
  final List<String> labels;
  final List<Series> series;

  /// [v] with its unit, as a reader writes it: a currency sign goes before
  /// the number, a percent sign right after it and any other unit after a
  /// space.
  String value(double v) {
    final negative = v < 0;
    final digits = groupThousands(_num(v.abs()));
    final s = unit.isEmpty
        ? digits
        : _currency.hasMatch(unit)
        ? '$unit$digits'
        : unit == '%'
        ? '$digits%'
        : '$digits $unit';
    return negative ? '−$s' : s;
  }

  /// The chart in words, for a screen reader.
  String get description => [
    '${type == ChartType.pie ? 'Split bar' : '${type.name} chart'}'
        '${title.isEmpty ? '' : ': $title'}',
    if (subtitle.isNotEmpty) subtitle,
    if (type == ChartType.scatter)
      for (final s in series)
        '${s.name} ${s.values.map((p) => '(${_num(p.$1)}, ${value(p.$2)})').join(' ')}'
    else
      for (var i = 0; i < labels.length; i++)
        '${labels[i]} ${[for (final s in series) '${series.length > 1 ? '${s.name} ' : ''}${value(s.values[i].$2)}'].join(', ')}',
  ].join('. ');

  /// The data as tab-separated values, which spreadsheets paste as cells.
  String tsv() {
    if (type == ChartType.scatter) {
      return [
        for (final s in series) ...[
          for (final p in s.values) '${s.name}\t${_num(p.$1)}\t${_num(p.$2)}',
        ],
      ].join('\n');
    }
    return [
      ['', for (final s in series) s.name].join('\t'),
      for (var i = 0; i < labels.length; i++)
        [labels[i], for (final s in series) _num(s.values[i].$2)].join('\t'),
    ].join('\n');
  }
}

final _currency = RegExp(r'^\p{Sc}+$', unicode: true);

/// [number] with its thousands separated by commas.
String groupThousands(String number) {
  if (number.startsWith('−')) return '−${groupThousands(number.substring(1))}';
  final dot = number.indexOf('.');
  final whole = dot < 0 ? number : number.substring(0, dot);
  if (number.contains('e') || whole.length < 4) return number;
  final b = StringBuffer();
  for (var i = 0; i < whole.length; i++) {
    if (i > 0 && (whole.length - i) % 3 == 0) b.write(',');
    b.write(whole[i]);
  }
  return '$b${dot < 0 ? '' : number.substring(dot)}';
}

String _num(double v) =>
    v == v.roundToDouble() && v.abs() < 1e15 ? v.toInt().toString() : '$v';

String _string(Object? v) => v is String ? v.trim() : '';

(double, double)? _range(Object? v, String name) {
  if (v == null) return null;
  if (v is List<Object?> &&
      v.length == 2 &&
      v.every((e) => e is num && e.isFinite)) {
    final a = (v[0]! as num).toDouble(), b = (v[1]! as num).toDouble();
    if (a < b) return (a, b);
  }
  throw FormatException('"$name" must be [min, max] with min < max');
}

/// Axis ticks on the 1-2-5 ladder: about [count] round values spanning
/// [lo]..[hi].
({double start, double step, List<double> ticks}) niceTicks(
  double lo,
  double hi, {
  int count = 5,
}) {
  final span = hi - lo;
  final raw = span / count;
  final mag = math.pow(10, (math.log(raw) / math.ln10).floor()).toDouble();
  final norm = raw / mag;
  final step =
      (norm < 1.5
          ? 1
          : norm < 3
          ? 2
          : norm < 7
          ? 5
          : 10) *
      mag;
  final start = (lo / step).ceil() * step;
  return (
    start: start,
    step: step,
    ticks: [
      for (var t = start; t <= hi + step * 1e-9; t += step)
        (t / step).round() * step,
    ],
  );
}

/// [v] for an axis whose ticks are [step] apart: as few decimals as the
/// step needs, with a true minus sign.
String tickLabel(double v, double step) {
  final decimals = step >= 1
      ? 0
      : (-(math.log(step) / math.ln10).floor()).clamp(0, 10);
  final abs = v.abs();
  final String s;
  if (abs >= 1e6 || (abs > 0 && abs < 1e-4)) {
    s = v.toStringAsExponential(1);
  } else {
    s = v.toStringAsFixed(decimals);
  }
  return s.startsWith('-') && double.parse(s) != 0
      ? '−${s.substring(1)}'
      : s.replaceFirst(RegExp(r'^-'), '');
}
