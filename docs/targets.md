# What Aithra has to reach

For a Pixel 8 with 8 GB of memory. The 0.10.1 values come from the speed test app
on a cool phone, with 0.10.1's engine, model file and settings and a 4,096-token
context. A release may not be worse than the one before it in
any row, and correctness comes before speed.

| Measure | 0.10.1 (CPU) | Target |
|---|---|---|
| New chat ready (hidden instructions read) | 4.6 s, 9.9 s the first time | 1 s |
| App opened to ready for text | about 13 s | 9 s |
| Back in the app to ready for text | the same load each time; to be measured | 9 s |
| Message sent to first word after a cold open, with 5 s of typing | to be measured | as low as it goes: 9 s to ready leaves about 4 s |
| Chat, first word | 0.7 s | 0.5 s |
| Chat, short reply complete | 2.2 s | 1.5 s |
| PDF answer complete | 5.0 s | 2.5 s |
| Photo answer complete | 8.8 s | 5 s |
| Writing speed, long reply | 17 tokens a second | 25 tokens a second |
| Speed kept after 10 minutes of use | to be measured | 85% of the first minute |
| Memory while answering | 2.35 GB | 2.3 GB or less |
| Memory the phone has left | 2.2 GB | 1.5 GB or more |
| Memory held with Aithra out of sight, the GPU's included | to be measured | 0.3 GB, about what the app uses with no model loaded |
| Battery for 10 minutes of chat | to be measured | lower than 0.10.1 |
| Long numbers copied exactly | all | all |
| Chat, PDF, photo and tool questions right | the eval set's score | higher |
| Instructions followed (39 cases) | to be measured | 90% |
| Ordinary messages that set off an action or are stored as a fact | to be measured | none |
| A chat of 60 messages or more | can stop with "start a new chat" | never stops, and answers from its first messages |
| Storage for the model | 2.6 GB and the engine's own files | 2.5 GB, one model at a time |

## What each file reaches

Engine 0.21.0 on the GPU, 4,096 tokens of context, on the same phone at 32 °C.
Starts are later ones, with the files the engine keeps already written.

| Measure | GPU file, text | GPU file, photos | Other file, text | Other file, photos |
|---|---|---|---|---|
| Model loaded | 7.4 to 7.6 s | 7.6 to 8.7 s | 3.4 to 3.8 s | 3.6 to 3.8 s |
| Ready: instructions read too | 8.8 to 9.0 s | 10.4 to 12.5 s | 4.6 to 5.7 s | 6.0 to 6.2 s |
| Chat, first word | 0.4 s | 0.4 s | 0.6 s | 0.6 s |
| Writing speed, short reply | 18 to 19 tokens a second | 18 | 14 | 13 to 14 |
| Memory while answering | 2.0 GB | 2.7 GB | 2.6 to 2.7 GB | 3.4 to 3.5 GB |
| The engine's own files | 1 MB | 156 MB | 799 MB | 955 MB |
| First start ever, ready | 10 s | 14 s | 33 s | 35 s |

Being ready in 5 s is not reachable with the GPU file. Its load takes the same
time at every start, also when the whole file is already in memory. The file is
used all the same: from the first message on it is the faster, it needs less
memory, and on this phone it copied 100 of 100 long numbers exactly.

On a long reply the GPU file wrote 19.0 tokens a second and the other 12.7.
Drafting gives the other file nothing there; it helps where a reply repeats
what was read, as with a PDF or a photo.

## How memory is counted

Both setups are counted alike: the app's proportional share (PSS), which holds
pages of the model file that Android can take back at once. Of the CPU's
2.35 GB about 1.1 GB are such pages; of the GPU's 2.5 to 2.8 GB only 0.3 to
0.5 GB are. What cannot be taken back is therefore about 1 GB more on the GPU,
and the memory the phone has left shows the same.
