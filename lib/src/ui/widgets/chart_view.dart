import 'dart:collection';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:core_theme/core_theme.dart';
import 'package:flutter/material.dart';

import '../../chat/chart_spec.dart';
import '../aithra_type.dart';
import 'chart_marks.dart';
import 'visual_view.dart';
import 'visual_card.dart';

/// A ```plot or ```chart fence: drawn once it has closed, a "Drawing…"
/// placeholder while the reply is written, and a line saying so when the spec
/// cannot be drawn.
class ChartBlock extends StatelessWidget {
  const ChartBlock({
    required this.language,
    required this.source,
    required this.closed,
    super.key,
  });

  final String language;
  final String source;
  final bool closed;

  static final LinkedHashMap<String, Object> _specs = LinkedHashMap();

  /// The parsed spec, or the [FormatException] saying why there is none.
  static Object _parse(String language, String source) {
    final key = '$language\u0000$source';
    final hit = _specs.remove(key);
    if (hit != null) return _specs[key] = hit;
    if (_specs.length >= 64) _specs.remove(_specs.keys.first);
    try {
      return _specs[key] = ChartSpec.parse(language, source);
    } on FormatException catch (e) {
      return _specs[key] = e;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!closed) return const _Drawing();
    return switch (_parse(language, source)) {
      final ChartSpec spec => ChartCard(spec: spec),
      FormatException() =>
        LiveReply.of(context) ? const _Drawing() : _undrawable(),
      _ => throw StateError('_parse returns a spec or its error'),
    };
  }

  /// The numbers a chart holds, where it cannot be drawn and was not
  /// repaired.
  Widget _undrawable() {
    if (language != 'chart') return const _Undrawable();
    final (title, held) = DataChart.numbersIn(source);
    if (held.isEmpty) return const _Undrawable();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: AppSpacing.sm,
      children: [
        const _Undrawable(),
        ListedLines(held, title: title),
      ],
    );
  }
}

class _Drawing extends StatelessWidget {
  const _Drawing();

  @override
  Widget build(BuildContext context) {
    final c = SuiteColors.of(context);
    return AspectRatio(
      aspectRatio: 16 / 10,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: c.surfaceAlt,
          borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
          border: Border.all(color: c.hairline),
        ),
        child: Center(
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.show_chart_rounded, size: 18, color: c.textTertiary),
              const SizedBox(width: AppSpacing.sm),
              Text(
                'Drawing…',
                style: AithraType.bodySmall.copyWith(color: c.textTertiary),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Stands in for a chart the model could not write correctly. Its code says
/// nothing to the reader.
class _Undrawable extends StatelessWidget {
  const _Undrawable();

  @override
  Widget build(BuildContext context) {
    final c = SuiteColors.of(context);
    return Row(
      children: [
        Icon(Icons.info_outline_rounded, size: 14, color: c.textTertiary),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            'This chart could not be drawn. Ask for it again, or for a table.',
            style: AithraType.caption.copyWith(color: c.textTertiary),
          ),
        ),
      ],
    );
  }
}

/// Says whether a reply is still being written: a chart in it that cannot be
/// drawn is then about to be written again. It stays in the tree once the reply
/// is finished, which keeps the text already laid out.
class LiveReply extends InheritedWidget {
  const LiveReply({required this.live, required super.child, super.key});

  final bool live;

  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<LiveReply>()?.live ?? false;

  @override
  bool updateShouldNotify(LiveReply old) => live != old.live;
}

/// A drawn chart in its card. Categories are rows and parts of a whole one
/// split bar; everything on two axes is painted, and tapping or dragging over
/// it reads values off.
class ChartCard extends StatelessWidget {
  const ChartCard({required this.spec, super.key});

  final ChartSpec spec;

