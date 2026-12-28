import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../chat/markdown.dart';

/// Where a list item of a reply stands among the numbered items around it,
/// which are drawn as chips joined by a rail.
@immutable
class ListPlace {
  const ListPlace._(this.start, this.through, {required this.runsOn});

  /// The place of the list item at [i] of [blocks]. A numbered item's own
  /// text starts [step] in from its chip, and so do the items nested in it.
  factory ListPlace.of(List<MdBlock> blocks, int i, {required double step}) {
    final item = blocks[i] as MdListItem;
    // The numbered items this one is nested in, outermost first.
    final above = <int>[];
    var level = item.indent;
    for (var j = i - 1; j >= 0 && level > 0; j--) {
      final b = blocks[j];
      if (b is! MdListItem) break;
      if (b.indent >= level) continue;
      level = b.indent;
      if (isNumbered(b)) above.insert(0, level);
    }
    double startOf(int indent, int nesting) =>
        indent * _indent + nesting * (step - _indent);
    return ListPlace._(
      startOf(item.indent, above.length),
      [
        for (final (n, indent) in above.indexed)
          if (_nextNumber(blocks, i, indent)) startOf(indent, n),
      ],
      runsOn: isNumbered(item) && _nextNumber(blocks, i, item.indent),
    );
  }

  static const _indent = 14.0;

  static bool isNumbered(MdListItem item) =>
      item.checked == null && item.marker != '•';

  /// Whether a number at [indent] follows the block at [i], with only items
  /// nested deeper between.
  static bool _nextNumber(List<MdBlock> blocks, int i, int indent) {
    for (var j = i + 1; j < blocks.length; j++) {
      final b = blocks[j];
      if (b is! MdListItem || b.indent < indent) return false;
      if (b.indent == indent) return isNumbered(b);
    }
    return false;
  }

  /// How far in the item starts.
  final double start;

  /// Where the rails of the numbers around it pass it by.
  final List<double> through;

  /// Whether a rail leads from this item's chip to the next number.
  final bool runsOn;

  @override
  bool operator ==(Object other) =>
      other is ListPlace &&
      other.start == start &&
      other.runsOn == runsOn &&
      listEquals(other.through, through);

  @override
  int get hashCode => Object.hash(start, runsOn, Object.hashAll(through));
}

/// The rails beside one list item, drawn on over the [gap] below it.
class RailPainter extends CustomPainter {
  const RailPainter({
    required this.place,
    required this.chip,
    required this.gap,
    required this.colour,
    required this.direction,
  });

  final ListPlace place;
  final double chip;
  final double gap;
  final Color colour;
  final TextDirection direction;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = colour
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    void rail(double start, double from, double to) {
      if (to <= from) return;
      final x = direction == TextDirection.rtl
          ? size.width - start - chip / 2
          : start + chip / 2;
      canvas.drawLine(Offset(x, from), Offset(x, to), paint);
    }

    for (final start in place.through) {
      rail(start, 0, size.height + gap);
    }
    if (place.runsOn) rail(place.start, chip + 4, size.height + gap - 4);
  }

  @override
  bool shouldRepaint(RailPainter old) =>
      old.place != place ||
      old.chip != chip ||
      old.gap != gap ||
      old.colour != colour ||
      old.direction != direction;
}
