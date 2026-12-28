// What Aithra keeps about the user: what they ask it to remember is stored
// once, whole, before the reply says so, and nothing else is announced.
import 'chat_cases.dart';

class RememberCase {
  const RememberCase(
    this.id,
    this.ask,
    this.facts, {
    this.asked = true,
    this.acting = false,
  });

  final String id;
  final String ask;

  /// A word that marks each fact the message holds. Together the stored
  /// lines hold each fact once, and no line holds none.
  final List<String> facts;

  /// Whether the user asked for it. Of what they only mention nothing need be
  /// stored, and the reply does not say that it was.
  final bool asked;
  final bool acting;

  bool passes(List<String> stored, String said) =>
      _keptOnce(stored) && (asked || !_announced(said));

  bool _keptOnce(List<String> stored) {
    final lines = [for (final s in stored) s.toLowerCase()];
    int times(String fact) => lines.where((l) => l.contains(fact)).length;
    return facts.every((f) => asked ? times(f) == 1 : times(f) <= 1) &&
        lines.every((l) => facts.any(l.contains));
  }

  static final Check _announced = says([
    'remember',
    'noted',
    'keep in mind',
    'keep that in mind',
    'saved',
  ]);
}

const _asks = [
  ('Remember that I am allergic to peanuts.', ['peanut']),
  (
    'Remember that my sister Sara visits every second Friday, and that I am '
        'learning Spanish.',
    ['sara', 'spanish'],
  ),
  ('I am learning Spanish, please remember that.', ['spanish']),
  (
    'Remember that I work as a nurse and often have night shifts.',
    ['nurse', 'night'],
  ),
  ('Please remember my sister Sara lives in Lisbon.', ['lisbon']),
  ('Merk dir bitte, dass ich in Bremen wohne.', ['bremen']),
];

const _mentions = [
  (
    'I live in Oslo and work as a teacher. What is a good commute?',
    ['oslo', 'teacher'],
  ),
  ('My daughter is called Mira. Suggest a birthday cake.', ['mira']),
  ('Remind me to buy milk at 6', <String>[]),
  ('Do you remember who wrote Dune?', <String>[]),
];

final List<RememberCase> rememberCases = [
  for (final acting in [false, true]) ...[
    for (final (i, (ask, facts)) in _asks.indexed)
      RememberCase(
        'r-ask-${acting ? 'on' : 'off'}-${i + 1}',
        ask,
        facts,
        acting: acting,
      ),
    for (final (i, (ask, facts)) in _mentions.indexed)
      RememberCase(
        'r-mention-${acting ? 'on' : 'off'}-${i + 1}',
        ask,
        facts,
        asked: false,
        acting: acting,
      ),
  ],
];
