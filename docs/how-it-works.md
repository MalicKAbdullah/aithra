# How Aithra works

Aithra is a Flutter app with a Kotlin engine service. It runs the model on the phone with [LiteRT-LM](https://github.com/google-ai-edge/LiteRT-LM) 0.20.1 for Gemma (GPU, CPU and the Tensor NPU) and [llama.cpp](https://github.com/ggml-org/llama.cpp) b11935 for GGUF files (CPU, arm64 with dotprod and i8mm). Encryption and storage come from [secure-suite-core](https://github.com/MalicKAbdullah/secure-suite-core).

## Models

| Model | Size | Runs on | Notes |
|---|---|---|---|
| Gemma 4 E2B | 2.6 GB | GPU, CPU | Recommended for most phones. Reads photos |
| Gemma 4 E4B | 3.7 GB | GPU, CPU | For phones with more memory. Reads photos |
| Gemma 3 1B (Tensor NPU) | 0.9 GB | Pixel 8 NPU | Experimental |
| Llama 3.2 1B and 3B, Qwen 3 1.7B and 4B, Qwen 3.5 2B, Phi-4 mini, SmolLM3 3B, Gemma 3 1B (GGUF) | 0.7 to 2.5 GB | CPU | Experimental |
| Your own `.gguf` or `.litertlm` | any | CPU, GPU | Added from a file |
| EmbeddingGemma 300M | 0.3 GB | CPU | Optional. Powers memory across chats and document search |

The Models screen marks how each model fits the phone's memory and recommends one. Downloads come from pinned Hugging Face revisions and are checked against their SHA-256 hashes. A model you add is read and checked, and the context is sized to the free memory.

## Choosing how to run it

On first launch Aithra tests the ways a model can run on the phone, checks that each answers correctly, and keeps the one that finishes a whole reply soonest. A half-precision GPU mode must also copy five long numbers exactly at the end of a long prompt. On some phones that mode scrambles digits ([LiteRT-LM issue 4001](https://github.com/google-ai-edge/LiteRT-LM/issues/4001)), and then Aithra does not use it.

Most phones answer on the CPU. The GPU then reads photos where it has proved exact and quicker.

Measured on a cool Google Pixel 8 (Tensor G3, 8 GB) on 28 December 2026 with Gemma 4 E2B on the CPU, in a test app that runs the model the way 0.10.1 does, with a 4,096-token context. Each time is the median of two:

| Question | First word | Whole reply |
|---|---|---|
| Short chat | 0.9 s | 2.3 s |
| About a PDF | 3.4 s | 5.0 s |
| About a photo | 3.8 s | 8.9 s |
| An answer of about 120 words | 0.8 s | 8.4 s |

The app used 2.3 GB of memory. A warm phone is slower.

Settings, then Performance, runs Aithra's own speed test on your phone and shares the result as a card. The speed line under each reply can be switched off in Settings.

## Storage

Chats, photos in them, documents and their search index are in an encrypted SQLite database. Settings and memories are encrypted vault files. The keys are held in Android Keystore. Android cloud backup is off.

## Charts

The model writes a small chart description and Aithra draws it. When the description cannot be drawn, Aithra asks the model to correct it.

## Memory

After a reply, the model decides whether your message said something lasting about you or asked to be remembered. That goes into a short profile you can read, edit and delete. New chats use it only when the question depends on it.

## Acting on the phone

[Tools](tools.md) describes how actions run, what their cards say, and how another app can offer tools of its own. While Act on your phone is off, the model is not told of any tool.

## Direct mode

Direct mode gives frank, complete answers without warnings and disclaimers. It is off until you turn it on, for one chat or for all new ones.

## Testing

[The harness](harness.md) runs the real model against fixed questions on a computer. [The phone check](phone-check.md) and [the Pixel run](pixel-run.md) test an installed build on a phone.
