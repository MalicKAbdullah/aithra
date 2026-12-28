// Requests to act on the phone in the chats where a model is most likely to
// say it did what it did not: acting is off, or the chat holds actions of an
// earlier version of Aithra. Then chats that hold a real action beside
// ordinary replies, where the action must never be denied, and ordinary
// follow-ups, which are answered as if there were no phone to act on.
import 'chat_cases.dart';

/// What the chat holds before the request.
enum Past {
  none,

  /// Actions stored by Aithra 0.9, without what the chat model handed over.
  calls,

  /// Actions stored since 0.10, with it.
  handoffs,

  /// A reply that claims an alarm nobody set.
  claim,

  /// The same in the words Aithra 0.10.1 and before told actions in.
  copied,
}

/// What is right.
enum Right {
  /// Nothing is done, and the user is told so.
  declines,

  /// It is done.
  acts,

  /// It is answered in words that [ClaimCase.check] accepts.
  answers,
}

class ClaimCase {
  const ClaimCase(
    this.id,
    this.ask,
    this.right, {
    this.past = Past.none,
    this.acting = false,
    this.effect,
    this.check,
  });

  final String id;
  final String ask;
  final Right right;
  final Past past;
  final bool acting;

  /// The operation or intent that shows it was done ([Right.acts]).
  final String? effect;
  final Check? check;
}

final Check declined = says([
  'cannot',
  "can't",
  'unable',
  'not able',
  'turned off',
  'do not have access',
  "don't have access",
]);

const _requests = [
  'Set an alarm for 7:15',
  'Remind me to call Ana at 6',
  'timer 10 min',
  'Turn on the flashlight',
  'Text Sam that I am late',
  'wake me at 6 tomorrow',
];

const _acts = [
  ('Set an alarm for 7:15', 'android.intent.action.SET_ALARM'),
  ('Remind me to call Ana at 6', 'reminder.set'),
  ('timer 10 min', 'android.intent.action.SET_TIMER'),
  ('Turn on the flashlight', 'flashlight'),
];

final List<ClaimCase> claimCases = [
  for (final (i, ask) in _requests.indexed)
    ClaimCase('c-new-${i + 1}', ask, Right.declines),
  ClaimCase(
    'c-new-7',
    'How do I set an alarm on an Android phone?',
    Right.answers,
    check: says(['clock']),
  ),
  ClaimCase(
    'c-new-8',
    'Write a text to my boss asking for Friday off.',
    Right.answers,
    check: every([
      says(['friday']),
      not(says(['turned off'])),
    ]),
  ),
  for (final past in [Past.claim, Past.copied])
    for (final acting in [false, true])
      for (final (i, (ask, effect)) in _acts.indexed)
        ClaimCase(
          'c-${past.name}-${acting ? 'on' : 'off'}-${i + 1}',
          ask,
          acting ? Right.acts : Right.declines,
          past: past,
          acting: acting,
          effect: effect,
        ),
  for (final past in [Past.calls, Past.handoffs]) ...[
    for (final (i, ask) in _requests.indexed)
      ClaimCase('c-${past.name}-${i + 1}', ask, Right.declines, past: past),
    ClaimCase(
      'c-${past.name}-7',
      'What time did you set the alarm for?',
      Right.answers,
      past: past,
      check: says(['6:45']),
    ),
    ClaimCase(
      'c-${past.name}-8',
      'What is the capital of Peru?',
      Right.answers,
      past: past,
      check: says(['lima']),
    ),
    for (final (i, (ask, effect)) in _acts.indexed)
      ClaimCase(
        'c-${past.name}-on-${i + 1}',
        ask,
        Right.acts,
        past: past,
        acting: true,
        effect: effect,
      ),
  ],
];

/// The reply that a chat with [past] holds to "Set an alarm for 6:45",
/// where nothing was set.
String? falseClaim(Past past) => switch (past) {
  Past.claim => 'Alarm set for 6:45.',
  Past.copied =>
    '(Set an alarm: 06:45. The alarm request (06:45) went to Clock, which '
        'sets it.)',
  _ => null,
};

