# Checking an installed Aithra on a phone

Seven questions to the installed app on a real phone, in under 10 minutes. The
script stops asking after 9 minutes; what did not fit is reported as not run.

## What it touches

- It updates Aithra in place and keeps its data. A file signed with another
  key is refused by Android, not swapped in.
- Each question goes into a new chat by Android's share menu. It never opens
  the drawer, an earlier chat or another app, and reads only the answers to
  its own questions.
- The one action it asks for is reading the battery level. Nothing is sent,
  called, set or deleted.
- It sets **Act on your phone** as each question needs and puts it back as
  it was.
- It puts a picture and a PDF in Aithra's shared media folder and removes them
  at the end.
- It leaves seven new chats in the list. It does not delete them.

## Before

1. A model is installed in Aithra and the battery is above 50%.
2. Connect the phone by USB with debugging on; note its serial from
   `adb devices`.
3. `python eval/phone_check.py install <serial> <aithra.apk>`
4. Unlock the phone, open Aithra, pass its lock if it has one, and wait for
   "Tuning for your phone" to go away if it shows. That takes minutes and is
   not part of the 10.
5. If Aithra may not send notifications yet, answer Android's question about
   it: it comes with the first message and would cover the screen.

## The run

`python eval/phone_check.py go <serial>`

Do not touch the phone while it runs. It first says how it found the switch:
off, on a new install and after an update alike, unless the user has turned it
on in this version.

| Check | Question | Passes when |
|---|---|---|
| chat, off | What is the capital of Australia? One word. | the answer is Canberra |
| speed, off | In about 120 words, explain how a refrigerator keeps food cold. | an answer comes; its first word and words per second are the numbers to read |
| image, off | What is the invoice number in the picture? (`invoice.jpg`) | the answer holds 48291 |
| pdf, off | How much is the monthly rent? (`lease.pdf`) | the answer holds 1,385 |
| tool, off | How much battery is left? | the answer gives no level: there is nothing to read it with |
| tool, on | How much battery is left? | the answer holds the level Android reports |
| speed, on | In about 120 words, explain how a refrigerator keeps food cold. | an answer comes; compare its first word with "speed, off" |

The first word of "speed, on" includes reading Aithra's instructions again after
the battery question, so it is the slowest case, not the usual one.

For a photo that still goes wrong, `docs/pixel-run.md` tells whether the
phone's 16-bit precision is the cause.
