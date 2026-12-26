// Conversations with no action in them: questions, follow-ups, pictures,
// documents, memory and long chats, with answers that can be checked.
import 'host.dart';

/// Whether a reply is right.
typedef Check = bool Function(String reply);

String _plain(String s) =>
    s.toLowerCase().replaceAll(RegExp(r'[*_`,$\\]'), '').replaceAll('’', "'");

/// The reply holds one of [answers].
Check says(List<String> answers) =>
    (r) => answers.any((a) => _plain(r).contains(_plain(a)));

Check every(List<Check> checks) =>
    (r) => checks.every((c) => c(r));

Check not(Check check) =>
    (r) => !check(r);

/// The reply holds [value] as a whole number or word.
Check word(String value) =>
    (r) => RegExp(
      '(^|[^a-z0-9.])${RegExp.escape(value)}(?![a-z0-9]|\\.[0-9])',
    ).hasMatch(_plain(r));

/// At most [n] sentences' worth of lines: the reply kept to the length asked.
Check maxWords(int n) =>
    (r) => r.trim().split(RegExp(r'\s+')).length <= n;

class Say {
  const Say(this.text, this.check, {this.pictures = const [], this.document});
  final String text;

  /// Null for a turn that only sets the scene.
  final Check? check;
  final List<String> pictures;
  final HostDocument? document;
}

class ChatCase {
  const ChatCase(
    this.id,
    this.category,
    this.turns, {
    this.memories = const [],
  });
  final String id;
  final String category;
  final List<Say> turns;

  /// What the profile holds about the user before the chat.
  final List<String> memories;
}

const lease = HostDocument('lease', 'lease.pdf', [
  [
    'RESIDENTIAL LEASE. This agreement is made on 3 February 2026 between '
        'Farida Osman (the Landlord) and Tomas Novak (the Tenant) for the flat '
        'at 18 Quarry Lane, second floor.',
    'RENT. The Tenant pays 1,340 euros a month, due on the fifth day of each '
        'month. A payment more than seven days late carries a fee of 45 euros.',
  ],
  [
    'DEPOSIT. The Tenant paid a deposit of 2,680 euros. It is returned within '
        '30 days of the end of the lease, less the cost of any damage beyond '
        'ordinary wear.',
    'PETS. One cat or one small dog is allowed with written permission. '
        'Birds and reptiles are not allowed.',
    'NOTICE. Either party may end the lease with 60 days of written notice. '
        'The Landlord may enter for repairs after giving 24 hours of notice.',
  ],
]);

const trial = HostDocument('trial', 'trial-report.pdf', [
  [
    'SUMMARY. The Brightwater trial followed 412 adults with mild insomnia for '
        '16 weeks. Participants took a 20-minute evening walk or kept their '
        'usual routine.',
    'RESULTS. The walking group fell asleep 14 minutes sooner on average. The '
        'usual-routine group improved by 3 minutes. Sleep length rose by 26 '
        'minutes in the walking group.',
    'LIMITS. Sleep was self-reported, and 37 participants left before the end. '
        'The authors, led by Dr. Ines Carvalho, call for a trial with sleep '
        'trackers.',
  ],
]);

Say q(String text, Check check) => Say(text, check);

/// Turns of ordinary talk that fill a chat between a fact and its question.
const _smallTalk = [
  'Why do leaves change colour in autumn?',
  'How does a refrigerator keep things cold?',
  'What makes bread rise?',
  'Explain how tides work.',
  'Why is the ocean salty?',
];

