import 'package:aithra/src/ui/widgets/markdown_view.dart';
import 'package:core_theme/core_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _app(Widget child) => MaterialApp(
  theme: AppTheme.build(Brightness.light),
  home: Scaffold(body: SingleChildScrollView(child: child)),
);

List<String> _texts(WidgetTester tester, Finder within) => [
  for (final p in tester.renderObjectList<RenderParagraph>(
    find.descendant(of: within, matching: find.byType(RichText)),
  ))
    p.text.toPlainText(),
];

void main() {
  testWidgets('a streaming code block lays out its whole lines apart from '
      'the line being written, and as one text once finished', (tester) async {
    const code = 'a = 1\nb = "two"\nc = th';
    await tester.pumpWidget(
      _app(const CodeBlock(language: 'python', code: code, streaming: true)),
    );
    final block = find.byType(CodeBlock);
    expect(
      _texts(tester, block),
      containsAllInOrder(['a = 1\nb = "two"', 'c = th']),
    );

    await tester.pumpWidget(
      _app(
        const CodeBlock(language: 'python', code: '$code\n', streaming: true),
      ),
    );
    expect(
      _texts(tester, block),
      // The break that ends the last line opens an empty one, as in a
      // single text.
      containsAllInOrder(['a = 1\nb = "two"', 'c = th\n']),
    );

    await tester.pumpWidget(
      _app(
        const CodeBlock(
          language: 'python',
          code: 'a = 1\nb = "two"\nc = three',
        ),
      ),
    );
    expect(_texts(tester, block), contains('a = 1\nb = "two"\nc = three'));
  });

  testWidgets('while a reply streams, its finished blocks are not rebuilt', (
    tester,
  ) async {
    final caret = AnimationController(vsync: const TestVSync());
    final text = ValueNotifier('One.\n\nTwo.\n\nThr');
    await tester.pumpWidget(
      _app(
        ValueListenableBuilder<String>(
          valueListenable: text,
          builder: (context, t, _) => MarkdownView(t, caret: caret),
        ),
      ),
    );
    // A rebuilt block makes a new RichText; a skipped one keeps its own.
    Widget first() => tester.widget(find.text('One.', findRichText: true));
    final before = first();
    text.value = 'One.\n\nTwo.\n\nThree and more';
    await tester.pump();
    expect(identical(first(), before), isTrue);
    expect(
      find.textContaining('Three and more', findRichText: true),
      findsOneWidget,
    );
    caret.dispose();
    text.dispose();
  });
}
