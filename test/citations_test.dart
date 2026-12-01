import 'package:aithra/src/docs/documents.dart';
import 'package:aithra/src/ui/widgets/markdown_view.dart';
import 'package:core_theme/core_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('a cited source tag in a reply opens its page when tapped', (
    tester,
  ) async {
    var opened = 0;
    final tag = passageHeader('lease.pdf', 2);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.build(Brightness.light),
        home: Scaffold(
          body: CitationScope(
            open: {tag: () => opened++},
            child: MarkdownView(
              'The deposit is two months. $tag Rent is due monthly.',
            ),
          ),
        ),
      ),
    );
    await tester.tapOnText(find.textRange.ofSubstring(tag));
    expect(opened, 1);
  });

  test('the tags a reply cites are found among those the block gave', () {
    final context = DocumentContext(
      text: '',
      tokens: 0,
      tags: {
        passageHeader('lease.pdf', 1): const DocTag('a', 1),
        passageHeader('lease.pdf', 2): const DocTag('a', 2),
        passageHeader('lease.pdf', 3): const DocTag('a', 3),
      },
      cited: const [],
      whole: true,
      searched: false,
    );
    final found = context.citedIn(
      'Two months ${passageHeader('lease.pdf', 3)}, monthly '
      '${passageHeader('lease.pdf', 1)}, and a made-up '
      '${passageHeader('lease.pdf', 9)}.',
    );
    // Only tags that were really given count; a invented page is ignored.
    expect([for (final t in found) t.page], [3, 1]);
  });
}
