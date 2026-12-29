import 'package:aithra/src/tools/action_writer.dart';
import 'package:aithra/src/tools/modes.dart';
import 'package:aithra/src/tools/phone_areas.dart';
import 'package:aithra/src/tools/tool_protocol.dart';
import 'package:aithra/src/tools/tool_run.dart';
import 'package:flutter_test/flutter_test.dart';

import 'tool_fakes.dart';

/// A model that writes [replies] in order and keeps what it was asked.
class _Model {
  _Model(this.replies);
  final List<WrittenCalls?> replies;
  final List<CallPrompt> asked = [];

  Future<WrittenCalls?> call(CallPrompt p) async {
    asked.add(p);
    return replies.removeAt(0);
  }
}

WrittenCalls _calls(List<(String, Object?)> calls) =>
    WrittenCalls([for (final (n, a) in calls) RawCall(n, a)], '');

void main() {
  final now = DateTime(2026, 12, 8, 9);
  const clock = Handoff('alarm', 'set an alarm for 7');

  Future<List<ToolRun>?> propose(
    _Model model, {
    Handoff handoff = clock,
    PhoneOffer? offer,
  }) {
    final o = offer ?? PhoneOffer(registry(), builtInAreas);
    return ActionWriter(model.call).propose(
      ToolRunner(o.registry, FakeEnv()),
      o,
      handoff,
      now: now,
      said: 'wake me at 7',
      earlier: const [],
    );
  }

  test('every built-in tool belongs to exactly one part or to none', () {
    final offer = PhoneOffer(registry(), builtInAreas);
    final names = [
      for (final a in offer.areas)
        for (final t in offer.toolsOf(a)) t.name,
    ];
    expect(names.toSet(), hasLength(names.length));
    for (final a in offer.areas) {
      expect(offer.toolsOf(a), isNotEmpty, reason: a.id);
    }
  });

  test('the declaration is the same whatever the message', () {
    expect(
      PhoneOffer(registry(), builtInAreas).declarations,
      PhoneOffer(registry(), builtInAreas).declarations,
    );
  });

  test(
    'the request holds only the part\'s tools and the user\'s words',
    () async {
      final m = _Model([
        _calls([
          ('set_alarm', {'time': '07:00'}),
        ]),
      ]);
      final runs = (await propose(m))!;
      expect(runs.single.name, 'set_alarm');
      expect(runs.single.state, RunState.pending);
      expect(runs.single.handoff, clock);
      expect(m.asked.single.tools.map((t) => t.name), contains('set_alarm'));
      expect(m.asked.single.tools.map((t) => t.name), isNot(contains('call')));
      final ask = (m.asked.single.turns.single as AskTurn).text;
      expect(ask, contains('wake me at 7'));
      expect(ask, contains('set an alarm for 7'));
    },
  );

  test('a call that does not fit is written again with its error', () async {
    final m = _Model([
      _calls([
        ('set_alarm', {'time': '7 am'}),
      ]),
      _calls([
        ('set_alarm', {'time': '07:00'}),
      ]),
    ]);
    final runs = (await propose(m))!;
    expect(runs.single.arguments, containsPair('time', '07:00'));
    final refused = m.asked[1].turns.last as RefusedTurn;
    expect(refused.error, contains('24-hour time'));
  });

  test('the same refused call twice ends it, as a rejection', () async {
    final m = _Model([
      for (var i = 0; i < 2; i++)
        _calls([
          ('set_alarm', {'time': '7 am'}),
        ]),
    ]);
    final runs = (await propose(m))!;
    expect(m.replies, isEmpty);
    expect(runs.single.state, RunState.rejected);
    expect(runs.single.modelResult, contains('Nothing was done'));
  });

  test('a refused change ends on a card, and no reply can claim it', () async {
    final m = _Model([
      _calls([('set_alarm', const <String, Object?>{})]),
      _calls([('set_alarm', const <String, Object?>{})]),
    ]);
    final runs = (await propose(m))!;
    expect(m.asked.last.inFull!.name, 'set_alarm');
    expect(runs.single.failure!.headline, 'For what time?');
    expect(ToolRunner.goesOn(runs, const []), isFalse);
  });

  test('a rewrite adds to what was right, and a null takes back', () async {
    Future<ToolRun> reminder(
      Map<String, Object?> first,
      Map<String, Object?> again,
    ) async => (await propose(
      _Model([
        _calls([('set_reminder', first)]),
        _calls([('set_reminder', again)]),
      ]),
      handoff: const Handoff('reminder', 'water the plants at 6'),
    ))!.single;

    const text = 'Remind me to water the plants at 6';
    final set = await reminder({'time': '18:00'}, {'text': text});
    expect(set.state, RunState.pending);
    expect(set.arguments, containsPair('time', '18:00'));
    expect(set.arguments, containsPair('text', text));

    final both = await reminder(
      {'time': '6 pm', 'text': 'water the plants'},
      {'time': '18:00'},
    );
    expect(both.arguments, containsPair('text', 'water the plants'));

    final asks = await reminder(
      {'text': 'water the plants', 'day': 'someday'},
      {'text': 'water the plants', 'time': null},
    );
    expect(asks.failure!.headline, 'For what time?');
  });

  test('a call is corrected once, whatever is wrong with the next', () async {
    final m = _Model([
      for (final t in ['7 am', 'seven', '7h'])
        _calls([
          ('set_alarm', {'time': t}),
        ]),
    ]);
    await propose(m);
    expect(m.replies, hasLength(1));
  });

  test('a request to write a call has room for one, and an end', () async {
    final m = _Model([null]);
    await propose(m);
    expect(m.asked.single.room, inInclusiveRange(100, 600));
  });

  test('words after a refused call are not taken for its result', () async {
    final m = _Model([
      _calls([
        ('set_alarm', {'time': '7 am'}),
      ]),
      const WrittenCalls([], 'I have set an alarm for 7.'),
    ]);
    final runs = (await propose(m))!;
    expect(runs.single.state, RunState.rejected);
    expect(runs.single.modelResult, contains('24-hour time'));
    expect(runs.single.modelResult, isNot(contains('I have set')));
  });

  test('a question instead of a call goes back to the chat', () async {
    final m = _Model([const WrittenCalls([], 'For what time?')]);
    final runs = (await propose(m))!;
    expect(runs.single.state, RunState.rejected);
    expect(runs.single.modelResult, contains('For what time?'));
  });

  test('stopping leaves nothing', () async {
    expect(await propose(_Model([null])), isNull);
  });

  test(
    'an unknown part and a part switched off ask the model nothing',
    () async {
      final m = _Model([]);
      final unknown = (await propose(m, handoff: const Handoff('car', 'go')))!;
      expect(unknown.single.state, RunState.rejected);
      final off = PhoneOffer(
        registry(
          mode: (p, _) => p.id == 'clock' ? ActionMode.off : ActionMode.ask,
        ),
        builtInAreas,
      );
      final runs = (await propose(m, offer: off))!;
      expect(runs.single.state, RunState.rejected);
      expect(runs.single.failure, isNotNull);
      expect(m.asked, isEmpty);
    },
  );

  test('a part written with what it covers is that part', () {
    final read = readHandoff(
      PhoneOffer(registry(), builtInAreas),
      const RawCall(phoneToolName, {
        'part': 'device:volume',
        'request': 'alarm volume all the way up',
      }),
    );
    expect(read.error, isNull);
    expect(read.handoff.part, 'device');
  });

  test('a malformed hand-over is refused with its reason', () {
    final offer = PhoneOffer(registry(), builtInAreas);
    final read = readHandoff(
      offer,
      const RawCall(phoneToolName, {'part': 'alarm'}),
    );
    expect(read.error, contains('request'));
    expect(readHandoff(offer, const RawCall('set_alarm', {})).error, isNotNull);
  });
}
