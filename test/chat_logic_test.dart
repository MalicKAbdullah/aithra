import 'package:aithra/src/chat/chat_models.dart';
import 'package:aithra/src/chat/context_builder.dart';
import 'package:aithra/src/chat/markdown.dart';
import 'package:aithra/src/chat/prompts.dart';
import 'package:aithra/src/voice/sentence_splitter.dart';
import 'package:aithra/src/voice/speech_service.dart';
import 'package:flutter_test/flutter_test.dart';

PromptMessage msg(int seq, String text, {bool user = true, int tokens = 1}) =>
    PromptMessage(seq: seq, isUser: user, text: text, tokens: tokens);

void main() {
  group('prompt planning', () {
    test('keeps everything when it fits', () {
      final plan = planPrompt(
        system: 'sys',
        history: [
          msg(0, 'hi', tokens: 5),
          msg(1, 'hello', user: false, tokens: 6),
          msg(2, 'how?', tokens: 6),
        ],
        contextTokens: 4096,
        headroomTokens: 1024,
        systemTokens: 40,
        overheadTokens: 3,
      );
      expect(plan.messages.map((m) => m.seq), [0, 1, 2]);
      expect(plan.promptTokens, 40 + 3 + 5 + 6 + 6);
    });

    test('drops the oldest messages first, on exact counts', () {
      final plan = planPrompt(
        system: 'sys',
        history: [
          msg(0, 'a', tokens: 1000),
          msg(1, 'b', tokens: 1100),
          msg(2, 'c', tokens: 900),
          msg(3, 'newest', tokens: 10),
        ],
        contextTokens: 3000,
        headroomTokens: 1024,
        systemTokens: 60,
        overheadTokens: 4,
      );
      expect(plan.messages.map((m) => m.seq), [2, 3]);
      expect(plan.promptTokens, 60 + 4 + 900 + 10);
    });

    test('an exchange stays or goes as one', () {
      PromptMessage result(int seq, int tokens) => PromptMessage(
        seq: seq,
        isUser: true,
        text: '',
        tokens: tokens,
        ofReply: true,
      );
      PromptPlan plan(int context) => planPrompt(
        system: 'sys',
        history: [
          msg(0, 'first', tokens: 10),
          msg(1, '', user: false, tokens: 20),
          result(2, 30),
          msg(3, 'done', user: false, tokens: 10),
          msg(4, 'second', tokens: 10),
          msg(5, '', user: false, tokens: 20),
          result(6, 30),
        ],
        contextTokens: context,
        headroomTokens: 0,
        systemTokens: 100,
        overheadTokens: 0,
      );
      expect(plan(230).messages, hasLength(7));
      // Room for part of the first exchange is no room for it.
      expect(plan(229).messages.map((m) => m.seq), [4, 5, 6]);
      expect(plan(229).promptTokens, 160);
      // The request stays with its result when nothing fits.
      expect(plan(110).messages.map((m) => m.seq), [4, 5, 6]);
    });

    test('always keeps the newest message', () {
      final plan = planPrompt(
        system: 'sys',
        history: [msg(0, 'long', tokens: 9000)],
        contextTokens: 2048,
        headroomTokens: 1024,
        systemTokens: 10,
        overheadTokens: 2,
      );
      expect(plan.messages.single.seq, 0);
    });

    test('estimates scale with UTF-8 bytes', () {
      expect(estimateTokens('abcd', byteBoundTokensPerByte), 4);
      expect(estimateTokens('é', byteBoundTokensPerByte), 2);
      expect(estimateTokens('abcdefgh', 0.25), 2);
    });

    test('a message that fits is left as it is', () async {
      final m = msg(0, 'short', tokens: 5);
      expect(
        await fitMessage(m, room: 10, cost: (t) async => t.length),
        same(m),
      );
    });

    test('an over-long message is clipped in the middle to fit', () async {
      final text = 'START ${'x' * 20000} END';
      Future<int> cost(String t) async => estimateTokens(t, 0.3);
      final fitted = await fitMessage(
        msg(0, text, tokens: await cost(text)),
        room: 3000,
        cost: cost,
      );
      expect(fitted.tokens, lessThanOrEqualTo(3000));
      expect(fitted.tokens, await cost(fitted.text));
      expect(fitted.text, startsWith('START '));
      expect(fitted.text, endsWith(' END'));
      expect(fitted.text, contains('characters left out'));
    });

    test('continuing a reply that filled the context keeps the question and '
        'the end of the reply', () async {
      // Context 8192, a quarter kept free, system 900, question 60: the
      // reply that filled the rest is larger than what is left.
      const context = 8192;
      final room = context - replyHeadroom(context) - 900;
      final reply = List.generate(6000, (i) => 'w${i % 10}').join();
      Future<int> cost(String t) async => t.length ~/ 3;
      final messages = [
        msg(0, 'What is a ferry timetable?', tokens: 60, user: true),
        msg(1, reply, tokens: 6000, user: false),
        msg(2, continuePrompt, tokens: 50, user: true),
      ];
      final fitted = await fitContinuation(messages, room: room, cost: cost);
      expect(fitted.map((m) => m.seq), [0, 1, 2]);
      expect(fitted.first.text, 'What is a ferry timetable?');
      // It is the end of the reply that is kept, so the model carries on
      // from the real text.
      expect(fitted[1].text, endsWith(reply.substring(reply.length - 500)));
      expect(fitted[1].text, startsWith('[… the first'));
      expect(fitted.fold(0, (n, m) => n + m.tokens), lessThanOrEqualTo(room));
      // The old planner kept only the hidden turn here.
      final plan = planPrompt(
        system: 's',
        history: messages,
        contextTokens: context,
        headroomTokens: replyHeadroom(context),
        systemTokens: 900,
        overheadTokens: 0,
      );
      expect(plan.messages.length, 1);
    });

    test('a continuation always fits, however long the question was', () async {
      final messages = [
        msg(0, 'q' * 900, tokens: 900, user: true),
        msg(1, 'a' * 2000, tokens: 2000, user: false),
        msg(2, continuePrompt, tokens: 50, user: true),
      ];
      final fitted = await fitContinuation(
        messages,
        room: 1000,
        cost: (t) async => t.length,
      );
      expect(fitted.fold(0, (n, m) => n + m.tokens), lessThanOrEqualTo(1000));
      expect(fitted.first.text, startsWith('q'));
      expect(fitted[1].text, endsWith('a'));
    });

    test(
      'fitting the turn context measures a logarithmic number of times',
      () async {
        var calls = 0;
        Future<int> cost(String t) async {
          calls++;
          return t.length;
        }

        final recalled = [
          for (var i = 0; i < 512; i++)
            RecalledMessage(fromUser: true, text: 'message number $i'),
        ];
        final full = buildTurnContext(related: const [], recalled: recalled);
        final fit = await fitTurnContext(
          related: const [],
          recalled: recalled,
          room: full.length ~/ 3,
          cost: cost,
        );
        expect(fit.tokens, lessThanOrEqualTo(full.length ~/ 3));
        expect(fit.text, contains('message number 0'));
        expect(fit.text, isNot(contains('message number 511')));
        // 512 items: about ten halvings and a final measure, not 512 passes.
        expect(calls, lessThan(16));
      },
    );

    List<bool> turns(List<int> tokens) => [
      for (var i = 0; i < tokens.length; i++) i.isEven,
    ];

    test('the newest exchanges that fit stay, never a reply without its '
        'question', () {
      int past(List<int> tokens, int keep) =>
          messagesPast(tokens: tokens, fromUser: turns(tokens), keep: keep);
      expect(past([10, 200, 10, 200, 10, 200], 630), 0);
      expect(past([10, 200, 10, 200, 10, 200, 10, 201], 420), 6);
      // The last exchange stays, however long it is.
      expect(past([10, 200, 10, 5000], 500), 2);
      expect(past([10, 5000], 500), 0);
      expect(past([10, 200, 10, 200], -50), 2);
    });

    test('a stretch to note ends with an exchange', () {
      int? end(List<int> tokens, int from, int atLeast) => stretch(
        tokens: tokens,
        fromUser: turns(tokens),
        from: from,
        atLeast: atLeast,
      );
      expect(end([10, 200, 10, 200, 10, 200], 0, 205), 2);
      expect(end([10, 200, 10, 200, 10, 200], 2, 211), 6);
      expect(end([10, 200, 10, 200], 2, 500), isNull);
      expect(end([600, 10, 10, 10], 0, 500), 2);
    });

    test('the built-in instructions stay short', () {
      // Every first message is read in full before a word appears, and past
      // about 2,000 tokens a 16-bit GPU misreads. This is what they took
      // when only answering, 775 tokens in Gemma 4's tokenizer.
      final system = buildSystemPrompt(
        SystemContext(now: DateTime(2026, 12, 8)),
      );
      expect(system.length, lessThanOrEqualTo(3193));
    });

    test('system prompt includes instructions, memories, summary', () {
      final p = buildSystemPrompt(
        SystemContext(
          now: DateTime(2026, 3, 4),
          aboutUser: 'I teach physics.',
          replyStyle: 'Be brief.',
          memories: ["User's name is Sam"],
          summary: 'Sam is planning a trip.',
        ),
      );
      expect(p, contains('Today is Wednesday 2026-03-04.'));
      expect(p, contains('LaTeX'));
      expect(p, contains(customInstructionsIntro));
      expect(p, contains('know about them:\nI teach physics.'));
      expect(p, contains('respond:\nBe brief.'));
      expect(p, contains("- User's name is Sam"));
      expect(p, endsWith('Sam is planning a trip.'));
      final bare = buildSystemPrompt(SystemContext(now: DateTime(2026)));
      expect(bare, isNot(contains('What you know about the user')));
      expect(bare, isNot(contains(customInstructionsIntro)));
    });

    test('an over-budget system prompt sheds memories, then shortens '
        'instructions, and keeps the summary', () async {
      final full = SystemContext(
        now: DateTime(2026),
        tier: PromptTier.compact,
        aboutUser: 'a' * 1000,
        replyStyle: 'b' * 1000,
        memories: [for (var i = 0; i < 8; i++) 'Memory $i'],
        summary: 'The summary.',
      );
      Future<int> cost(String s) async => s.length;
      final first = buildSystemPrompt(full);

      final halved = await fitSystemPrompt(
        full,
        budget: first.length - 5,
        firstCost: first.length,
        cost: cost,
      );
      expect(halved, contains('Memory 3'));
      expect(halved, isNot(contains('Memory 4')));
      expect(halved, contains('a' * 1000));

      final tight = await fitSystemPrompt(
        full,
        budget: 1900,
        firstCost: first.length,
        cost: cost,
      );
      expect(tight, isNot(contains('Memory 0')));
      expect(tight.length, lessThanOrEqualTo(1900));
      expect(tight, endsWith('The summary.'));

      expect(
        await fitSystemPrompt(
          full,
          budget: 1 << 20,
          firstCost: first.length,
          cost: cost,
        ),
        first,
      );
    });

    test('every built-in variant tells the model to use memories quietly', () {
      final now = DateTime(2026);
      for (final tier in PromptTier.values) {
        for (final direct in [false, true]) {
          expect(
            buildSystemPrompt(
              SystemContext(now: now, tier: tier, direct: direct),
            ),
            contains(useQuietly),
          );
        }
      }
      expect(
        buildSystemPrompt(SystemContext(now: now, spoken: true)),
        contains(useQuietly),
      );
    });

    test('the built-in instruction tier follows the measured cost', () async {
      final ctx = SystemContext(now: DateTime(2026));
      Future<int> chars(String s) async => s.length;
      final full = buildSystemPrompt(ctx).length;
      expect(await chooseTier(ctx, budget: full, cost: chars), PromptTier.full);
      expect(
        await chooseTier(ctx, budget: full - 1, cost: chars),
        PromptTier.compact,
      );
      // Nothing smaller exists, so a tiny budget still gets the smallest.
      expect(await chooseTier(ctx, budget: 1, cost: chars), PromptTier.compact);
    });

    test('memories are shed from the end of the list, so the first one '
        'is kept longest', () {
      final c = SystemContext(
        now: DateTime(2026),
        memories: const ['first', 'second', 'third', 'fourth'],
      );
      expect(c.shed()!.memories, ['first', 'second']);
      expect(c.shed()!.shed()!.memories, ['first']);
      expect(c.shed()!.shed()!.shed()!.memories, isEmpty);
      expect(c.shed()!.shed()!.shed()!.shed(), isNull);
    });

    test('per-message context rides with the newest turn, recalled '
        'messages shed first when room is short', () async {
      expect(buildTurnContext(), isEmpty);
      const related = ['Bakes bread', 'Keeps bees'];
      const recalled = [
        RecalledMessage(fromUser: true, text: 'When is high tide?'),
        RecalledMessage(fromUser: false, text: 'High tide is at 14:05.'),
      ];
      final all = buildTurnContext(related: related, recalled: recalled);
      expect(all, contains('- Bakes bread\n- Keeps bees'));
      expect(all, contains('- The user wrote: When is high tide?'));
      expect(all, contains('- You replied: High tide is at 14:05.'));
      Future<int> cost(String s) async => s.length;
      final noRecall = buildTurnContext(related: related);
      expect(
        await fitTurnContext(
          related: related,
          recalled: recalled,
          room: noRecall.length,
          cost: cost,
        ),
        (text: noRecall, tokens: noRecall.length),
      );
      expect(
        await fitTurnContext(
          related: related,
          recalled: recalled,
          room: 3,
          cost: cost,
        ),
        (text: '', tokens: 0),
      );
    });

    test('summarize prompt labels speakers', () {
      final p = summarizePrompt([
        (isUser: true, text: 'Hi'),
        (isUser: false, text: 'Hello'),
      ]);
      expect(p, contains('User: Hi\nAssistant: Hello'));
    });
  });

  test('titles come from the first line, shortened', () {
    expect(titleFrom('  Plan my week\nwith details'), 'Plan my week');
    expect(titleFrom(''), 'Image');
    expect(titleFrom('a' * 60).length, 48);
  });

  group('markdown', () {
    test('blocks', () {
      final b = parseMarkdown(
        '# Title\n\nSome *text*.\n- one\n  - two\n3. three\n> quote\n---\n```dart\nvoid main() {}\n```',
      );
      expect(b[0], isA<MdHeading>());
      expect((b[1] as MdParagraph).text, 'Some *text*.');
      expect((b[2] as MdListItem).marker, '•');
      expect((b[3] as MdListItem).indent, 1);
      expect((b[4] as MdListItem).marker, '3.');
      expect(b[5], isA<MdQuote>());
      expect(b[6], isA<MdRule>());
      final code = b[7] as MdCode;
      expect(code.language, 'dart');
      expect(code.code, 'void main() {}');
      expect(code.closed, isTrue);
    });

    test('an unclosed fence while streaming is still code', () {
      final b = parseMarkdown('Here:\n```py\nprint(1)');
      final code = b.last as MdCode;
      expect(code.code, 'print(1)');
      expect(code.closed, isFalse);
    });

    test('inline styles', () {
      expect(parseInline('a **b** *c* `d` [e](http://x) ***f***'), const [
        MdSpan('a ', InlineStyle.plain),
        MdSpan('b', InlineStyle.bold),
        MdSpan(' ', InlineStyle.plain),
        MdSpan('c', InlineStyle.italic),
        MdSpan(' ', InlineStyle.plain),
        MdSpan('d', InlineStyle.code),
        MdSpan(' ', InlineStyle.plain),
        MdSpan('e', InlineStyle.link, url: 'http://x'),
        MdSpan(' ', InlineStyle.plain),
        MdSpan('f', InlineStyle.boldItalic),
      ]);
    });

    test('a lone asterisk stays plain', () {
      expect(parseInline('2 * 3 = 6'), const [
        MdSpan('2 * 3 = 6', InlineStyle.plain),
      ]);
    });
  });

  group('sentence splitter', () {
    test('emits sentences as soon as they complete', () {
      final s = SentenceSplitter();
      expect(s.add('Hello there'), isEmpty);
      expect(s.add('. How are'), ['Hello there.']);
      expect(s.add(' you? I am'), ['How are you?']);
      expect(s.flush(), ['I am']);
    });

    test('skips code blocks and strips markdown', () {
      final s = SentenceSplitter();
      final out = [
        ...s.add('Use **this**:\n\n```\nx = 1. y = 2.\n```\n\nDone. '),
        ...s.flush(),
      ];
      expect(out, ['Use this:', 'Done.']);
    });

    test('speakable removes links and list markers', () {
      expect(speakable('- see [docs](http://x) `now`'), 'see docs now');
    });
  });

  test('speech latencies come from recognizer event times', () {
    final clock = SpeechClock()
      ..on('ready', 0)
      ..on('begin', 100)
      ..on('partial', 380)
      ..on('partial', 600)
      ..on('end', 1500)
      ..on('final', 1720);
    final m = clock.metrics;
    expect(m.firstPartialMs, 280);
    expect(m.finalMs, 220);
    clock.reset();
    expect(clock.metrics.firstPartialMs, isNull);
  });

  test('missing language pack errors are recognised', () {
    expect(languageMissingErrors.contains(13), isTrue);
    expect(speechErrorMessage(9), 'Microphone permission is needed');
  });

  group('chat list', () {
    test('preview drops Markdown and collapses whitespace', () {
      expect(
        plainPreview('## Steps\n- Run `pip install x`\n\n```sh\nls -la\n```'),
        'Steps Run pip install x ls -la',
      );
    });

    test('dates read as time, Yesterday, weekday, day month, then year', () {
      final now = DateTime(2026, 11, 13, 16); // a Friday
      expect(friendlyDate(DateTime(2026, 11, 13, 9, 5), now), '09:05');
      expect(friendlyDate(DateTime(2026, 11, 12, 23), now), 'Yesterday');
      expect(friendlyDate(DateTime(2026, 11, 9, 8), now), 'Mon');
      expect(friendlyDate(DateTime(2026, 11, 4), now), '4 Nov');
      expect(friendlyDate(DateTime(2025, 12, 30), now), '30 Dec 2025');
    });
  });
}
