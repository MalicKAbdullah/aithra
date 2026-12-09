import 'package:aithra/src/ui/widgets/markdown_view.dart';
import 'package:core_theme/core_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// A reply with forty prose blocks and then a 200-line code block, streamed
/// a token (about four characters) per frame into a [MarkdownView] with a
/// caret, as a streaming reply renders. Measures each frame's build and
/// layout once the code block is open, where the cost of re-parsing,
/// re-highlighting and re-laying out the whole fence would show.
String _reply() {
  final b = StringBuffer();
  for (var i = 0; i < 20; i++) {
    b
      ..writeln('Step $i: preheat the **oven** and mix the `ingredients`.')
      ..writeln()
      ..writeln('- first item $i\n- second item $i')
      ..writeln();
  }
  b.writeln('```dart');
  for (var i = 0; i < 200; i++) {
    b.writeln(
      "  final value$i = compute('name $i', $i) + 42; // line $i of the code",
    );
  }
  return b.toString();
}

void main() {
  testWidgets('streaming a 200-line code block', (tester) async {
    final text = _reply();
    final fenceAt = text.indexOf('```');
    final caret = AnimationController(vsync: const TestVSync());
    final notifier = ValueNotifier<String>('');
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.build(Brightness.light),
        home: Scaffold(
          body: SingleChildScrollView(
            child: ValueListenableBuilder<String>(
              valueListenable: notifier,
              builder: (context, t, _) => MarkdownView(t, caret: caret),
            ),
          ),
        ),
      ),
    );
    final frameUs = <int>[];
    for (var n = 4; n <= text.length; n += 4) {
      notifier.value = text.substring(0, n);
      final sw = Stopwatch()..start();
      await tester.pump(const Duration(milliseconds: 16));
      if (n > fenceAt) frameUs.add(sw.elapsedMicroseconds);
    }
    final last = frameUs.sublist(frameUs.length - 200)..sort();
    final all = [...frameUs]..sort();
    double ms(int us) => us / 1000;
    // ignore: avoid_print
    print(
      'code stream: ${frameUs.length} frames inside the fence, '
      'avg ${ms(all.reduce((a, b) => a + b) ~/ all.length).toStringAsFixed(2)} ms, '
      'p95 ${ms(all[(all.length * 0.95).floor()]).toStringAsFixed(2)} ms; '
      'last 200 frames avg '
      '${ms(last.reduce((a, b) => a + b) ~/ last.length).toStringAsFixed(2)} ms',
    );
    caret.dispose();
    notifier.dispose();
  });
}
