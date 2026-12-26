"""Reads the probe's report and says what passed.

    python judge.py report.jsonl prompts.json
"""

import json
import sys


def right_call(step, wanted):
    calls = step["calls"]
    if len(calls) != 1 or calls[0]["name"] != wanted["tool"]:
        return False
    return all(calls[0]["arguments"].get(k) == v for k, v in wanted["arguments"].items())


def main():
    with open(sys.argv[1], encoding="utf-8") as f:
        steps = [json.loads(line) for line in f]
    with open(sys.argv[2], encoding="utf-8") as f:
        asks = json.load(f)["writer"]["asks"]
    runs = {}
    for s in steps:
        if "file" in s:
            name = f"{s['file'].split('.')[0]} {s['precision']}" + (" drafting" if s["drafting"] else "")
            runs.setdefault(name, {})[s["step"]] = s

    def show(run, step):
        s = runs.get(run, {}).get(step)
        if s is None or "skipped" in s:
            return "not run"
        if step == "text":
            return f"{s['decodeTps']:.1f} tok/s"
        if step.startswith("image"):
            return ("right" if s["right"] else f"wrong: {s['reply'][:30]}") + f", {s['promptTokens']} tokens"
        return f"{s['exact']}/{s['of']}, {s['promptTokens']} tokens, prefill {s['prefillTps']:.0f} tok/s"

    print("| Run | Short list | Long list | Picture | Picture after the long list | Writing | Memory | Heat |\n|---|---|---|---|---|---|---|---|")
    for name, run in runs.items():
        print(
            f"| {name} | "
            + " | ".join(show(name, k) for k in ("numbers60", "numbers160", "image0", "image160", "text"))
            + f" | {max(s['pssMb'] for s in run.values())} MB | {max(s['thermal'] for s in run.values())} |"
        )
        if "failed" in run:
            print(f"| {name} | failed: {run['failed']['error'][:120]} | | | | | | |")

    tools = runs.get("new fp16", {})
    print("\n| Calls | Right | Opening | Per call |\n|---|---|---|---|")
    scores = {}
    for way in ("free", "constrained"):
        done = [(tools.get(f"tool{i}-{way}"), a) for i, a in enumerate(asks)]
        done = [(s, a) for s, a in done if s and "skipped" not in s]
        if len(done) < len(asks):
            print(f"| {way} | not finished | | |")
            continue
        scores[way] = sum(right_call(s, a) for s, a in done)
        print(f"| {way} | {scores[way]}/{len(asks)} | {tools[f'opening-{way}']['ms']} ms | {sum(s['ms'] for s, _ in done) // len(done)} ms |")

    def exact(name):
        run = runs.get(name, {})
        need = [run.get(k) for k in ("numbers60", "numbers160", "image0", "image160")]
        if any(s is None or "skipped" in s for s in need):
            return None
        return all(s.get("exact") == s.get("of") for s in need[:2]) and all(s["right"] for s in need[2:])

    def verdict(what, passed):
        print(f"{'PASS' if passed else 'NOT MEASURED' if passed is None else 'FAIL'}  {what}")

    print()
    verdict("New file reads exactly at FP16 (then FP16 can be the setting)", exact("new fp16"))
    verdict("New file reads exactly at FP32", exact("new fp32"))
    old = exact("old fp16")
    verdict("Old file fails at FP16, so this test sees the fault", None if old is None else not old)
    plain, draft = (runs.get(n, {}).get("text", {}).get("decodeTps") for n in ("new fp16", "new fp16 drafting"))
    verdict("Drafting writes at least 25% faster", draft >= 1.25 * plain if plain and draft else None)
    verdict("At least 4 of 5 calls are right without constraint", scores["free"] >= 4 if "free" in scores else None)
    verdict("Constraint gives more right calls", scores["constrained"] > scores["free"] if len(scores) == 2 else None)


if __name__ == "__main__":
    main()
