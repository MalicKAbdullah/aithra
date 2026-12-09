// Runs the tool eval (tool_eval.dart) inside the app as installed, so the
// model loads with this phone's measured context. Build it with
// `flutter build apk --debug -t integration_test/tool_eval_main.dart`,
// install with `adb install -r` (keeps the downloaded models), launch, and
// pull files/eval/report.json; progress goes to logcat as `EVAL` lines.
// Conditions and request ids may be narrowed with --dart-define
// EVAL_CONDITIONS=all,selection and EVAL_CASES=1,2,3.
import 'dart:io';

import 'package:aithra/main.dart' as app;
import 'package:aithra/src/platform/native.dart';
import 'package:aithra/src/services.dart';
import 'package:flutter/widgets.dart';

import 'tool_eval.dart';
import 'tool_eval_cases.dart';

const _conditions = String.fromEnvironment(
  'EVAL_CONDITIONS',
  defaultValue: 'selection,all,small',
);
const _cases = String.fromEnvironment('EVAL_CASES');

Future<void> main() async {
  // A report left by an earlier run would hold the app on its crash
  // screen.
  WidgetsFlutterBinding.ensureInitialized();
  await NativeBridge().crashClear();
  await app.main();
  final services = await _services();
  // Runs as a user's chat does once the phone has measured the context it
  // can hold: the warm-up measurement finishes first.
  while (services.assistant.activeModel == null) {
    await Future<void>.delayed(const Duration(seconds: 1));
  }
  final spec = services.assistant.activeModel!;
  while (services.settings.contextCosts[spec.id] == null) {
    services.assistant.warmUp();
    await Future<void>.delayed(const Duration(seconds: 2));
  }
  debugPrint(
    'EVAL measured ${services.settings.contextCosts[spec.id]!.toJson()}',
  );
  // Next to the models folder, in the app's external files, where adb
  // can pull it.
  await services.models.refresh();
  final model = services.models.pathOf(services.assistant.activeModel!)!;
  final dir = Directory('${File(model).parent.parent.path}/eval');
  await dir.create(recursive: true);
  final ids = {
    for (final s in _cases.split(','))
      if (s.isNotEmpty) int.parse(s),
  };
  debugPrint('EVAL start');
  await runEval(
    services,
    conditions: [
      for (final c in _conditions.split(',')) Condition.values.byName(c),
    ],
    cases: [
      for (final c in evalCases)
        if (ids.isEmpty || ids.contains(c.id)) c,
    ],
    out: File('${dir.path}/report.json'),
    log: debugPrint,
  );
  debugPrint('EVAL done');
}

Future<Services> _services() async {
  while (true) {
    await Future<void>.delayed(const Duration(milliseconds: 300));
    Services? found;
    void visit(Element e) {
      if (found != null) return;
      if (e.widget case ServicesScope(:final services)) {
        found = services;
        return;
      }
      e.visitChildren(visit);
    }

    WidgetsBinding.instance.rootElement?.visitChildren(visit);
    if (found case final s?) return s;
  }
}
