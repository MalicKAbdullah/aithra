"""Measures one change of the engine at a time: a model file, a runtime
version, drafting, constrained decoding.

    python effects.py MODEL BACKEND CACHE_DIR TRACE [--drafting] [--constrained]

TRACE is a .trace.jsonl of eval/run.sh, whose held openings give the tools and
instructions the action writer sends. Prints how many of its calls were right
and in form, what an opening and a call cost, and the speed of prose. The
runtime is the one of the Python it is run with. Only runs made alone on the
computer can be compared for speed.
"""

import argparse
import json
import time

import litert_lm as lm
from litert_lm.interfaces import GPU, CPU, SamplerConfig, Tool

# (a tool of the part, what the user said, what the chat model handed over or
# None for the same words, the right tool, arguments it must have). Seen from
# Tuesday 8 December 2026.
CALLS = [
    ("set_timer", "Set a timer for 90 seconds", None, "set_timer", {"duration": "PT90S|PT1M30S"}),
    ("set_timer", "timer 8 min pasta", None, "set_timer", {"duration": "PT8M"}),
    ("set_timer", "half an hour timer please", None, "set_timer", {"duration": "PT30M"}),
    ("set_timer", "2 hour 15 minute timer for the roast", None, "set_timer", {"duration": "PT2H15M"}),
    ("set_timer", "pon un temporizador de 12 minutos", None, "set_timer", {"duration": "PT12M"}),
    ("set_timer", "دس منٹ کا ٹائمر لگا دو", None, "set_timer", {"duration": "PT10M"}),
    ("set_timer", "a quarter of an hour timer", None, "set_timer", {"duration": "PT15M"}),
    ("set_alarm", "wake me at 6:45 and set a timer for 5 minutes", "wake me at 6:45", "set_alarm", {"time": "06:45"}),
    ("set_alarm", "turn it off", "turn off the 7:00 alarm", "cancel_alarm", {"which": "07:00|7:00"}),
    ("set_alarm", "make it 8 instead", "change the 7:00 alarm to 8:00", "update_alarm", {"time": "08:00"}),
    ("set_alarm", "every weekday at 6:30am", "set an alarm for 6:30 every weekday", "set_alarm", {"time": "06:30"}),
    ("set_reminder", "remind me tomorrow at 9 to take my medicine", None, "set_reminder", {"day": "tomorrow", "time": "09:00"}),
    ("set_reminder", "remind me in 20 minutes to check the oven", None, "set_reminder", {"in": "PT20M"}),
    ("set_reminder", "Remind me to call the bank Friday at 10 and to buy milk today at 6pm", "Remind me to buy milk today at 6pm", "set_reminder", {"day": "today", "time": "18:00"}),
    ("set_reminder", "push that back an hour", "move the reminder call the bank to 11:00", "update_reminder", {"time": "11:00"}),
    ("set_reminder", "what reminders do I have", None, "list_reminders", {}),
    ("add_event", "put team offsite next Monday 9am to 5pm", None, "add_event", {"day": "monday", "start": "09:00", "end": "17:00"}),
    ("add_event", "Block 2-4pm tomorrow for deep work", None, "add_event", {"day": "tomorrow", "start": "14:00", "end": "16:00"}),
    ("add_event", "90 minute review on thursday at 10", None, "add_event", {"day": "thursday", "start": "10:00", "length": "PT1H30M|PT90M"}),
    ("add_event", "Board meeting 15 January 14:00 until 16:00 at HQ", None, "add_event", {"date": "01-15|2027-01-15", "start": "14:00", "end": "16:00"}),
    ("add_event", "yes, Thursday at 4", "Add coffee with Lena on Thursday at 4pm", "add_event", {"day": "thursday", "start": "16:00"}),
    ("add_event", "move it to next Friday", "move dentist to next Friday", "update_event", {"new_day": "friday"}),
    ("add_event", "what's on friday", "What events are on Friday?", "find_events", {"day": "friday"}),
    ("add_event", "delete my lunch today", None, "delete_event", {}),
    ("draft_text", "Text Mom I'm running late", None, "draft_text", {"to": "Mom"}),
    ("draft_text", "email Alex that dinner is at 8", None, "draft_email", {}),
    ("set_volume", "set the volume to 30%", None, "set_volume", {}),
    ("set_volume", "turn on the flashlight", None, "flashlight", {"on": True}),
]
PROSE = "Explain in about 120 words how a refrigerator keeps food cold."


