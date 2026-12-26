"""Prints eval runs side by side: answers right by category, and what a
message costs.

    python report.py RESULTS_DIR LABEL [LABEL…] [--half dev|held]

Only cases every named run has are compared, so the columns always hold the
same questions.
"""

import argparse
import json
from collections import defaultdict
from pathlib import Path
from statistics import median


def rows(path):
    with open(path, encoding="utf-8") as f:
        return [json.loads(line) for line in f]


def table(head, body):
    print("| " + " | ".join(head) + " |")
    print("|" + "---|" * len(head))
    for line in body:
        print("| " + " | ".join(str(c) for c in line) + " |")
    print()


def main():
    p = argparse.ArgumentParser()
    p.add_argument("results", type=Path)
    p.add_argument("labels", nargs="+")
    p.add_argument("--half", choices=["dev", "held"])
    a = p.parse_args()

    runs = {n: {c["id"]: c for c in rows(a.results / f"{n}.jsonl")} for n in a.labels}
    shared = [
        i
        for i, c in runs[a.labels[0]].items()
        if (a.half is None or c["half"] == a.half) and all(i in r for r in runs.values())
    ]
    categories = defaultdict(list)
    for i in shared:
        categories[runs[a.labels[0]][i]["category"]].append(i)
    print(f"{len(shared)} cases in every run" + (f", {a.half} half" if a.half else "") + "\n")
    table(
        ["Category", *a.labels],
        [
            [name, *(f"{sum(bool(r[i]['pass']) for i in ids)}/{len(ids)}" for r in runs.values())]
            for name, ids in categories.items()
        ],
    )

    kept = set(shared)
    body = []
    for label in a.labels:
        by_case = defaultdict(list)
        for g in rows(a.results / f"{label}.trace.jsonl"):
            if g["tag"] in kept:
                by_case[g["tag"]].append(g)
        for name, ids in categories.items():
            cases = [by_case[i] for i in ids if by_case[i]]
            if not cases:
                continue
            front = [[g for g in c if not g["background"]] for c in cases]
            replies = [g["result"] for c in front for g in c]
            # What a pass had to read anew; tokens it kept are counted apart.
            read = [sum(g["result"]["promptTokens"] for g in c) for c in front]
            # A few tokens after a kept state say nothing about the rate.
            prefill = [
                r["promptTokens"] / r["prefillMs"] * 1000
                for r in replies
                if r["prefillMs"] and r["reusedTokens"] == 0
            ]
            # One token is written by the prefill itself, so a rate needs more.
            decode = [r["decodeTokens"] / r["decodeMs"] * 1000 for r in replies if r["decodeTokens"] > 1]
            body.append(
                [
                    name,
                    label,
                    round(median(c[0]["result"]["promptTokens"] for c in front if c)),
                    round(median(read)),
                    f"{sum(map(len, front)) / len(cases):.1f}",
                    f"{(sum(map(len, cases)) - sum(map(len, front))) / len(cases):.1f}",
                    round(median(r["ttftMs"] for r in replies if r["ttftMs"] is not None)),
                    round(median(prefill)),
                    round(median(decode)),
                    round(max(g["peakRssMb"] for c in cases for g in c)),
                ]
            )
    body.sort(key=lambda b: (list(categories).index(b[0]), a.labels.index(b[1])))
    table(
        ["Category", "Run", "First prompt (tokens)", "Read per case (tokens)", "Passes per case", "Background passes",
         "First token (ms)", "Prefill (tok/s)", "Decode (tok/s)", "Peak memory (MB)"],
        body,
    )


if __name__ == "__main__":
    main()
