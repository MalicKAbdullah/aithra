import 'package:aithra/src/chat/markdown.dart';
import 'package:flutter_test/flutter_test.dart';

/// A reply of about a thousand tokens: paragraphs, a list, a table and a
/// code block, streamed in 12-character steps as a frame would see them.
String _longReply() {
  final b = StringBuffer();
  for (var i = 0; i < 18; i++) {
    b
      ..writeln('## Step $i')
      ..writeln()
      ..writeln(
        'Preheat the **oven** and mix the `ingredients` with *care*; '
        'then rest the dough for ${i + 10} minutes before shaping it.',
      )
      ..writeln()
      ..writeln('- first item $i\n- second item $i\n')
      ..writeln('| a | b |\n|:--|--:|\n| $i | ${i * 2} |\n')
      ..writeln('```dart\nvoid main() {\n  print($i);\n}\n```\n');
  }
  return b.toString();
}

void main() {
  test('streaming parse cost: full reparse against incremental', () {
    final text = _longReply();
    const step = 12;
    final full = Stopwatch()..start();
    var fullBlocks = 0;
    for (var n = step; n <= text.length; n += step) {
      fullBlocks = parseMarkdown(text.substring(0, n)).length;
    }
    full.stop();
    final inc = IncrementalMarkdown();
    final fast = Stopwatch()..start();
    var incBlocks = 0;
    for (var n = step; n <= text.length; n += step) {
      incBlocks = inc.parse(text.substring(0, n)).length;
    }
    fast.stop();
    final frames = text.length ~/ step;
    // ignore: avoid_print
    print(
      'markdown streaming ${text.length} chars, $frames frames: '
      'full ${(full.elapsedMicroseconds / frames).round()} us/frame, '
      'incremental ${(fast.elapsedMicroseconds / frames).round()} us/frame',
    );
    expect(incBlocks, fullBlocks);
    expect(fast.elapsedMicroseconds, lessThan(full.elapsedMicroseconds));
  });
}
