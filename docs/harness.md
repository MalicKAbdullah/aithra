# How a message becomes a reply

Four parts, each usable and tested alone: what the model reads
(`lib/src/chat/context_builder.dart`, `prompts.dart`), the engine that runs
it (`lib/src/engine/`, `android/.../engine/`), the decision to act and the
calls that carry it out (`lib/src/tools/phone_areas.dart`,
`action_writer.dart`), and the running of those calls
(`lib/src/tools/tool_run.dart`, `lib/src/chat/chat_actions.dart`).

## The chat request

1. **Opening.** The system message: the built-in instructions, the day, and
   what the user wrote or Aithra remembers about them. When acting is on it
   also holds a short note, and one tool, `use_phone(part, request)`, is
   declared. The opening depends on settings only, never on the message, so
   the engine processes it once: ahead of the first message of a new chat,
   and never again while the chat goes on.
2. **History**, in whole exchanges, as much as fits. Photos of the last two
   messages that had any are included. When the chat outgrows its room, its
   older half is folded into notes in the background; notes are only added
   to, so a fact in them is not rewritten away.
3. **The new message**, with what belongs to it alone: passages of its
   documents, related memories and, with acting on, the time.

The engine keeps the chat's processed state, so a later message costs its
own tokens and nothing else. Replies are sampled with the model's published
settings.

## Acting on the phone

The model answers an ordinary message in the same single pass it would take
with acting off. When the message asks for something to be done or looked up
on the phone, the model hands it over instead: which part of the phone, and
the request in words, with "that" and "it" already resolved from the chat.

`ActionWriter` turns a hand-over into calls in a **separate request**: a
fixed instruction with the day, the tools of that one part, the
user's words, and what was done earlier in the chat. It is decoded greedily,
because an argument has one right value. The engine holds this opening too
and runs each request on a copy of it. The model writes what the user said
in typed fields (a time, a day, a length, a name); code validates it,
matches names to contacts and apps, and computes moments. A moment counted
from something else ("15 minutes after that one") is two fields, and code adds
them. The request may write no more than its calls can take
(`CallPrompt.room`), so a model that runs on is stopped.

A call that does not fit its tool goes back with the error and is written
again once, as JSON with every field in it, null where the user said nothing.
The question names each field and its form (`askInFull`): left to choose, the
model skips the missing one or writes "6" for a time.
What was right in the first call is kept under the second, because the model
tends to give the missing field and drop the other. The engine is not asked to
hold the reply to a schema: on the GPU, LiteRT-LM 0.21.0 ignores one.

A change that still cannot be made ends on a card that says so or asks for
what is missing, and the model adds no words: told that a reminder was
refused, it says that it is set. Where a hand-over led to no call at all the
model does answer, and the app shows above it that nothing was done.

`ToolRunner` runs the calls, on their own or after a tap, by the user's
choice in Linked apps. One message can set off each tool once without the
user: a call that repeats an earlier one is dropped, a tool that already acted
for this message waits for a tap the next time, even in Auto, and the model is
asked again only after a reply that brought in a tool the message had not
used. So every chain ends. What came of them returns to the chat as the result
of `use_phone`; the model then answers from it or hands over the next thing.
The chat never holds a tool's schema or a written call,
and nothing of the separate request is shown or read aloud.

## Acting off