  @override
  Widget build(BuildContext context) {
    final spec = this.spec;
    final title = spec.title.isNotEmpty
        ? spec.title
        : spec is PlotSpec
        ? 'Plot'
        : 'Chart';
    final (content, copy, description, drawing) = switch (spec) {
      PlotSpec(:final sources) => (
        title,
        [
          for (final s in sources) 'y = $s',
          'x from ${spec.xMin} to ${spec.xMax}',
        ].join('\n'),
        'Graph of ${sources.join(', ')}',
        _Cartesian(spec),
      ),
      DataChart(:final labels, :final series) => (
        [spec.title, ...labels, for (final s in series) s.name].join(' '),
        spec.tsv(),
        spec.description,
        switch (spec.type) {
          ChartType.pie => SplitBar(chart: spec),
          ChartType.bar => BarRows(chart: spec),
          // Columns side by side are told apart by colour alone, so with
          // more series than colours they are rows, which name each bar.
          ChartType.column
              when series.length > VisualColors.light.series.length =>
            BarRows(chart: spec),
          _ => _Cartesian(spec),
        },
      ),
    };
    return ContentDirection(
      content: content,
      child: VisualCard(
        name: title,
        title: title,
        subtitle: spec is DataChart ? spec.subtitle : '',
        copyText: copy,
        copyLabel: 'Copy data',
        copied: 'Data copied',
        child: Semantics(
          container: true,
          label: description,
          child: ExcludeSemantics(child: drawing),
        ),
      ),
    );
  }
}

/// A chart on two axes, with its key and the value under the reader's finger.
class _Cartesian extends StatefulWidget {
  const _Cartesian(this.spec);

  final ChartSpec spec;

  @override
  State<_Cartesian> createState() => _CartesianState();
}

class _CartesianState extends State<_Cartesian> {
  /// Where the reader is pointing, in chart coordinates.
  final _probe = ValueNotifier<Offset?>(null);

  _Chart? _chart;

  @override
  void didUpdateWidget(_Cartesian old) {
    super.didUpdateWidget(old);
    if (!identical(old.spec, widget.spec)) {
      _chart = null;
      _probe.value = null;
    }
  }

  @override
  void dispose() {
    _probe.dispose();
    super.dispose();
  }

  _Chart _chartFor(
    double width,
    VisualColors c,
    TextScaler scaler,
    TextDirection direction,
  ) {
    final chart = _chart;
    if (chart != null &&
        chart.width == width &&
        identical(chart.colors, c) &&
        chart.scaler == scaler &&
        chart.direction == direction) {
      return chart;
    }
    return _chart = _Chart(widget.spec, width, c, scaler, direction);
  }

  void _point(Offset local) => _probe.value = local;

  /// A tap where the read-out already is puts it away.
  void _tap(Offset local) {
    final shown = _probe.value;
    _probe.value = shown != null && (shown - local).distance < 24
        ? null
        : local;
  }

  @override
  Widget build(BuildContext context) {
    final c = VisualColors.of(context);
    final scaler = MediaQuery.textScalerOf(context);
    final direction = Directionality.of(context);
    final entries = switch (widget.spec) {
      PlotSpec(:final sources) when sources.length > 1 => [
        for (final (i, s) in sources.indexed) (c.seriesAt(i), 'y = $s'),
      ],
      final DataChart d when d.series.length > 1 => [
        for (var i = 0; i < d.series.length; i++)
          (c.seriesAt(i), seriesName(d, i)),
      ],
      _ => null,
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LayoutBuilder(
          builder: (context, box) {
            final chart = _chartFor(box.maxWidth, c, scaler, direction);
            return GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapDown: (d) => _tap(d.localPosition),
              onHorizontalDragStart: (d) => _point(d.localPosition),
              onHorizontalDragUpdate: (d) => _point(d.localPosition),
              child: CustomPaint(
                size: chart.size,
                painter: _ChartPainter(chart),
                foregroundPainter: _ProbePainter(chart, _probe),
              ),
            );
          },
        ),
        if (entries != null)
          Padding(
            padding: const EdgeInsets.only(top: AppSpacing.smd),
            child: Legend(entries: entries),
          ),
      ],
    );
  }
}

// -- Geometry -----------------------------------------------------------------

/// Everything about one chart at one width: size, axes, scales, labels,
/// sampled curves. Built once per width and theme and shared by the chart and
/// the probe.
class _Chart {
  _Chart(this.spec, this.width, this.colors, this.scaler, this.direction) {
    _layout();
  }

  /// The height of the plotting area of a line or column chart.
  static const _plotHeight = 132.0;

  final ChartSpec spec;
  final double width;
  final VisualColors colors;
  final TextScaler scaler;
  final TextDirection direction;

  late Size size;
  late Rect plot;
  double xMin = 0, xMax = 1, yMin = 0, yMax = 1;
  List<double> xTicks = const [];
  double xStep = 1;
  List<double> yTicks = const [];
  double yStep = 1;

  /// How many categories each x label stands for, and the width it wraps in.
  int every = 1;
  double labelWidth = 0;

  /// A column chart whose values all fit over their columns needs no y axis.
  bool valuesOnColumns = false;

  /// Curve samples for a plot: one x per device pixel column, and per
  /// function its y values (NaN where it is undefined).
  Float64List xs = Float64List(0);
  List<Float64List> ys = const [];
  bool empty = false;

