# Changelog

## 0.10.1

- On some phones the GPU's fast mode can mix up digits in long chats, photos and files, and Aithra's check could miss it. That mode must now copy five long numbers exactly before it is used.
- If your phone was using that mode, Aithra switches to an exact one straight away. Answers may come more slowly until the fast mode has passed the new check, and they stay that way if it fails.
- Aithra now picks the mode that finishes a whole answer soonest, reading and writing together, at the chat length your phone really uses. It measures this once for each model while the app is open and idle, and not while the phone is warm or in Battery Saver. You can chat meanwhile.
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
