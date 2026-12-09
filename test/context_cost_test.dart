import 'package:aithra/src/calibration/context_cost.dart';
import 'package:aithra/src/calibration/correctness.dart';
import 'package:flutter_test/flutter_test.dart';

import 'measured_costs.dart';

void main() {
  group('Gemma 4 E2B on the 4 GB emulator, CPU', () {
    final cost = emulatorCpu();
    final context = cost.contextTokens(limit: 32003);
    int peakAt(int tokens) =>
        emulatorLowPeakBytes +
        (cost.bytesPerToken! * (tokens - cost.lowTokens)).round();

    test('a context token costs about 117 KB, 13 times its 9216-byte '
        'cache', () {
      expect(cost.bytesPerToken!.round(), 119767);
    });

    test('the larger size tried is the most that fits even if all the '
        'memory the smaller one took grew with context', () {
      expect(
        probeContext(
          lowTokens: 4096,
          lowPeakBytes: emulatorLowPeakBytes,
          baselineBytes: emulatorBaselineBytes,
          budgetBytes: emulatorBudgetBytes,
          limit: 32003,
        ),
        emulatorHighTokens,
      );
    });

    test('picks the largest context whose peak fits the budget, well short '
        'of the size the low-memory killer killed', () {
      expect(context, 16384);
      expect(peakAt(context), lessThanOrEqualTo(emulatorBudgetBytes));
      expect(peakAt(context + 256), greaterThan(emulatorBudgetBytes));
      expect(peakAt(32000), greaterThan(emulatorKilledBytes));
    });

    test('a Pixel 8-like budget gives the file\'s whole context', () {
      final pixel8 = emulatorCpu(budgetBytes: pixel8BudgetBytes);
      expect(pixel8.contextTokens(limit: 32003), 32000);
    });
  });

  test('a larger limit than the one measured under is not used: the output '
      'was checked only at the size chosen then', () {
    final measured = ContextCost.fromJson({
      ...emulatorCpu(budgetBytes: pixel8BudgetBytes).toJson(),
      'checkedLimit': 8192,
    });
    expect(measured.contextTokens(limit: 32003), 8192);
  });

  test('with no room to try a larger size, the measured one', () {
    expect(
      chooseContext(
        lowTokens: 4096,
        lowPeakBytes: 900,
        highTokens: 4096,
        highPeakBytes: 900,
        budgetBytes: 1000,
        limit: 32003,
      ),
      4096,
    );
  });

  test('a tighter budget than the smaller size took gives less context', () {
    expect(
      chooseContext(
        lowTokens: 4096,
        lowPeakBytes: 2000,
        highTokens: 8192,
        highPeakBytes: 2000 + 4096 * 100,
        budgetBytes: 2000 - 1024 * 100,
        limit: 32003,
      ),
      3072,
    );
  });

  test('the probe prompt is no longer than the tokens asked at the ratio', () {
    final prompt = probePrompt(speedPassage, tokens: 3072, tokensPerByte: 0.25);
    expect(prompt.length, lessThanOrEqualTo(3072 / 0.25));
    expect(prompt.length, greaterThan(3072 / 0.25 - speedPassage.length - 1));
  });

  test(
    'a stored cost holds for its file, backend and runtime version only',
    () {
      final cost = ContextCost.fromJson(emulatorCpu().toJson());
      expect(
        cost.measures(
          fileSize: 2588147712,
          backendId: 'cpu',
          runtimeVersion: '0.19.1',
        ),
        isTrue,
      );
      expect(
        cost.measures(
          fileSize: 2588147712,
          backendId: 'gpu',
          runtimeVersion: '0.19.1',
        ),
        isFalse,
      );
      expect(
        cost.measures(
          fileSize: 2588147712,
          backendId: 'cpu',
          runtimeVersion: '0.20.0',
        ),
        isFalse,
      );
    },
  );
}