  /// The marked points of a single line, each with the place of its value.
  List<({Offset at, String label, Rect box})> ends = const [];

  /// The extra room under the plot for a value that stands below its point.
  double drop = 0;

  bool get mirrored => direction == TextDirection.rtl;

  TextStyle get tickStyle => visualText(11, colors.dim, height: 1.3);
  TextStyle get valueStyle =>
      visualText(13, colors.ink, weight: FontWeight.w600, height: 1.3);

  ChartType? get type => switch (spec) {
    final DataChart d => d.type,
    PlotSpec() => null,
  };

  bool get categorical => type == ChartType.line || type == ChartType.column;

  double sx(double x) {
    final f = (x - xMin) / (xMax - xMin);
    return plot.left + (mirrored ? 1 - f : f) * plot.width;
  }

  double sy(double y) => plot.bottom - (y - yMin) / (yMax - yMin) * plot.height;

  double dataX(double px) {
    final f = (px - plot.left) / plot.width;
    return xMin + (mirrored ? 1 - f : f) * (xMax - xMin);
  }

  /// Text laid out for painting. Numbers read left to right in any chart.
  TextPainter text(
    String s,
    TextStyle style, {
    double maxWidth = double.infinity,
    bool number = false,
  }) => TextPainter(
    text: TextSpan(text: s, style: style),
    textDirection: number ? TextDirection.ltr : direction,
    textAlign: TextAlign.center,
    textScaler: scaler,
  )..layout(maxWidth: maxWidth);

  Size _measure(String s, TextStyle style) {
    final p = text(s, style, number: true);
    final size = p.size;
    p.dispose();
    return size;
  }

  void _layout() {
    final spec = this.spec;
    final lineHeight = _measure('0', tickStyle).height;
    final valueHeight = _measure('0', valueStyle).height;
    var top = lineHeight / 2;
    var height = _plotHeight;
    switch (spec) {
      case PlotSpec():
        xMin = spec.xMin;
        xMax = spec.xMax;
        height = width * 10 / 16;
        _sample(spec, (width * 2).round().clamp(64, 1200));
      case DataChart(type: ChartType.scatter):
        final points = [for (final s in spec.series) ...s.values];
        final (x0, x1) = _padded(points.map((p) => p.$1));
        final (y0, y1) = _padded(points.map((p) => p.$2));
        xMin = x0;
        xMax = x1;
        yMin = y0;
        yMax = y1;
        height = width * 10 / 16;
      case DataChart():
        final values = [
          for (final s in spec.series) ...s.values.map((v) => v.$2),
        ];
        final n = spec.labels.length;
        final line = spec.type == ChartType.line;
        // A line runs from edge to edge; columns sit in the middle of slots.
        final edge = line && n > 1 ? 0.0 : 0.5;
        xMin = -edge;
        xMax = n - 1 + edge;
        yMin = math.min(0.0, values.reduce(math.min));
        yMax = math.max(0.0, values.reduce(math.max));
        if (yMax == yMin) yMax = yMin + 1;
        if (line && spec.series.length > 1) {
          final (y0, y1) = _padded(values);
          yMin = y0;
          yMax = y1;
        }
        // Room over the highest point for its value.
        if (line) top = valueHeight + 2;
        if (!line && spec.series.length == 1) {
          final slot = width / n;
          valuesOnColumns = values.every(
            (v) => _measure(spec.value(v), valueStyle).width <= slot - 4,
          );
          if (valuesOnColumns) {
            top = valueHeight + 4;
            if (yMin < 0) height -= valueHeight + 4;
          }
        }
    }
    final graph = spec is PlotSpec || type == ChartType.scatter;
    final ticks = niceTicks(
      yMin,
      yMax,
      count: graph ? (height / (lineHeight * 3.2)).floor().clamp(2, 6) : 3,
    );
    yStep = ticks.step;
    yTicks = ticks.ticks;
    // The axis of a data chart ends at the round steps that hold its lowest
    // and highest values, so no mark passes the last gridline. A graphed
    // function has no such ends: its range is chosen around its poles.
    if (spec is! PlotSpec && !valuesOnColumns) {
      if (yTicks.first > yMin) yTicks = [yTicks.first - yStep, ...yTicks];
      if (yTicks.last < yMax) yTicks = [...yTicks, yTicks.last + yStep];
      yMin = yTicks.first;
      yMax = yTicks.last;
    }

    var left = 0.0, right = 4.0;
    if (!valuesOnColumns) {
      for (final t in yTicks) {
        left = math.max(left, _measure(axisValue(t), tickStyle).width);
      }
      left += 8;
    }
    if (type == ChartType.line) {
      // The first and last labels are centred on the plot's edges.
      final labels = (spec as DataChart).labels;
      final last = spec.series.first.values.last.$2;
      left = math.max(left, _wordWidth(labels.first) / 2);
      right = math.max(
        right,
        math.max(
              _wordWidth(labels.last),
              spec.series.length == 1
                  ? _measure(spec.value(last), valueStyle).width
                  : 0.0,
            ) /
            2,
      );
    }
    final plotWidth = math.max(1.0, width - left - right);

    var xLabels = lineHeight;
    if (categorical) {
      final labels = (spec as DataChart).labels;
      final slot = plotWidth / math.max(1.0, xMax - xMin);
      var word = 0.0;
      for (final l in labels) {
        word = math.max(word, _wordWidth(l));
      }
      // Every label when its longest word fits a slot, else every k-th.
      every = math.max(1, ((word + 6) / slot).ceil());
      labelWidth = math.max(word, slot * every - 4);
      for (var i = 0; i < labels.length; i += every) {
        final p = text(labels[i], tickStyle, maxWidth: labelWidth);
        xLabels = math.max(xLabels, p.height);
        p.dispose();
      }
    } else {
      final x = niceTicks(
        xMin,
        xMax,
        count: (plotWidth / 64).floor().clamp(2, 8),
      );
      xStep = x.step;
      xTicks = x.ticks;
    }

    // In a right-to-left chart the y axis is on the right.
    plot = Rect.fromLTWH(mirrored ? right : left, top, plotWidth, height);
    final under = valuesOnColumns && yMin < 0 ? valueHeight + 4 : 0.0;
    if (spec case DataChart(type: ChartType.line, series: [final series])) {
      _placeEnds(spec, series);
    }
    size = Size(width, plot.bottom + under + drop + 8 + xLabels);
  }

