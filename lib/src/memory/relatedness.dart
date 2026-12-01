import 'dart:math';

/// What unrelated texts score against each other under an embedding model:
/// a robust centre and scale of their similarities.
class NullFit {
  const NullFit(this.center, this.scale);

  final double center;
  final double scale;

  /// The similarity beyond which a text is related, when [candidates]
  /// texts are compared: the point an unrelated text would reach for at
  /// most one query in [candidates]. The more candidates, the further out.
  double threshold(int candidates) =>
      center + upperTailZ(1 / (candidates * candidates)) * scale;
}

/// The embedding model's measured scores for unrelated pairs in this
/// phone's own messages (see `Relatedness.kt`): a query against a message,
/// and a message against a message, over [n] messages.
class Calibration {
  const Calibration({required this.query, required this.doc, required this.n});

  factory Calibration.fromMap(Map<String, Object?> m) => Calibration(
    query: NullFit(
      (m['center']! as num).toDouble(),
      (m['scale']! as num).toDouble(),
    ),
    doc: NullFit(
      (m['docCenter']! as num).toDouble(),
      (m['docScale']! as num).toDouble(),
    ),
    n: m['n']! as int,
  );

  final NullFit query;
  final NullFit doc;
  final int n;

  /// A question is related to a line when it scores above this.
  double get queryThreshold => query.threshold(n);

  /// Two lines say the same thing when they score above this.
  double get docThreshold => doc.threshold(n);
}

/// z with P(Z > z) = [tail] for a standard normal Z (Acklam's rational
/// approximation).
double upperTailZ(double tail) {
  assert(tail > 0 && tail < 0.5, 'tail out of range');
  const c = [
    -7.784894002430293e-03,
    -3.223964580411365e-01,
    -2.400758277161838e+00,
    -2.549732539343734e+00,
    4.374664141464968e+00,
    2.938163982698783e+00,
  ];
  const d = [
    7.784695709041462e-03,
    3.224671290700398e-01,
    2.445134137142996e+00,
    3.754408661907416e+00,
  ];
  final q = sqrt(-2 * log(tail));
  final num =
      ((((c[0] * q + c[1]) * q + c[2]) * q + c[3]) * q + c[4]) * q + c[5];
  final den = (((d[0] * q + d[1]) * q + d[2]) * q + d[3]) * q + 1;
  return -(num / den);
}
