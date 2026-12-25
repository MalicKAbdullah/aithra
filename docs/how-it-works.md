# How Aithra works

Aithra is a Flutter and Kotlin app. It runs models with [LiteRT-LM](https://github.com/google-ai-edge/LiteRT-LM) 0.20.1 (Gemma, on GPU, CPU or Tensor NPU) and [llama.cpp](https://github.com/ggml-org/llama.cpp) b11935 (GGUF, arm64 with dotprod and i8mm). Encryption and storage code comes from [secure-suite-core](https://github.com/MalicKAbdullah/secure-suite-core).

## Picking a backend

On first launch Aithra tries each way of running the model on the phone, checks that the answers are correct, including a question at the end of a prompt as long as a chat sends, and keeps the fastest that passes. The benchmark can be run again under Settings, Performance, and shared as a card.

## Measured speed

Measured by the built-in benchmark on a Google Pixel 8 (Tensor G3, 8 GB) running Gemma 4 E2B, with a prompt of about 500 tokens and 128 generated tokens:

| Backend | First word | Reading speed (prefill) | Writing speed (decode) | Peak RAM |
| --- | --- | --- | --- | --- |
| GPU, full precision (picked) | 3.00 s | 181 tok/s | 11.2 tok/s | 3.1 GB |
| CPU | 4.22 s | 119 tok/s | 9.7 tok/s | 1.8 GB |
| GPU, half precision | 1.45 s | 367 tok/s | 15.0 tok/s | 2.4 GB |

On this phone the half-precision GPU fails the correctness check: past a few thousand tokens it scrambles digits ([LiteRT-LM issue 4001](https://github.com/google-ai-edge/LiteRT-LM/issues/4001)), so Aithra does not use it.

## Models

| Model | Size | Runs on | Notes |
| --- | --- | --- | --- |
| Gemma 4 E2B | 2.6 GB | GPU or CPU | Reads images |
| Gemma 4 E4B | 3.7 GB | GPU or CPU | Reads images, needs more RAM |
| Gemma 3 1B (Tensor NPU) | 0.9 GB | Pixel 8 NPU | Experimental |
| Llama 3.2 1B and 3B, Qwen 3 1.7B and 4B, Qwen 3.5 2B, Phi-4 mini, SmolLM3 3B, Gemma 3 1B (GGUF) | 0.7 to 2.5 GB | CPU | Experimental |
| Your own `.gguf` or `.litertlm` | any | CPU or GPU | Imported from a file |
| EmbeddingGemma 300M | 0.3 GB | CPU | Optional, for memory across chats and search by meaning |

Catalog downloads come from pinned Hugging Face revisions and are checked against SHA-256 hashes. Imported files are inspected, and the context size follows the free memory.

## Actions

The model calls tools described by a name and a JSON Schema. Each linked app is set to Auto, Ask first or Off. Built-in apps default to Auto. Apps from other developers are off until you enable them and then ask first. See [tools](tools.md).

## Documents and library

PDF, Word (`.docx`) and text files are read on the phone, and answers cite the page. Scanned pages are read by the vision model. Library folders are indexed in the background and the index is encrypted; the files stay where they are.

## Storage

Chats live in a SQLite database with message text, titles, summaries, drafts, action records and attached photos encrypted with AES-256-GCM. Settings and memories are encrypted files. Android cloud backup and device transfer are disabled.

## Releases

`.github/workflows/release.yml` builds the arm64 APK when a `v*` tag is pushed.
