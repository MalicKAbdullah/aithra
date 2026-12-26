"""Whether a model file reads long prompts exactly on a backend.

    python precision.py MODEL BACKEND CACHE_DIR [PICTURE]

BACKEND is gpu (16-bit activations) or gpu_fp32 or cpu. A list of numbered
codes fills the prompt to several lengths; the model copies codes from its
start, middle and end. With PICTURE (eval/pictures.py's invoice) it also reads
the invoice number behind each length of text.
"""

import base64
import json
import random
import re
import sys

import litert_lm as lm
from litert_lm.interfaces import CPU, GPU, SamplerConfig

LENGTHS = [700, 1500, 1900, 2300, 3000, 3700]


def main():
    path, backend, cache = sys.argv[1:4]
    picture = base64.b64encode(open(sys.argv[4], "rb").read()).decode() if len(sys.argv) > 4 else None
    make = CPU if backend == "cpu" else GPU
    options = {"activation_data_type": lm.ActivationDataType.FLOAT32} if backend == "gpu_fp32" else {}
    engine = lm.Engine(path, backend=make(), vision_backend=make() if picture else None,
                       max_num_tokens=4096, cache_dir=cache, enable_benchmark=True, **options)
    greedy = SamplerConfig(top_k=1, top_p=1.0, temperature=1.0, seed=0)
    rng = random.Random(5)

    def ask(content):
        conversation = engine.create_conversation(sampler_config=greedy)
        text = "".join(
            c.get("text", "")
            for chunk in conversation.send_message_async({"role": "user", "content": content}, max_output_tokens=120)
            for c in chunk.get("content") or []
        )
        info = conversation.get_benchmark_info()
        conversation.close()
        return text.strip(), info

    for length in LENGTHS:
        lines, tokens = [], 0
        while tokens < length:
            lines.append(f"Item {len(lines) + 1}: code {rng.randint(10**7, 10**8 - 1)}")
            tokens += len(engine.tokenize(lines[-1] + "\n"))
        wanted = [1, len(lines) // 2, len(lines)]
        listing = "\n".join(lines)
        ask_codes = "Copy the codes of items " + ", ".join(map(str, wanted)) + " exactly, one per line, nothing else."
        reply, info = ask([{"type": "text", "text": f"{listing}\n\n{ask_codes}"}])
        exact = [lines[i - 1].split()[-1] in reply for i in wanted]
        out = {"backend": backend, "promptTokens": info.last_prefill_token_count, "exact": f"{sum(exact)}/3",
               "prefill": round(info.last_prefill_tokens_per_second), "decode": round(info.last_decode_tokens_per_second, 1),
               "reply": reply[:90]}
        if picture:
            seen, info = ask([{"type": "text", "text": listing}, {"type": "image", "blob": picture},
                              {"type": "text", "text": "What is the invoice number in the picture? Only the number."}])
            out["image"] = {"promptTokens": info.last_prefill_token_count, "right": bool(re.search("48291", seen)), "reply": seen[:60]}
        print(json.dumps(out, ensure_ascii=False), flush=True)


if __name__ == "__main__":
    main()