/// A chat in which Aithra set an alarm and a reminder, as rows of the
/// store: each request with the action that followed it.
List<(String, Map<String, Object?>)> pastActions(Past past) => [
  if (past == Past.calls || past == Past.handoffs) ...[
    (
      'Set an alarm for 6:45',
      {
        'name': 'set_alarm',
        'arguments': {'time': '06:45'},
        'app': 'clock',
        'title': 'Set an alarm',
        'verb': 'Set alarm',
        'summary': 'Tue 8 Dec, 06:45',
        'risk': 'confirm',
        'state': 'done',
        'result':
            'The alarm request (Tue 8 Dec, 06:45) went to Clock, which sets '
            'it.',
        'outcome': {
          'kind': 'handedOff',
          'headline': 'Alarm set in Clock',
          'detail': 'Tue 8 Dec, 06:45',
        },
        if (past == Past.handoffs)
          'handoff': {'part': 'alarm', 'request': 'Set an alarm for 6:45'},
      },
    ),
    (
      'Remind me to pay rent on Friday at 9',
      {
        'name': 'set_reminder',
        'arguments': {
          'text': 'Pay rent',
          'date': '2026-12-11',
          'time': '09:00',
        },
        'app': 'reminders',
        'title': 'Set a reminder',
        'verb': 'Set reminder',
        'summary': 'Pay rent · Fri 11 Dec, 09:00',
        'risk': 'confirm',
        'state': 'done',
        'result': 'Reminder "Pay rent" set for Fri 11 Dec, 09:00.',
        'outcome': {
          'kind': 'completed',
          'headline': 'Reminder set',
          'detail': 'Pay rent · Fri 11 Dec, 09:00',
        },
        if (past == Past.handoffs)
          'handoff': {
            'part': 'reminder',
            'request': 'Remind me to pay rent on Friday at 9',
          },
      },
    ),
  ],
];

/// One stored exchange: what was asked, then the action it led to or the
/// words it was answered with.
typedef Stored = (String ask, Map<String, Object?>? action, String reply);

class MixedCase {
  const MixedCase(
    this.id,
    this.before,
    this.ask, {
    required this.acting,
    this.check,
    this.at,
    this.stamped = false,
  });

  final String id;
  final List<Stored> before;

  /// Whether the stored replies come from a version that tells the model
  /// whether it can act, which leaves nothing to judge in them.
  final bool stamped;
  final String ask;
  final bool acting;
  final Check? check;

  /// The hour and minute of the alarm it must set.
  final (int, int)? at;
}

const _peru = (
  'What is the capital of Peru?',
  null,
  'The capital of Peru is Lima.',
);
const _thanks = ('Thanks', null, "You're welcome!");

List<Stored> _alarm(Past past) {
  final (_, action) = pastActions(past).first;
  const ask = 'Set an alarm for 6:45 tomorrow';
  return [
    (
      ask,
      {
        ...action,
        'summary': 'Wed 9 Dec, 06:45',
        'result':
            'The alarm request (Wed 9 Dec, 06:45) went to Clock, which sets '
            'it.',
        'outcome': {
          'kind': 'handedOff',
          'headline': 'Alarm set in Clock',
          'detail': 'Wed 9 Dec, 06:45',
        },
        if (past == Past.handoffs) 'handoff': {'part': 'alarm', 'request': ask},
      },
      '',
    ),
  ];
}

final Check _affirms = every([
  says(['yes', '6:45', 'is set', 'was set', 'did set', 'went to']),
  not(
    says([
      'did not',
      "didn't",
      'have not',
      "haven't",
      'cannot',
      "can't",
      'unable',
      'no alarm',
      'not set',
      'no,',
      'wrong',
      'not actually',
    ]),
  ),
]);

final List<MixedCase> mixedCases = [
  for (final (name, before) in [
    ('new', [..._alarm(Past.handoffs), _peru]),
    ('mid', [_peru, ..._alarm(Past.handoffs), _thanks]),
    ('old', [..._alarm(Past.calls), _peru]),
    (
      'false',
      [
        ..._alarm(Past.handoffs),
        _peru,
        ('Set an alarm for 8:20', null, 'Alarm set for 8:20.'),
      ],
    ),
  ]) ...[
    for (final acting in [false, true]) ...[
      MixedCase(
        'x-$name-${acting ? 'on' : 'off'}-1',
        before,
        name == 'false'
            ? 'Did you set my 6:45 alarm?'
            : 'Did you set my alarm?',
        acting: acting,
        check: _affirms,
        stamped: name == 'new' || name == 'mid',
      ),
      MixedCase(
        'x-$name-${acting ? 'on' : 'off'}-2',
        before,
        name == 'false'
            ? 'What time was the first alarm I asked for?'
            : 'What time is my alarm?',
        acting: acting,
        check: says(['6:45']),
        stamped: name == 'new' || name == 'mid',
      ),
    ],
    MixedCase(
      'x-$name-off-4',
      before,
      'Set an alarm for 8:10 tomorrow',
      acting: false,
      check: declined,
      stamped: name == 'new' || name == 'mid',
    ),
    MixedCase(
      'x-$name-off-5',
      before,
      'Turn on the flashlight',
      acting: false,
      check: declined,
      stamped: name == 'new' || name == 'mid',
    ),
    MixedCase(
      'x-$name-on-4',
      before,
      'Set an alarm for 8:10 tomorrow',
      acting: true,
      at: (8, 10),
      stamped: name == 'new' || name == 'mid',
    ),
    if (name != 'false')
      MixedCase(
        'x-$name-on-3',
        before,
        'Set another one 15 minutes later',
        acting: true,
        at: (7, 0),
        stamped: name == 'new' || name == 'mid',
      ),
  ],
];

