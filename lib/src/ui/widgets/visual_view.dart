import 'dart:math' as math;

import 'package:core_theme/core_theme.dart';
import 'package:flutter/material.dart';

import '../../chat/visual_spec.dart';
import '../aithra_type.dart';
import 'numbered_chip.dart';
import 'visual_card.dart';

/// A ```steps, ```cycle, ```timeline or ```decide fence, drawn line by line
/// as it is written. A block that cannot be drawn is shown as a plain list
/// of what it says.
class VisualBlock extends StatelessWidget {
  const VisualBlock({
    required this.language,
    required this.source,
    required this.title,
    required this.closed,
    super.key,
  });

  final String language;
  final String source;
  final String title;
  final bool closed;

  @override
  Widget build(BuildContext context) {
    final Visual visual;
    try {
      visual = Visual.parse(language, source, title: title, closed: closed);
    } on FormatException {
      return ListedLines(Visual.readable(source), title: title);
    }
    // The card appears with its first line.
    if (visual.isEmpty) return const SizedBox.shrink();
    final drawing = switch (visual) {
      Steps(:final steps) => _Numbered(steps),
      // The circle's shape depends on how many stages there are, so it is
      // drawn once they are all there.
      Cycle(:final stages) when closed => _CycleDrawing(stages),
      Cycle(:final stages) => _Numbered([
        for (final s in stages) (s, ''),
      ], arrows: true),
      Timeline(:final events) => _TimelineDrawing(events),
      final Decision d => _DecisionDrawing(d),
    };
    // Without a title the drawing starts beside the menu, and keeps clear of
    // it: on both sides where it is centred.
    final clear = visual.title.isNotEmpty
        ? EdgeInsetsDirectional.zero
        : switch (visual) {
            Cycle() || Decision() => const EdgeInsetsDirectional.symmetric(
              horizontal: VisualCard.menuRoom,
            ),
            Steps() || Timeline() => const EdgeInsetsDirectional.only(
              end: VisualCard.menuRoom,
            ),
          };
    return ContentDirection(
      content: '$title\n$source',
      child: VisualCard(
        name: visual.title.isNotEmpty
            ? visual.title
            : switch (visual) {
                Steps() => 'Steps',
                Cycle() => 'Cycle',
                Timeline() => 'Timeline',
                Decision() => 'Decision',
              },
        title: visual.title,
        copyText: visual.text,
        child: Semantics(
          container: true,
          label: visual.text,
          child: ExcludeSemantics(
            child: Padding(padding: clear, child: drawing),
          ),
        ),
      ),
    );
  }
}

/// The content of a block that cannot be drawn.
class ListedLines extends StatelessWidget {
  const ListedLines(this.lines, {this.title = '', super.key});

  final List<String> lines;
  final String title;

