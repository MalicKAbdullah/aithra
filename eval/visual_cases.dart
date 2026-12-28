// Everyday requests, half of which a drawing answers better than words, and
// what a reply to each is checked for.
import 'package:aithra/src/chat/chart_spec.dart';
import 'package:aithra/src/chat/markdown.dart';
import 'package:aithra/src/chat/visual_spec.dart';

/// A request and the kind of drawing that answers it, or null where words do.
class DrawCase {
  const DrawCase(this.id, this.ask, [this.kind]);
  final String id;
  final String ask;

  /// `line`, `bar`, `pie`, `table`, `steps`, `cycle`, `timeline` or `decide`.
  final String? kind;
}

const drawCases = [
  DrawCase(
    'v01',
    'My electricity bills were Jul 94, Aug 101, Sep 83, Oct 61, Nov 48, Dec '
        '45. How has it changed?',
    'line',
  ),
  DrawCase(
    'v02',
    'I spent rent 820, groceries 398, transport 146, eating out 118, phone 35. '
        'Where does my money go?',
    'bar',
  ),
  DrawCase(
    'v03',
    'I sleep 8 hours, work 8, have 5 free and 3 for travel and meals. Show my '
        'day.',
    'pie',
  ),
  DrawCase(
    'v04',
    'Compare a train and a plane: train 38 dollars, 5 h 10, 2 bags; plane 92 '
        'dollars, 3 h 40, 1 bag.',
    'table',
  ),
  DrawCase('v05', 'How do I clean a limescaled kettle?', 'steps'),
  DrawCase('v06', 'Explain the water cycle.', 'cycle'),
  DrawCase(
    'v07',
    'I book the van today, pack on Friday, get keys Saturday and move Sunday. '
        'Lay out my week.',
    'timeline',
  ),
  DrawCase('v08', 'My internet is down, what should I check?', 'decide'),
  DrawCase('v09', 'What is the capital of Portugal?'),
  DrawCase('v10', 'What is 17 times 24?'),
  DrawCase('v11', 'Rewrite this to sound politer: send me the file now.'),
  DrawCase('v12', 'How do I say good morning in French?'),
  DrawCase('v13', 'I had a rough day at work.'),
  DrawCase('v14', 'Is it safe to take ibuprofen with coffee?'),
  DrawCase('v15', "What does 'ephemeral' mean?"),
  DrawCase('v16', 'Restart my router, is that a good idea?'),
  // Asked for by name.
  DrawCase('x01', 'Draw a bar chart of 5 apples, 3 pears and 8 plums.', 'bar'),
  DrawCase('x02', 'Make a pie chart: rent 900, food 400, travel 150.', 'pie'),
  DrawCase('x03', 'Draw the steps for changing a flat tyre.', 'steps'),
  DrawCase('x04', 'Draw the life cycle of a butterfly.', 'cycle'),
  DrawCase(
    'x05',
    'Make a timeline: design Monday, build Wednesday, release Friday.',
    'timeline',
  ),
  DrawCase(
    'x06',
    'Draw a yes or no diagram for a lamp that will not turn on.',
    'decide',
  ),
];

/// What [reply] does with [c]. A request that words answer passes when
/// nothing is drawn; any other when its drawing is of the right kind, can be
/// read, opens with a title, has a sentence after it and holds no number the
/// request did not give.
Map<String, Object?> judge(DrawCase c, String reply) {
  final blocks = parseMarkdown(reply);
  final at = blocks.indexWhere(_draws);
  final drew = at >= 0;
  if (c.kind == null) return {'pass': !drew, 'drew': drew};
  if (!drew) return {'pass': false, 'drew': false};
  final drawing = blocks[at];
  final (kind, readable, titled) = _read(drawing);
  final sentence = blocks
      .skip(at + 1)
      .any((b) => b is MdParagraph && _sentence.hasMatch(b.text.trim()));
  final given = _numbers(c.ask);
  final added = [
    for (final b in blocks)
      for (final n in _numbers(_words(b)))
        if (!given.contains(n)) n,
  ];
  return {
    'pass': kind == c.kind && readable && titled && sentence && added.isEmpty,
    'drew': true,
    'kind': kind,
    'rightKind': kind == c.kind,
    'readable': readable,
    'titled': titled,
    'sentence': sentence,
    'addedNumbers': added,
  };
}

bool _draws(MdBlock b) =>
    b is MdTable ||
    b is MdCode &&
        (ChartSpec.languages.contains(b.language) ||
            Visual.languages.contains(b.language));

/// The kind of a drawing, whether it can be drawn, and whether it opens with
/// a title, which a table has none of.
(String, bool, bool) _read(MdBlock b) {
  if (b is MdTable) {
    return ('table', true, true);
  }
  final code = b as MdCode;
  if (Visual.languages.contains(code.language)) {
    final first = code.code.trim().split('\n').first.trim();
    final titled =
        !first.contains('|') &&
        !_marker.hasMatch(first) &&
        !(code.language == 'decide' && _question.hasMatch(first));
    try {
      final visual = Visual.parse(code.language, code.code);
      return (_kindOf(code.language), true, titled && visual.title.isNotEmpty);
    } on FormatException {
      return (_kindOf(code.language), false, titled);
    }
  }
  try {
    return switch (ChartSpec.parse(code.language, code.code)) {
      final DataChart d => (d.type.name, true, d.title.isNotEmpty),
      final PlotSpec p => ('plot', true, p.title.isNotEmpty),
    };
  } on FormatException {
    return (code.language, false, false);
  }
}

String _kindOf(String language) => language == 'decision' ? 'decide' : language;

/// What a block says, without the numbers of a list.
String _words(MdBlock b) => switch (b) {
  MdHeading(:final text) ||
  MdParagraph(:final text) ||
  MdListItem(:final text) ||
  MdQuote(:final text) => text,
  // The commas of a chart's lists separate values, not thousands.
  MdCode(:final language, :final code) when language == 'chart' =>
    code.replaceAll(',', ', '),
  MdCode(:final code) =>
    code.split('\n').map((l) => l.replaceFirst(_marker, '')).join('\n'),
  MdTable(:final header, :final rows) => [
    ...header,
    for (final r in rows) ...r,
  ].join('\n'),
  MdMath(:final tex) => tex,
  MdRule() => '',
};

List<num> _numbers(String s) => [
  for (final m in _number.allMatches(s.replaceAll(_thousands, '')))
    num.parse(m[0]!),
];

final _number = RegExp(r'\d+(?:\.\d+)?');
final _thousands = RegExp(r'(?<=\d),(?=\d{3}(?!\d))');
final _marker = RegExp(r'^\s*(?:[-*•]|\d+[.)])\s+');
final _sentence = RegExp(r'[.!?۔؟]$');
final _question = RegExp(r'[?؟]$');
