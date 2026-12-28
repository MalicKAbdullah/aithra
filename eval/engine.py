"""LiteRT-LM on this computer, answering the requests Aithra's Kotlin engine
answers on a phone.

Reads one JSON request per line on stdin and writes JSON lines on stdout:
`token` events while a reply streams, then one `result` or `error` carrying
the request's `id`. It mirrors `LiteRtEngine.kt`: one chat state,
kept or prepared, and a call the runtime cannot parse kept out of the
text. Every generation is also appended to the trace file with the exact
prompt and its token count by part.
"""

from __future__ import annotations

import atexit
import json
import os
import resource
import secrets
import socket
import subprocess
import sys
import time
import urllib.request

import litert_lm as lm
from litert_lm.interfaces import (
    CPU,
    GPU,
    ConstrainedDecodingConfig,
    ResponseFormat,
    SamplerConfig,
    ThinkingConfig,
    Tool,
)

CALL_OPEN = "<|tool_call>"

# Embedder.DIMS
EMBEDDING_DIMS = 256


def unparsed_call(error):
    """The call in the engine's message that it could not be parsed."""
    _, found, rest = error.partition("full response: ")
    at = rest.find(CALL_OPEN)
    return rest[at:].split("\nerror:", 1)[0] if found and at >= 0 else None


class DeclaredTool(Tool):
    """A declaration only: the app runs the calls."""

    def __init__(self, declaration):
        self._declaration = {"type": "function", "function": declaration}

    def get_tool_description(self):
        return self._declaration

    def execute(self, param):
        raise NotImplementedError("Tool calls are run by the app")


def message(turn):
    role = turn["role"]
    if role == "tool":
        return {
            "role": "tool",
            "content": [
                {
                    "type": "tool_response",
                    "name": r["name"],
                    "response": {k: r[k] for k in ("result", "error") if k in r},
                }
                for r in turn["toolResults"]
            ],
        }
    text = turn["text"]
    if turn.get("context"):
        text = f"{turn['context']}\n\n{text}"
    content = [
        {"type": "image", "blob": image} for image in turn.get("images", [])
    ]
    calls = turn.get("toolCalls") or []
    if text or not calls:
        content.append({"type": "text", "text": text})
    out = {"role": "assistant" if role == "model" else role, "content": content}
    if calls:
        out["tool_calls"] = [
            {
                "type": "function",
                "function": {"name": c["name"], "arguments": c["arguments"]},
            }
            for c in calls
        ]
    return out


def identity(turn):
    """What makes a processed turn the same one: `ConversationCache.sameTurn`."""
    text = turn["text"].strip() if turn["role"] == "model" else turn["text"]
    return (
        turn["role"],
        text,
        tuple(turn.get("images", [])),
        tuple(c["name"] for c in turn.get("toolCalls") or []),
        json.dumps(turn.get("toolResults") or []),
    )


class EmbeddingServer:
    def __init__(self, model):
        with socket.socket() as free:
            free.bind(("127.0.0.1", 0))
            self._url = f"http://127.0.0.1:{free.getsockname()[1]}"
        port = self._url.rsplit(":", 1)[1]
        self._process = subprocess.Popen(
            [os.environ["AITHRA_EVAL_LLAMA_SERVER"], "-m", model, "--embedding",
             "--host", "127.0.0.1", "--port", port, "-ub", "2048", "-b", "2048"],
            stdout=sys.stderr, stderr=sys.stderr,
        )
        atexit.register(self._process.terminate)
        while True:
            try:
                urllib.request.urlopen(f"{self._url}/health").close()
                return
            except OSError:
                if self._process.poll() is not None:
                    raise RuntimeError("llama-server ended while starting")
                time.sleep(0.2)

    def embed(self, texts):
        request = urllib.request.Request(
            f"{self._url}/v1/embeddings",
            json.dumps({"input": texts}).encode(),
            {"Content-Type": "application/json"},
        )
        with urllib.request.urlopen(request) as reply:
            data = json.load(reply)["data"]
        return [d["embedding"] for d in sorted(data, key=lambda d: d["index"])]