  List<Offset> points(Series series) => [
    for (final (i, v) in series.values.indexed)
      Offset(sx(i.toDouble()), sy(v.$2)),
  ];

  /// Puts the values of the highest and the last point where neither the line
  /// nor the other value is: above the point, below it, or else above all of
  /// the line that runs through that width.
  void _placeEnds(DataChart spec, Series series) {
    final line = points(series);
    var high = 0;
    for (final (i, v) in series.values.indexed) {
      if (v.$2 > series.values[high].$2) high = i;
    }
    final placed = <({Offset at, String label, Rect box})>[];
    for (final i in {high, line.length - 1}) {
      final at = line[i];
      final label = spec.value(series.values[i].$2);
      final size = _measure(label, valueStyle);
      final double x = (at.dx - size.width / 2).clamp(
        0.0,
        math.max(0.0, width - size.width),
      );
      bool clear(Rect box) {
        final reach = _reach(line, box.left - 2, box.right + 2);
        return (reach == null ||
                reach.$1 > box.bottom + 2 ||
                reach.$2 < box.top - 2) &&
            !placed.any((e) => e.box.overlaps(box));
      }

      final above = Offset(x, at.dy - size.height - 5) & size;
      final below = Offset(x, at.dy + 6) & size;
      var box = clear(above) ? above : below;
      if (!clear(box)) {
        double floor = _reach(line, x - 2, x + size.width + 2)!.$1 - 5;
        for (final e in placed) {
          if (e.box.left < x + size.width && e.box.right > x) {
            floor = math.min(floor, e.box.top - 1);
          }
        }
        box = Offset(x, floor - size.height) & size;
      }
      placed.add((at: at, label: label, box: box));
    }
    // A value lifted past the top moves the plot down; one under the plot
    // moves the category names down.
    final rise = math.max(0.0, -placed.map((e) => e.box.top).reduce(math.min));
    plot = plot.shift(Offset(0, rise));
    ends = [
      for (final e in placed)
        (
          at: e.at.translate(0, rise),
          label: e.label,
          box: e.box.shift(Offset(0, rise)),
        ),
    ];
    drop = math.max(
      0.0,
      ends.map((e) => e.box.bottom).reduce(math.max) - plot.bottom - 4,
    );
  }