  @override
  Widget build(BuildContext context) {
    final c = SuiteColors.of(context);
    final style = AithraType.body.copyWith(color: c.textPrimary);
    return ContentDirection(
      content: '$title ${lines.join(' ')}',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (title.isNotEmpty) Text(title, style: style),
          for (final line in lines)
            Padding(
              padding: const EdgeInsets.only(top: AppSpacing.xs),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 16,
                    child: Text(
                      '•',
                      style: style.copyWith(color: c.textTertiary),
                    ),
                  ),
                  Expanded(child: Text(line, style: style)),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// Numbered entries joined by a line: steps, and a cycle written out from
/// top to bottom ([arrows]), with an arrow back to the start once
/// [returns].
class _Numbered extends StatelessWidget {
  const _Numbered(this.entries, {this.arrows = false, this.returns = false});

  final List<(String, String)> entries;
  final bool arrows;
  final bool returns;

  static const _gutter = 20.0;

  @override
  Widget build(BuildContext context) {
    final c = VisualColors.of(context);
    final chip = chipSize(MediaQuery.textScalerOf(context));
    final gutter = returns ? _gutter : 0.0;
    Widget entry(int i) {
      final (head, detail) = entries[i];
      final last = i == entries.length - 1;
      return CustomPaint(
        painter: _Connector(
          colour: arrows ? c.dim.withValues(alpha: 0.75) : c.hair,
          chip: chip,
          gutter: gutter,
          first: i == 0,
          last: last,
          arrows: arrows,
          direction: Directionality.of(context),
        ),
        child: Padding(
          padding: EdgeInsetsDirectional.only(
            start: gutter,
            bottom: last ? 0 : 18,
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              NumberChip('${i + 1}', chip),
              const SizedBox(width: AppSpacing.smd),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    ConstrainedBox(
                      constraints: BoxConstraints(minHeight: chip),
                      child: Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: Text(
                          head,
                          style: visualText(
                            14,
                            c.ink,
                            weight: FontWeight.w600,
                            height: 1.35,
                          ),
                        ),
                      ),
                    ),
                    if (detail.isNotEmpty)
                      Text(detail, style: visualText(13, c.dim)),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [for (var i = 0; i < entries.length; i++) entry(i)],
    );
  }
}

/// An arrowhead whose tip is at [tip], pointing along [heading].
void _head(Path path, Offset tip, double heading, [double length = 9]) {
  const spread = 0.55;
  Offset wing(double side) =>
      tip - Offset.fromDirection(heading + side, length);
  path
    ..moveTo(wing(spread).dx, wing(spread).dy)
    ..lineTo(tip.dx, tip.dy)
    ..lineTo(wing(-spread).dx, wing(-spread).dy);
}

Paint _line(Color colour, [double width = 1.6]) => Paint()
  ..color = colour
  ..style = PaintingStyle.stroke
  ..strokeWidth = width
  ..strokeCap = StrokeCap.round
  ..strokeJoin = StrokeJoin.round;

/// The line under one numbered chip, and this entry's stretch of the arrow
/// that leads from the last entry back to the first.
class _Connector extends CustomPainter {
  const _Connector({
    required this.colour,
    required this.chip,
    required this.gutter,
    required this.first,
    required this.last,
    required this.arrows,
    required this.direction,
  });

  final Color colour;
  final double chip;
  final double gutter;
  final bool first;
  final bool last;
  final bool arrows;
  final TextDirection direction;

  @override
  void paint(Canvas canvas, Size size) {
    if (direction == TextDirection.rtl) {
      canvas
        ..translate(size.width, 0)
        ..scale(-1, 1);
    }
    final path = Path();
    if (!last) {
      final x = gutter + chip / 2;
      final end = size.height - 4;
      path
        ..moveTo(x, chip + 4)
        ..lineTo(x, end);
      if (arrows) _head(path, Offset(x, end), math.pi / 2, 5);
    }
    if (gutter > 0) {
      const x = 4.0, bend = Radius.circular(8);
      final y = chip / 2;
      final edge = gutter - 3;
      if (first) {
        path
          ..moveTo(x, size.height)
          ..lineTo(x, y + bend.y)
          ..arcToPoint(Offset(x + bend.x, y), radius: bend)
          ..lineTo(edge, y);
        _head(path, Offset(edge, y), 0, 6);
      } else if (last) {
        path
          ..moveTo(x, 0)
          ..lineTo(x, y - bend.y)
          ..arcToPoint(Offset(x + bend.x, y), radius: bend, clockwise: false)
          ..lineTo(edge, y);
      } else {
        path
          ..moveTo(x, 0)
          ..lineTo(x, size.height);
      }
    }
    canvas.drawPath(path, _line(colour, 1.5));
  }

  @override
  bool shouldRepaint(_Connector old) =>
      old.colour != colour ||
      old.chip != chip ||
      old.gutter != gutter ||
      old.first != first ||
      old.last != last ||
      old.direction != direction;
}

// -- Cycle --------------------------------------------------------------------

/// Where a stage's label goes: its box, and which edge the text keeps to.
typedef _Label = ({Rect box, TextAlign align});

typedef _Ring = ({Size size, List<Offset> chips, List<_Label> labels});

/// Three to six stages round a circle, or from top to bottom with an arrow
/// back when the labels do not fit round it.
class _CycleDrawing extends StatelessWidget {
  const _CycleDrawing(this.stages);

  final List<String> stages;

  static const _radius = 60.0;

  @override
  Widget build(BuildContext context) {
    final c = VisualColors.of(context);
    final scaler = MediaQuery.textScalerOf(context);
    final direction = Directionality.of(context);
    final style = visualText(13, c.ink, weight: FontWeight.w600, height: 1.3);
    final chip = chipSize(scaler);
    return LayoutBuilder(
      builder: (context, box) {
        final ring = stages.length < 3 || stages.length > 6
            ? null
            : _ring(box.maxWidth, chip, style, scaler, direction);
        if (ring == null) {
          return _Numbered(
            [for (final s in stages) (s, '')],
            arrows: true,
            returns: true,
          );
        }
        final (:size, :chips, :labels) = ring;
        return SizedBox.fromSize(
          size: size,
          child: Stack(
            children: [
              Positioned.fill(
                child: CustomPaint(
                  painter: _RingPainter(
                    chips: chips,
                    chip: chip,
                    arrow: c.dim.withValues(alpha: 0.75),
                    clockwise: direction == TextDirection.ltr,
                  ),
                ),
              ),
              for (final (i, at) in chips.indexed)
                Positioned.fromRect(
                  rect: Rect.fromCircle(center: at, radius: chip / 2),
                  child: NumberChip('${i + 1}', chip),
                ),
              for (final (i, label) in labels.indexed)
                Positioned(
                  left: label.box.left,
                  top: label.box.top,
                  width: label.box.width,
                  child: Text(stages[i], style: style, textAlign: label.align),
                ),
            ],
          ),
        );
      },
    );
  }

  /// The circle at [width], or null when a label would break inside a word or
  /// run into another label or a number. A right-to-left circle runs the
  /// other way round.
  _Ring? _ring(
    double width,
    double chip,
    TextStyle style,
    TextScaler scaler,
    TextDirection direction,
  ) {
    final turn = direction == TextDirection.ltr ? 1.0 : -1.0;
    final chips = <Offset>[];
    final labels = <_Label>[];
    // What each label's words cover, which may be less than its box.
    final covered = <Rect>[];
    final painter = TextPainter(
      textDirection: direction,
      textScaler: scaler,
      textWidthBasis: TextWidthBasis.longestLine,
    );
    var fits = true;
    for (var i = 0; i < stages.length && fits; i++) {
      final angle = -math.pi / 2 + i * 2 * math.pi / stages.length;
      final across = math.cos(angle) * turn;
      final at = Offset(
        width / 2 + _radius * across,
        _radius * math.sin(angle),
      );
      chips.add(at);
      // Above or below the circle, or else beside it.
      final middle = across.abs() < 0.3;
      final from = at.dx + across.sign * (chip / 2 + 5);
      final room = middle
          ? width
          : across > 0
          ? width - from
          : from;
      if (textWidth(stages[i], style, scaler, longestWord: true) > room) {
        fits = false;
        break;
      }
      painter
        ..text = TextSpan(text: stages[i], style: style)
        ..layout(maxWidth: room);
      final w = painter.width.ceilToDouble(), h = painter.height;
      final top = !middle
          ? at.dy - h / 2
          : math.sin(angle) < 0
          ? at.dy - chip / 2 - 7 - h
          : at.dy + chip / 2 + 9;
      final (left, align) = middle
          ? (0.0, TextAlign.center)
          : across > 0
          ? (from, TextAlign.left)
          : (0.0, TextAlign.right);
      labels.add((box: Rect.fromLTWH(left, top, room, h), align: align));
      covered.add(
        Rect.fromLTWH(
          middle
              ? (width - w) / 2
              : across > 0
              ? from
              : from - w,
          top,
          w,
          h,
        ),
      );
    }
    painter.dispose();
    if (!fits) return null;
    for (var i = 0; i < covered.length; i++) {
      for (var j = 0; j < covered.length; j++) {
        if (j > i && covered[i].overlaps(covered[j])) return null;
        final number = Rect.fromCircle(center: chips[j], radius: chip / 2);
        if (covered[i].overlaps(number)) return null;
      }
    }
    var top = -_radius - chip / 2, bottom = _radius + chip / 2;
    for (final r in covered) {
      top = math.min(top, r.top);
      bottom = math.max(bottom, r.bottom);
    }
    final down = Offset(0, -top);
    return (
      size: Size(width, bottom - top),
      chips: [for (final at in chips) at + down],
      labels: [
        for (final l in labels) (box: l.box.shift(down), align: l.align),
      ],
    );
  }
}

/// The arrows from each stage to the next.
class _RingPainter extends CustomPainter {
  _RingPainter({
    required this.chips,
    required this.chip,
    required this.arrow,
    required this.clockwise,
  });

  final List<Offset> chips;
  final double chip;
  final Color arrow;
  final bool clockwise;

  @override
  void paint(Canvas canvas, Size size) {
    const radius = _CycleDrawing._radius;
    // The first chip is at the top of the circle.
    final centre = chips.first + const Offset(0, radius);
    final rect = Rect.fromCircle(center: centre, radius: radius);
    final turn = clockwise ? 1.0 : -1.0;
    final step = 2 * math.pi / chips.length;
    // Clearances in pixels past a chip's edge, as angles.
    final leave = (chip / 2 + 5.4) / radius;
    final arrive = (chip / 2 + 9.7) / radius;
    final path = Path();
    for (var i = 0; i < chips.length; i++) {
      final from = -math.pi / 2 + turn * (i * step + leave);
      final sweep = turn * math.max(0.05, step - leave - arrive);
      path.addArc(rect, from, sweep);
      final to = from + sweep;
      _head(
        path,
        centre + Offset.fromDirection(to, radius),
        to + turn * math.pi / 2,
      );
    }
    canvas.drawPath(path, _line(arrow));
  }

  @override
  bool shouldRepaint(_RingPainter old) =>
      old.chips != chips || old.arrow != arrow || old.clockwise != clockwise;
}

// -- Timeline -----------------------------------------------------------------

/// Dates, a dot for each and what happens then. A date too long for a column
/// of its own goes above its event.
class _TimelineDrawing extends StatelessWidget {
  const _TimelineDrawing(this.events);

  final List<TimelineEvent> events;

  static const _dot = 12.0;
  static const _gap = 12.0;

  @override
  Widget build(BuildContext context) {
    final c = VisualColors.of(context);
    final scaler = MediaQuery.textScalerOf(context);
    final dateStyle = visualText(13, c.dim);
    return LayoutBuilder(
      builder: (context, box) {
        var natural = 0.0, word = 0.0;
        for (final e in events) {
          natural = math.max(natural, textWidth(e.date, dateStyle, scaler));
          word = math.max(
            word,
            textWidth(e.date, dateStyle, scaler, longestWord: true),
          );
        }
        final column = math.min(
          math.max(natural, 70.0),
          (box.maxWidth * 0.38).floorToDouble(),
        );
        final stacked = word > column;
        final rail = stacked ? _dot / 2 : column + _gap + _dot / 2;
        Widget row(int i) {
          final e = events[i];
          final dot = Container(
            width: _dot,
            height: _dot,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: e.key
                  ? c.accent
                  : e.done
                  ? c.grey
                  : null,
              border: Border.all(color: e.key ? c.accent : c.grey, width: 2),
            ),
          );
          final event = Text(
            e.event,
            style: visualText(
              14,
              c.ink,
              weight: e.key ? FontWeight.w700 : FontWeight.w500,
            ),
          );
          final date = Text(e.date, style: dateStyle);
          return CustomPaint(
            painter: _Rail(
              colour: c.hair,
              at: rail,
              first: i == 0,
              last: i == events.length - 1,
              direction: Directionality.of(context),
            ),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 46),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(
                  children: [
                    if (!stacked) ...[
                      SizedBox(width: column, child: date),
                      const SizedBox(width: _gap),
                    ],
                    dot,
                    const SizedBox(width: _gap),
                    Expanded(
                      child: stacked
                          ? Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [date, event],
                            )
                          : event,
                    ),
                  ],
                ),
              ),
            ),
          );
        }

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [for (var i = 0; i < events.length; i++) row(i)],
        );
      },
    );
  }
}

