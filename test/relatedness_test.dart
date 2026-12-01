import 'package:aithra/src/memory/relatedness.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the z for a tail matches the normal distribution', () {
    expect(upperTailZ(0.025), closeTo(1.96, 0.001));
    expect(upperTailZ(1e-6), closeTo(4.7534, 0.001));
  });

  test('the threshold rises with the number of candidates', () {
    const fit = NullFit(0.2, 0.1);
    expect(fit.threshold(20000), greaterThan(fit.threshold(1000)));
    expect(fit.threshold(1000), closeTo(0.2 + 4.7534 * 0.1, 0.001));
  });
}