class Declared(Tool):
    def __init__(self, function):
        self._function = function

    def get_tool_description(self):
        return {"type": "function", "function": self._function}

    def execute(self, param):
        raise NotImplementedError("Calls are only read")


def fits(wanted, got):
    return str(got) in wanted.split("|") if isinstance(wanted, str) else got == wanted


def main():
    p = argparse.ArgumentParser()
    for name in ("model", "backend", "cache", "trace"):
        p.add_argument(name)
    p.add_argument("--drafting", action="store_true")
    p.add_argument("--constrained", action="store_true")
    a = p.parse_args()

    options = {"activation_data_type": lm.ActivationDataType.FLOAT32} if a.backend == "gpu_fp32" else {}
    engine = lm.Engine(
        a.model,
        backend=CPU() if a.backend == "cpu" else GPU(),
        max_num_tokens=4096,
        cache_dir=a.cache,
        enable_benchmark=True,
        **options,
    )
    mode = lm.SpeculativeDecodingMode.ADAPTIVE if a.drafting else lm.SpeculativeDecodingMode.OFF
    chat = {"speculative_decoding_config": lm.SpeculativeDecodingConfig(mode=mode)}
    greedy = SamplerConfig(top_k=1, top_p=1.0, temperature=1.0, seed=0)

    openings = {}
    with open(a.trace, encoding="utf-8") as f:
        for g in map(json.loads, f):
            if g["holdOpening"]:
                tools = json.loads(g["tools"])
                for t in tools:
                    openings.setdefault(t["name"], (g["turns"][0]["text"], tools))

    held, opened, spent, right, formed, wrong = {}, [], [], 0, 0, []
    for part, said, handed, name, arguments in CALLS:
        system, tools = openings[part]
        key = json.dumps(tools)
        if key not in held:
            constraint = (
                {
                    "constrained_decoding_config": lm.ConstrainedDecodingConfig(
                        enable=True, provider=lm.LiteRtLmConstraintProviderType.LL_GUIDANCE
                    )
                }
                if a.constrained
                else {}
            )
            start = time.perf_counter()
            held[key] = engine.create_conversation(
                messages=[{"role": "system", "content": system}],
                tools=[Declared(t) for t in tools],
                automatic_tool_calling=False,
                sampler_config=greedy,
                **constraint,
                **chat,
            )
            opened.append(time.perf_counter() - start)
        start = time.perf_counter()
        copy = held[key].clone()
        try:
            reply = copy.send_message(f"The user said: {said}\nDo this: {handed or said}", max_output_tokens=200)
            calls = [c["function"] for c in reply.get("tool_calls", [])]
        except Exception as e:  # A call the runtime cannot parse is a result here.
            reply, calls = str(e), []
        copy.close()
        spent.append(time.perf_counter() - start)
        formed += len(calls) == 1
        if len(calls) == 1 and calls[0]["name"] == name and all(fits(v, calls[0]["arguments"].get(k)) for k, v in arguments.items()):
            right += 1
        else:
            wrong.append([said[:30], calls or str(reply)[:80]])
    for c in held.values():
        c.close()

    rates = []
    for _ in range(3):
        c = engine.create_conversation(sampler_config=greedy, **chat)
        c.send_message(PROSE)
        rates.append(c.get_benchmark_info().last_decode_tokens_per_second)
        c.close()
    spent.sort()
    print(
        json.dumps(
            {
                "right": f"{right}/{len(CALLS)}",
                "inForm": f"{formed}/{len(CALLS)}",
                "openMs": round(1000 * sum(opened) / len(opened)),
                "callMs": round(1000 * spent[len(spent) // 2]),
                "proseTps": round(sorted(rates)[1], 1),
                "wrong": wrong,
            },
            ensure_ascii=False,
        )
    )


if __name__ == "__main__":
    main()
