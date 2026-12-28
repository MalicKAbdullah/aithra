import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'visual_card.dart';

/// The side of a numbered chip, which grows with the reader's text size.
double chipSize(TextScaler scaler) => math.max(26, scaler.scale(13) * 2);

/// A number in a circle, which stretches for a number too long for one.
class NumberChip extends StatelessWidget {
  const NumberChip(this.number, this.size, {super.key});

  final String number;
  final double size;

  @override
  Widget build(BuildContext context) {
    final c = VisualColors.of(context);
    return Container(
      constraints: BoxConstraints(minWidth: size),
      height: size,
      alignment: Alignment.center,
      decoration: ShapeDecoration(color: c.chip, shape: const StadiumBorder()),
      child: Text(
        number,
        style: visualText(13, c.accent, weight: FontWeight.w700, height: 1.2),
      ),
    );
  }
}
