"""Writes the probe's prompts from an eval run, so the phone is asked exactly
what Aithra asks.

    python prompts.py RESULTS_DIR LABEL OUT.json
"""

import json
import sys
from pathlib import Path

# Requests to the calendar part, the one with the most tools and arguments,
# with what a right call holds. Seen from the eval's day, 8 December 2026.
WANTED = {
    "Add dentist Friday 3pm at Main St Clinic": ("add_event", {"day": "friday", "start": "15:00"}),
    "put team offsite next Monday 9am to 5pm": ("add_event", {"day": "monday", "start": "09:00", "end": "17:00"}),
    "Rename lunch with Ana to lunch with Ana and Bilal": ("update_event", {"new_title": "lunch with Ana and Bilal"}),
    "What's on my calendar on Friday?": ("find_events", {"day": "friday"}),
    "Delete the dentist appointment on Friday": ("delete_event", {}),
}


def main():
    results, label, out = Path(sys.argv[1]), sys.argv[2], Path(sys.argv[3])
    with open(results / f"{label}.trace.jsonl", encoding="utf-8") as f:
        writer = next(
            g for g in map(json.loads, f) if g["holdOpening"] and "add_event" in g["tools"]
        )
    out.write_text(
        json.dumps(
            {
                "text": "Explain in about 120 words how a refrigerator keeps food cold.",
                "image": "What is the invoice number in the picture? Only the number.",
                "imageAnswer": "48291",
                "writer": {
                    "system": writer["turns"][0]["text"],
                    "tools": json.loads(writer["tools"]),
                    "asks": [
                        {"ask": f"The user said: {said}\nDo this: {said}", "tool": tool, "arguments": arguments}
                        for said, (tool, arguments) in WANTED.items()
                    ],
                },
            },
            ensure_ascii=False,
            indent=1,
        ),
        encoding="utf-8",
    )


if __name__ == "__main__":
    main()
