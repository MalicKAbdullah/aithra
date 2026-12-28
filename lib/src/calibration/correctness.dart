import 'dart:convert';

/// A question with one known answer, used to catch backends that run fast
/// but produce wrong output (seen with some GPU drivers).
class Probe {
  const Probe(this.prompt, this.expected, this.pattern);

  final String prompt;

  /// Shown in reports.
  final String expected;
  final RegExp pattern;

  bool passes(String answer) => pattern.hasMatch(cleanAnswer(answer));
}

final List<Probe> probes = [
  Probe(
    'What is 17 + 25? Reply with only the number.',
    '42',
    RegExp(r'(^|[^0-9])42([^0-9]|$)'),
  ),
  Probe(
    'What is the capital of France? Reply with only the city name.',
    'Paris',
    RegExp(r'\bparis\b', caseSensitive: false),
  ),
  Probe(
    'What is 9 multiplied by 8? Reply with only the number.',
    '72',
    RegExp(r'(^|[^0-9])72([^0-9]|$)'),
  ),
];

/// A question asked at the end of a prompt as long as the chats a model
/// will answer: some backends answer short probes correctly but corrupt
/// their output once a prompt is long (a GPU path whose reduced precision
/// overflows), which only a prompt of real length shows.
final lengthProbe = Probe(
  'In what year was the lighthouse in the passage above built? Reply with '
      'only the year.',
  '1874',
  RegExp(r'(^|[^0-9])1874([^0-9]|$)'),
);

/// [lengthProbe]'s question after [speedPassage] repeated to about
/// [tokens] tokens at [tokensPerByte].
String lengthProbePrompt({
  required int tokens,
  required double tokensPerByte,
}) =>
    '${probePrompt(speedPassage, tokens: tokens, tokensPerByte: tokensPerByte)}'
    '\n${lengthProbe.prompt}';

/// The codes [copyPrompt] spreads through a long prompt. Each stands there
/// once, so only a backend that read every part of the prompt exactly can
/// copy them all; the answer to [lengthProbe] stands there many times, and a
/// backend that corrupts digits still finds it.
const List<String> copyCodes = [
  '28034063',
  '86397250',
  '18470054',
  '44234785',
  '25826780',
];

/// Room to write [copyCodes] in the form asked for, and a few words more.
const int copyMaxTokens = 80;

/// [speedPassage] repeated to about [tokens] tokens at [tokensPerByte], with
/// [copyCodes] evenly spread from its start to its end, and the request to
/// copy them.
String copyPrompt({required int tokens, required double tokensPerByte}) {
  final passages = probePassages(
    speedPassage,
    tokens: tokens,
    tokensPerByte: tokensPerByte,
  );
  final gaps = copyCodes.length - 1;
  final b = StringBuffer();
  for (var i = 0; i < passages; i++) {
    b.writeln(speedPassage);
    for (final (n, code) in copyCodes.indexed) {
      if (i == (passages - 1) * n ~/ gaps) {
        b.writeln('The code of locker ${n + 1} is $code.');
      }
    }
  }
  b.write(
    '\nCopy the codes of lockers 1 to ${copyCodes.length} from the text '
    'above, one per line. Reply with only the codes.',
  );
  return b.toString();
}

/// Asked about `assets/locker_codes.jpg`, which shows [copyCodes].
const String copyPicturePrompt =
    'Copy the locker codes in this picture, one per line. Reply with only the '
    'codes.';

/// Whether [answer] holds every one of [copyCodes], digit for digit.
bool copiedExactly(String answer) {
  final numbers = {
    for (final m in RegExp(r'\d+').allMatches(cleanAnswer(answer))) m[0],
  };
  return numbers.containsAll(copyCodes);
}

/// Drops reasoning blocks some models emit before the answer.
String cleanAnswer(String raw) =>
    raw.replaceAll(RegExp(r'<think>[\s\S]*?(</think>|$)'), '').trim();

/// A fixed ~500-token English passage. Speed runs ask the model to repeat it,
/// which keeps decoding going for the whole token budget.
const String speedPassage =
    'The lighthouse at the end of the harbour was built in 1874 by a crew of '
    'twelve stonemasons who sailed in from the northern islands every spring. '
    'They cut granite from a quarry two miles inland, hauled each block to the '
    'shore on wooden sledges, and floated it across the bay on flat barges '
    'when the tide was high and the wind was calm. The work took six summers. '
    'In the first year a storm destroyed the scaffolding and two of the '
    'barges, and the masons spent the autumn rebuilding what the sea had '
    'taken. In the second year the foundation was finished and sealed with '
    'lime mortar mixed with crushed shells, a recipe the foreman had learned '
    'from his grandfather. By the fourth year the tower rose higher than the '
    'church steeple in the village, and children climbed the hill each '
    'evening to watch the last stones being lifted into place by a wooden '
    'crane powered by four horses walking in a circle. The lantern room was '
    'shipped from a foundry in the south: a cage of iron and brass holding a '
    'great lens made of hundreds of polished glass prisms. When the lamp was '
    'lit for the first time, on a cold night in late October, its beam could '
    'be seen from the fishing grounds twenty miles offshore. The first keeper '
    'was a former sailor named Elias Hart, who lived in the cottage at the '
    'base of the tower with his wife and three daughters. Every evening at '
    'dusk he climbed the one hundred and fourteen steps, trimmed the wick, '
    'polished the lens, and wound the clockwork that turned the light. Every '
    'morning at dawn he climbed them again to put the flame out and draw the '
    'curtains so that the sun would not crack the glass. He kept a logbook in '
    'which he recorded the weather, the ships that passed, and the birds that '
    'struck the windows during the autumn migration. The logbook still '
    'exists. It records forty years of storms, three shipwrecks, one royal '
    'visit, and the night in 1899 when the keeper rowed out alone through '
    'heavy surf to rescue the crew of a coal schooner that had run aground on '
    'the reef. Today the light is automatic and the cottage is a small '
    'museum, but the townspeople still say that on clear winter nights you '
    'can hear footsteps on the stairs.';

const String speedPrompt =
    '$speedPassage\n\nRepeat the passage above word for word, then continue '
    'the story in the same style.';

/// A prompt of about [tokens] tokens at [tokensPerByte] (the highest ratio
/// measured, so it is not longer): [passage] repeated.
String probePrompt(
  String passage, {
  required int tokens,
  required double tokensPerByte,
}) =>
    '$passage\n' *
    probePassages(passage, tokens: tokens, tokensPerByte: tokensPerByte);

/// How many lines of [passage] make about [tokens] tokens.
int probePassages(
  String passage, {
  required int tokens,
  required double tokensPerByte,
}) => (tokens / tokensPerByte) ~/ utf8.encode('$passage\n').length;
