// The app's recall over stored messages, as ChatDb.kt and Relatedness.kt do
// it, on vectors of the real embedding model.
import 'dart:math' as math;
import 'dart:typed_data';

typedef Embed =
    Future<List<Float32List>> Function(
      List<String> texts, {
      required bool query,
    });

class HostRecall {
  HostRecall(this._embed);
  final Embed _embed;
  final Map<int, Float32List> _vectors = {};

  /// Those of [candidates] related to [query], most similar first. What
  /// unrelated looks like is taken from pairs within [all].
  Future<List<Map<String, Object?>>> recall(
    String query, {
    required List<Map<String, Object?>> all,
    required bool Function(Map<String, Object?>) candidate,
  }) async {
    final stored = [
      for (final m in all)
        if ((m['content']! as String).trim().isNotEmpty) m,
    ];
    final fresh = [
      for (final m in stored)
        if (!_vectors.containsKey(m['id'])) m,
    ];
    if (fresh.isNotEmpty) {
      final vectors = await _embed([
        for (final m in fresh) m['content']! as String,
      ], query: false);
      for (final (i, m) in fresh.indexed) {
        _vectors[m['id']! as int] = vectors[i];
      }
    }
    final candidates = stored.where(candidate).toList();
    if (candidates.isEmpty) return const [];

    final n = math.sqrt(stored.length).ceil();
    final sample = [
      for (var i = 0; i < n; i++) stored[(i * stored.length / n).floor()],
    ];
    final [asked, ...samples] = await _embed([
      query,
      for (final m in sample) m['content']! as String,
    ], query: true);
    final unrelated = [
      for (final (i, s) in sample.indexed)
        for (final m in stored)
          if (m['id'] != s['id']) _dot(samples[i], _vectors[m['id']]!),
    ];
    if (unrelated.isEmpty) return const [];
    final centre = _median(unrelated);
    final scale =
        1.4826 * _median([for (final u in unrelated) (u - centre).abs()]);
    final limit =
        centre + _z(1 / (candidates.length * candidates.length)) * scale;
    final scored = [
      for (final m in candidates) (m, _dot(asked, _vectors[m['id']]!)),
    ].where((c) => c.$2 > limit).toList()..sort((a, b) => b.$2.compareTo(a.$2));
    return [
      for (final (m, score) in scored) {...m, 'score': score},
    ];
  }

  static double _dot(Float32List a, Float32List b) {
    var s = 0.0;
    for (var i = 0; i < a.length; i++) {
      s += a[i] * b[i];
    }
    return s;
  }

  static double _median(List<double> values) {
    final v = [...values]..sort();
    final mid = v.length ~/ 2;
    return v.length.isOdd ? v[mid] : (v[mid - 1] + v[mid]) / 2;
  }

  /// z such that a standard normal exceeds it with probability [tail].
  static double _z(double tail) {
    var (low, high) = (0.0, 40.0);
    for (var i = 0; i < 80; i++) {
      final z = (low + high) / 2;
      _upperTail(z) > tail ? low = z : high = z;
    }
    return low;
  }

  /// P(Z > z), by the continued fraction for large z and the series below.
  static double _upperTail(double z) {
    final density = math.exp(-z * z / 2) / math.sqrt(2 * math.pi);
    if (z > 3) {
      var f = z;
      for (var k = 60; k > 0; k--) {
        f = z + k / f;
      }
      return density / f;
    }
    var term = z;
    var sum = z;
    for (var k = 1; k < 100; k++) {
      term *= z * z / (2 * k + 1);
      sum += term;
    }
    return 0.5 - density * sum;
  }
}
