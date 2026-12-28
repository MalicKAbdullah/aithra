import 'dart:math' as math;

import 'package:core_theme/core_theme.dart';
import 'package:flutter/material.dart';

import '../../chat/chart_spec.dart';
import 'visual_card.dart';

/// The name of series [i], for one the model left unnamed.
String seriesName(DataChart chart, int i) =>
    chart.series[i].name.isEmpty ? 'Series ${i + 1}' : chart.series[i].name;

/// A bar chart as rows, one per category: the name, then a bar with its
/// value at the tip. A name too long for a column of its own goes above its
/// bar.
class BarRows extends StatelessWidget {
  const BarRows({required this.chart, super.key});

  final DataChart chart;

  static const _gap = 18.0;
  static const _tip = 8.0;

  /// The narrowest a bar area may get beside the names.
  static const _minArea = 72.0;

  @override
  Widget build(BuildContext context) {
    final c = VisualColors.of(context);
    final scaler = MediaQuery.textScalerOf(context);
    final nameStyle = visualText(13, c.ink, weight: FontWeight.w500);
    final valueStyle = visualText(13, c.ink, weight: FontWeight.w600);
    final series = chart.series;
    // With more series than colours, each bar says whose it is.
    final named = series.length > c.series.length;
    String tip(int s, int i) {
      final value = chart.value(series[s].values[i].$2);
      return named ? '${seriesName(chart, s)} ${leftToRight(value)}' : value;
    }

    final all = [
      for (final s in series)
        for (final v in s.values) v.$2,
    ];
    final lo = math.min(0.0, all.reduce(math.min));
    final hi = math.max(0.0, all.reduce(math.max));
    final span = hi == lo ? 1.0 : hi - lo;

    return LayoutBuilder(
      builder: (context, box) {
        final width = box.maxWidth;
        var natural = 0.0, word = 0.0, valueWidth = 0.0;
        for (final (i, label) in chart.labels.indexed) {
          natural = math.max(natural, textWidth(label, nameStyle, scaler));
          word = math.max(
            word,
            textWidth(label, nameStyle, scaler, longestWord: true),
          );
          for (var s = 0; s < series.length; s++) {
            valueWidth = math.max(
              valueWidth,
              textWidth(tip(s, i), valueStyle, scaler),
            );
          }
        }
        // A value wider than its share of a narrow card wraps.
        valueWidth = math.min(valueWidth, width / (lo < 0 ? 2 : 1) - _tip);
        // Negative values grow the other way from zero, and need room for
        // their own label there.
        final negative = lo < 0 ? valueWidth + _tip : 0.0;
        final names = math.min(natural, (width * 0.4).floorToDouble());
        final beside = width - names - _gap - negative - _tip - valueWidth;
        final stacked = word > names || beside < _minArea;
        final area = math.max(
          0.0,
          stacked ? width - negative - _tip - valueWidth : beside,
        );
        final zero = -lo / span * area;
        final thickness = series.length == 1 ? 18.0 : 14.0;

        Widget bar(int s, int i) {
          final v = series[s].values[i].$2;
          final length = v.abs() / span * area;
          final color = series.length > 1
              ? c.seriesAt(s)
              : v == hi
              ? c.accent
              : c.soft;
          const end = Radius.circular(4);
          final mark = Container(
            width: length,
            height: thickness,
            decoration: BoxDecoration(
              color: color,
              borderRadius: v < 0
                  ? const BorderRadiusDirectional.horizontal(start: end)
                  : const BorderRadiusDirectional.horizontal(end: end),
            ),
          );
          final label = ConstrainedBox(
            constraints: BoxConstraints(maxWidth: valueWidth),
            child: Text(
              tip(s, i),
              style: valueStyle,
              textDirection: named ? null : TextDirection.ltr,
            ),
          );
          return Row(
            children: v < 0
                ? [
                    // From the lowest value's place to this one's.
                    SizedBox(width: (v - lo) / span * area),
                    SizedBox(
                      width: valueWidth,
                      child: Align(
                        alignment: AlignmentDirectional.centerEnd,
                        child: label,
                      ),
                    ),
                    const SizedBox(width: _tip),
                    mark,
                  ]
                : [
                    SizedBox(width: negative + zero),
                    mark,
                    const SizedBox(width: _tip),
                    label,
                  ],
          );
        }

        Widget row(int i) {
          final name = Text(chart.labels[i], style: nameStyle);
          final bars = Column(
            children: [
              for (var s = 0; s < series.length; s++)
                Padding(
                  padding: EdgeInsets.only(top: s == 0 ? 0 : 3),
                  child: bar(s, i),
                ),
            ],
          );
          return ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 32),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: stacked
                  ? Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [name, const SizedBox(height: 2), bars],
                    )
                  : Row(
                      children: [
                        SizedBox(width: names, child: name),
                        const SizedBox(width: _gap),
                        Expanded(child: bars),
                      ],
                    ),
            ),
          );
        }

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var i = 0; i < chart.labels.length; i++) row(i),
            if (series.length > 1 && !named)
              Padding(
                padding: const EdgeInsets.only(top: AppSpacing.sm),
                child: Legend(
                  entries: [
                    for (var s = 0; s < series.length; s++)
                      (c.series[s], seriesName(chart, s)),
                  ],
                ),
              ),
          ],
        );
      },
    );
  }
}

