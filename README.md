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
    <td width="33%"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/1-dark.webp"><img src="docs/screenshots/1-light.webp" alt="A chat where Aithra set an alarm and added a calendar event, shown as action cards." width="100%"></picture></td>
    <td width="33%"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/2-dark.webp"><img src="docs/screenshots/2-light.webp" alt="A photo of ingredients on a table with Aithra suggesting a vegetarian dish." width="100%"></picture></td>
    <td width="33%"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/3-dark.webp"><img src="docs/screenshots/3-light.webp" alt="An answer about the coach time that cites the file and page it came from." width="100%"></picture></td>
  </tr>
  <tr>
    <td align="center">Ask it to act</td>
    <td align="center">Ask about a photo</td>
    <td align="center">Answers from your files</td>
  </tr>
</table>

Aithra is a free, open-source AI assistant for Android. Once it is set up, your chats stay on your phone and it answers without internet. It needs a fairly recent phone, and it is slower and less capable than the large online assistants.

## Features

- **Chat**: ask questions and get answers, even without internet.
- **Photos**: show it a picture and ask about it.
- **Documents**: ask about your PDF, Word and text files.
- **Voice**: talk to it and hear the answers.
- **Everyday tasks**: set alarms, add calendar events and draft messages.
- **Phone assistant**: set it as your assistant and ask about what is on your screen.
- **Memory**: it can remember things about you, and you can see and delete them.
- **Charts**: ask for a chart of your numbers.
- **Your choice of model**: use a suggested one or bring your own.
- **Lock**: keep your chats behind an optional app lock.

<table>
  <tr>
    <td width="33%"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/4-dark.webp"><img src="docs/screenshots/4-light.webp" alt="A bar chart of monthly rainfall drawn inside a chat reply." width="100%"></picture></td>
    <td width="33%"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/5-dark.webp"><img src="docs/screenshots/5-light.webp" alt="The model list with Gemma 4 and other models, their sizes and whether they fit the phone." width="100%"></picture></td>
    <td width="33%"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/6-dark.webp"><img src="docs/screenshots/6-light.webp" alt="Things Aithra remembers about the user, each of which can be edited or deleted." width="100%"></picture></td>
  </tr>
  <tr>
    <td align="center">Charts in the reply</td>
    <td align="center">Pick a model</td>
    <td align="center">Memory you can edit</td>
  </tr>
</table>

## Install

1. On your phone, open the [latest release](https://github.com/MalicKAbdullah/aithra/releases/latest).
2. Under Assets, download the file named `aithra-<version>-arm64-v8a.apk`. It needs Android 12 or newer on an arm64 phone.
3. Open the downloaded file. Android says your browser is not allowed to install unknown apps. Tap Settings, allow it, go back and tap Install.
4. Google Play Protect may warn about an app it has not seen or ask to scan it. The source for this app is in this repository if you want to check it first.
5. Open Aithra and download a model, or import one from a file. Gemma 4 E2B is a 2.6 GB download, so use Wi-Fi and keep about 3 GB free.
6. The app tells you when a new version is out. Tap the card to download it, then confirm the install. You can switch the check off in Settings.

## Privacy and permissions

Chats, attached photos, memories, the folder index and settings stay on the phone. Chats and the index are encrypted with AES-256-GCM under a key in Android Keystore. Android cloud backup is switched off.

When an action runs, the Android app that carries it out receives what it needs, such as an event title and time. A tool from another app is off until you enable it. Speech is recognised by your phone's on-device recognizer where it has one. Otherwise Aithra uses the default Android recognizer and asks it to work offline, and that service follows its own privacy policy.

Network requests:

- A model is downloaded from Hugging Face only when you tap Download. You can import a file instead.
- The app asks `api.github.com` for the latest version when it opens. You can switch this off in Settings.
- It downloads an update from GitHub only when you tap to update.

There are no accounts, ads, analytics or crash reporting.

| Permission | Why | Optional |
| --- | --- | --- |
| Internet | Model downloads, update check and download | Used only for those |
| Network state | Check the connection for downloads | No |
| Microphone | Dictation, voice mode and voice notes | Yes |
| Calendar, read and write | Find, add and change events | Yes |
| Contacts | Find the person you name | Yes |
| Phone calls | Call from a card you tap. Without it the dialer opens | Yes |
| Send SMS | Send a text from a card you tap while Aithra is your assistant. Without it Messages opens | Yes |
| Set alarms | Ask the clock app to set an alarm or timer | No |
| Exact alarms | Fire Aithra's reminders on time | Yes |
| Run at boot | Set reminders again after a restart | No |
| Modify system settings | Change screen brightness | Yes |
| Do Not Disturb access | Switch Do Not Disturb | Yes |
| Notification access | Control what is playing. It does not read notifications | Yes |
| Notifications | Downloads, replies and reminders | Yes |
| Foreground service, wake lock | Keep a download or reply running in the background | No |
| Reorder tasks | Return you to the app you asked from | No |
| Biometrics, fingerprint | App lock | Yes |
| Aithra's own tool permission | Only let Aithra call other apps' tool services | No |
| Install packages | Hand a downloaded update to Android's installer | Used only when you update |
| Shared storage | Added to the app by a library that opens a downloaded update. The app never asks for it | Not requested |

## Limits

- It needs Android 12 or newer on a 64-bit ARM phone. There is no iPhone release.
- By default, actions such as alarms and calendar events run as soon as you ask. Turn off Run without asking to approve each one.
- A small model can be wrong, misread a request or pick the wrong action. Check important answers and actions.
- It does not search the web and knows nothing newer than its model.
- Speed depends on the phone. The first word takes seconds, and the larger models need more memory.
- GGUF models in the catalog are marked experimental and run on the CPU. Only Gemma 4 in the catalog reads photos.
- There is no cloud backup or sync. A new phone starts empty.

## Questions

### Does Aithra work without internet?

Yes, once a model is on the phone. Model downloads and update checks are the only things that need a connection.

### How fast is it?

On a Google Pixel 8 with 8 GB of memory, Gemma 4 E2B on the full-precision GPU wrote 11.2 tokens a second, with the first word after 3.00 seconds, in the built-in benchmark with a prompt of about 500 tokens and 128 generated tokens. Other phones differ.

### Will it act without asking me?

By default, yes for most built-in actions. Calls and texts stop at the dialer or Messages for you to finish. You can switch Run without asking off in Settings, Linked apps.

### Which models can I use?

Gemma 4 E2B or E4B, a set of small GGUF models from the catalog, or your own `.gguf` or `.litertlm` file.

### Is Aithra free?

Yes. It is free, open source under the MIT licence, and has no ads or paid tier. The models have their own licences.

## Build from source

You need Flutter 3.41.3 and the Android SDK, with the NDK and CMake for the native engine.

```sh
git clone https://github.com/MalicKAbdullah/aithra.git
cd aithra
flutter pub get
flutter test
flutter build apk --release --target-platform android-arm64
```

Without `android/key.properties` the release build is signed with your debug key, so it cannot update an installed copy from GitHub.

[How it works](docs/how-it-works.md) describes the design.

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
