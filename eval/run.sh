#!/bin/bash
# Runs the eval on one checkout of Aithra with the model on this computer.
#
#   AITHRA_EVAL_PYTHON=…/bin/python  a Python with litert-lm-api and pillow
#   AITHRA_EVAL_MODEL=…              gemma-4-E2B-it.litertlm
#   eval/run.sh LABEL [CHECKOUT]
#
# Optional: AITHRA_EVAL_BACKEND (cpu, gpu, gpu_fp32), AITHRA_EVAL_HALF (dev,
# held), AITHRA_EVAL_ONLY (case ids or categories, comma-separated),
# AITHRA_EVAL_ACTIONS=off, AITHRA_EVAL_OUT, FLUTTER, and for recall and ranking
# AITHRA_EVAL_EMBEDDER (embeddinggemma-300M-Q8_0.gguf) with
# AITHRA_EVAL_LLAMA_SERVER (llama.cpp's llama-server).
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
export AITHRA_EVAL_LABEL=${1:?a label for the results}
checkout=${2:-$here/..}
: "${AITHRA_EVAL_PYTHON:?}" "${AITHRA_EVAL_MODEL:?}"
export AITHRA_EVAL_ENGINE=$here/engine.py
export AITHRA_EVAL_BACKEND=${AITHRA_EVAL_BACKEND:-gpu_fp32}
export AITHRA_EVAL_CONTEXT=${AITHRA_EVAL_CONTEXT:-4096}
export AITHRA_EVAL_SEED=${AITHRA_EVAL_SEED:-7}
export AITHRA_EVAL_OUT=${AITHRA_EVAL_OUT:-$here/results}
# LiteRT-LM names its cache files after the model alone, so runs on different
# backends at the same time would write the same files: each has its own folder.
export AITHRA_EVAL_CACHE=${AITHRA_EVAL_CACHE:-$AITHRA_EVAL_OUT/cache}/$AITHRA_EVAL_BACKEND
mkdir -p "$AITHRA_EVAL_OUT" "$AITHRA_EVAL_CACHE"
rm -f "$AITHRA_EVAL_OUT/$AITHRA_EVAL_LABEL".{trace.jsonl,jsonl}
[ -d "$AITHRA_EVAL_OUT/pictures" ] ||
  "$AITHRA_EVAL_PYTHON" "$here/pictures.py" "$AITHRA_EVAL_OUT/pictures"
cd "$checkout"
"${FLUTTER:-flutter}" test --no-pub --concurrency=1 eval/run_test.dart