class Engine:
    def __init__(self, emit, trace, seed):
        self._emit = emit
        self._trace = trace
        self._seed = seed
        self._engine = None
        self._embedder = None
        self._kept = None
        self._held = None

    def load(self, r):
        self.unload()
        backend = r["backend"]
        make = (lambda: CPU(thread_count=r.get("threads"))) if backend == "cpu" else GPU
        options = {}
        if backend == "gpu_fp32":
            options["activation_data_type"] = lm.ActivationDataType.FLOAT32
        start = time.perf_counter()
        self._engine = lm.Engine(
            r["path"],
            backend=make(),
            vision_backend=make() if r["vision"] else None,
            max_num_tokens=r["maxTokens"],
            cache_dir=r["cacheDir"],
            enable_benchmark=True,
            **options,
        )
        return {
            "loadMs": (time.perf_counter() - start) * 1000,
            "contextSize": r["contextSize"],
        }

    def unload(self):
        for held in [self._kept, self._held]:
            if held:
                held["conversation"].close()
        self._kept = self._held = None
        if self._engine:
            self._engine.close()
            self._engine = None
        return {}

    def _opened_with(self, r):
        return json.dumps(
            [r["temperature"], r["topK"], r["topP"], r.get("tools"), bool(r.get("schema"))]
        )

    def _open(self, prefix, r):
        greedy = r["temperature"] <= 0
        sampler = (
            SamplerConfig(top_k=1, top_p=1.0, temperature=1.0, seed=0)
            if greedy
            else SamplerConfig(
                top_k=r["topK"],
                top_p=r["topP"],
                temperature=r["temperature"],
                seed=self._seed if self._seed is not None else secrets.randbits(31),
            )
        )
        options = {}
        if r.get("schema"):
            options["constrained_decoding_config"] = ConstrainedDecodingConfig(
                enable=True,
                provider=lm.LiteRtLmConstraintProviderType.LL_GUIDANCE,
            )
        return self._engine.create_conversation(
            messages=[message(t) for t in prefix],
            tools=[DeclaredTool(d) for d in json.loads(r["tools"])] if r.get("tools") else None,
            automatic_tool_calling=False,
            sampler_config=sampler,
            **options,
        )

    def prepare(self, r):
        """The turns a chat's next reply will start from."""
        key = self._key(r["turns"], r)
        if r.get("reuse", True) and self._kept and self._kept["key"] == key:
            return {}
        self._drop_kept()
        self._kept = {"conversation": self._open(r["turns"], r), "key": key}
        return {}

    def _drop_kept(self):
        if self._kept:
            self._kept["conversation"].close()
        self._kept = None

    def _key(self, prefix, r):
        return (tuple(identity(t) for t in prefix), self._opened_with(r))

    def generate(self, r):
        turns = r["turns"]
        prefix, last = turns[:-1], turns[-1]
        keep = r.get("keepContext") and not r.get("thinking")
        key = self._key(prefix, r)
        conversation, reused, opening = None, 0, 0
        if keep and not r.get("reuse", True):
            self._drop_kept()
        if keep and self._kept and self._kept["key"] == key:
            conversation = self._kept["conversation"]
            reused = conversation.token_count
            self._kept = None
        elif r.get("holdOpening") and len(prefix) == 1:
            if not self._held or self._held["key"] != key:
                if self._held:
                    self._held["conversation"].close()
                self._held = {"conversation": self._open(prefix, r), "key": key, "tokens": None}
            conversation = self._held["conversation"].clone()
            opening = self._held["tokens"]
        if conversation is None:
            conversation = self._open(prefix, r)
        if keep:
            self._drop_kept()

        options = {}
        if r.get("maxTokens"):
            options["max_output_tokens"] = r["maxTokens"]
        if r.get("thinking"):
            options["thinking_config"] = ThinkingConfig(enable_thinking=True)
        if r.get("schema"):
            options["response_format"] = ResponseFormat.json(r["schema"])

        text, calls, unreadable = "", [], None
        first = None
        start = time.perf_counter()
        chunks = iter(conversation.send_message_async(message(last), **options))
        while True:
            try:
                chunk = next(chunks, None)
            except RuntimeError as e:
                # The engine ends a reply whose call it cannot parse with an
                # error, and the call is in its message alone.
                unreadable = unparsed_call(str(e))
                if unreadable is None:
                    raise
                break
            if chunk is None:
                break
            if first is None:
                first = time.perf_counter()
            piece = "".join(
                c["text"] for c in chunk.get("content") or [] if c.get("type") == "text"
            )
            calls += [
                {"name": c["function"]["name"], "arguments": c["function"]["arguments"]}
                for c in chunk.get("tool_calls") or []
            ]
            if unreadable is None and CALL_OPEN in piece:
                piece, rest = piece.split(CALL_OPEN, 1)
                unreadable = CALL_OPEN + rest
            elif unreadable is not None:
                unreadable += piece
                piece = ""
            if piece:
                text += piece
                self._emit({"event": "token", "requestId": r["requestId"], "text": piece})
        end = time.perf_counter()
        info = conversation.get_benchmark_info()
        total = conversation.token_count
        if keep and unreadable is None:
            said = text.strip() or calls
            processed = [*turns, {"role": "model", "text": text, "toolCalls": calls}] if said else turns
            self._kept = {"conversation": conversation, "key": self._key(processed, r)}
        else:
            conversation.close()

        decoded = info.last_decode_token_count
        prefilled = total - decoded - reused
        if r.get("holdOpening") and len(prefix) == 1:
            # This runtime's Python API processes an opening with the first
            # message after it, so a copy of the held one processes it again.
            # On Android it is processed once (prefillPrefaceOnInit): the
            # tokens a repeat would find there are counted as reused.
            if opening is None:
                self._held["tokens"] = self._opening_tokens(r)
            else:
                reused, prefilled = opening, prefilled - opening
        result = {
            "text": text,
            "toolCalls": calls,
            "unreadableCalls": [unreadable] if unreadable else [],
            "promptTokens": prefilled,
            "prefillMs": _ms(info.last_prefill_token_count, info.last_prefill_tokens_per_second),
            "ttftMs": (first - start) * 1000 if first else None,
            "decodeTokens": decoded,
            "decodeMs": _ms(decoded, info.last_decode_tokens_per_second),
            "contextTokens": total,
            "reusedTokens": reused,
            "cancelled": False,
            "contextFull": False,
        }
        self._record(r, result, (end - start) * 1000)
        return result

    def _opening_tokens(self, r):
        system = r["turns"][0]["text"]
        return sum(len(self._engine.tokenize(t)) for t in [system, r.get("tools") or ""] if t)

    def _record(self, r, result, total_ms):
        turns = r["turns"]
        count = lambda s: len(self._engine.tokenize(s)) if s else 0
        system = "".join(t["text"] for t in turns if t["role"] == "system")
        parts = {
            "system": count(system),
            "history": sum(count(t["text"]) for t in turns[:-1] if t["role"] != "system"),
            "context": sum(count(t.get("context") or "") for t in turns),
            "message": count(turns[-1]["text"]),
            "toolDeclarations": count(r.get("tools") or ""),
        }
        images = sum(len(t.get("images", [])) for t in turns)
        self._trace.write(
            json.dumps(
                {
                    "tag": r.get("tag"),
                    "background": r.get("background", False),
                    "kept": bool(r.get("keepContext")),
                    "holdOpening": bool(r.get("holdOpening")),
                    "temperature": r["temperature"],
                    "parts": parts,
                    "images": images,
                    "turns": [
                        {**t, "images": len(t.get("images", []))} for t in turns
                    ],
                    "tools": r.get("tools"),
                    "schema": r.get("schema"),
                    "result": result,
                    "totalMs": total_ms,
                    "peakRssMb": resource.getrusage(resource.RUSAGE_SELF).ru_maxrss / 1048576,
                },
                ensure_ascii=False,
            )
            + "\n"
        )
        self._trace.flush()

    def embed(self, r):
        """EmbeddingGemma as Embedder.kt runs it (llama.cpp), for recall and
        ranking. The server is llama.cpp's own, on a port of this computer."""
        if self._embedder is None:
            self._embedder = EmbeddingServer(r["path"])
        prompt = "task: search result | query: {}" if r["query"] else "title: none | text: {}"
        out = []
        for v in self._embedder.embed([prompt.format(t) for t in r["texts"]]):
            v = v[:EMBEDDING_DIMS]
            norm = sum(x * x for x in v) ** 0.5
            out.append([x / norm for x in v])
        return {"vectors": out}

    def tokens(self, r):
        return {"counts": [len(self._engine.tokenize(t)) if t else 0 for t in r["texts"]]}


def _ms(tokens, per_second):
    return tokens / per_second * 1000 if tokens > 0 and per_second > 0 else None


def main():
    trace_path = sys.argv[1]
    seed = int(sys.argv[2]) if len(sys.argv) > 2 else None
    out = sys.stdout
    sys.stdout = sys.stderr

    def emit(event):
        out.write(json.dumps(event, ensure_ascii=False) + "\n")
        out.flush()

    with open(trace_path, "a", encoding="utf-8") as trace:
        engine = Engine(emit, trace, seed)
        for line in sys.stdin:
            r = json.loads(line)
            try:
                handler = getattr(engine, r["op"])
                emit({"event": "result", "id": r["id"], "value": handler(r)})
            except Exception as e:  # The app shows an engine's error; so does the eval.
                emit({"event": "error", "id": r["id"], "message": f"{type(e).__name__}: {e}"})
        engine.unload()


if __name__ == "__main__":
    main()
