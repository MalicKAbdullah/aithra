import 'package:aithra/src/chat/highlight.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  String kinds(List<CodeToken> t) => t
      .where((x) => x.kind != TokenKind.plain)
      .map((x) => '${x.kind.name}:${x.text}')
      .join(' ');

  test('python keywords, strings, numbers and comments', () {
    final t = highlight('def f(x):\n    return "a#b" + 2  # done', 'python');
    expect(
      kinds(t),
      'keyword:def keyword:return string:"a#b" number:2 comment:# done',
    );
    expect(
      t.map((x) => x.text).join(),
      'def f(x):\n    return "a#b" + 2  # done',
    );
  });

  test('C-like comments; # is not a comment in JavaScript', () {
    expect(
      kinds(highlight('const a = 1; // one\n/* two */ let b = "#x";', 'js')),
      'keyword:const number:1 comment:// one comment:/* two */ keyword:let string:"#x"',
    );
  });

  test('an unclosed string while streaming runs to the end of the line', () {
    expect(kinds(highlight('print("hal', 'python')), 'string:"hal');
  });

  test('identifiers containing digits are not numbers', () {
    expect(kinds(highlight('x1 = y2', 'python')), '');
  });

  test('highlighting a growing block equals highlighting it whole at every '
      'prefix', () {
    const samples = {
      'python':
          'def f(x):\n    # note\n    s = "a\\\n b"\n    return x + 2.5\n\n'
          'print(f(1))  # done\n',
      'js':
          'const a = `multi\nline ${1}`;\n/* block\n comment */ let b = 0x1F;\n'
          'if (a) { return "x"; } // end',
      '': '#include <x>\nint main() { return 0; } # not\n  # comment\n',
      'sql': 'SELECT a -- pick\nFROM t WHERE b = \'q\';\n',
    };
    for (final MapEntry(key: language, value: code) in samples.entries) {
      final growing = IncrementalHighlight();
      for (var n = 0; n <= code.length; n++) {
        final prefix = code.substring(0, n);
        expect(
          growing.of(prefix, language),
          highlight(prefix, language),
          reason: '$language prefix $n: "$prefix"',
        );
      }
    }
  });

  test('a growing block that is not an extension starts over', () {
    final growing = IncrementalHighlight()..of('let a = 1;\nlet b', 'js');
    expect(growing.of('x = "y"', 'python'), highlight('x = "y"', 'python'));
  });
}