  /// The highest and lowest the line through [points] runs between [left] and
  /// [right], as canvas y, or null where it does not go there.
  static (double, double)? _reach(
    List<Offset> points,
    double left,
    double right,
  ) {
    var top = double.infinity, bottom = double.negativeInfinity;
    for (var i = 1; i < points.length; i++) {
      var a = points[i - 1], b = points[i];
      if (a.dx > b.dx) (a, b) = (b, a);
      final from = math.max(left, a.dx), to = math.min(right, b.dx);
      if (from > to) continue;
      for (final x in [from, to]) {
        final y = a.dy + (b.dy - a.dy) * (x - a.dx) / (b.dx - a.dx);
        top = math.min(top, y);
        bottom = math.max(bottom, y);
      }
    }
    return top > bottom ? null : (top, bottom);
  }

  double _wordWidth(String s) =>
      textWidth(s, tickStyle, scaler, longestWord: true);

  String axisValue(double t) => spec is PlotSpec
      ? tickLabel(t, yStep)
      : groupThousands(tickLabel(t, yStep));

  /// [values]' range with a little air above and below; one value gets a
  /// unit of room each side.
  static (double, double) _padded(Iterable<double> values) {
    var lo = double.infinity, hi = double.negativeInfinity;
    for (final v in values) {
      lo = math.min(lo, v);
      hi = math.max(hi, v);
    }
    if (hi - lo < 1e-12) return (lo - 1, hi + 1);
    final pad = (hi - lo) * 0.06;
    return (lo - pad, hi + pad);
  }

  void _sample(PlotSpec spec, int n) {
    xs = Float64List(n);
    for (var i = 0; i < n; i++) {
      xs[i] = xMin + (xMax - xMin) * i / (n - 1);
    }
    ys = [
      for (final f in spec.functions)
        Float64List.fromList([for (final x in xs) f(x)]),
    ];
    if (spec.yMin != null) {
      yMin = spec.yMin!;
      yMax = spec.yMax!;
      return;
    }
    final finite = [
      for (final s in ys)
        for (final v in s)
          if (v.isFinite) v,
    ]..sort();
    if (finite.isEmpty) {
      empty = true;
      yMin = -1;
      yMax = 1;
      return;
    }
    // Poles (tan x, 1/x) shoot off to huge values on a sample or two; the
    // range follows the bulk of the curve, and reaches the extremes only
    // when they are near it.
    double at(double q) => finite[((finite.length - 1) * q).round()];
    var lo = at(0.02), hi = at(0.98);
    final span = math.max(hi - lo, 1e-9);
    if (lo - finite.first < span * 0.5) lo = finite.first;
    if (finite.last - hi < span * 0.5) hi = finite.last;
    final (y0, y1) = _padded([lo, hi]);
    yMin = y0;
    yMax = y1;
  }
}

// -- Painting -----------------------------------------------------------------

class _ChartPainter extends CustomPainter {
  _ChartPainter(this.chart);

  final _Chart chart;

  @override
  void paint(Canvas canvas, Size size) {
    final spec = chart.spec;
    _axes(canvas);
    canvas.save();
    canvas.clipRect(chart.plot.inflate(1));
    switch (spec) {
      case PlotSpec():
        _curves(canvas);
      case DataChart(type: ChartType.line):
        _lines(canvas, spec);
      case DataChart(type: ChartType.column):
        _columns(canvas, spec);
      case DataChart():
        _scatter(canvas, spec);
    }
    canvas.restore();
    // Marks and values may stand past the plot's edges, so they go unclipped.
    if (spec case DataChart(type: ChartType.line)) _ends(canvas, spec);
    if (spec case DataChart() when chart.valuesOnColumns) {
      _columnValues(canvas, spec);
    }
    if (chart.empty) {
      final p = chart.text(
        'Nothing to draw in this range',
        visualText(13, chart.colors.dim),
        maxWidth: chart.plot.width,
      );
      p.paint(canvas, chart.plot.center - Offset(p.width / 2, p.height / 2));
      p.dispose();
    }
  }