/// One part of a whole.
typedef Part = ({String label, double value, bool other});

/// The parts of [chart]: one per label while each can have a colour of its
/// own (the series colours and grey); past that, the smallest join into
/// "Other", in the grey.
List<Part> partsOf(DataChart chart) {
  final values = chart.series.single.values;
  final parts = <Part>[
    for (var i = 0; i < chart.labels.length; i++)
      (label: chart.labels[i], value: values[i].$2, other: false),
  ];
  final colours = VisualColors.light.series.length;
  if (parts.length <= colours + 1) return parts;
  final largest = [for (var i = 0; i < parts.length; i++) i]
    ..sort((a, b) => parts[b].value.compareTo(parts[a].value));
  final kept = largest.take(colours).toSet();
  return [
    for (final (i, p) in parts.indexed)
      if (kept.contains(i)) p,
    (
      label: 'Other',
      value: largest.skip(colours).fold(0.0, (s, i) => s + parts[i].value),
      other: true,
    ),
  ];
}

/// Parts of a whole as one bar cut to their shares, with a key under it. A
/// value too wide for its segment is given in the key instead.
class SplitBar extends StatelessWidget {
  const SplitBar({required this.chart, super.key});

  final DataChart chart;

  static const _gap = 2.0;
  static const _inset = 8.0;

  @override
  Widget build(BuildContext context) {
    final c = VisualColors.of(context);
    final scaler = MediaQuery.textScalerOf(context);
    final parts = partsOf(chart);
    final total = parts.fold(0.0, (s, p) => s + p.value);
    final style = visualText(13, c.onSeries, weight: FontWeight.w600);
    Color colour(int i) =>
        parts[i].other || i >= c.series.length ? c.grey : c.series[i];

    return LayoutBuilder(
      builder: (context, box) {
        final shown = parts.where((p) => p.value > 0).length;
        final usable = math.max(0.0, box.maxWidth - _gap * (shown - 1));
        final inside = [
          for (final p in parts)
            p.value > 0 &&
                textWidth(chart.value(p.value), style, scaler) + 2 * _inset <=
                    usable * p.value / total,
        ];
        final height = math.max(28.0, scaler.scale(13) * 1.45 + 9);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              spacing: _gap,
              children: [
                for (final (i, p) in parts.indexed)
                  if (p.value > 0)
                    Container(
                      width: usable * p.value / total,
                      height: height,
                      alignment: AlignmentDirectional.centerStart,
                      padding: inside[i]
                          ? const EdgeInsetsDirectional.only(start: _inset)
                          : null,
                      decoration: BoxDecoration(
                        color: colour(i),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: inside[i]
                          ? Text(
                              chart.value(p.value),
                              textDirection: TextDirection.ltr,
                              style: colour(i) == c.grey
                                  ? style.copyWith(color: c.ink)
                                  : style,
                            )
                          : null,
                    ),
              ],
            ),
            const SizedBox(height: 14),
            Legend(
              entries: [
                for (final (i, p) in parts.indexed)
                  (
                    colour(i),
                    inside[i]
                        ? p.label
                        : '${p.label}, ${leftToRight(chart.value(p.value))}',
                  ),
              ],
            ),
          ],
        );
      },
    );
  }
}
