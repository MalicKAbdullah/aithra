# The short run on a real phone

A computer shows whether the model reads and calls correctly. It cannot show
what a phone's GPU does with 16-bit precision, how fast a phone writes, or
how hot it gets. This run answers those in **at most 9 minutes** of the
phone's time. It uses a small app of its own (`eval/pixel`, "Aithra probe")
and never opens Aithra or its data.

## Before (no phone time that needs watching)

1. Build the probe:
   `<gradle> -p eval/pixel assembleDebug`, with the Gradle of
   `android/gradle/wrapper/gradle-wrapper.properties`.
2. Write its prompts from an eval run, so they are the ones Aithra sends:
   `python eval/pixel/prompts.py <results> <label> eval/pixel/prompts.json`
3. Connect the phone by USB with debugging on, note its serial from
   `adb devices`, and have 7 GB free on it. Then install and copy both model
   files:
   `eval/pixel/run.sh prepare <serial> <old.litertlm> <new.litertlm>`
4. Close other apps, charge above 50%, and let the phone cool to the touch.

## The run

`eval/pixel/run.sh go <serial>`

The screen stays on and lists each step. The probe stops itself after 540
seconds; steps that did not fit are reported as not run, never as passed.
A GPU load that is under way at that moment is finished first.

| Order | Model file | Precision | What it does |
|---|---|---|---|
| 1 | new | FP16 | writes 120 words; copies 3 codes from a list of 60 and of 160; reads the invoice number in a picture, alone and behind the list of 160; 5 calendar requests without, then with, constrained decoding |
| 2 | new | FP16, drafting | writes the same 120 words |
| 3 | new | FP32 | writing, codes, both pictures |
| 4 | old | FP16 | writing, codes, both pictures |
| 5 | old | FP32 | writing, codes, both pictures |

Afterwards: `eval/pixel/run.sh clean <serial>` removes the probe and both
model copies.

## What passes

The script prints these with the numbers behind them.

| Check | Passes when | What it decides |
|---|---|---|
| New file at FP16 | all 6 codes and both pictures are right | FP16 may become the setting; until then it stays FP32 |
| New file at FP32 | all 6 codes and both pictures are right | the new file may replace the old one |
| Old file at FP16 | at least one code or picture is wrong | the test sees the known fault; a wrong picture behind the list also proves why Aithra misread photos; if this one is exact, a pass above proves nothing |
| Drafting | the same text at least 25% faster | drafting is worth its memory |
| Calls | at least 4 of 5 right without constraint | the action design holds on the phone |
| Constraint | more right calls than without | constrained decoding is worth its opening time |

Six codes and two pictures show a fault; they do not prove its absence. After
a pass, the setting changes in a test build first, where Aithra's own check
behind a long prompt decides on each phone.