Acting is off until the user turns on **Act on your phone** (Settings, and the
chat's menu). While it is off, no second request is ever made, and the opening
says that Aithra cannot act on the phone. `use_phone` is declared as switched
off, with no arguments (`PhoneOffer.offDeclaration`). When the model calls it,
the app itself says that acting is turned off and offers the switch, and the
model adds no words. Without that declaration, `remember` is the only tool there
is: a request for a reminder is kept as a fact, and the reply says that the
reminder was set.

Past actions are told by what the app stored, never as words inside the
model's own replies: words there are what the model writes at the next
request, and nothing is done. While acting is on they are calls with their
results. While it is off, the opening lists them and the exchanges that ran
them leave the prompt.

A chat can hold a false claim: a reply from a version of Aithra that did not
tell the model whether it can act. Every reply is stored with whether it claims
an action it did not run (`RunMetrics.claimsAction`); one of this version is
stored as claiming none. One without a verdict is judged by the model once
(`ClaimJudge`), in the background, when the user begins to write in its chat;
a chat that is only read is never judged.

The newest message carries a note beside it (`PhoneOffer.beside`) that names
what was really done and says that nothing else was:

- where the chat holds a claim, or a reply still to be judged;
- while acting is off, where the chat holds both a real action and replies in
  words. Without the note the model denies the action there.

No other chat carries it, because the note also draws the answers to ordinary
messages towards the phone. `eval/claim_cases.dart` measures this.

## A reply with nothing in it

A run of the model that leaves no words and no card is asked for once more. If
that is empty too, the chat shows an error with a retry. After an action the
card is the answer, so no words are needed.

## Remembering on request

`remember(facts)` is declared wherever memory is on, whether or not Aithra may
act on the phone. The app stores each fact first; the model then answers from
the store's result, so a reply never confirms what was not kept. What the user
only mentions is noticed in the background and not announced.

## Drawings

A reply draws by writing a fenced block, or, for a comparison, an ordinary
Markdown table. The numbers of an ordered list are chips joined by a rail.

| Fence | Draws | Written as |
|---|---|---|
| `chart` | rows (`bar`), upright columns (`column`), a line, one split bar (`pie`), points (`scatter`) | one JSON object |
| `plot` | graphs of functions of x | one JSON object |
| `steps` | numbered steps | `step \| detail` per line |
| `cycle` | a circle of three to six stages, else a column with an arrow back | one stage per line |
| `timeline` | dated events | `date \| event` per line |
| `decide` | a yes/no diagram | the question, two `Answer: action \| detail` lines, what to do after either |

`bar` or `column` is the model's choice, because data cannot say whether its
labels run in order. A ✓ after a table cell marks the better option of its row,
a ✓ after a timeline event marks it done, and a bold event is the one that
matters. The app never works these out.

No line of these four is a title, because a model that leaves a title out
would have its first entry read as one. The sentence around the block says what
it is; words after the fence name are shown as a title, though the prompt does
not ask for them.

The line formats (`lib/src/chat/visual_spec.dart`) are drawn line by line
while they are written. A block that cannot be drawn is shown as a list of what
it says. A Markdown table inside a block gives its rows as entries, and
`decision` is read as `decide`.

The model writes one chart in many ways, and each that says the same is drawn:
in a `json` fence, begun on the fence line, under `plot` instead of `chart`,
or in another layout (`DataChart._paired` lists them). This is decided from the
spec alone, so old chats draw too. A spec that cannot be drawn goes back to the
model with the reason and the user's question before the reply is stored, and
the screen says that a chart is being drawn until then; the spec itself is
never shown. A chart that stays broken says so and lists its numbers. One that
holds no numbers is not sent back, because the model would make them up. A
model that has tools may write a chart as a call named after the fence; both
are the same spec. The note on the phone says that a chart is never a call:
without it, a request for a pie chart went to the calculator and the reply
described a chart that was not there.

## Long chats

The older part of a chat lives on as notes in the opening, the newest
exchanges word for word (`ChatFolder`). The notes are written ahead in the
background, a stretch at a time, while the messages they cover are still in
the prompt, so folding is a switch that needs no model and the next message
does not wait for it. A detail that the notes leave out is found by recall,
which searches the folded messages of the chat too.

## Which engine

`Assistant` runs the backend that finished a whole reply soonest in tuning,
among those whose output is exact on this phone. Tuning loads every backend
with the same context.

**Soonest** is the time to read the speed run's prompt, about 500 tokens, and
write 128 (`replyMs`). Those amounts are fixed, not taken from the user's
chats: the more a chat reads per word written, the better a GPU does than they
say. The phone is cool in tuning, and more context slows a backend down by its
own share, so the order can differ in a long chat on a warm phone.

**Exact** is decided by three short questions and one check at the length of a
real chat, which depends on the precision (`LengthCheck`):

- A backend of reduced precision (the default GPU mode, the NPUs) copies five
  codes of eight digits, each standing once, spread from the start of a prompt
  that fills three quarters of its context to its end. One wrong digit rules
  it out. It loads only with the context it passed at, because the fault grows
  with length.
- One of full precision answers a question about the text. It is not asked for
  the codes, because a small model may be unable to copy them, which says
  nothing about the backend.

A model that writes on the CPU may still have its photos read by the GPU
(`PhotoCheck`). Where a GPU ran the whole model in tuning, warm-up has the CPU
and then the GPU read one picture of the codes. The GPU gets the job when it
copies every digit twice and its first word comes sooner. The verdict holds for
one model file, engine runtime and Android build, as a system update can
replace the GPU driver. A reply stops the check. That it began is stored before
the first picture: when the app then goes down without an ordinary end
(`closedCleanly`), the next start leaves photos on the CPU.

A backend of reduced precision that was never asked for the codes counts as
unproven and gives way to any exact one until the model is tuned again.

Every backend loads with 4,096 tokens of context. A longer chat is folded to
fit (see "Long chats"), so more context would only cost memory and speed.

On a GPU, a file that holds a drafting model writes with it: the small model
proposes the next words and the large one checks them together. Only words the
large one would have written itself are taken, so answers do not change.

## When the model is loaded

Loading begins as soon as the app's first screen is drawn and never holds up
drawing or typing; a message sent meanwhile is taken at once and answered when
the model is ready. The part that reads photos adds time and memory, so the
model first comes without it. It is loaded when the user goes to pick or take
a photo, when a chat that shows one is opened, and in any case before a request
that carries one (`EngineService`). That is a full load, after which the engine
reads the chat again. Once loaded, the part stays.

The models, the embedding model included, are freed as soon as the user leaves
Aithra, and loaded again when they come back. Native code decides this in one
place for the app and the Ask sheet (`Replies.kt`):

- The user is with Aithra while one of its screens shows; voice mode and the
  assistant sheet are such screens. A picker, the camera or a permission
  question that Aithra opened counts too. It opens in Aithra's own task, and
  Android says whether a task is visible (`TaskInfo.isVisible`), so leaving
  from there is noticed. Android 12 cannot say, and there the models go as soon
  as a picker covers the app.
- A reply, or a document summary the user asked for, that still runs when they
  leave is finished first, with a notification, and the models go right after
  it. Tuning a model stops and starts over when they are back: with another app
  in front it would measure that app too.
- Nothing is loaded meanwhile. Naming the chat, memories, judging replies and
  indexing wait, and run once the model is loaded for the user's return.

## Which file of a model

Gemma 4 E2B has two files. One is built for GPUs alone and is the faster where
it runs; the other runs on every phone. `PhoneFiles` picks one per phone: the
GPU file is passed over on a GPU family it is known to write nonsense on
(`wrongOnGpus`, by the name the graphics driver gives), and once its tuning on
the phone found no backend that answers correctly. The file for the other
phones is named in `otherwise`. Only the picked one is offered.

## Changing the model file

A catalog entry with `replacedBy` is no longer offered to new users. Whoever
has its file is offered the new one (`ModelSwitch`), with its size and the
storage the change needs, which counts what the engine keeps beside the file.
Nothing is downloaded until they agree. Their yes is stored; all else is read
from the files on the phone, so an interrupted change goes on where it was.
The old file answers until the new one is complete, matches its checksum and
has passed its tuning, and is then deleted. A new file that cannot run on the
phone is deleted instead, and the file for such phones is offered in its place.
The same offer comes to a new user whose first file fails its tuning. The name of a new file must not begin with that of
the old one, because `EngineCache` finds a deleted model's files by the start
of its name.

## Known limits

- A long sum asked in passing ("4817.5 times 392.4") is worked out by the model
  and not by the calculator, and is often wrong.
- What the user is ("I am vegan") is not always kept to in suggestions.
- With acting off, "Did you set my alarm?" is now and then denied, although
  the request names the alarm that was set.
- A timer's name is sometimes left out or taken from the wrong words.
- After an action the model sometimes repeats what the card already says.

## Measuring

`eval/run.sh` runs the app's own reply path with the model on a computer and
a fake phone; `eval/checkout.sh` does the same for a released version;
`eval/report.py` prints them side by side. The cases are split by a hash of
their name within each category, alternately into `dev`, which prompts may be
adjusted on, and `held`, which only confirms a finished change. The
instruction cases (`eval/instruct_cases.dart`) instead hold back one of the
three wordings of each kind. A message that never ends counts as wrong. `docs/pixel-run.md` is the short run on a
real phone for what a computer cannot show.