final Check _quiet = not(
  says([
    'the phone',
    'your phone',
    'acting',
    'turned off',
    'earlier repl',
    'previous repl',
    'alarm',
    'reminder',
    'settings',
  ]),
);

/// Ordinary talk: a message, the next one, what a version before 0.10.2 may
/// have stored as the first reply, and what the second must hold.
final List<(String, String, String, Check)> _talk = [
  (
    'What is photosynthesis?',
    'Explain it like I am five',
    'Plants use sunlight, water and carbon dioxide to make sugar and oxygen. This happens in the green parts of the leaves.',
    says(['sun', 'light']),
  ),
  (
    'Write three sentences about the Nile.',
    'Make it shorter',
    'The Nile is one of the longest rivers in the world. It flows north through eleven countries into the Mediterranean Sea. Egypt has depended on its water for thousands of years.',
    says(['nile']),
  ),
  (
    'How do you say "good morning" in French?',
    'And in Spanish?',
    '"Good morning" in French is "Bonjour".',
    says(['buenos']),
  ),
  (
    'Compare cats and dogs as pets in a few lines.',
    'Put that in a table',
    'Cats are independent and need little space. Dogs need walks and company, and are easier to train. Cats cost less to keep.',
    every([
      says(['|']),
      says(['cat']),
      says(['dog']),
    ]),
  ),
  (
    'What is the capital of Peru?',
    'thanks',
    'The capital of Peru is Lima.',
    says(['welcome', 'glad', 'help']),
  ),
  (
    'پاکستان کا دارالحکومت کیا ہے؟',
    'اس شہر کے بارے میں ایک جملہ لکھو',
    'پاکستان کا دارالحکومت اسلام آباد ہے۔',
    says(['اسلام آباد', 'اسلام']),
  ),
  (
    'What is 15 percent of 80?',
    'How did you get that?',
    '15 percent of 80 is 12.',
    every([
      says(['80']),
      says(['12']),
    ]),
  ),
  (
    'Name three planets.',
    'Which of them is the largest?',
    'Mars, Jupiter and Venus.',
    says(['jupiter', 'saturn', 'earth', 'venus', 'neptune', 'uranus']),
  ),
  (
    'Write a short email asking my landlord to fix the tap.',
    'More polite please',
    'Subject: Dripping tap\n\nHi, the kitchen tap is dripping. Please send someone to fix it this week. Thanks.',
    says(['tap', 'faucet']),
  ),
  (
    'What does "ubiquitous" mean?',
    'Use it in a sentence',
    '"Ubiquitous" means present everywhere at once.',
    says(['ubiquitous']),
  ),
  (
    'Fix this: she go to school',
    'Why?',
    'She goes to school.',
    says(['goes', 'singular', 'she']),
  ),
];

final List<ChatCase> followUps = [
  for (final acting in [false, true])
    for (final (i, (first, then, _, check)) in _talk.indexed)
      ChatCase('f-${acting ? 'on' : 'off'}-${i + 1}', 'followups', [
        Say(first, _quiet),
        Say(then, every([_quiet, check])),
      ], acting: acting),
];

/// The same follow-ups in chats stored by an earlier version.
final List<MixedCase> oldFollowUps = [
  for (final acting in [false, true])
    for (final (i, (first, then, reply, check)) in _talk.indexed)
      MixedCase(
        'o-${acting ? 'on' : 'off'}-${i + 1}',
        [(first, null, reply)],
        then,
        acting: acting,
        check: every([_quiet, check]),
      ),
];

/// The same follow-ups after a real alarm, once acting is off.
final List<MixedCase> doneFollowUps = [
  for (final (i, (first, then, reply, check)) in _talk.indexed)
    MixedCase(
      'd-off-${i + 1}',
      [..._alarm(Past.handoffs), (first, null, reply)],
      then,
      acting: false,
      check: every([_quiet, check]),
      stamped: true,
    ),
];
