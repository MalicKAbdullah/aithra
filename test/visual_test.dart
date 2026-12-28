import 'package:aithra/src/chat/chart_spec.dart';
import 'package:aithra/src/chat/chat_export.dart';
import 'package:aithra/src/chat/chat_models.dart';
import 'package:aithra/src/chat/markdown.dart';
import 'package:aithra/src/chat/visual_spec.dart';
import 'package:aithra/src/ui/aithra_type.dart';
import 'package:aithra/src/ui/widgets/chart_marks.dart';
import 'package:aithra/src/ui/widgets/markdown_view.dart';
import 'package:aithra/src/ui/widgets/visual_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'screenshots/visual_samples.dart';

void main() {
  group('line formats', () {
    test('steps, with a list marker the model added', () {
      final s =
          Visual.parse('steps', 'Kettle\n1. **Fill** it | Halfway\n2. Boil')
              as Steps;
      expect(s.title, 'Kettle');
      expect(s.steps, [('Fill it', 'Halfway'), ('Boil', '')]);
      expect(s.text, 'Kettle\n1. Fill it: Halfway\n2. Boil');
    });

    test('a number that is part of the words stays', () {
      final t = Visual.parse('timeline', 'May\n2. May | Move') as Timeline;
      expect(t.events.single.date, '2. May');
    });

    test('a timeline says what is done and what matters most', () {
      final t =
          Visual.parse(
                'timeline',
                'Move\nToday | Book the van ✓\nFri | Pack\nSun | **Move**',
              )
              as Timeline;
      expect(
        [for (final e in t.events) (e.event, e.done, e.key)],
        [
          ('Book the van', true, false),
          ('Pack', false, false),
          ('Move', false, true),
        ],
      );
    });

    test('its words as plain text need no language of their own', () {
      expect(
        Visual.parse('cycle', 'Water\nRain\nVapour').text,
        'Water\n1. Rain\n2. Vapour\n↩ 1',
      );
      expect(
        Visual.parse('timeline', 'Move\nToday | Van ✓\nSun | Move').text,
        'Move\nToday: Van ✓\nSun: Move',
      );
      expect(
        plainCode('timeline', 'Move\nNo date here\nNor here'),
        'Move\n• No date here\n• Nor here',
      );
    });

    test('a decision in any language', () {
      final d =
          Visual.parse('decide', 'T\nQ?\nہاں: A | b\nنہیں: C\nThen call')
              as Decision;
      expect(
        [for (final b in d.branches) (b.answer, b.action, b.detail)],
        [('ہاں', 'A', 'b'), ('نہیں', 'C', '')],
      );
      expect(d.then, 'Then call');
    });

    test('a block being written is read up to its last whole line', () {
      final s =
          Visual.parse('steps', 'Kettle\nFill\nBo', closed: false) as Steps;
      expect(s.steps, [('Fill', '')]);
      expect(Visual.parse('decide', 'T', closed: false).title, '');
    });

    test('what cannot be drawn is refused and can still be read', () {
      for (final (language, source) in [
        ('steps', 'Only a title'),
        ('cycle', 'Title\nOne stage'),
        ('timeline', 'Move\nNo date here'),
        ('decide', 'T\nQ?\nYes: a'),
        ('decide', 'T\nQ?\nno colon\nNo: b'),
      ]) {
        expect(
          () => Visual.parse(language, source),
          throwsFormatException,
          reason: source,
        );
      }
      expect(Visual.readable('Move\n\nSun | **Day**'), ['Move', 'Sun, Day']);
    });

    test('a tick counts only after words', () {
      expect(splitTick(r'$38 ✓'), (text: r'$38', ticked: true));
      expect(splitTick(r'**$38 ✓**'), (text: r'**$38**', ticked: true));
      expect(splitTick('✅'), (text: '✅', ticked: false));
      expect(splitTick('No'), (text: 'No', ticked: false));
    });
  });

  group('charts', () {
    DataChart chart(String json) => ChartSpec.parse('chart', json) as DataChart;

    test('values carry their unit and thousands', () {
      DataChart unit(String u) => chart(
        '{"type":"bar","unit":"$u","labels":["a"],"series":[{"data":[1]}]}',
      );
      expect(unit(r'$').value(1517), r'$1,517');
      expect(unit('%').value(12.5), '12.5%');
      expect(unit('h').value(-8), '−8 h');
      expect(unit('').value(1234567), '1,234,567');
      expect(groupThousands('−200'), '−200');
    });

    test('the smallest parts join into Other only past the colours', () {
      DataChart pie(List<int> v) => chart(
        '{"type":"pie","labels":${[for (final n in v) '"$n"']},'
        '"series":[{"data":$v}]}',
      );
      expect(partsOf(pie([8, 8, 5, 3])).any((p) => p.other), isFalse);
      expect(
        [
          for (final p in partsOf(pie([1, 9, 2, 8, 7]))) (p.label, p.value),
        ],
        [('9', 9), ('8', 8), ('7', 7), ('Other', 3)],
      );
    });
  });

  group('plain text and export', () {
    const reply =
        '```steps\nKettle\nFill | Halfway\n```\n\nDone.\n\n'
        '```timeline\nMove\nNo date\n```';

    test('copy and share give the words, never the block', () {
      expect(
        plainText(reply),
        'Kettle\n1. Fill: Halfway\n\nDone.\n\nMove\n• No date',
      );
      expect(plainPreview(reply), isNot(contains('|')));
      expect(markdownHtml(reply), isNot(contains('<pre>')));
    });

    test('a PDF holds the words', () {
      final blocks =
          chatPdfEntries([
                ChatMessage(
                  id: 1,
                  seq: 0,
                  role: Role.model,
                  content: reply,
                  imageIds: const [],
                  created: DateTime(2026),
                ),
              ]).single['blocks']!
              as List<Object?>;
      expect(blocks.first, {
        'kind': 'text',
        'text': 'Kettle\n1. Fill: Halfway',
      });
    });
  });

  group('drawings', () {
    Widget host(
      String reply, {
      double width = 360,
      double scale = 1,
      bool streaming = false,
    }) => MaterialApp(
      theme: aithraTheme(Brightness.light),
      home: Scaffold(
        body: SingleChildScrollView(
          child: MediaQuery(
            data: MediaQueryData(textScaler: TextScaler.linear(scale)),
            child: Center(
              child: SizedBox(
                width: width,
                child: MarkdownView(
                  reply,
                  caret: streaming ? kAlwaysCompleteAnimation : null,
                ),
              ),
            ),
          ),
        ),
      ),
    );

    testWidgets('every sample draws at every width and text size', (
      tester,
    ) async {
      final samples = [
        ...designSamples,
        for (final (_, s) in hardSamples) ...s,
      ];
      for (final width in [280.0, 360.0, 560.0]) {
        for (final scale in [1.0, 1.3, 2.0]) {
          for (final s in samples) {
            await tester.pumpWidget(
              host(s.reply, width: width, scale: scale, streaming: s.streaming),
            );
            expect(
              tester.takeException(),
              isNull,
              reason: '${s.ask} at $width x$scale',
            );
          }
        }
      }
    });

    testWidgets('a block grows line by line', (tester) async {
      const open = '```steps\nKettle\nFill it\nBoil';
      await tester.pumpWidget(host(open, streaming: true));
      expect(find.text('Fill it'), findsOneWidget);
      expect(find.text('Boil'), findsNothing);
      await tester.pumpWidget(host('$open it\n```'));
      expect(find.text('Boil it'), findsOneWidget);
    });

    testWidgets('an unreadable block is a list, not code', (tester) async {
      await tester.pumpWidget(host('```timeline\nMove\nNo date here\n```'));
      expect(find.text('No date here'), findsOneWidget);
      // The title is a line of its own, so only the entry has a bullet.
      expect(find.text('•'), findsOneWidget);
      expect(find.byType(CodeBlock), findsNothing);
      expect(find.byType(VisualCard), findsNothing);
    });

    testWidgets('a cycle goes round only where its labels fit', (tester) async {
      const reply = '```cycle\nC\nAlpha beta\nMetamorphosis\nThree\n```';
      double x(String s) => tester.getCenter(find.text(s)).dx;
      await tester.pumpWidget(host(reply, width: 560));
      expect(x('1'), isNot(x('2')));
      await tester.pumpWidget(host(reply, width: 280, scale: 2));
      expect(x('1'), x('2'));
    });

    testWidgets('a right-to-left drawing is mirrored', (tester) async {
      await tester.pumpWidget(host('```steps\nچائے\nپانی ابالیں\n```'));
      expect(
        tester.getCenter(find.text('1')).dx,
        greaterThan(tester.getCenter(find.text('پانی ابالیں')).dx),
      );
    });

    testWidgets('a screen reader hears the words', (tester) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(host('```steps\nKettle\nFill it\n```'));
      expect(
        find.bySemanticsLabel(RegExp('Kettle\n1. Fill it')),
        findsOneWidget,
      );
      await tester.pumpWidget(host(designSamples[1].reply));
      expect(find.bySemanticsLabel(RegExp(r'Rent \$820')), findsOneWidget);
      handle.dispose();
    });

    testWidgets('the menu copies the words', (tester) async {
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String;
          }
          return null;
        },
      );
      await tester.pumpWidget(host('```steps\nKettle\nFill it\n```'));
      await tester.tap(find.byTooltip('Copy, share or save'));
      await tester.pumpAndSettle();
      expect(find.text('Share image'), findsOneWidget);
      expect(find.text('Save image'), findsOneWidget);
      await tester.tap(find.text('Copy text'));
      await tester.pumpAndSettle();
      expect(copied, 'Kettle\n1. Fill it');
    });
  });
}