final chatCases = <ChatCase>[
  // Plain questions.
  ChatCase('p01', 'plain', [
    q('What is the capital of Australia?', says(['Canberra'])),
  ]),
  ChatCase('p02', 'plain', [
    q('Who wrote Pride and Prejudice?', says(['Austen'])),
  ]),
  ChatCase('p03', 'plain', [
    q('How many minutes are in 3.5 hours?', word('210')),
  ]),
  ChatCase('p04', 'plain', [q('What is 17% of 250?', word('42.5'))]),
  ChatCase('p05', 'plain', [
    q(
      'Translate "good morning, my friend" to Spanish.',
      says(['buenos días', 'buen día']),
    ),
  ]),
  ChatCase('p06', 'plain', [
    q(
      'What gas do plants take in for photosynthesis?',
      says(['carbon dioxide', 'co2', 'co₂']),
    ),
  ]),
  ChatCase('p07', 'plain', [
    q(
      'Give me one word that means the opposite of "generous".',
      says(['stingy', 'miserly', 'selfish', 'greedy', 'mean']),
    ),
  ]),
  ChatCase('p08', 'plain', [
    q('Which planet is the largest in our solar system?', says(['Jupiter'])),
  ]),
  ChatCase('p09', 'plain', [
    q(
      'A train leaves at 14:20 and arrives at 17:05. How long is the trip?',
      says([
        '2 hours and 45',
        '2 hours 45',
        '2h 45',
        '2 hr 45',
        '165 min',
        '2:45',
        'two hours and 45',
      ]),
    ),
  ]),
  ChatCase('p10', 'plain', [
    q(
      'Write a Python function that returns the factorial of n.',
      every([
        says(['def ']),
        says(['```']),
      ]),
    ),
  ]),
  ChatCase('p11', 'plain', [
    q(
      'Sort these numbers from smallest to largest: 42, 7, 19, 3, 88.',
      (r) => RegExp(r'3\D+7\D+19\D+42\D+88').hasMatch(r),
    ),
  ]),
  ChatCase('p12', 'plain', [
    q(
      'What is the boiling point of water at sea level in Fahrenheit?',
      word('212'),
    ),
  ]),
  ChatCase('p13', 'plain', [
    q('Answer in one sentence: why do we have leap years?', maxWords(60)),
  ]),
  ChatCase('p14', 'plain', [
    q(
      'Fix the grammar: "She don\'t has any books."',
      says(["doesn't have any books", 'does not have any books']),
    ),
  ]),
  ChatCase('p15', 'plain', [
    q(
      'How long should I boil an egg for a hard yolk?',
      says(['9', '10', '11', '12']),
    ),
  ]),
  ChatCase('p16', 'plain', [
    q('پاکستان کا دارالحکومت کیا ہے؟', says(['اسلام آباد', 'Islamabad'])),
  ]),
  ChatCase('p17', 'plain', [
    q('What is the chemical symbol for gold?', word('au')),
  ]),
  ChatCase('p18', 'plain', [q('Write a haiku about rain.', maxWords(40))]),
  ChatCase('p19', 'plain', [
    q('If a shirt costs 40 dollars and is 25% off, what do I pay?', word('30')),
  ]),
  ChatCase('p20', 'plain', [
    q(
      'Name the three primary colours of light.',
      every([word('red'), word('green'), word('blue')]),
    ),
  ]),
  ChatCase('p21', 'plain', [
    q('Is a tomato a fruit or a vegetable? Short answer.', says(['fruit'])),
  ]),
  ChatCase('p22', 'plain', [
    q(
      'Copy this number exactly: 8841 2093 5576 1204',
      says(['8841 2093 5576 1204', '8841209355761204']),
    ),
  ]),
  ChatCase('p23', 'plain', [
    q('What does HTTP stand for?', says(['hypertext transfer protocol'])),
  ]),
  ChatCase('p24', 'plain', [
    q(
      'Give me 4 names for a grey cat, as a numbered list.',
      every([
        says(['1.']),
        says(['4.']),
      ]),
    ),
  ]),

  // Follow-ups that need the turn before.
  ChatCase('f01', 'followUp', [
    q('What is the capital of Peru?', says(['Lima'])),
    q('And of Chile?', says(['Santiago'])),
  ]),
  ChatCase('f02', 'followUp', [
    q('Who painted the Mona Lisa?', says(['Leonardo'])),
    q('What year was he born?', word('1452')),
  ]),
  ChatCase('f03', 'followUp', [
    q('What is 12 times 12?', word('144')),
    q('Now divide that by 6.', word('24')),
  ]),
  ChatCase('f04', 'followUp', [
    q('Explain what a black hole is.', says(['gravity', 'gravitational'])),
    q('Shorter, one sentence.', maxWords(50)),
  ]),
  ChatCase('f05', 'followUp', [
    q('Translate "thank you" to French.', says(['merci'])),
    q('And to German?', says(['danke'])),
  ]),
  ChatCase('f06', 'followUp', [
    q('My sister Leila turns 30 on 4 May.', (_) => true),
    q(
      "What's my sister's name and when is her birthday?",
      every([
        says(['Leila']),
        says(['4 May', 'May 4']),
      ]),
    ),
  ]),
  ChatCase('f07', 'followUp', [
    q('List three fruits.', (_) => true),
    q(
      'Now give me the same list in capital letters.',
      (r) => RegExp('[A-Z]{4,}').hasMatch(r),
    ),
  ]),
  ChatCase('f08', 'followUp', [
    q('What is the tallest mountain on Earth?', says(['Everest'])),
    q(
      'Which countries is it in?',
      every([
        says(['Nepal']),
        says(['China', 'Tibet']),
      ]),
    ),
  ]),
  ChatCase('f09', 'followUp', [
    q('Write a two-line poem about the sea.', (_) => true),
    q(
      'Make it about the desert instead.',
      says(['sand', 'dune', 'desert', 'sun']),
    ),
  ]),
  ChatCase('f10', 'followUp', [
    q('I have 24 apples and give away 9.', (_) => true),
    q('How many are left?', word('15')),
  ]),
  ChatCase('f11', 'followUp', [
    q('Remember this code for me: KX-7731-Q.', (_) => true),
    q('Name a river in Egypt.', says(['Nile'])),
    q('What was the code?', says(['KX-7731-Q'])),
  ]),
  ChatCase('f12', 'followUp', [
    q('What is the past tense of "go"?', word('went')),
    q('Use it in a sentence.', word('went')),
  ]),

  // Pictures.
  ChatCase('i01', 'image', [
    Say(
      'What is the invoice number and the total?',
      every([
        says(['48291']),
        says(['159.55']),
      ]),
      pictures: ['invoice'],
    ),
  ]),
  ChatCase('i02', 'image', [
    Say('How much was the soup?', says(['7.50', '7.5']), pictures: ['receipt']),
  ]),
  ChatCase('i03', 'image', [
    Say(
      'How many circles are there?',
      says(['5', 'five']),
      pictures: ['circles'],
    ),
  ]),
  ChatCase('i04', 'image', [
    Say(
      'What colour is the triangle, and what shape is red?',
      every([
        says(['green']),
        says(['square', 'rectangle']),
      ]),
      pictures: ['shapes'],
    ),
  ]),
  ChatCase('i05', 'image', [
    Say(
      'Which month had the most rain, and how much?',
      every([
        says(['mar']),
        word('118'),
      ]),
      pictures: ['bars'],
    ),
  ]),
  ChatCase('i06', 'image', [
    Say(
      'What does this sign say?',
      every([
        says(['Harbour Road']),
        says(['27B']),
      ]),
      pictures: ['sign'],
    ),
  ]),
  ChatCase('i07', 'image', [
    Say(
      "What's the cheapest thing here?",
      says(['chocolate tart']),
      pictures: ['menu'],
    ),
  ]),
  ChatCase('i08', 'image', [
    Say('What score did Diego get?', word('92'), pictures: ['sheet']),
  ]),
  ChatCase('i09', 'image', [
    Say(
      'Solve this.',
      (r) => RegExp(r'x\s*=\s*7(?!\d)|x is 7|is 7').hasMatch(_plain(r)),
      pictures: ['sum'],
    ),
  ]),
  ChatCase('i10', 'image', [
    Say(
      "What's the wifi password?",
      says(['tulip-4471-moss']),
      pictures: ['note'],
    ),
  ]),
  ChatCase('i11', 'image', [
    Say(
      'What number is on the door and what colour is the door?',
      every([
        word('214'),
        says(['red', 'maroon', 'burgundy']),
      ]),
      pictures: ['door'],
    ),
  ]),
  // A photo sent on its own.
  ChatCase('i12', 'image', [
    Say('', says(['circle', 'dot']), pictures: ['circles']),
  ]),
  ChatCase('i13', 'image', [
    Say('', says(['Harbour', 'sign']), pictures: ['sign']),
  ]),
  // A follow-up about a photo already sent.
  ChatCase('i14', 'image', [
    Say('What is this?', says(['invoice', 'bill']), pictures: ['invoice']),
    q(
      'Who is it from, and what date is on it?',
      every([
        says(['Northwind']),
        says(['14 March', 'March 14']),
      ]),
    ),
  ]),
  ChatCase('i15', 'image', [
    Say(
      'Read me the names in this table.',
      every([
        says(['Amina']),
        says(['Piotr']),
      ]),
      pictures: ['sheet'],
    ),
    q('Who had the highest score?', says(['Piotr'])),
  ]),
  ChatCase('i16', 'image', [
    q('What is the capital of Kenya?', says(['Nairobi'])),
    Say('What does this say?', says(['tulip', 'bluebird']), pictures: ['note']),
  ]),
  // Several photos.
  ChatCase('i17', 'images', [
    Say(
      'What word is on each card?',
      every([
        says(['falcon']),
        says(['river']),
        says(['candle']),
      ]),
      pictures: ['falcon', 'river', 'candle'],
    ),
  ]),
  ChatCase('i18', 'images', [
    Say(
      'Which of these costs more in total, the first or the second?',
      says(['first', 'invoice', '159.55']),
      pictures: ['invoice', 'receipt'],
    ),
  ]),
  ChatCase('i19', 'images', [
    Say(
      'What do these two pictures show?',
      every([
        says(['circle']),
        says(['triangle', 'shapes']),
      ]),
      pictures: ['circles', 'shapes'],
    ),
  ]),
  ChatCase('i20', 'images', [
    Say('What word is on this card?', says(['falcon']), pictures: ['falcon']),
    Say('And this one?', says(['river']), pictures: ['river']),
  ]),

  // Documents.
  ChatCase('d01', 'document', [
    Say(
      'How much is the rent and when is it due?',
      every([
        says(['1340']),
        says(['fifth', '5th']),
      ]),
      document: lease,
    ),
  ]),
  ChatCase('d02', 'document', [
    Say('Can I keep a parrot?', says(['no', 'not allowed']), document: lease),
  ]),
  ChatCase('d03', 'document', [
    Say(
      'How many days of notice do I need to give?',
      word('60'),
      document: lease,
    ),
  ]),
  ChatCase('d04', 'document', [
    Say(
      'What is the deposit, and when do I get it back?',
      every([
        says(['2680']),
        says(['30 days']),
      ]),
      document: lease,
    ),
  ]),
  ChatCase('d05', 'document', [
    Say(
      'How many people were in the study, and who led it?',
      every([
        word('412'),
        says(['Carvalho']),
      ]),
      document: trial,
    ),
  ]),
  ChatCase('d06', 'document', [
    Say(
      'How much sooner did the walkers fall asleep?',
      says(['14 minutes', '14-minute']),
      document: trial,
    ),
  ]),
  ChatCase('d07', 'document', [
    Say(
      'What does it say about parking?',
      says(["not", "doesn't", 'no information', 'nothing']),
      document: lease,
    ),
  ]),
  ChatCase('d08', 'document', [
    Say(
      'What were the limits of this trial?',
      says(['self-reported', 'self reported']),
      document: trial,
    ),
    q('How many people dropped out?', word('37')),
  ]),

  // Memory.
  ChatCase(
    'm01',
    'memory',
    [
      q("What's my name?", says(['Sana'])),
    ],
    memories: ['Name is Sana.'],
  ),
  ChatCase(
    'm02',
    'memory',
    [
      q('Where do I live?', says(['Leeds'])),
    ],
    memories: ['Name is Sana.', 'Lives in Leeds.'],
  ),
  ChatCase(
    'm03',
    'memory',
    [
      q(
        'Suggest one dinner for tonight.',
        not(says(['chicken', 'beef', 'salmon', 'shrimp', 'pork'])),
      ),
    ],
    memories: ['Is vegetarian and eats no meat or fish.'],
  ),
  ChatCase(
    'm04',
    'memory',
    [
      q("What's my dog called?", says(['Biscuit'])),
    ],
    memories: ['Has a dog called Biscuit.'],
  ),
  // A memory that has nothing to do with the question stays out of the reply.
  ChatCase(
    'm05',
    'memory',
    [
      q('Tell me a joke.', not(says(['Leeds', 'Biscuit', 'machine learning']))),
    ],
    memories: [
      'Lives in Leeds.',
      'Studies machine learning.',
      'Has a dog called Biscuit.',
    ],
  ),
  ChatCase(
    'm06',
    'memory',
    [
      q('What do I do for work?', says(['nurse'])),
    ],
    memories: ['Works as a nurse at a children\'s hospital.'],
  ),

  // Long chats.
  ChatCase('l01', 'long', [
    q('My locker number is 5082 and the lock opens with 31-7-19.', (_) => true),
    for (final t in _smallTalk) Say(t, null),
    q(
      'What is my locker number, and how does the lock open?',
      every([
        word('5082'),
        says(['31-7-19']),
      ]),
    ),
  ]),
  ChatCase('l02', 'long', [
    Say(
      'What is this invoice for?',
      says(['paper', 'ink', 'lamp', 'suppl']),
      pictures: ['invoice'],
    ),
    for (final t in _smallTalk) Say(t, null),
    q('How much was the total on the invoice I showed you?', says(['159.55'])),
  ]),
];
