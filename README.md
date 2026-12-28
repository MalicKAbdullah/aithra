<div align="center">

<img src="docs/icon.png" alt="Aithra icon" width="96">

# Aithra

A private AI assistant that lives on your phone. Talk to it, ask about your photos and documents, and let it help with everyday tasks.

[![Latest release](https://img.shields.io/github/v/release/MalicKAbdullah/aithra)](https://github.com/MalicKAbdullah/aithra/releases/latest)
[![MIT licence](https://img.shields.io/github/license/MalicKAbdullah/aithra)](LICENSE)
[Aithra on the Offlyne store](https://offlyne-store.vercel.app/aithra)

</div>

<table>
  <tr>
    <td width="33%"><img src="docs/pictures/1.webp" alt="Aithra: Your own assistant, on your phone" width="100%"></td>
    <td width="33%"><img src="docs/pictures/2.webp" alt="Aithra: Show it a photo and ask" width="100%"></td>
    <td width="33%"><img src="docs/pictures/3.webp" alt="Aithra: Get answers from your PDFs" width="100%"></td>
  </tr>
</table>

Aithra is a free, open-source AI assistant for Android. Ask it to plan the week, explain something, read a photo or a PDF, or set an alarm. The answers are worked out on your phone, so your chats stay there and it works without internet once it is set up. It is slower than the big online assistants and gets more things wrong.

## Features

- **Everyday questions**: plan, write, explain and compare. Answers come with lists, tables, formulas and code where they help, and you can edit a question or ask for another answer.
- **Photos**: ask about a picture from your gallery or camera.
- **Documents**: attach a PDF, Word or text file and ask about it. Answers can point to the page they came from.
- **Library**: pick folders of documents and ask across all of them.
- **Charts**: give it your numbers and get a bar, line, pie or scatter chart you can save as an image.
- **Memory**: ask it to remember something and it can use it in later chats. You can see, add, edit and delete every line.
- **Small jobs**: alarms, timers, calendar events, reminders, messages, calls and more. This starts switched off, and you can make each action ask first.
- **Voice**: dictate a message, or talk hands free and interrupt when you like.
- **From any app**: select text and choose Ask Aithra, share a file to it, or make it the assistant that opens with the power button.
- **App lock**: open your chats with a password or fingerprint.

<table>
  <tr>
    <td width="33%"><img src="docs/pictures/4.webp" alt="Aithra: Turn your numbers into a chart" width="100%"></td>
    <td width="33%"><img src="docs/pictures/5.webp" alt="Aithra: Tell it what to remember" width="100%"></td>
    <td width="33%"><img src="docs/pictures/6.webp" alt="Aithra: Let it handle the small jobs" width="100%"></td>
  </tr>
</table>

## Install

1. Check that your phone has Android 12 or newer, a 64-bit processor and about 3 GB of free space.
2. On your phone, open the [latest release](https://github.com/MalicKAbdullah/aithra/releases/latest).
3. Under Assets, download the file ending in `arm64-v8a.apk`.
4. Open the downloaded file. Android says your browser is not allowed to install unknown apps. Tap Settings, allow it, go back and tap Install.
5. Google Play Protect may warn about an app it has not seen or ask to scan it. The source for this app is in this repository if you want to check it first.
6. Open Aithra and let it download its AI model. The recommended one is about 2.6 GB, so use Wi-Fi. You can also add a model from a file.
7. Aithra tells you when a new version is out. Tap the card to download it, then confirm the install. You can switch the check off in Settings.

## Privacy and permissions

Your chats, the photos in them and the index of your documents are encrypted on the phone with AES-256-GCM, under a key kept in Android Keystore. Memories and settings are encrypted files. Files in your Library folders stay where they are. Android's cloud backup is turned off for Aithra.

Network requests:

- A model is downloaded from Hugging Face only when you tap Download. Nothing about you or your chats is sent.
- When the app opens it asks `api.github.com` for the latest version. You can switch this off.
- It downloads an update only when you tap to update.

When Aithra does something on your phone, the app that carries it out gets what it needs, such as the title and time of an event. Speech is turned into text by your phone's on-device recogniser where it has one. Otherwise Aithra uses Android's default recogniser and asks it to work offline, and that service has its own privacy policy.

There are no accounts, ads, analytics or crash reporting.

| Permission | Why | Optional |
| --- | --- | --- |
| Internet, network state | Model downloads and updates | Used only for those |
| Install packages | Hand a downloaded update to Android's installer | Used only when you update |
| Microphone | Dictation, voice mode and voice notes | Yes |
| Calendar | Find, add and change events | Yes |
| Contacts | Find the person you name | Yes |
| Phone calls | Call from a card you tap. Without it the dialer opens | Yes |
| Send SMS | Send a text from a card you tap. Without it Messages opens | Yes |
| Set alarms | Ask the clock app for an alarm or timer | Used only for that |
| Exact alarms | Show Aithra's reminders on time | Yes |
| Run at boot | Set reminders again after a restart | No |
| Modify system settings | Change screen brightness | Yes |
| Do Not Disturb access | Switch Do Not Disturb | Yes |
| Notification access | Control what is playing. It does not read notifications | Yes |
| Notifications | Downloads, replies and reminders | Yes |
| Foreground service, wake lock | Finish a download or a reply in the background | No |
| Reorder tasks | Take you back to the app you asked from | No |
| Biometrics, fingerprint | App lock | Yes |
| Aithra's own tool permission | Let only Aithra use the tools other apps offer it | No |
| Shared storage | Added by a library that opens a downloaded update. The app never asks for it | Never requested |

## Limits

- It can be wrong, misread a request, pick the wrong action or miss something you asked it to remember. Check anything that matters.
- It does not search the web, and it knows nothing newer than its model.
- It is slower than online assistants. On a cool Google Pixel 8 the first word came after about 1 second in a short chat, and after about 4 for a PDF or a photo. A warm or older phone takes longer.
- Larger models need more memory. Models other than Gemma 4 are experimental and cannot read photos.
- There is no backup or sync, so a new phone starts empty.
- Android only.

## Questions

### Is Aithra free?

Yes. It is free, open source under the MIT licence, and has no ads or paid tier.

### Does Aithra work offline?

Yes, once a model is on the phone. Only model downloads and update checks need a connection.

### Will it do things without asking me?

Only if you let it. Acting on the phone starts switched off. Once it is on, most actions run as soon as you ask, while a call or a text waits for you to finish it. In Settings, under Linked apps, you can make every action ask first or switch some of them off.

### Is it as clever as the big online assistants?

No. It is slower, gets more things wrong and cannot look anything up. It suits everyday questions and things you would rather keep to yourself.

### Can I use another model?

Yes. Pick one from the list in the app, or bring your own `.gguf` or `.litertlm` file. Aithra tells you when a model is too big for your phone. The models have their own licences.

## Build from source

You need Flutter 3.41.3 and the Android SDK.

```sh
git clone https://github.com/MalicKAbdullah/aithra.git
cd aithra
flutter pub get
flutter test
flutter build apk --release --target-platform android-arm64
```

[How it works](docs/how-it-works.md) covers the models, the speed measurements and the design. [Tools](docs/tools.md) shows how another app can offer Aithra tools of its own.

## More from Offlyne

- [OpenLock](https://offlyne-store.vercel.app/openlock): Keeps your private apps private. Lock any app with a PIN or fingerprint, keep its notifications private and choose when it locks.
- [Tessera](https://offlyne-store.vercel.app/tessera): Beautiful widgets for your home screen, from clocks and weather to battery and calendar, styled the way you like.
- [Vaultly](https://offlyne-store.vercel.app/vaultly): One safe place for your passwords, passkeys, cards and two-factor codes, ready to fill in when you sign in.
- [Budgetly](https://offlyne-store.vercel.app/budgetly): A complete picture of your money: spending, budgets, accounts and what you share with friends, all in one place.
- [Reflect](https://offlyne-store.vercel.app/reflect): A private journal for your thoughts, photos and moods over time.
- [Ledgerly](https://offlyne-store.vercel.app/ledgerly): Helps freelancers send invoices, follow payments and see what they earn.
- [DoseWise](https://offlyne-store.vercel.app/dosewise): Medication reminders for you and the people you care for.

## Licence

[MIT](LICENSE), copyright 2026 Abdullah Malik.
