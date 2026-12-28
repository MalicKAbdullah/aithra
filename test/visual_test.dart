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
          Visual.parse(
                'steps',
                '1. **Fill** it | Halfway\n2. Boil',
                title: 'Kettle',
              )
              as Steps;
      expect(s.title, 'Kettle');
      expect(s.steps, [('Fill it', 'Halfway'), ('Boil', '')]);
      expect(s.text, 'Kettle\n1. Fill it: Halfway\n2. Boil');
    });

    test('every line is an entry', () {
      final s = Visual.parse('steps', 'Loosen the nuts\nLift') as Steps;
      expect(s.title, '');
      expect(s.steps, [('Loosen the nuts', ''), ('Lift', '')]);
      expect(s.text, '1. Loosen the nuts\n2. Lift');
    });

    test('the words on the fence line are the title', () {
      final b = parseMarkdown('```steps Clean a kettle\nFill\n```').single;
      expect((b as MdCode).title, 'Clean a kettle');
      expect(plainCode(b), 'Clean a kettle\n1. Fill');
    });

    test('a number that is part of the words stays', () {
      final t = Visual.parse('timeline', '2. May | Move') as Timeline;
      expect(t.events.single.date, '2. May');
    });

    test('a timeline says what is done and what matters most', () {
      final t =
          Visual.parse(
                'timeline',
                'Today | Book the van ✓\nFri | Pack\nSun | **Move**',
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
        Visual.parse('cycle', 'Rain\nVapour').text,
        '1. Rain\n2. Vapour\n↩ 1',
      );
      expect(
        Visual.parse('timeline', 'Today | Van ✓\nSun | Move').text,
        'Today: Van ✓\nSun: Move',
      );
      expect(
        plainCode(
          const MdCode(
            'timeline',
            'No date here\nNor here',
            closed: true,
            title: 'Move',
          ),
        ),
        'Move\n• No date here\n• Nor here',
      );
    });

    test('a decision in any language', () {
      final d =
          Visual.parse('decide', 'Q?\nہاں: A | b\nنہیں: C\nThen call')
              as Decision;
      expect(d.question, 'Q?');
      expect(
        [for (final b in d.branches) (b.answer, b.action, b.detail)],
        [('ہاں', 'A', 'b'), ('نہیں', 'C', '')],
      );
      expect(d.then, 'Then call');
    });

    test('a block being written is read up to its last whole line', () {
      final s = Visual.parse('steps', 'Fill\nBo', closed: false) as Steps;
      expect(s.steps, [('Fill', '')]);
      expect(Visual.parse('decide', 'Q', closed: false).isEmpty, isTrue);
    });

    test('what cannot be drawn is refused and can still be read', () {
      for (final (language, source) in [
        ('steps', ''),
        ('cycle', 'One stage'),
        ('timeline', 'No date here'),
        ('decide', 'Q?\nYes: a'),
        ('decide', 'Q?\nno colon\nNo: b'),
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
        '```steps Kettle\nFill | Halfway\n```\n\nDone.\n\n'
        '```timeline Move\nNo date\n```';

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
      const open = '```steps Kettle\nFill it\nBoil';
      await tester.pumpWidget(host(open, streaming: true));
      expect(find.text('Fill it'), findsOneWidget);
      expect(find.text('Boil'), findsNothing);
      await tester.pumpWidget(host('$open it\n```'));
      expect(find.text('Boil it'), findsOneWidget);
    });

    testWidgets('an unreadable block is a list, not code', (tester) async {
      await tester.pumpWidget(host('```timeline Move\nNo date here\n```'));
      expect(find.text('No date here'), findsOneWidget);
      // The title is a line of its own, so only the entry has a bullet.
      expect(find.text('•'), findsOneWidget);
      expect(find.byType(CodeBlock), findsNothing);
      expect(find.byType(VisualCard), findsNothing);
    });

    testWidgets('a cycle goes round only where its labels fit', (tester) async {
      const reply = '```cycle C\nAlpha beta\nMetamorphosis\nThree\n```';
      double x(String s) => tester.getCenter(find.text(s)).dx;
      await tester.pumpWidget(host(reply, width: 560));
      expect(x('1'), isNot(x('2')));
      await tester.pumpWidget(host(reply, width: 280, scale: 2));
      expect(x('1'), x('2'));
    });

    testWidgets('a right-to-left drawing is mirrored', (tester) async {
      await tester.pumpWidget(host('```steps چائے\nپانی ابالیں\n```'));
      expect(
        tester.getCenter(find.text('1')).dx,
        greaterThan(tester.getCenter(find.text('پانی ابالیں')).dx),
      );
    });

    testWidgets('a drawing without a title keeps clear of the menu', (
      tester,
    ) async {
      const long = 'Loosen every nut on the wheel before the car goes up';
      for (final reply in [
        '```steps\n$long\n```',
        '```timeline\nMonday | $long\n```',
      ]) {
        await tester.pumpWidget(host(reply, width: 280));
        expect(
          tester.getRect(find.text(long)).right,
          lessThanOrEqualTo(
            tester.getRect(find.byTooltip('Copy, share or save')).left,
          ),
          reason: reply,
        );
      }
    });

    testWidgets('a screen reader hears the words', (tester) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(host('```steps Kettle\nFill it\n```'));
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
      await tester.pumpWidget(host('```steps Kettle\nFill it\n```'));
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
