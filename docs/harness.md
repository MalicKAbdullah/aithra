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
matches names to contacts and apps, and computes moments. A call that does
not fit its tool goes back with the error and is written again as long as
that yields a new call.

`ToolRunner` runs the calls, on their own or after a tap, by the user's
choice in Linked apps. One message can set off each tool once without the
user: a call that repeats an earlier one is dropped, a tool that already acted
for this message waits for a tap the next time, even in Auto, and the model is
asked again only after a reply that brought in a tool the message had not
used. So every chain ends. What came of them returns to the chat as the result
of `use_phone`; the model then answers from it or hands over the next thing.
The chat never holds a tool's schema, a written call or an error of form,
and nothing of the separate request is shown or read aloud.

## Acting off

Acting is off until the user turns on **Act on your phone** (Settings, and the
chat's menu). While it is off, the tool is not declared, no second request is
ever made, and the opening says in one sentence that Aithra cannot act on the
phone: without it the model claims to have set the alarm it was asked for. The
prompt equals byte for byte that of an Aithra with no tools; the "acting off"
tests in `test/chat_sessions_test.dart` hold it to that.

Past actions are told by what the app stored, never as words inside the
model's own replies: words there are what the model writes at the next
request, and nothing is done. While acting is on they are calls with their
results. While it is off, the exchanges that ran them leave the prompt and the
opening lists what was done, because a model shown a request that was carried
out says that the next one was too.

A chat can hold a false claim: a reply from a version of Aithra that did not
tell the model whether it can act. Every reply is stored with whether it claims
an action it did not run (`RunMetrics.claimsAction`). A reply of this version is
stored as claiming none. One without a verdict is judged by the model once
(`ClaimJudge`), in the background, when the user begins to write in its chat;
a chat that is only read is never judged.

The newest message carries a note beside it (`PhoneOffer.beside`) that names
what was really done and says that nothing else was:

- where the chat holds a claim, or a reply still to be judged;
- while acting is off, where the chat holds both a real action and replies in
  words. Without the note the model denies the action there.

No other chat carries it, because the note also draws the answers to ordinary
messages towards the phone.

A model that asks to act while acting is off gets no answer written for it: the
chat shows that acting is off, with a button that turns it on and runs the
request again. `eval/claim_cases.dart` measures all of this.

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

One of full precision loads with the context the phone holds. `ContextMeter`
measures its memory while the app is open and idle, reading a long prompt in
pieces: LiteRT-LM finishes what one call hands it even when cancelled, so a
reply that arrives meanwhile waits for one piece at most. The answers are not
used. In pieces, half precision answers nothing even where it works in a chat,
so a check made that way would reject it for the wrong reason.

## Measuring

`eval/run.sh` runs the app's own reply path with the model on a computer and
a fake phone; `eval/checkout.sh` does the same for a released version;
`eval/report.py` prints them side by side. The cases are split by a hash of
their name within each category, alternately into `dev`, which prompts may be
adjusted on, and `held`, which only confirms a finished change. A message
that never ends counts as wrong. `docs/pixel-run.md` is the short run on a
real phone for what a computer cannot show.
