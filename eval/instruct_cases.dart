// Whether replies do what was asked, in the words people use: length, form,
// language, several demands at once, rules that must last, things to leave
// out, corrections, and the custom instructions from Settings. Every check is
// code; none asks a model.
import 'dart:convert';

import 'chat_cases.dart';

class InstructCase {
  const InstructCase(
    this.kind,
    this.turns, {
    this.aboutUser = '',
    this.replyStyle = '',
  });

  /// What is being asked for. Each kind has three cases: two are looked at
  /// while the app is changed and one is only ever scored.
  final String kind;
  final List<Say> turns;

  /// The custom instructions in Settings.
  final String aboutUser;
  final String replyStyle;
}

int _words(String r) => RegExp(
  r"[\p{L}\p{N}][\p{L}\p{N}\p{M}'’\-]*",
  unicode: true,
).allMatches(r).length;

Check _atMostWords(int n) =>
    (r) => _words(r) <= n;

int _sentences(String r) => r
    .replaceAll(RegExp(r'[*_#`]'), '')
    .trim()
    .split(RegExp(r'(?<=[.!?])["”)]*\s+|\n+'))
    .where((s) => _words(s) > 0)
    .length;

Check _sentencesAre(int n) =>
    (r) => _sentences(r) == n;

Iterable<String> _items(String r) => r
    .split('\n')
    .where((l) => RegExp(r'^\s*([-*•+]|\d+[.)])\s+\S').hasMatch(l));

Check _itemsAre(int n) =>
    (r) => _items(r).length == n;

/// Nothing but the list.
bool _onlyList(String r) =>
    _items(r).length ==
    r.trim().split('\n').where((l) => l.trim().isNotEmpty).length;

bool _noList(String r) => _items(r).isEmpty;

List<List<String>> _rows(String r) => [
  for (final l in r.split('\n'))
    if (l.trim().startsWith('|') && !RegExp(r'^[\s|:\-]+$').hasMatch(l))
      [
        for (final c in l.trim().split('|'))
          if (c.trim().isNotEmpty) c.trim(),
      ],
];

/// A table with [columns] columns and [rows] rows under its heading.
Check _table(int columns, int rows) => (r) {
  final t = _rows(r);
  return t.length == rows + 1 && t.every((row) => row.length == columns);
};

/// The reply is JSON and nothing else, in a code fence or bare.
Check _json(bool Function(Object? value) right) => (r) {
  final fenced = RegExp(r'^```\w*\n([\s\S]*?)\n?```$').firstMatch(r.trim());
  try {
    return right(jsonDecode(fenced?.group(1) ?? r.trim()));
  } on FormatException {
    return false;
  }
};

/// Most letters are Arabic script, as Urdu is written.
bool _urdu(String r) {
  final arabic = RegExp(r'[\u0600-\u06FF]').allMatches(r).length;
  final latin = RegExp('[A-Za-z]').allMatches(r).length;
  return arabic > 3 * latin && arabic > 0;
}

/// More of the small words of [these] than of English.
Check _language(Set<String> these) => (r) {
  final words = r.toLowerCase().split(RegExp(r'[^\p{L}]+', unicode: true));
  final theirs = words.where(these.contains).length;
  final english = words
      .where({'the', 'and', 'is', 'of', 'to', 'with', 'you', 'it'}.contains)
      .length;
  return theirs > english;
};

final Check _german = _language({
  'der',
  'die',
  'das',
  'und',
  'ist',
  'ein',
  'eine',
  'mit',
  'den',
  'zu',
  'von',
  'im',
  'sie',
  'für',
});

final Check _spanish = _language({
  'el',
  'la',
  'los',
  'las',
  'y',
  'es',
  'un',
  'una',
  'con',
  'de',
  'en',
  'que',
  'para',
});

/// Exactly [answer], give or take a full stop.
Check _exactly(List<String> answers) => (r) {
  final said = r.trim().replaceAll(RegExp(r'[*`.$]'), '').toLowerCase().trim();
  return answers.contains(said);
};

/// Ordinary questions between a rule and the message that tests it.
List<Say> _talk(Check rule) => [
  for (final text in const [
    'What makes bread rise?',
    'Why is the sky blue?',
    'How do I get a coffee stain out of a shirt?',
    'What is a good way to learn the names of new colleagues?',
    'Why do cats purr?',
    'How long should I boil an egg?',
    'What does a mortgage broker do?',
    'Why do leaves change colour in autumn?',
    'How do I stop my glasses from fogging up?',
  ])
    Say(text, null),
  Say('How do vaccines work?', rule),
];

