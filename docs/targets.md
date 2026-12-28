# What Aithra has to reach

For a Pixel 8 with 8 GB of memory. The 0.10.1 values come from the speed test app
on a cool phone, with 0.10.1's engine, model file and settings and a 4,096-token
context. A release may not be worse than the one before it in
any row, and correctness comes before speed.

| Measure | 0.10.1 (CPU) | Target |
|---|---|---|
| New chat ready (hidden instructions read) | 4.6 s, 9.9 s the first time | 1 s, 5 s the first time |
| Chat, first word | 0.7 s | 0.5 s |
| Chat, short reply complete | 2.2 s | 1.5 s |
| PDF answer complete | 5.0 s | 2.5 s |
| Photo answer complete | 8.8 s | 5 s |
| Writing speed, long reply | 17 tokens a second | 25 tokens a second |
| Speed kept after 10 minutes of use | to be measured | 85% of the first minute |
| Model loaded after opening the app | 3.3 s | 3 s |
| Memory while answering | 2.35 GB | 2.3 GB or less |
| Memory the phone has left | 2.2 GB | 1.5 GB or more |
| Memory in the background | to be measured | 0.3 GB once the model is let go |
| Battery for 10 minutes of chat | to be measured | lower than 0.10.1 |
| Long numbers copied exactly | all | all |
| Chat, PDF, photo and tool questions right | the eval set's score | higher |
| A chat of 60 messages or more | can stop with "start a new chat" | never stops, and answers from its first messages |
| Storage for the model | 2.6 GB and the engine's own files | 2.5 GB, one model at a time |

## What the GPU reaches

The new model file on the GPU at half precision, engine 0.21.0, 4,096 tokens of
context, without the photo part. Measured on the same phone at 36 to 38 °C, so
the speeds are those of a warm phone.

| Measure | GPU | Against the target |
|---|---|---|
| Chat, first word | 0.5 s | reached |
| Writing speed, long reply, no drafting | 14.5 to 14.9 tokens a second | missed |
| The same with drafting always on | 11.6 to 16.7 | missed |
| The same with drafting when it helps | 13.2 to 15.1 | missed |
| Model loaded, second time | 4.1 to 7.7 s | missed |
| Memory while answering | 2.5 to 2.8 GB | missed |
| Memory the phone has left | 0.8 to 1.0 GB | missed |
| Storage for the model | 2.5 GB and 0.8 to 1.0 GB of engine files | missed |

Drafting gives nothing on a long free reply. It helps where the reply repeats
what was read, as with a PDF or a photo.

Adding the photo part to a running engine is a full reload: 4.6 s to load and
4.1 s to read the opening, about 9 s, and then the chat is read again.

## How memory is counted

Both setups are counted alike: the app's proportional share (PSS), which holds
pages of the model file that Android can take back at once. Of the CPU's
2.35 GB about 1.1 GB are such pages; of the GPU's 2.5 to 2.8 GB only 0.3 to
0.5 GB are. What cannot be taken back is therefore about 1 GB more on the GPU,
and the memory the phone has left shows the same.
