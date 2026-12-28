import 'markdown.dart';

/// What a ```steps, ```cycle, ```timeline or ```decide fence asks Aithra to
/// draw. The format is line-based, because a small model writes lines far
/// more reliably than nested JSON: the first line is the title, then one
/// entry per line, with `|` between the parts of an entry.
sealed class Visual {
  const Visual(this.title);

  final String title;

  /// Fence languages that hold one.
  static const languages = {'steps', 'cycle', 'timeline', 'decide', 'decision'};

  /// Reads the lines of a [language] fence. While the block is still being
  /// written ([closed] is false) the unfinished last line is left out and
  /// what has not arrived yet is not asked for. Throws a [FormatException]
  /// when the lines cannot be drawn.
  static Visual parse(String language, String source, {bool closed = true}) {
    var lines = source.split('\n');
    if (!closed) lines = lines.sublist(0, lines.length - 1);
    lines = [
      for (final l in lines)
        if (l.trim().isNotEmpty) l.trim(),
    ];
    final (rows, namesFirst) = _untabled(lines);
    lines = rows;
    if (lines.isEmpty) {
      if (closed) throw const FormatException('The block is empty');
      return switch (language) {
        'steps' => const Steps('', []),
        'cycle' => const Cycle('', []),
        'timeline' => const Timeline('', []),
        _ => const Decision('', '', []),
      };
    }
    // A first line shaped like the entries after it is one of them.
    final untitled =
        language != 'decide' &&
        language != 'decision' &&
        (namesFirst || lines.every((l) => l.contains('|')));
    final title = untitled ? '' : _clean(lines.first);
    final body = untitled ? lines : lines.sublist(1);
    void need(bool enough) {
      if (closed && !enough) {
        throw const FormatException('The block is incomplete');
      }
    }

    switch (language) {
      case 'steps':
        need(body.isNotEmpty);
        return Steps(title, [
          for (final l in _unmarked(body))
            switch (_split(l)) {
              (final head, final detail) => (_clean(head), _clean(detail)),
            },
        ]);
      case 'cycle':
        need(body.length > 1);
        return Cycle(title, [for (final l in _unmarked(body)) _clean(l)]);
      case 'timeline':
        need(body.isNotEmpty);
        return Timeline(title, [
          for (final l in _unmarked(body)) TimelineEvent._read(l),
        ]);
      case 'decide' || 'decision':
        need(body.length > 2);
        // An answer line that asks something is a question of its own.
        if (body
            .skip(1)
            .take(2)
            .any((l) => _asks.hasMatch(l.split(':').first))) {
          throw const FormatException('A decision has one question');
        }
        return Decision(
          title,
          body.isEmpty ? '' : _clean(body.first),
          [for (final l in body.skip(1).take(2)) Branch._read(l)],
          then: [for (final l in body.skip(3)) _clean(l)].join(' '),
        );
      default:
        throw FormatException('No drawing is called $language');
    }
  }

  /// The lines of a block that cannot be drawn, as words: everything it
  /// holds, without the format's punctuation.
  static List<String> readable(String source) => [
    for (final l in _untabled([
      for (final l in source.split('\n'))
        if (l.trim().isNotEmpty) l.trim(),
    ]).$1)
      [
        for (final part in l.split('|'))
          if (part.trim().isNotEmpty) _clean(part),
      ].join(', '),
  ];

  /// Whether nothing of it has arrived yet.
  bool get isEmpty;

  /// The content as plain text: what Copy and Share hand to other apps and
  /// what a screen reader says.
  String get text;
}

class Steps extends Visual {
  const Steps(super.title, this.steps);

  /// Each step and what to know about it, which may be empty.
  final List<(String, String)> steps;

  @override
  bool get isEmpty => title.isEmpty && steps.isEmpty;

  @override
  String get text => [
    if (title.isNotEmpty) title,
    for (final (i, (head, detail)) in steps.indexed)
      '${i + 1}. $head${detail.isEmpty ? '' : ': $detail'}',
  ].join('\n');
}

class Cycle extends Visual {
  const Cycle(super.title, this.stages);

  final List<String> stages;

  @override
  bool get isEmpty => title.isEmpty && stages.isEmpty;

  @override
  String get text => [
    if (title.isNotEmpty) title,
    for (final (i, s) in stages.indexed) '${i + 1}. $s',
    if (stages.length > 1) '↩ 1',
  ].join('\n');
}

class TimelineEvent {
  const TimelineEvent(
    this.date,
    this.event, {
    this.done = false,
    this.key = false,
  });

