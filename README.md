<div align="center">

<img src="docs/icon.png" width="112" alt="Aithra icon"/>

# Aithra: a private AI assistant that runs offline on your phone

**Chat, talk, ask about photos, documents and your own folders, and let it set alarms, add events or open apps, all on your Android phone.
No cloud, no account, and nothing you type ever leaves the device.**

[![Download APK](https://img.shields.io/github/v/release/MalicKAbdullah/aithra?label=Download%20APK&style=for-the-badge&color=C2410C)](https://github.com/MalicKAbdullah/aithra/releases/latest)
[![Offlyne store](https://img.shields.io/badge/Offlyne-store-FF9A5C?style=for-the-badge)](https://offlyne-store.vercel.app/aithra)
[![License: MIT](https://img.shields.io/badge/license-MIT-34d399?style=for-the-badge)](LICENSE)

</div>

Aithra runs a large language model **directly on your phone**: Google's Gemma 4, or any GGUF model you bring.
You download the model once, and from then on it works in flight mode. Your chats, photos, documents and
memories stay encrypted on the device. It's part of [Offlyne](https://offlyne-store.vercel.app), a family of
privacy-first apps that work without the internet.

## Why Aithra

- **Fully offline.** Your questions are answered on the phone's CPU, GPU or NPU. The only network access
  is a model download, which only happens when you tap it, and an update check that contacts GitHub only,
  sends nothing about you and can be switched off in Settings. You can also import the model from a file and
  never go online.
- **Fast.** On first launch, Aithra tests every way to run the model on your phone, checks each one gives
  correct answers, and keeps the fastest.
- **Bring your own model.** Import any `.gguf` (llama.cpp) or `.litertlm` (LiteRT-LM) file. Aithra checks the
  file, reads the model's details, warns you if it won't fit in your phone's memory, and sizes the context to
  the RAM you have free.
- **Private by design.** Every message, image, document and memory is encrypted with AES-256-GCM, under a key
  held in the Android Keystore. There's no account, no analytics and no cloud backup, and you can add an app lock.

## Speed on a real phone

Measured by Aithra's built-in benchmark on a **Google Pixel 8** (Tensor G3, 8 GB) running Gemma 4 E2B,
with a ~500-token prompt and 128 generated tokens:

| Backend | First word | Reading speed (prefill) | Writing speed (decode) | Peak RAM |
|---|---|---|---|---|
| **GPU (full precision)** ★ | **3.00 s** | **181 tok/s** | **11.2 tok/s** | 3.1 GB |
| CPU | 4.22 s | 119 tok/s | 9.7 tok/s | 1.8 GB |
| GPU (half precision) | 1.45 s | 367 tok/s | 15.0 tok/s | 2.4 GB |

★ The backend Aithra picked automatically: the fastest one that answered every check correctly, including a question at the end of a prompt as long as a chat sends. On this phone the half-precision GPU fails that check: past a few thousand tokens it scrambles digits ([LiteRT-LM issue 4001](https://github.com/google-ai-edge/LiteRT-LM/issues/4001)), so Aithra does not use it.
Every reply shows its own speed. To run the same benchmark on your phone and share the result as a card, open **Settings → Performance**.

## What it can do

| | |
|---|---|
| ⚡ **Actions** | "Wake me at 6:30", "add lunch with Sara on Friday", "text Mum I'm running late": Aithra sets alarms and timers, adds calendar events and reminders, drafts messages and emails, calls, opens apps and maps, and toggles the flashlight, volume and Do Not Disturb. Anything that changes something waits for your tap. You can switch each tool on or off, or all of it with one switch: Aithra then only answers. |
| 🧩 **Tools from other apps** | Apps can offer Aithra their own tools through an on-device protocol shaped like MCP. A provider is off until you enable it, and every call it handles waits for your tap. See [docs/tools.md](docs/tools.md) to build one. |
| 🟠 **Your phone's assistant** | Set Aithra as the default digital assistant, then long-press power in any app. It reads the screen, and the screenshot if you allow it, and answers about what you're looking at. |
| 📚 **Library** | Pick folders of PDFs, Word and text files. Aithra indexes them in the background, keeps the index encrypted, and answers with the exact file and page. |
| 💬 **Chat** | Replies stream as they're written, with formatted text, tables, code highlighting and LaTeX math. You can stop, regenerate, edit and branch a conversation, and copy a reply as Markdown or plain text. |
| 📊 **Charts and graphs** | Ask it to plot `sin(x)` or chart your numbers, and it draws bar, line, pie and scatter charts right in the reply. If the model gets the chart format wrong, Aithra asks it to fix the chart. You can copy the data straight into a spreadsheet. |
| 📄 **Documents** | Attach a PDF, Word or text file, or share one to Aithra. Answers cite the page they came from, like `[report.pdf · p.3]`, and scanned pages are read by the vision model. |
| 🖼️ **Photos** | Ask about a picture from your gallery or camera. Gemma 4 sees it on the device. |
| 🎙️ **Voice** | Dictate with live text, or have a hands-free voice conversation that you can interrupt mid-reply. There's also a Quick Settings tile. |
| 🧠 **Memory** | Aithra keeps a short profile of what matters to you, uses it only when a question depends on it, and recalls past chats by meaning. You can view, edit and delete every memory. |
| ✨ **Ask from anywhere** | Select text in any app and choose **Ask Aithra**, or share text, images and files to it. |
| 🎯 **Direct mode** | Frank, complete answers without the hedging, for adults who want them. |

## Models

| Model | Size | Runs on | Notes |
|---|---|---|---|
| Gemma 4 E2B | 2.6 GB | GPU / CPU | Recommended for most phones; understands images |
| Gemma 4 E4B | 3.7 GB | GPU / CPU | Smarter, for phones with more RAM; understands images |
| Gemma 3 1B (Tensor NPU) | 0.9 GB | Pixel 8 NPU | Experimental |
| Llama 3.2 1B / 3B, Qwen 3 1.7B / 4B, Qwen 3.5 2B, Phi-4 mini, SmolLM3 3B, Gemma 3 1B (GGUF) | 0.7–2.5 GB | CPU (llama.cpp) | Experimental |
| Your own `.gguf` / `.litertlm` | any | CPU / GPU | Import from a file |
| EmbeddingGemma 300M | 0.3 GB | CPU | Optional: powers memory across chats and document search |

The Models screen badges each model by how it fits your phone's memory and recommends one. Downloads come from pinned Hugging Face revisions and are checked against their SHA-256 hashes.

## Install

Download `aithra-<version>-arm64-v8a.apk` from the [latest release](https://github.com/MalicKAbdullah/aithra/releases/latest),
or get it from the [Offlyne store](https://offlyne-store.vercel.app/aithra). You need Android 12 or newer on an
arm64 phone, plus about 3 GB of free storage for the recommended model.

## Privacy

Aithra makes two kinds of network request: downloading a model file you chose, and an update check that asks
GitHub for the latest release when the app opens. The update check contacts GitHub only, sends nothing about
you, and can be switched off under Settings → Updates. Chats, images, documents
and their search index live in an encrypted SQLite database, and settings and memories are encrypted vault
files. Android cloud backup is turned off for the app.
Actions use Android's own apps through intents. Contacts, calendar and Do Not Disturb access are requested the first time a tool needs them. See the [privacy page](https://offlyne-store.vercel.app/aithra/privacy) for each permission and why it's needed.

## Under the hood

Aithra is built with Flutter and Kotlin. It uses [LiteRT-LM](https://github.com/google-ai-edge/LiteRT-LM) 0.19.1
for Gemma on the GPU, CPU and Tensor NPU, and [llama.cpp](https://github.com/ggml-org/llama.cpp) b11935 for GGUF
models (arm64 with dotprod and i8mm). The shared encryption and storage code comes from
[secure-suite-core](https://github.com/MalicKAbdullah/secure-suite-core).

```sh
flutter pub get
flutter build apk --release --target-platform android-arm64
```

Releases are built by `.github/workflows/release.yml` when a `v*` tag is pushed.

## License

[MIT](LICENSE)
