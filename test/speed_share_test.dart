import 'package:aithra/src/calibration/calibration.dart';
import 'package:aithra/src/engine/run_metrics.dart';
import 'package:aithra/src/ui/widgets/benchmark_card.dart';
import 'package:aithra/src/ui/widgets/speed_line.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('speed line', () {
    test('shows only what was measured', () {
      const full = RunMetrics(
        decodeTokens: 150,
        decodeMs: 10000,
        ttftMs: 1400,
        backend: 'gpu',
      );
      expect(speedText(full), '15.0 tok/s · first word 1.4 s · GPU');
      expect(speedText(const RunMetrics(ttftMs: 900)), 'first word 0.9 s');
      expect(speedText(const RunMetrics()), isNull);
    });

    test('the backend is stored with the reply and read back', () {
      final m = const RunMetrics().withRun(direct: false, backend: 'cpu4');
      expect(RunMetrics.fromMap(m.toJson()).backend, 'cpu4');
    });
  });

  group('benchmark card', () {
    final calibration = Calibration(
      modelId: 'm',
      fileSize: 1,
      chosenBackend: 'gpu',
      finishedAt: DateTime(2026),
      results: const [
        BackendResult(
          backendId: 'gpu',
          loadPeakRssMb: 3000,
          speed: RunMetrics(
            decodeTokens: 100,
            decodeMs: 5000,
            promptTokens: 500,
            prefillMs: 1000,
            ttftMs: 1200,
            peakRssMb: 3100,
          ),
        ),
      ],
    );
    final device = {
      'manufacturer': 'Google',
      'model': 'Pixel 8',
      'socManufacturer': 'Google',
      'socModel': 'Tensor G3',
      'totalRamMb': 8192,
    };

    test('takes the chosen backend\'s measured figures', () {
      final f = BenchmarkFacts.of(
        device: device,
        modelName: 'Gemma 4 E2B',
        calibration: calibration,
      )!;
      expect(f.device, 'Google Pixel 8');
      expect(f.ram, '8.0 GB');
      expect(f.backend, 'GPU');
      expect(f.figures, [
        ('Decode', '20.0 tok/s'),
        ('Prefill', '500 tok/s'),
        ('First word', '1.20 s'),
        ('Peak RAM', '3100 MB'),
      ]);
    });

    test('no chosen backend, no card', () {
      final none = Calibration(
        modelId: 'm',
        fileSize: 1,
        chosenBackend: null,
        finishedAt: DateTime(2026),
        results: const [],
      );
      expect(
        BenchmarkFacts.of(device: device, modelName: 'x', calibration: none),
        isNull,
      );
    });

    testWidgets('draws the name, device and the offline line', (tester) async {
      final f = BenchmarkFacts.of(
        device: device,
        modelName: 'Gemma 4 E2B',
        calibration: calibration,
      )!;
      await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: BenchmarkCard(f))),
      );
      expect(find.text('Aithra'), findsOneWidget);
      expect(find.text('Google Pixel 8'), findsOneWidget);
      expect(find.text('Runs fully offline on this phone'), findsOneWidget);
      expect(find.text('20.0 tok/s'), findsOneWidget);
    });
  });
}