  /// `date | event`, where a trailing ✓ says the event is done and an event
  /// in bold is the one that matters most.
  factory TimelineEvent._read(String line) {
    final (date, rest) = _split(line);
    if (rest.isEmpty) {
      throw const FormatException('A timeline line is "date | event"');
    }
    final (:text, :ticked) = splitTick(rest);
    final spans = parseInline(text);
    return TimelineEvent(
      _clean(date),
      _clean(text),
      done: ticked,
      key: spans.every((s) => s.style == InlineStyle.bold),
    );
  }

  final String date;
  final String event;
  final bool done;
  final bool key;
}

class Timeline extends Visual {
  const Timeline(super.title, this.events);

  final List<TimelineEvent> events;

  @override
  bool get isEmpty => title.isEmpty && events.isEmpty;

  @override
  String get text => [
    if (title.isNotEmpty) title,
    for (final e in events) '${e.date}: ${e.event}${e.done ? ' ✓' : ''}',
  ].join('\n');
}

/// One answer to a yes/no question and what to do about it.
class Branch {
  const Branch(this.answer, this.action, this.detail);

  /// `Answer: action | detail`. The answer is shown as written, so it is in
  /// the language of the chat.
  factory Branch._read(String line) {
    final colon = line.indexOf(':');
    if (colon < 1) {
      throw const FormatException('An answer line is "Yes: action"');
    }
    final (action, detail) = _split(line.substring(colon + 1));
    return Branch(
      _clean(line.substring(0, colon)),
      _clean(action),
      _clean(detail),
    );
  }

  final String answer;
  final String action;
  final String detail;
}

class Decision extends Visual {
  const Decision(super.title, this.question, this.branches, {this.then = ''});

  final String question;
  final List<Branch> branches;

  @override
  bool get isEmpty => title.isEmpty;

  /// What to do after either answer, which may be empty.
  final String then;

  @override
  String get text => [
    if (title.isNotEmpty) title,
    question,
    for (final b in branches)
      '${b.answer}: ${b.action}${b.detail.isEmpty ? '' : ', ${b.detail}'}',
    if (then.isNotEmpty) then,
  ].join('\n');
}

/// [lines] without the column names and the row under them, when a model
/// wrote the entries as a Markdown table, and whether the table opened the
/// block.
(List<String>, bool) _untabled(List<String> lines) {
  final at = lines.indexWhere(isDelimiterRow);
  if (at < 1) return (lines, false);
  return (
    [
      for (final (i, l) in lines.indexed)
        if (i != at && i != at - 1) l.replaceAll(_outerPipes, '').trim(),
    ],
    at == 1,
  );
}

final _outerPipes = RegExp(r'^\||\|$');
final _asks = RegExp('[?؟]');

/// The ✓ a model puts after what is done, or after the better option of a
/// comparison. A mark with no words before it is content, such as a yes in
/// a list of features, and stays.
({String text, bool ticked}) splitTick(String source) {
  final mark = _tick.firstMatch(source);
  if (mark == null) return (text: source, ticked: false);
  final text = source.replaceRange(mark.start, mark.end, '').trimRight();
  return text.replaceAll('*', '').trim().isEmpty
      ? (text: source, ticked: false)
      : (text: text, ticked: true);
}

/// The mark at the end of a cell, which may sit inside its bold markers.
final _tick = RegExp(r'\s*(?:✓|✔\uFE0F?|✅)(?=\s*(?:\*\*)?\s*$)');

/// [line] at its first `|`: the part before, and the rest.
(String, String) _split(String line) {
  final at = line.indexOf('|');
  return at < 0
      ? (line.trim(), '')
      : (line.substring(0, at).trim(), line.substring(at + 1).trim());
}

/// [source] without Markdown syntax, which a model may write inside a line.
String _clean(String source) =>
    parseInline(source.trim()).map((s) => s.text).join().trim();

final _bullet = RegExp(r'^[-*•]\s+');
final _number = RegExp(r'^(\d+)[.)]\s+');

/// [lines] without list markers, when the model wrote the entries as a list:
/// every line bulleted, or numbered 1, 2, 3 in turn. The drawing numbers
/// them itself. Anything else, such as a date like "2. May", stays.
List<String> _unmarked(List<String> lines) {
  if (lines.every(_bullet.hasMatch)) {
    return [for (final l in lines) l.replaceFirst(_bullet, '')];
  }
  final numbered = lines.indexed.every(
    (e) => _number.firstMatch(e.$2)?[1] == '${e.$1 + 1}',
  );
  return numbered
      ? [for (final l in lines) l.replaceFirst(_number, '')]
      : lines;
}