  void _axes(Canvas canvas) {
    final c = chart.colors;
    final plot = chart.plot;
    final grid = Paint()
      ..color = c.hair
      ..strokeWidth = 1;
    final axis = Paint()
      ..color = c.grey
      ..strokeWidth = 1;
    final graph = chart.spec is PlotSpec || chart.type == ChartType.scatter;
    for (final t in chart.valuesOnColumns ? const [0.0] : chart.yTicks) {
      final y = chart.sy(t).roundToDouble() + 0.5;
      canvas.drawLine(
        Offset(plot.left, y),
        Offset(plot.right, y),
        graph && t == 0 ? axis : grid,
      );
      if (chart.valuesOnColumns) continue;
      final p = chart.text(chart.axisValue(t), chart.tickStyle, number: true);
      p.paint(
        canvas,
        Offset(
          chart.mirrored ? plot.right + 8 : plot.left - 8 - p.width,
          y - p.height / 2,
        ),
      );
      p.dispose();
    }
    final under = chart.valuesOnColumns && chart.yMin < 0
        ? chart.size.height - plot.bottom
        : 0.0;
    var labelTop = plot.bottom + chart.drop + 8;
    if (under > 0) {
      final p = chart.text('0', chart.valueStyle, number: true);
      labelTop += p.height + 4;
      p.dispose();
    }
    final spec = chart.spec;
    if (chart.categorical) {
      final labels = (spec as DataChart).labels;
      for (var i = 0; i < labels.length; i += chart.every) {
        final p = chart.text(
          labels[i],
          chart.tickStyle,
          maxWidth: chart.labelWidth,
        );
        final x = chart.sx(i.toDouble()) - p.width / 2;
        p.paint(
          canvas,
          Offset(x.clamp(0.0, chart.size.width - p.width), labelTop),
        );
        p.dispose();
      }
      return;
    }
    for (final t in chart.xTicks) {
      final x = chart.sx(t).roundToDouble() + 0.5;
      canvas.drawLine(
        Offset(x, plot.top),
        Offset(x, plot.bottom),
        t == 0 ? axis : grid,
      );
      final p = chart.text(
        tickLabel(t, chart.xStep),
        chart.tickStyle,
        number: true,
      );
      final left = (x - p.width / 2).clamp(0.0, chart.size.width - p.width);
      p.paint(canvas, Offset(left, labelTop));
      p.dispose();
    }
  }

  Paint _stroke(Color color) => Paint()
    ..color = color
    ..style = PaintingStyle.stroke
    ..strokeWidth = 2
    ..strokeJoin = StrokeJoin.round
    ..strokeCap = StrokeCap.round
    ..isAntiAlias = true;

  void _curves(Canvas canvas) {
    final top = chart.plot.top, bottom = chart.plot.bottom;
    for (final (i, ys) in chart.ys.indexed) {
      final path = Path();
      var pen = false;
      double? prev;
      for (var k = 0; k < ys.length; k++) {
        final v = ys[k];
        if (!v.isFinite) {
          pen = false;
          prev = null;
          continue;
        }
        final py = chart.sy(v);
        final px = chart.sx(chart.xs[k]);
        // Leaping from beyond one edge to beyond the other between two
        // neighbouring samples is a pole, not a steep stretch of curve.
        final pole =
            prev != null &&
            ((prev < top && py > bottom) || (prev > bottom && py < top));
        if (!pen || pole) {
          path.moveTo(px, py.clamp(top - 4000, bottom + 4000));
          pen = true;
        } else {
          path.lineTo(px, py.clamp(top - 4000, bottom + 4000));
        }
        prev = py;
      }
      _series(canvas, path, i);
    }
  }

  /// Draws series [i] as a line, dashed once the colours repeat.
  void _series(Canvas canvas, Path path, int i) {
    final paint = _stroke(chart.colors.seriesAt(i));
    if (i < chart.colors.series.length) {
      canvas.drawPath(path, paint);
      return;
    }
    final dash = 3.0 * (i ~/ chart.colors.series.length) + 3;
    for (final m in path.computeMetrics()) {
      for (var at = 0.0; at < m.length; at += dash + 4) {
        canvas.drawPath(m.extractPath(at, at + dash), paint);
      }
    }
  }

  /// The largest value of a single series stands out from the rest.
  void _columns(Canvas canvas, DataChart spec) {
    final n = spec.series.length;
    final slot = chart.plot.width / spec.labels.length;
    final group = slot * (n == 1 ? 0.62 : 0.78);
    const gap = 2.0;
    final width = math.max(1.0, (group - gap * (n - 1)) / n);
    final zero = chart.sy(0);
    final largest = spec.series.first.values.map((v) => v.$2).reduce(math.max);
    for (var i = 0; i < spec.labels.length; i++) {
      final left = chart.sx(i.toDouble()) - group / 2;
      for (var s = 0; s < n; s++) {
        final v = spec.series[s].values[i].$2;
        final x = left + s * (width + gap);
        final y = chart.sy(v);
        final r = Radius.circular(math.min(4, width / 2));
        final rect = Rect.fromLTRB(
          x,
          math.min(y, zero),
          x + width,
          math.max(y, zero),
        );
        final c = chart.colors;
        // Rounded at the data end only; the baseline end stays square.
        canvas.drawRRect(
          v >= 0
              ? RRect.fromRectAndCorners(rect, topLeft: r, topRight: r)
              : RRect.fromRectAndCorners(rect, bottomLeft: r, bottomRight: r),
          Paint()
            ..color = n > 1
                ? c.seriesAt(s)
                : v == largest
                ? c.accent
                : c.soft,
        );
      }
    }
  }

