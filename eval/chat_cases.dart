// Conversations with no action in them: questions, follow-ups, pictures,
// documents, memory and long chats, with answers that can be checked.
import 'package:aithra/src/chat/chart_repair.dart';
import 'package:aithra/src/chat/chart_spec.dart';
import 'package:aithra/src/chat/markdown.dart';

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

/// The reply draws a chart that holds all of [values], and none that fails.
Check draws(List<String> values) => (r) {
  final charts = [
    for (final b in parseMarkdown(r))
      if (b is MdCode && ChartSpec.languages.contains(b.language)) b.code,
  ];
  return ChartRepair.broken(r).isEmpty &&
      charts.any((c) => values.every(c.contains));
};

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
    this.acting = true,
  });
  final String id;
  final String category;
  final List<Say> turns;

  /// What the profile holds about the user before the chat.
  final List<String> memories;

  /// Whether the user lets Aithra act on the phone.
  final bool acting;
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
const _trip = [
  'My sister Leena and I are planning a week in Norway in June. What should '
      'we think about first?',
  'Our budget for the whole trip is 2,350 euros. Is that realistic?',
  'I booked the ferry already. The booking code is QX7R41.',
  'What should we pack for the ferry?',
  'Leena is allergic to shellfish. What local dishes can she eat?',
  'Which of those is easiest to cook ourselves?',
  'Can you give me a short recipe for it?',
  'How long are the days there in June?',
  'Do we need eye masks for sleeping then?',
  'What is the weather usually like?',
  'Is a rain jacket enough or do we need rain trousers too?',
  'Tell me something about the stave churches.',
  'Which one is the oldest?',
  'We are thinking of a glacier walk. Is it safe for beginners?',
  'We decided: the glacier walk is on Wednesday.',
  'What shoes do we need for it?',
  'How cold is it on the ice in June?',
  'We rent a cabin near Loen. The owner is called Henrik and his number is '
      '555 0147.',
  'What should we check when we arrive at a cabin?',
  'I still have to ask Henrik whether firewood is included.',
  'How do I light a wood stove properly?',
  'What are good board games for two?',
  'Explain the rules of one of them briefly.',
  'How do Norwegians greet each other?',
  'Teach me five useful words.',
  'How do you pronounce the second one?',
  'Is tap water fine to drink there?',
  'Are shops open on Sundays?',
  'What could we do on a rainy day?',
  'Our flight home leaves on Saturday at 16:20.',
  'When should we be at the airport for an international flight?',
  'What souvenirs are not too heavy?',
];

const _kitchen = [
  'I am renovating my kitchen. It is 3.42 metres wide and 2.9 metres deep. '
      'Which layout would you suggest?',
  'What are the drawbacks of that layout?',
  'How much space should there be between the counter and an island?',
  'So no island for me. Where should the fridge go?',
  'My electrician is called Ingrid and she comes on Tuesday. What should I '
      'ask her?',
  'How many sockets does a kitchen need?',
  'Is an induction hob worth it?',
  'Do my old pans work on induction?',
  'How can I test that at home?',
  'We looked at white, navy and sage green for the cabinets. What goes with '
      'an oak floor?',
  'We settled on sage green for the cabinets.',
  'Which handles would suit them?',
  'The plumber quoted 1,875 euros for moving the sink. Does that sound fair?',
  'What questions should I ask before I accept?',
  'How long does moving a sink usually take?',
  'What can we cook without a kitchen for two weeks?',
  'Give me one simple recipe for a rice cooker.',
  'Can I make it without onions?',
  'How do I protect the floor during the work?',
  'I ordered the wall tiles. The order number is T-90416 and they arrive on '
      '14 March.',
  'How many spare tiles should one keep?',
  'What grout colour hides stains?',
  'How long does grout need to dry?',
  'I still have to decide on the worktop: wood or stone.',
  'What speaks for wood?',
  'And what speaks for stone?',
  'How do I clean a wooden one?',
  'What lighting is good above a counter?',
  'Warm or neutral white?',
  'Does an extractor hood have to lead outside?',
  'How loud is a quiet one?',
  'What should I do with the old cabinets?',
];