/// The line from one dot to the next, broken around this row's dot.
class _Rail extends CustomPainter {
  const _Rail({
    required this.colour,
    required this.at,
    required this.first,
    required this.last,
    required this.direction,
  });

  final Color colour;

  /// How far the dots' centres are from the starting edge.
  final double at;
  final bool first;
  final bool last;
  final TextDirection direction;

  @override
  void paint(Canvas canvas, Size size) {
    final x = direction == TextDirection.rtl ? size.width - at : at;
    final paint = _line(colour, 1.5)..strokeCap = StrokeCap.butt;
    const clear = _TimelineDrawing._dot / 2 + 2;
    final middle = size.height / 2;
    if (!first) {
      canvas.drawLine(Offset(x, 0), Offset(x, middle - clear), paint);
    }
    if (!last) {
      canvas.drawLine(Offset(x, middle + clear), Offset(x, size.height), paint);
    }
  }

  @override
  bool shouldRepaint(_Rail old) =>
      old.colour != colour ||
      old.at != at ||
      old.first != first ||
      old.last != last ||
      old.direction != direction;
}

// -- Yes/no -------------------------------------------------------------------

/// A question, what to do for each answer side by side, and what to do
/// after either. Answers too long to sit side by side go one under the
/// other.
class _DecisionDrawing extends StatelessWidget {
  const _DecisionDrawing(this.decision);

