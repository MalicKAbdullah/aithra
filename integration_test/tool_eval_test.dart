// The tool eval as an integration test. It needs a model on the device;
// `flutter test` uninstalls the app afterwards, deleting downloaded
// models, so on a phone that keeps them run tool_eval_main.dart instead.
import 'dart:io';

import 'package:aithra/main.dart' as app;
import 'package:aithra/src/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'tool_eval.dart';
import 'tool_eval_cases.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('tool calls of the real model', (tester) async {
    final testOnError = FlutterError.onError;
    addTearDown(() => FlutterError.onError = testOnError);
    await app.main();
    await tester.pump(const Duration(seconds: 2));
    final services = ServicesScope.of(
      tester.element(find.byType(Navigator).first),
    );
    final out = File('${Directory.systemTemp.path}/tool_eval.json');
    await runEval(
      services,
      conditions: Condition.values,
      cases: evalCases,
      out: out,
      log: debugPrint,
    );
    expect(out.existsSync(), isTrue);
  }, timeout: Timeout.none);
}