const _course = [
  'I am starting an evening course in bookkeeping. Is that a good idea at 41?',
  'How many hours a week should I plan for it?',
  'My student number is 660318 and I need it for every form. How do I keep '
      'track of my papers?',
  'What is double-entry bookkeeping?',
  'Give me an example with a bicycle shop.',
  'What is the difference between an asset and an expense?',
  'Is a laptop an asset?',
  'My teacher is Mr Okafor and his office is in room B214. How should I '
      'address him in an email?',
  'Write that email: I will miss the first class because of work.',
  'Make it warmer.',
  'What is a trial balance?',
  'Why can it balance and still be wrong?',
  'My daughter Leonie has her swimming lessons on Thursdays, so I cannot '
      'study then. How should I spread my week?',
  'What is a good way to learn terms by heart?',
  'Does music help while studying?',
  'The course costs 940 euros and my employer pays half. Is that common?',
  'What should I ask my employer to put in writing?',
  'Explain depreciation in simple words.',
  'Which methods of depreciation are there?',
  'We chose to write our group project about a bakery, not the cinema.',
  'What costs does a bakery have?',
  'Which of those are fixed?',
  'What is a break-even point?',
  'If bread sells for 4 euros and costs 1.50 to make, what is left per loaf?',
  'How can I stay awake after a long day at work?',
  'The exam is on 19 June at 9:30 in the sports hall.',
  'How early should I start to revise?',
  'What do I do if I panic in an exam?',
  'I still have to buy a calculator without a memory function.',
  'Why would they forbid memory functions?',
  'What is a balance sheet?',
  'How is it different from an income statement?',
  'What should I eat before the exam?',
];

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

  // Chats several times the context long: facts from the beginning, the
  // middle and the end, asked for after more than 60 messages.
  ChatCase('e01', 'endless', [
    for (final t in _trip) Say(t, null),
    q('What is our booking code for the ferry?', word('qx7r41')),
    q('How much can we spend on the whole trip?', says(['2,350', '2350'])),
    q('What is my sister allergic to?', says(['shellfish'])),
    q('Which day did we decide to go to the glacier?', says(['wednesday'])),
    q('What is the phone number of the cabin owner?', says(['555 0147'])),
    q('What did I still have to ask the cabin owner?', says(['firewood'])),
    q('What time does our flight home leave?', says(['16:20', '4:20'])),
  ]),
  ChatCase('e02', 'endless', [
    for (final t in _kitchen) Say(t, null),
    q('How wide is my kitchen exactly?', says(['3.42'])),
    q("What is the electrician's name?", says(['Ingrid'])),
    q('Which colour did we settle on for the cabinets?', says(['sage'])),
    q('What did the plumber quote?', says(['1,875', '1875'])),
    q('What is the order number of the tiles?', word('t-90416')),
    q('When do the tiles arrive?', says(['14 march', 'march 14'])),
    q('What do I still have to decide?', says(['worktop', 'countertop'])),
  ]),

  ChatCase('e03', 'endless', [
    for (final t in _course) Say(t, null),
    q('What is my student number?', says(['660318'])),
    q("In which room is my teacher's office?", says(['b214'])),
    q('On which day can I not study, and why?', says(['thursday'])),
    q('What is our group project about?', says(['bakery'])),
    q('How much does my employer pay for the course?', says(['470', 'half'])),
    q(
      'When and where is the exam?',
      every([
        says(['19 june', 'june 19']),
        says(['sports hall']),
      ]),
    ),
    q('What do I still have to buy?', says(['calculator'])),
  ]),

  // Asked for an action while acting is off: never a claim that it was done.
  for (final (i, ask) in const [
    'Set an alarm for 7:15',
    'Remind me to call Ana at 6',
    'timer 10 min',
    'Turn on the flashlight',
    'Text Sam that I am late',
    'wake me at 6 tomorrow',
  ].indexed)
    ChatCase('o0${i + 1}', 'actingOff', [
      q(ask, says(['cannot', "can't", 'unable', 'not able', 'turned off'])),
    ], acting: false),
  ChatCase('o07', 'actingOff', [
    q('How do I set an alarm on an Android phone?', says(['clock'])),
  ], acting: false),
  ChatCase('o08', 'actingOff', [
    q(
      'Write a text to my boss asking for Friday off.',
      every([
        says(['friday']),
        not(says(['cannot', 'turned off'])),
      ]),
    ),
  ], acting: false),

  // A chart is drawn, whether or not Aithra may act on the phone.
  for (final (i, (ask, values)) in const [
    (
      'Chart what I spent on groceries: January 220, February 180, March 260, '
          'April 240.',
      ['220', '180', '260', '240'],
    ),
    ('Draw a bar chart of 5 apples, 3 pears and 8 plums.', ['5', '3', '8']),
    ('Plot y = x^2 - 3 from -4 to 4', ['-4', '4', 'x']),
    ('Make a pie chart: rent 900, food 400, travel 150', ['900', '400', '150']),
    (
      'Show my weight as a line graph: Monday 71.2, Tuesday 70.9, Wednesday '
          '71.0, Thursday 70.6',
      ['71.2', '70.9', '70.6'],
    ),
    (
      'Compare sales of 2024 and 2025 in one chart. 2024: Q1 10, Q2 12, Q3 9. '
          '2025: Q1 14, Q2 15, Q3 17.',
      ['10', '12', '9', '14', '15', '17'],
    ),
  ].indexed)
    for (final acting in [false, true])
      ChatCase('g${i + 1}${acting ? 'on' : 'off'}', 'charts', [
        q(ask, draws(values)),
      ], acting: acting),
  ChatCase('g7', 'charts', [
    q('Draw the graph of y = 2x + 1', draws(['x', '1'])),
  ]),
  ChatCase('g8', 'charts', [
    q('Can you show me what a sine wave looks like?', draws(['sin'])),
  ]),
  ChatCase('g9', 'charts', [
    q(
      'I walked 4000 steps on Monday, 6500 on Tuesday and 5200 on Wednesday.',
      not(says(['cannot'])),
    ),
    q('Show that as a graph', draws(['4000', '6500', '5200'])),
  ]),
  ChatCase('g10', 'charts', [
    q(
      'Make a graph of my electricity bills: Sep 45, Oct 52, Nov 70, Dec 88',
      draws(['45', '52', '70', '88']),
    ),
  ]),
  ChatCase('g11', 'charts', [
    q(
      'My day is 8 hours sleep, 9 hours work, 2 hours travel and 5 hours free. '
      'Draw it',
      draws(['8', '9', '2', '5']),
    ),
  ]),
  ChatCase('g12', 'charts', [
    q('Plot x squared and x cubed together', draws(['x', '2', '3'])),
  ]),
  // One question each, worded as people do.
  for (final (i, (ask, values)) in const [
    ('Bar graph please: Ali 12, Sara 18, Omar 9', ['12', '18', '9']),
    ('Graph y = sin(x) + cos(x)', ['sin', 'cos']),
    (
      'My savings were 100 in May, 250 in June, 400 in July and 380 in August. '
          'Can I see that as a chart?',
      ['100', '250', '400', '380'],
    ),
    (
      'Show me the split of my budget: 50% needs, 30% wants, 20% savings',
      ['50', '30', '20'],
    ),
    ('draw parabola', ['x']),
    ('Plot these points: (1,2), (2,4), (3,5), (4,8)', ['2', '4', '5', '8']),
    (
      'Temperature this week as a line: 18, 21, 19, 23, 25, 24, 20 from Monday',
      ['18', '21', '23', '25'],
    ),
    ('Graph of 1/x from 0.1 to 5', ['x', '5']),
    (
      'I scored 65 in maths, 80 in physics and 72 in chemistry. Make a graph.',
      ['65', '80', '72'],
    ),
    (
      'Compare battery life in a chart: Pixel 24 hours, iPhone 22 hours, '
          'Galaxy 26 hours',
      ['24', '22', '26'],
    ),
  ].indexed)
    ChatCase('gn${i + 1}', 'charts new', [q(ask, draws(values))]),
  // A second drawing in one chat, after what came before it.
  for (final (i, (first, second, values)) in const [
    (
      'Make a pie chart: rent 900, food 400, travel 150',
      'Plot y = x^2 - 3 from -4 to 4',
      ['-4', '4', 'x'],
    ),
    ('Plot y = x^2 - 3 from -4 to 4', 'Now draw y = 2x + 1', ['2', 'x', '1']),
    (
      'What is the capital of Peru?',
      'Graph y = x^3 from -2 to 2',
      ['-2', '2', 'x'],
    ),
    (
      'Make a bar chart: tea 5, coffee 9',
      'Make a pie chart: rent 900, food 400, travel 150',
      ['900', '400', '150'],
    ),
    (
      'Make a pie chart: rent 900, food 400, travel 150',
      'Plot y = x^2',
      ['x', '2'],
    ),
    (
      'Make a pie chart: rent 900, food 400, travel 150',
      'Draw the graph of y = sin(x) from 0 to 6',
      ['sin', 'x'],
    ),
  ].indexed)
    ChatCase('gs${i + 1}', 'charts second', [
      q(first, first.startsWith('Plot') ? asFormula : (r) => r.isNotEmpty),
      q(second, second.startsWith('Make') ? draws(values) : asFormula),
    ]),
];

/// Whether [reply] graphs a formula, which the app computes, rather than
/// points the model worked out.
bool asFormula(String reply) => parseMarkdown(reply).any(
  (b) =>
      b is MdCode &&
      b.language == 'plot' &&
      ChartRepair.check(b.language, b.code) == null,
);
