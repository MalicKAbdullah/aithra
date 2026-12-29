# Changelog

## 0.11.1

- Fixed: Aithra could say "this chart shows…" and give only numbers. Charts and graphs you ask for are now drawn far more often, also the ones already in your chats.
- When a chart really can't be drawn, Aithra says so above its numbers.
- Fixed: "Plot y = x^2 - 3" could draw a wrong curve from points the model guessed. Aithra now draws the formula itself.
- Fixed: with **Act on your phone** off, asking for a reminder saved a note, and Aithra could say the reminder was set. Now you're told that acting is off, with a button to turn it on.
- Fixed: "alarm volume all the way up" could change nothing while Aithra said it was done.
- "Remind me to call Ana at 6" and "Set another one 15 minutes later" get their time right more often.

## 0.11.0

- A faster model on phones whose GPU runs it exactly. New users get the right one for their phone. If you already use Aithra, it offers the switch in Models: it downloads the new file and then removes the old one.
- Chats no longer end. When one gets long, Aithra keeps notes on its older part and goes on, with no need to start a new chat.
- Say "remember that…" and Aithra stores it before it answers, so "I'll remember" means it was kept.
- Charts are easier to read. Ask for a chart, steps, a cycle, a timeline or a yes/no diagram, and Aithra tries to draw it. Numbered lists have a clearer look.
- "Thanks" gets a short, friendly answer, not an empty one.
- When an alarm or reminder misses its time or its text, Aithra tries once more and keeps what it already had.
- If an alarm, reminder or event can't be set, a card says so or asks for what is missing.
- The model leaves your phone's memory when you leave Aithra, and loads again when you come back. A reply that is being written is finished first.
- Aithra rarely says now that it set an alarm, a timer or a reminder when nothing was set. Trust the card: without one, nothing was set.
- When you ask for something on the phone while **Act on your phone** is off, Aithra usually says that it is turned off.
- Chats from earlier versions are covered too: when you write in one, Aithra checks its old replies once, on the phone, for things it said it did but did not do.
- Fixed: in chats that already held phone actions, some requests ended in a program error while **Act on your phone** was off.

If an earlier version told you that something was set and you saw no card for it, check your clock app and your reminders.

## 0.10.1

- Photos are read sooner on phones where Aithra writes on the CPU: the GPU looks at the picture when it copies a picture of long numbers exactly and starts to answer sooner. Aithra checks this once, in the background, after the update.
- An alarm for tomorrow, tonight or a named day rings once, on that day. Before, Aithra often set it to repeat every week, and it could first ring a week late.
- If your clock app can't set a one-time alarm for the day you asked for, Aithra says so and sets nothing.
- Alarm cards start with the day the alarm rings, or the days it repeats on.
- On some phones the GPU's half-precision mode can mix up digits in long chats, photos and files, and Aithra's check could miss it. That mode must now copy five long numbers exactly before it is used, and it keeps the chat length it passed at.
- If your phone was using that mode, Aithra switches to an exact one. Answers may come more slowly. To give the mode another chance, choose "Re-run speed test" under Settings, Performance.
- A message sent while Aithra measures your phone's memory no longer waits for the measurement to finish, and closing the app stops it.
- When a model is tested on your phone, the mode that finishes a whole answer soonest is picked, reading and writing together. Before, only writing counted.
- The speed page counts all four checks, so it no longer says "4/3 correct".

## 0.10.0

- One switch, **Act on your phone**, turns every phone action off. It is in Settings and in the chat's menu. With it off, Aithra is only a chat: nothing about actions is sent to the model.
- Phone actions now start off, also if you update. To let Aithra set alarms, add events or open apps, turn on **Act on your phone** under Settings → Actions. Your choices for each app come back with it.
- An ordinary question or photo gives the model about half as much to read as in 0.9.1, so the first word comes sooner.
- Documents are read again. Aithra had stopped seeing most of a file when actions were on.
- Long chats keep the facts from their beginning, and later messages no longer start by reading the whole chat again.
- One message can no longer set the same reminder over and over. A second go of the same action waits for your tap.
- Alarms, timers, events and reminders use the day, time and length you said, and Aithra works out the date.
- The action that opened the clock screen is gone.
- A small card on a new chat asks for a GitHub star after two weeks. You can put it off once, or say no for good.
