// Runs the drawing cases through the app's reply path and scores them, writing
// results that eval/report.py reads. eval/run.sh starts eval/run_test.dart, so
// this one is started with the variables it sets, from the checkout, with
// AITHRA_EVAL_PYTHON and AITHRA_EVAL_MODEL exported:
//
//   out=$PWD/eval/results; mkdir -p $out/cache/gpu_fp32
//   AITHRA_EVAL_LABEL=visuals AITHRA_EVAL_ENGINE=$PWD/eval/engine.py \
//   AITHRA_EVAL_BACKEND=gpu_fp32 AITHRA_EVAL_CONTEXT=4096 AITHRA_EVAL_SEED=7 \
//   AITHRA_EVAL_OUT=$out AITHRA_EVAL_CACHE=$out/cache/gpu_fp32 \
//     flutter test --no-pub --concurrency=1 eval/visual_run_test.dart
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'host.dart';
import 'run_test.dart' show Rig;
import 'split.dart';
import 'visual_cases.dart';

String _category(DrawCase c) => c.kind == null
    ? 'drawsNot'
    : c.id.startsWith('x')
    ? 'asked'
    : 'draws';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('drawing eval', timeout: Timeout.none, () async {
    final config = HostConfig.read();
    final half = halves([
      for (final c in drawCases) (c.id, _category(c), c.id),
    ]);
    final native = HostNative(config);
    await native.start();
    final rig = Rig(native, config, actions: true);
    final out = File('${config.out}/${config.label}.jsonl').openWrite();
    for (final c in drawCases) {
      native.engine.tag = c.id;
      final clock = Stopwatch()..start();
      Map<String, Object?> result;
      try {
        await rig.start();
        final replies = await rig.send(c.ask);
        result = {
          ...judge(c, replies.join('\n')),
          'prompt': c.ask,
          'replies': replies,
        };
      } on Object catch (e, trace) {
        result = {'pass': false, 'error': '$e\n$trace'};
      }
      out.writeln(
        jsonEncode({
          'id': c.id,
          'category': _category(c),
          'half': half[c.id],
          'ms': clock.elapsedMilliseconds,
          ...result,
        }),
      );
      await out.flush();
    }
    await out.close();
    await native.engine.close();
  });
}