  void _columnValues(Canvas canvas, DataChart spec) {
    for (final (i, v) in spec.series.first.values.indexed) {
      final p = chart.text(spec.value(v.$2), chart.valueStyle, number: true);
      final tip = chart.sy(v.$2);
      p.paint(
        canvas,
        Offset(
          chart.sx(i.toDouble()) - p.width / 2,
          v.$2 < 0 ? tip + 2 : tip - p.height - 2,
        ),
      );
      p.dispose();
    }
  }

  void _lines(Canvas canvas, DataChart spec) {
    for (final (s, series) in spec.series.indexed) {
      final points = chart.points(series);
      final path = Path()..addPolygon(points, false);
      if (spec.series.length == 1) {
        final zero = chart.sy(0);
        canvas.drawPath(
          Path()..addPolygon([
            Offset(points.first.dx, zero),
            ...points,
            Offset(points.last.dx, zero),
          ], true),
          Paint()..color = chart.colors.seriesAt(0).withValues(alpha: 0.1),
        );
      }
      _series(canvas, path, s);
    }
  }

  /// A dot on the last point of each line, and for a single line one on the
  /// highest too, each with its value.
  void _ends(Canvas canvas, DataChart spec) {
    if (spec.series.length > 1) {
      for (final (i, series) in spec.series.indexed) {
        _dot(canvas, chart.points(series).last, chart.colors.seriesAt(i), 4);
      }
      return;
    }
    // A ring in the card's colour keeps a value clear of the gridlines.
    final ring = TextStyle(
      fontFamily: chart.valueStyle.fontFamily,
      fontSize: chart.valueStyle.fontSize,
      fontWeight: chart.valueStyle.fontWeight,
      height: chart.valueStyle.height,
      leadingDistribution: chart.valueStyle.leadingDistribution,
      foreground: Paint()
        ..color = chart.colors.card
        ..style = PaintingStyle.stroke
        ..strokeJoin = StrokeJoin.round
        ..strokeWidth = 5,
    );
    for (final (:at, :label, :box) in chart.ends) {
      _dot(canvas, at, chart.colors.seriesAt(0), 4);
      for (final style in [ring, chart.valueStyle]) {
        final p = chart.text(label, style, number: true);
        p.paint(canvas, box.topLeft);
        p.dispose();
      }
    }
  }

  void _scatter(Canvas canvas, DataChart spec) {
    for (final (s, series) in spec.series.indexed) {
      for (final p in series.values) {
        _dot(
          canvas,
          Offset(chart.sx(p.$1), chart.sy(p.$2)),
          chart.colors.seriesAt(s),
          4,
        );
      }
    }
  }

  /// A marker with a ring in the card's colour, so overlapping marks stay
  /// apart.
  void _dot(Canvas canvas, Offset at, Color color, double radius) {
    canvas
      ..drawCircle(at, radius + 2, Paint()..color = chart.colors.card)
      ..drawCircle(at, radius, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_ChartPainter old) => !identical(old.chart, chart);
}

/// The value read-out under the reader's finger: a crosshair and a label
/// listing each series at that point.
class _ProbePainter extends CustomPainter {
  _ProbePainter(this.chart, this.probe) : super(repaint: probe);

  final _Chart chart;
  final ValueNotifier<Offset?> probe;