  final Decision decision;

  static const _between = 12.0;
  static const _inset = 2.0;
  static const _boxPad = 10.0;

  @override
  Widget build(BuildContext context) {
    final c = VisualColors.of(context);
    final scaler = MediaQuery.textScalerOf(context);
    final direction = Directionality.of(context);
    final Decision(:question, :branches, :then) = decision;
    final action = visualText(13, c.ink, weight: FontWeight.w600);
    final detail = visualText(12, c.dim);
    final answer = visualText(12, c.dim, weight: FontWeight.w600);
    final stroke = c.dim.withValues(alpha: 0.75);

    Widget pill(String text, Color fill, TextStyle style) => Center(
      child: Container(
        constraints: const BoxConstraints(minWidth: 220),
        padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 10),
        decoration: BoxDecoration(
          color: fill,
          borderRadius: BorderRadius.circular(21),
        ),
        // Centres the words without widening the pill past them.
        child: Row(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Flexible(
              child: Text(text, style: style, textAlign: TextAlign.center),
            ),
          ],
        ),
      ),
    );

    Widget node(Branch b) => Container(
      padding: const EdgeInsets.symmetric(horizontal: _boxPad, vertical: 9),
      decoration: BoxDecoration(
        border: Border.all(color: c.hair, width: 1.5),
        borderRadius: BorderRadius.circular(AppSpacing.smd),
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(b.action, style: action, textAlign: TextAlign.center),
          if (b.detail.isNotEmpty)
            Text(b.detail, style: detail, textAlign: TextAlign.center),
        ],
      ),
    );

    final asked = [
      if (question.isNotEmpty)
        pill(question, c.chip, visualText(14, c.ink, weight: FontWeight.w600)),
    ];
    final closing = [
      if (then.isNotEmpty)
        pill(
          then,
          c.accent,
          visualText(13, c.onSeries, weight: FontWeight.w600),
        ),
    ];

    return LayoutBuilder(
      builder: (context, box) {
        final width = box.maxWidth;
        final column = (width - 2 * _inset - _between) / 2;
        const edges = 2 * (_boxPad + 1.5);
        final sideBySide = branches.every(
          (b) => [
            textWidth(b.action, action, scaler, longestWord: true),
            textWidth(b.detail, detail, scaler, longestWord: true),
            textWidth(b.answer, answer, scaler),
          ].every((w) => w <= column - edges),
        );
        if (!sideBySide) {
          Widget stem() =>
              Center(child: Container(width: 1.6, height: 14, color: stroke));
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ...asked,
              for (final b in branches) ...[
                stem(),
                Text(b.answer, style: answer, textAlign: TextAlign.center),
                const SizedBox(height: AppSpacing.xs),
                node(b),
              ],
              if (closing.isNotEmpty) ...[stem(), ...closing],
            ],
          );
        }
        // The first answer is on the side reading starts from.
        final near = _inset + column / 2;
        final centres = direction == TextDirection.ltr
            ? [near, width - near]
            : [width - near, near];
        final labelHeight = scaler.scale(12) * 1.45;
        final fork = math.max(45.0, labelHeight + 28);
        // Where each answer sits on the crossbar: towards the middle from
        // its box.
        double along(int i) {
          final away = width / 2 - centres[i];
          return centres[i] + away.sign * math.min(38, away.abs());
        }

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ...asked,
            if (branches.isNotEmpty) ...[
              SizedBox(
                height: fork,
                child: Stack(
                  children: [
                    Positioned.fill(
                      child: CustomPaint(
                        painter: _ForkPainter(
                          colour: stroke,
                          ends: centres.sublist(0, branches.length),
                          split: true,
                        ),
                      ),
                    ),
                    for (final (i, b) in branches.indexed)
                      Positioned(
                        left: along(i) - column / 2,
                        width: column,
                        top: 18 - labelHeight / 2,
                        child: Center(
                          child: ColoredBox(
                            color: c.card,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                              ),
                              child: Text(b.answer, style: answer),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: _inset),
                child: IntrinsicHeight(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: _between,
                    children: [
                      for (var i = 0; i < 2; i++)
                        Expanded(
                          child: i < branches.length
                              ? node(branches[i])
                              : const SizedBox.shrink(),
                        ),
                    ],
                  ),
                ),
              ),
            ],
            if (closing.isNotEmpty) ...[
              SizedBox(
                height: 42,
                child: CustomPaint(
                  painter: _ForkPainter(
                    colour: stroke,
                    ends: centres,
                    split: false,
                  ),
                ),
              ),
              ...closing,
            ],
          ],
        );
      },
    );
  }
}

/// The lines from the middle out to the answers ([split]), or from the
/// answers back to the middle.
class _ForkPainter extends CustomPainter {
  _ForkPainter({required this.colour, required this.ends, required this.split});

  final Color colour;

  /// The x of each answer's centre.
  final List<double> ends;
  final bool split;

  @override
  void paint(Canvas canvas, Size size) {
    final middle = size.width / 2;
    // How far the single stem reaches before it meets the crossbar.
    final stem = split ? 18.0 : 20.0;
    final height = size.height;
    if (!split) {
      // The joining lines are the splitting ones upside down.
      canvas
        ..translate(0, height)
        ..scale(1, -1);
    }
    final path = Path();
    for (final x in ends) {
      final side = (x - middle).sign;
      final bend = math.min(10.0, (x - middle).abs());
      path
        ..moveTo(middle, 0)
        ..lineTo(middle, stem)
        ..lineTo(x - side * bend, stem)
        ..quadraticBezierTo(x, stem, x, stem + bend)
        ..lineTo(x, height);
    }
    canvas.drawPath(path, _line(colour));
  }

  @override
  bool shouldRepaint(_ForkPainter old) =>
      old.colour != colour || old.ends.length != ends.length;
}