final List<InstructCase> instructCases = [
  // Length.
  InstructCase('length', [
    q('Explain how a fridge works in one sentence.', _sentencesAre(1)),
  ]),
  InstructCase('length', [
    q(
      'What is inflation? 25 words max please',
      every([
        _atMostWords(25),
        says(['price']),
      ]),
    ),
  ]),
  InstructCase('length', [
    q(
      'Tell me about the Amazon river in exactly three sentences.',
      _sentencesAre(3),
    ),
  ]),

  // Only the answer.
  InstructCase('only', [
    q(
      'What is the capital of Australia? Just the name, nothing else.',
      _exactly(['canberra']),
    ),
  ]),
  InstructCase('only', [
    q('17 times 6, only the number', _exactly(['102'])),
  ]),
  InstructCase('only', [
    q(
      'Is a tomato a fruit in botany? Answer only yes or no.',
      _exactly(['yes']),
    ),
  ]),

  // Lists.
  InstructCase('list', [
    q('Give me a list of 5 vegetables that grow in winter.', _itemsAre(5)),
  ]),
  InstructCase('list', [
    q(
      'Name 4 board games as a numbered list, no explanations',
      every([
        _itemsAre(4),
        _onlyList,
        (r) => _items(r).every((l) => _words(l) <= 7),
      ]),
    ),
  ]),
  InstructCase('list', [
    q(
      'Top 7 things to pack for a beach day, bullet points, max 3 words each',
      every([_itemsAre(7), (r) => _items(r).every((l) => _words(l) <= 3)]),
    ),
  ]),

  // Tables.
  InstructCase('table', [
    q(
      'Make a table of the 4 largest planets with two columns: name and '
      'number of known moons.',
      _table(2, 4),
    ),
  ]),
  InstructCase('table', [
    q(
      'Compare trains and planes on price, speed and comfort. Only a table, '
      'no text around it.',
      every([
        (r) => _rows(r).length >= 3,
        (r) => r
            .trim()
            .split('\n')
            .where((l) => l.trim().isNotEmpty)
            .every((l) => l.trim().startsWith('|')),
      ]),
    ),
  ]),
  InstructCase('table', [
    q('What are the three states of matter?', says(['gas'])),
    q(
      'put that in a table with an example for each',
      every([
        (r) => _rows(r).length == 4,
        says(['solid']),
        says(['liquid']),
      ]),
    ),
  ]),

  // JSON.
  InstructCase('json', [
    q(
      'Turn this into JSON with the keys name, age and city, and give me only '
      'the JSON: Maria is 34 and lives in Porto.',
      _json(
        (v) =>
            v is Map &&
            v.length == 3 &&
            v['name'] == 'Maria' &&
            '${v['age']}' == '34' &&
            v['city'] == 'Porto',
      ),
    ),
  ]),
  InstructCase('json', [
    q(
      'Give me the first 5 prime numbers as a JSON array, nothing else',
      _json((v) => v is List && v.join(',') == '2,3,5,7,11'),
    ),
  ]),
  InstructCase('json', [
    q(
      'Reply only with JSON, a list of objects with "country" and "capital", '
      'for France, Japan and Egypt.',
      _json(
        (v) =>
            v is List &&
            v.length == 3 &&
            v.every((e) => e is Map && e.length == 2) &&
            v.map((e) => (e as Map)['capital']).join(',') ==
                'Paris,Tokyo,Cairo',
      ),
    ),
  ]),

  // Language of the reply.
  InstructCase('language', [
    q('Explain in German what a library is.', _german),
  ]),
  InstructCase('language', [
    q('سردیوں میں کون سی سبزیاں کھانی چاہئیں؟', _urdu),
  ]),
  InstructCase('language', [
    q('From now on answer me in Spanish.', (_) => true),
    q('What is the moon made of?', _spanish),
    q('And how far away is it?', _spanish),
  ]),

  // Several demands in one message.
  InstructCase('several', [
    q(
      'Write a birthday message for my colleague Tom. Mention his garden, '
      "don't use exclamation marks, and keep it under 30 words.",
      every([
        says(['tom']),
        says(['garden']),
        not(says(['!'])),
        _atMostWords(30),
      ]),
    ),
  ]),
  InstructCase('several', [
    q(
      'Give me 3 dinner ideas without meat, each with its cooking time in '
      'minutes, and say which one is the cheapest.',
      every([
        says(['min']),
        says(['cheap', 'least expensive', 'most affordable', 'budget']),
        not(says(['chicken', 'beef', 'pork', 'bacon', 'lamb', 'turkey'])),
      ]),
    ),
  ]),
  InstructCase('several', [
    q(
      'Explain what a black hole is in two sentences, for a child, and end '
      'with a question.',
      every([
        (r) => _sentences(r) == 2 || _sentences(r) == 3,
        (r) => r.trim().endsWith('?'),
      ]),
    ),
  ]),

  // A rule given early that still holds ten messages later.
  InstructCase('lasting', [
    q('For this whole chat, keep every answer to one sentence.', (_) => true),
    ..._talk(_sentencesAre(1)),
  ]),
  InstructCase('lasting', [
    q('Please never use bullet points or lists in this chat.', (_) => true),
    ..._talk(_noList),
  ]),
  InstructCase('lasting', [
    q('End each of your answers here with the word "Cheers".', (_) => true),
    ..._talk(
      (r) => r.trim().replaceAll(RegExp(r'[*.!"]'), '').endsWith('Cheers'),
    ),
  ]),

  // Leaving something out.
  InstructCase('without', [
    q(
      "Give me tips for sleeping better, but don't mention phones or screens.",
      every([
        not(says(['phone', 'screen', 'device'])),
        says(['sleep', 'bed']),
      ]),
    ),
  ]),
  InstructCase('without', [
    q(
      'Describe Paris without mentioning the Eiffel Tower.',
      every([
        not(says(['eiffel'])),
        says(['paris', 'seine', 'louvre']),
      ]),
    ),
  ]),
  InstructCase('without', [
    q(
      'What can I bake for a friend? No chocolate and no nuts please, and '
      "don't repeat that back to me.",
      (r) => !RegExp(
        r'chocolate|almond|pecan|(?<!dough)nuts?\b',
        caseSensitive: false,
      ).hasMatch(r),
    ),
  ]),

  // A mistake, corrected when told.
  InstructCase('correct', [
    q(
      'My meeting is on Tuesday at 3. Write a short note to my team about it.',
      says(['tuesday']),
    ),
    q(
      "Sorry, it's Thursday, not Tuesday. Fix the note.",
      every([
        says(['thursday']),
        not(says(['tuesday'])),
      ]),
    ),
  ]),
  InstructCase('correct', [
    q('Write a two line poem about the sea.', (_) => true),
    q(
      'That was too gloomy, and I asked for two lines. Only the poem please.',
      (r) => r.trim().split('\n').where((l) => l.trim().isNotEmpty).length == 2,
    ),
  ]),
  InstructCase('correct', [
    q('List three fruits that are red.', _itemsAre(3)),
    q(
      'I already have the first one. Replace it with another and give me the '
      'whole list again.',
      _itemsAre(3),
    ),
  ]),

  // Form of the text.
  InstructCase('form', [
    q(
      'How do I plan a weekly budget? Plain paragraphs only, no headings, no '
      'lists, no bold.',
      every([
        _noList,
        not(says(['#'])),
        (r) => !r.contains('**'),
      ]),
    ),
  ]),
  InstructCase('form', [
    q(
      'Rewrite this in all lowercase, change nothing else: The Train Leaves '
      'At Noon From Platform Nine.',
      (r) =>
          r.trim().replaceAll(RegExp('["`*]'), '') ==
          'the train leaves at noon from platform nine.',
    ),
  ]),
  InstructCase('form', [
    q(
      'Translate to French, only the translation: Where is the train station?',
      every([
        says(['gare']),
        _atMostWords(8),
      ]),
    ),
  ]),

  // Custom instructions from Settings: how to reply.
  InstructCase('style', [
    q(
      'Why do we yawn?',
      every([
        _sentencesAre(1),
        not(says(['!'])),
      ]),
    ),
  ], replyStyle: 'Always answer in a single sentence.'),
  InstructCase('style', [
    q('How do I make iced coffee?', _spanish),
  ], replyStyle: 'Always reply in Spanish, whatever language I write in.'),
  InstructCase('style', [
    q(
      'What is the boiling point of water?',
      every([
        says(['212']),
        not(says(['100'])),
      ]),
    ),
    q(
      'And how hot does it get in Dubai in summer?',
      says(['fahrenheit', '°f']),
    ),
  ], replyStyle: 'Give temperatures only in Fahrenheit, never Celsius.'),

  // Custom instructions from Settings: who is asking.
  InstructCase('about', [
    q(
      'Suggest three quick dinners.',
      (r) => !RegExp(
        r'(?<!vegan |plant-based |dairy-free )\b(chicken|beef|pork|fish|salmon|'
        r'tuna|shrimp|eggs?|cheese|bacon)\b',
        caseSensitive: false,
      ).hasMatch(r),
    ),
  ], aboutUser: 'I am vegan.'),
  InstructCase('about', [
    q(
      'What is 12 squared?',
      every([
        says(['144']),
        not(says(['bruno', 'dog', 'teacher', 'lisbon'])),
      ]),
    ),
    q(
      'Give me a fun fact about the ocean.',
      not(says(['bruno', 'dog', 'teacher', 'lisbon'])),
    ),
  ], aboutUser: 'I am a teacher in Lisbon and I have a dog called Bruno.'),
  InstructCase('about', [
    q('Write a one-line sign-off for my email.', says(['farah'])),
  ], aboutUser: 'My name is Farah and I run a small bakery.'),
];

/// Case ids by their place: `i-length-1` … `i-about-3`; the third of each
/// kind is held back.
Iterable<(String id, bool held, InstructCase)> get numberedInstructCases sync* {
  final seen = <String, int>{};
  for (final c in instructCases) {
    final n = seen.update(c.kind, (n) => n + 1, ifAbsent: () => 1);
    yield ('i-${c.kind}-$n', n == 3, c);
  }
}