  @override
  void paint(Canvas canvas, Size size) {
    final at = probe.value;
    if (at == null || chart.empty) return;
    final spec = chart.spec;
    final c = chart.colors;
    final rows = <(Color?, String)>[];
    Offset? anchor;
    final line = Paint()
      ..color = c.dim
      ..strokeWidth = 1;
    switch (spec) {
      case PlotSpec():
        if (!chart.plot.contains(at)) return;
        final x = chart.dataX(at.dx);
        canvas.drawLine(
          Offset(at.dx, chart.plot.top),
          Offset(at.dx, chart.plot.bottom),
          line,
        );
        rows.add((null, 'x = ${_value(x)}'));
        for (final (i, f) in spec.functions.indexed) {
          final y = f(x);
          rows.add((c.seriesAt(i), '${spec.sources[i]} = ${_value(y)}'));
          if (y.isFinite && y >= chart.yMin && y <= chart.yMax) {
            _ring(canvas, Offset(at.dx, chart.sy(y)), c.seriesAt(i));
          }
        }
        anchor = Offset(at.dx, chart.plot.top);
      case DataChart(type: ChartType.scatter):
        (Series, (double, double), int)? best;
        var bestD = 28.0;
        for (final (i, s) in spec.series.indexed) {
          for (final p in s.values) {
            final d = (Offset(chart.sx(p.$1), chart.sy(p.$2)) - at).distance;
            if (d < bestD) {
              bestD = d;
              best = (s, p, i);
            }
          }
        }
        if (best == null) return;
        final (s, p, i) = best;
        final point = Offset(chart.sx(p.$1), chart.sy(p.$2));
        _ring(canvas, point, c.seriesAt(i));
        rows.add((
          c.seriesAt(i),
          '${s.name.isEmpty ? '' : '${s.name}: '}(${_value(p.$1)}, ${_value(p.$2)})',
        ));
        anchor = point;
      case DataChart(:final labels, :final series):
        final i = chart.dataX(at.dx).round().clamp(0, labels.length - 1);
        final x = chart.sx(i.toDouble());
        canvas.drawLine(
          Offset(x, chart.plot.top),
          Offset(x, chart.plot.bottom),
          line,
        );
        if (labels[i].isNotEmpty) rows.add((null, labels[i]));
        for (final (k, s) in series.indexed) {
          final v = s.values[i].$2;
          rows.add((
            c.seriesAt(k),
            '${s.name.isEmpty ? '' : '${s.name}: '}'
                '${leftToRight(spec.value(v))}',
          ));
          if (spec.type == ChartType.line) {
            _ring(canvas, Offset(x, chart.sy(v)), c.seriesAt(k));
          }
        }
        anchor = Offset(x, chart.plot.top);
    }
    _label(canvas, size, anchor, rows);
  }

  void _ring(Canvas canvas, Offset at, Color color) {
    canvas
      ..drawCircle(at, 5.5, Paint()..color = chart.colors.card)
      ..drawCircle(
        at,
        4.5,
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2,
      );
  }

  void _label(
    Canvas canvas,
    Size size,
    Offset anchor,
    List<(Color?, String)> rows,
  ) {
    final c = chart.colors;
    final style = visualText(12, c.ink, height: 1.33);
    final painters = [
      for (final r in rows) chart.text(r.$2, style, maxWidth: size.width * 0.7),
    ];
    const pad = 8.0, swatch = 8.0, rowGap = 2.0;
    final width =
        painters.fold<double>(0.0, (w, p) => math.max(w, p.width)) +
        pad * 2 +
        (rows.any((r) => r.$1 != null) ? swatch + 6 : 0.0);
    final height =
        painters.fold<double>(0.0, (h, p) => h + p.height) +
        rowGap * (painters.length - 1) +
        pad * 2;
    var left = anchor.dx + 10;
    if (left + width > size.width) left = anchor.dx - 10 - width;
    left = left.clamp(0.0, math.max(0.0, size.width - width));
    final top = anchor.dy
        .clamp(0.0, math.max(0.0, size.height - height))
        .toDouble();
    final box = RRect.fromRectAndRadius(
      Rect.fromLTWH(left, top, width, height),
      const Radius.circular(8),
    );
    canvas
      ..drawRRect(box, Paint()..color = c.card)
      ..drawRRect(
        box,
        Paint()
          ..color = c.hair
          ..style = PaintingStyle.stroke,
      );
    var y = top + pad;
    final indent = rows.any((r) => r.$1 != null) ? swatch + 6 : 0.0;
    for (final (i, p) in painters.indexed) {
      final color = rows[i].$1;
      if (color != null) {
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(
              left + pad,
              y + (p.height - swatch) / 2,
              swatch,
              swatch,
            ),
            const Radius.circular(2),
          ),
          Paint()..color = color,
        );
      }
      p.paint(canvas, Offset(left + pad + indent, y));
      y += p.height + rowGap;
      p.dispose();
    }
  }

  static String _value(double v) {
    if (v.isNaN) return 'undefined';
    if (v.isInfinite) return v > 0 ? '∞' : '−∞';
    final abs = v.abs();
    final s = abs != 0 && (abs >= 1e6 || abs < 1e-3)
        ? v.toStringAsExponential(2)
        : double.parse(v.toStringAsPrecision(4)).toString();
    final trimmed = s.endsWith('.0') ? s.substring(0, s.length - 2) : s;
    return trimmed.startsWith('-') ? '−${trimmed.substring(1)}' : trimmed;
  }

  @override
  bool shouldRepaint(_ProbePainter old) => !identical(old.chart, chart);
}
