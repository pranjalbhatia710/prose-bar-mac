# Why long dictations took longer

[Mac 0.6.2 release measurements](mac-0.6.2.md) · [Individual experimental timings](mac-0.6.2-paced.csv)

These are development runs. They mix different builds, policies and machines. Compare pairs within a run. The row totals count attempts, including repeats on the same recording. The CSV identifies the run, the block in execution order, the position within that block and the reading ID. Append the run number to `https://github.com/pranjalbhatia710/prose-bar-mac/actions/runs/` to inspect the corresponding GitHub Actions run. Times in the CSV are rounded to a tenth of a millisecond. Empty fields mean unavailable. Each count of word errors is for one take.

The first 524 attempts across 19 experiments included seven failures to deliver a final transcript. One happened under the old policy, two with three separate encoders and four in the combined three-encoder package. Failed rows retain their elapsed times and count the missing words as deletions. Every one of the other 517 outputs matched a fresh decode on that same recording, including mistakes against the reference.

## What changed at 4.88 and 15 seconds

[0.6.1](mac-0.6.1.md) used the 64-position encoder only when the entire take fit in 78,080 samples at 16 kHz. One more sample made the entire take go through the original 188-position encoder. The first use of that graph after shorter replies was especially slow. In a [paced run on macOS 26](https://github.com/pranjalbhatia710/prose-bar-mac/actions/runs/49170678347), the old routing timed out on the first 5.86-second reading. It returned the same reading in 540 ms later in that block. With three graphs and only the shortest warmed, 8,032 ms of the 8,035 ms wait for the first 14.9-second reading was spent decoding. A [two-graph control](https://github.com/pranjalbhatia710/prose-bar-mac/actions/runs/49171649688) reduced peak resident memory from 3.87 to 2.86 GB but still spent 7,781 ms on that decode. These runs locate the wait in the model call. They cannot isolate compilation, paging and scheduling inside Core ML.

For a long recording [FluidAudio 0.18.7](https://github.com/FluidInference/FluidAudio/blob/a4a2679591e9c9c2fa73c417f60c5cdc1930bdfb/Sources/FluidAudio/ASR/Parakeet/SlidingWindow/TDT/ChunkProcessor.swift) selects overlapping windows, then reconciles the words at their edges. [Prose](../mac/CompletedWindows.swift) starts work on completed windows during speech. The extra worker shares the model, processes one window at a time and cancels before the changing tail. At Stop the recognizer receives all the audio, chooses boundaries again and reuses a result only if the [cache key](https://github.com/FluidInference/FluidAudio/blob/a4a2679591e9c9c2fa73c417f60c5cdc1930bdfb/Sources/FluidAudio/ASR/Parakeet/SlidingWindow/TDT/BatchWindowReuseCache.swift) matches, including exact PCM bytes, model identity and decoder settings. It still processes the ending and merges the windows. Up to eight windows are retained in memory for one take. A partial result is never inserted as a final.

A short ending can still require almost 15 seconds of audio. The [v3 window planner](https://github.com/FluidInference/FluidAudio/blob/a4a2679591e9c9c2fa73c417f60c5cdc1930bdfb/Sources/FluidAudio/ASR/Parakeet/SlidingWindow/TDT/ChunkProcessor.swift#L188-L218) fills a short final window backwards with real audio and suppresses the earlier words. Using only the last few seconds would change the audio context available to the model. That last prediction still costs time after Stop, even if the earlier windows are ready.

The release keeps two encoders with the same Parakeet TDT v3 weights as 0.6.1. It prepares both in advance when possible. A change in length can trigger a silent prediction while the user is still speaking. This moves work into setup and speech. It can cost extra memory and CPU. It cannot eliminate a slow first call. During a launch, the hotkey can interrupt preparation. A final that needs an already busy decoder still has to wait for it to be safe to use.

## How the recordings were timed

[PassageCheck](../mac/tests/PassageCheck.swift) sends 20 ms packets at recording speed to the app's streaming path. The elapsed time from Stop to the final callback includes queued audio, unfinished background work and final recognition. Review, manual approval and writing into another app come later. Worker timing, packet lag and individual timings are in the receipts. The [recording recipe](../benchmarks/passages.py) uses complete public LibriSpeech readings. The 18.29-second clip is one uninterrupted reading. The longer stress tests join clips by the same voice, sometimes with silence at the start. The 14.9 and 15.1-second cases use the same speech. The longest case reaches the 55-second recording limit.

The app decodes each recording again from scratch after the timed block. It compares the final text byte for byte after trimming outer whitespace and counts word errors against the published transcript. A matching result can still contain a transcription mistake. Different hosts repeat the same inputs. They do not increase the number of distinct voices.

## Why the extra encoder stayed out

The [additional conversation check](../benchmarks/independent.py) identified 19 complete EdAcc turns longer than 4.88 seconds and at most 8.72 seconds. It excluded the earlier 104 files by ID and audio hash and excluded duplicate reference sequences. Speakers can overlap. See the [dataset credits and limits](../benchmarks/holdout.md#credits). Each host alternated which encoder ran first. Across all 321 reference words both decoders made 40 word errors on each host. Every paired transcript matched byte for byte after trimming outside whitespace. These are isolated decoder timings, excluding setup, preview and review.

| Host | 188 positions | 112 positions | Faster with 112 | Identical |
| --- | ---: | ---: | ---: | ---: |
| [macOS 15](https://github.com/pranjalbhatia710/prose-bar-mac/actions/runs/49172545063) | 1,673 ms | 1,106 ms | 19/19 | 19/19 |
| [macOS 26](https://github.com/pranjalbhatia710/prose-bar-mac/actions/runs/49172337575) | 363 ms | 283 ms | 15/19 | 19/19 |

[Per-turn times and errors](mac-0.6.2-conversations.csv). The same voices and recordings were used on both hosts, so there are 19 distinct turns. This checks for regressions on those recordings. It cannot establish equal accuracy on all voices.

## What failed

The 112-position model was faster on many recordings in isolation. Alternating three loaded encoders during dictation was less reliable. Even a shared model package combining all three lengths missed two of sixteen final transcripts on [macOS 15](https://github.com/pranjalbhatia710/prose-bar-mac/actions/runs/49174200872) and two on [macOS 26](https://github.com/pranjalbhatia710/prose-bar-mac/actions/runs/49174196278). Those attempts remain in the data. Processing the remaining windows serially also cost time. Both 55-second trials on [macOS 15](https://github.com/pranjalbhatia710/prose-bar-mac/actions/runs/49175301019) took over 3.6 seconds in sequence, compared with less than 2 seconds using parallel final decoding in that experiment.

A [single graph with two conditional paths](https://github.com/pranjalbhatia710/prose-bar-mac/actions/runs/49171324317) reproduced the measured encoder features exactly. Predictions still took 1.7–2.6 seconds on macOS 26. Another [alternating graph test](https://github.com/pranjalbhatia710/prose-bar-mac/actions/runs/49170157683) had individual calls over ten seconds. We kept the slow and failed attempts in the [paced experiment data](mac-0.6.2-paced.csv).

## About 129 ms

The [Windows result](https://github.com/pranjalbhatia710/prose-bar-mac/actions/runs/49147514813) was the median of 128, 144 and 129 ms from Stop to Review for one 2.45-second clip. Windows started its ONNX worker during playback. The Mac measurements here time the final transcript callback. The [previous comparison](mac-0.6.1.md) used 247 conversational reference words and counted 69 errors on Windows and 48 on Mac. The Windows number is a short-clip reference only.

## Earlier Mac runs and the slow control

The first two prepared encoders were not enough by themselves. These same-run comparisons used the [experiment build](https://github.com/pranjalbhatia710/prose-bar-mac/commit/e1ed8bb9654d663cf147c60f66b0377c3002687e) with two policies. The earlier policy used the 0.6.1 routing, with no precomputed windows. The initial candidate also ran silent predictions during speech and processed completed sections as soon as each became eligible. Both used the same final model weights and audio. The old policy ran first on [26](https://github.com/pranjalbhatia710/prose-bar-mac/actions/runs/49177138303), second on [15](https://github.com/pranjalbhatia710/prose-bar-mac/actions/runs/49177143285).

The values show elapsed time from Stop to the final callback, from earlier policy to initial candidate, rounded to the nearest millisecond. Take numbers give playback order. Rows group identical recordings. The “reply” fixture contains 39,119 samples or 2.4449375 seconds. Prior reports call this 2.45 seconds.

| Take | Speech (s) | macOS 15 (ms) | macOS 26 (ms) | Sections reused, 15 / 26 |
| ---: | ---: | ---: | ---: | ---: |
| 1 | 2.44 | 729 → 1239 | 116 → 131 | 0 / 0 |
| 6 | 2.44 | 1005 → 871 | 2887 → 118 | 0 / 0 |
| 16 | 2.44 | 1082 → 624 | 2192 → 113 | 0 / 0 |
| 2 | 5.86 | 2463 → 3062 | 1778 → 202 | 0 / 0 |
| 3 | 5.64 | 1545 → 2947 | 301 → 198 | 0 / 0 |
| 4 | 5.12 | 1781 → 3439 | 965 → 227 | 0 / 0 |
| 5 | 5.60 | 2140 → 2667 | 243 → 235 | 0 / 0 |
| 15 | 5.86 | 1867 → 3023 | 203 → 218 | 0 / 0 |
| 7 | 14.90 | 2427 → 2544 | 860 → 456 | 0 / 0 |
| 8 | 15.10 | 2531 → 2474 | 470 → 506 | 0 / 0 |
| 9 | 18.29 | 2380 → 1721 | 984 → 313 | 1 / 1 |
| 10 | 23.00 | 2447 → 2298 | 433 → 381 | 1 / 1 |
| 11 | 30.00 | 2284 → 5002 | 1182 → 296 | 2 / 2 |
| 12 | 43.00 | 3646 → 3966 | 1031 → 320 | 3 / 3 |
| 13 | 54.00 | 4007 → 2567 | 1299 → 647 | 2 / 2 |
| 14 | 55.00 | 4705 → 2546 | 1070 → 461 | 3 / 3 |

The initial candidate was faster on 13 of 16 trials on macOS 26 and 7 of 16 on macOS 15. All 64 outputs matched the respective full replay after trimming. A single input can appear more than once. On the slower runner, the 30-second recording took 5,002 ms. Of that delay, 1,340 ms was spent on setup and 3,658 ms in the decoder. Waiting for a worker accounts for only part of that slowdown. Processor contention may also affect the last decode. Some callbacks resumed later than scheduled, so an eight-second application watchdog is not a precise time guarantee.

The first [clean installation on 15](https://github.com/pranjalbhatia710/prose-bar-mac/actions/runs/49178374713) returned the 30-second take in 1,429 ms, the [one on 26](https://github.com/pranjalbhatia710/prose-bar-mac/actions/runs/49178379886) in 768 ms. The same software can vary substantially across hosted Macs. These initial runs are retained for comparison. See the linked release measurements for the later build.

## Did preparation or reuse cause the delay?

The [timing experiment](https://github.com/pranjalbhatia710/prose-bar-mac/commit/037e6704a3f0c99cc9a9c6826047efd82707d14b) crossed two switches. Every configuration prepared both encoders at setup. `live` also ran silent predictions during speech, and `setup` skipped those calls. `first` computed just the first completed section in advance, while `all` also attempted later sections. Every trial rechecked the full recording after Stop. A second macOS 15 machine ran the blocks in reverse order. macOS 26 used that reversed order too. The table uses whole milliseconds as printed by the app, truncated. The CSV includes the two other short replies per block.

| Host | Policy | 5.86 s | 5.12 s | 28.1 s | 30 s | 33 s | 55 s | Reply after 55 s |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| [15 A](https://github.com/pranjalbhatia710/prose-bar-mac/actions/runs/49179383775) | live-all | 5079 | 4700 | 2560 | 4203 | 2230 | 3047 | 2141 |
| [15 A](https://github.com/pranjalbhatia710/prose-bar-mac/actions/runs/49179383775) | setup-all | 1996 | 1398 | 3093 | 2772 | 1754 | 2472 | 1204 |
| [15 A](https://github.com/pranjalbhatia710/prose-bar-mac/actions/runs/49179383775) | live-first | 2274 | 3682 | 2040 | 2432 | 2223 | 4630 | 730 |
| [15 A](https://github.com/pranjalbhatia710/prose-bar-mac/actions/runs/49179383775) | setup-first | 2338 | 2215 | 3473 | 2624 | 2743 | 5328 | 5543 |
| [15 B](https://github.com/pranjalbhatia710/prose-bar-mac/actions/runs/49179394786) | live-all | 2331 | 2883 | 1847 | 2174 | 3096 | 2322 | 571 |
| [15 B](https://github.com/pranjalbhatia710/prose-bar-mac/actions/runs/49179394786) | setup-all | 2657 | 2895 | 2571 | 2538 | 2143 | 2378 | 1017 |
| [15 B](https://github.com/pranjalbhatia710/prose-bar-mac/actions/runs/49179394786) | live-first | 1971 | 2660 | 1757 | 2460 | 2049 | 3834 | 574 |
| [15 B](https://github.com/pranjalbhatia710/prose-bar-mac/actions/runs/49179394786) | setup-first | 1826 | 1496 | 1602 | 1971 | 1941 | 4389 | 972 |
| [26](https://github.com/pranjalbhatia710/prose-bar-mac/actions/runs/49179388531) | live-all | 411 | 1126 | 1133 | 589 | 858 | 1280 | 146 |
| [26](https://github.com/pranjalbhatia710/prose-bar-mac/actions/runs/49179388531) | setup-all | 2593 | 1027 | 1315 | 503 | 931 | 1009 | 1040 |
| [26](https://github.com/pranjalbhatia710/prose-bar-mac/actions/runs/49179388531) | live-first | 758 | 1312 | 1349 | 1336 | 1435 | 1850 | 171 |
| [26](https://github.com/pranjalbhatia710/prose-bar-mac/actions/runs/49179388531) | setup-first | 1052 | 557 | 1246 | 1333 | 1378 | 1982 | 816 |

On all three hosts, restricting the worker to the first section was slower at 55 seconds for both preflight choices. Adding live predictions sometimes helped replies after a long reading, especially on macOS 26. On the two macOS 15 hosts, the 5.12-second speech recorded a 1.2–2.6 second setup wait in all four blocks that ran live predictions. The same clip had no comparable wait in any setup-only block. On macOS 26 the extra wait was 782–844 ms. This isolated one unnecessary delay. The 30-second total still varied widely.

### How that changed the app

The optional full-length silent prediction now depends on the cost of the most recent recognition. A compact decode taking at least 500 ms or a full decode taking at least 1,000 ms suppresses it. A slow silent prediction for the short encoder in the same take suppresses it as well. These limits are scheduling choices. Neither changes which model transcribes the audio. They require no device classification. The app forgets the hint when it unloads the speech models.

The worker checks around the expected boundaries at intervals corresponding to the two seconds of overlap. A pause can move a boundary earlier. A check that reads only cached sections does not count as a new speed measurement. Near the 55-second cap the worker must have time for another prediction based on its last measured duration and a margin. A pause, a slow call or a missed probe can still leave work at Stop.

## The first take after loading the models

The first implementation treated an unknown decoder speed as fast. A 5.12-second recording gives the extra prediction about 220 ms to finish when the first eligible packet arrives at 4.90 seconds. If the worker is still busy at Stop, the final call waits.

We started a new process for each recording on [macOS 15](https://github.com/pranjalbhatia710/prose-bar-mac/actions/runs/49217203703) and [macOS 26](https://github.com/pranjalbhatia710/prose-bar-mac/actions/runs/49217211845). Both policies prepared both encoders in setup. “Extra” also warmed the full model while the first recording was playing. The order alternated for each recording. Processes on a runner can share OS caches. These are two public clips repeated twice per policy per machine, not sixteen independent speakers or fresh OS installs.

| Mac | Duration | Extra, first pair | Setup only, first pair | Extra, second pair | Setup only, second pair |
| --- | ---: | ---: | ---: | ---: | ---: |
| 15 | 5.12 s | 2,712 ms | 2,370 ms | 5,048 ms | 1,954 ms |
| 15 | 5.86 s | 3,142 ms | 3,171 ms | 3,608 ms | 2,672 ms |
| 26 | 5.12 s | 1,075 ms | 384 ms | 711 ms | 658 ms |
| 26 | 5.86 s | 345 ms | 284 ms | 371 ms | 1,146 ms |

Setup alone had a shorter Stop-to-final wait in six of eight pairs, including every 5.12-second pair. On macOS 15, the extra call left 1,033–2,775 ms of setup work at Stop. The setup-only cases spent under 10 ms there. The decoder itself still took time. The last pair on macOS 26 favored the extra prediction by 775 ms. All 16 transcripts matched the complete replay byte for byte after trimming and had zero word errors against the references.

The release waits for a real decode time before enabling extra live preparation. A model unload discards that measurement. Startup preparation, the choice of encoder, audio and final assembly are unchanged. The [first-take experiment](../.github/workflows/long.yml) retains the rejected behavior only in a separate test build. Select `study=first` with `paced=true` to reproduce it. In the CSV the 5.12-second clip is `mid2` and the 5.86-second clip is `mid0`.

## The adaptive policy in reverse order

The [next comparison](https://github.com/pranjalbhatia710/prose-bar-mac/commit/a554ef0a2cd43a0d31ef1a70ebf8abc6111c1d06) reversed the order relative to the first paired experiment. On [macOS 15](https://github.com/pranjalbhatia710/prose-bar-mac/actions/runs/49216714182) the earlier policy ran first. On [macOS 26](https://github.com/pranjalbhatia710/prose-bar-mac/actions/runs/49216719109) the new one ran first. We timed the two policies in the same experimental binary. This is a controlled test of scheduling, separate from the installed DMG results. Playback starts with a short reply, so the first-use change described above does not affect this sequence.

The arrows show milliseconds from Stop to final for the old policy and the adaptive policy. Hit counts show completed windows reused by the adaptive policy on each Mac.

| Take | Reading | Seconds | macOS 15 | macOS 26 | Hits 15 / 26 |
| ---: | --- | ---: | ---: | ---: | ---: |
| 1 | reply | 2.44 | 2,049 → 724 | 1,123 → 170 | 0 / 0 |
| 2 | mid0 | 5.86 | 3,887 → 1,994 | 1,321 → 420 | 0 / 0 |
| 3 | mid1 | 5.64 | 2,820 → 1,611 | 1,077 → 241 | 0 / 0 |
| 4 | mid2 | 5.12 | 2,943 → 2,017 | 345 → 655 | 0 / 0 |
| 5 | mid3 | 5.60 | 3,173 → 1,667 | 863 → 974 | 0 / 0 |
| 6 | reply | 2.44 | 2,192 → 756 | 713 → 130 | 0 / 0 |
| 7 | before | 14.90 | 2,612 → 2,339 | 1,116 → 907 | 0 / 0 |
| 8 | after | 15.10 | 2,804 → 2,556 | 1,057 → 1,238 | 0 / 0 |
| 9 | book0 | 18.29 | 2,943 → 1,952 | 757 → 559 | 1 / 1 |
| 10 | one | 23.00 | 3,242 → 1,903 | 828 → 1,165 | 1 / 1 |
| 11 | two | 30.00 | 2,701 → 1,830 | 1,022 → 523 | 2 / 2 |
| 12 | three | 43.00 | 4,887 → 1,776 | 1,594 → 459 | 3 / 3 |
| 13 | limit | 54.00 | 4,918 → 2,787 | 1,713 → 864 | 3 / 3 |
| 14 | cap | 55.00 | 5,346 → 2,578 | 2,348 → 605 | 3 / 4 |
| 15 | mid0 | 5.86 | 1,679 → 2,397 | 294 → 1,366 | 0 / 0 |
| 16 | reply | 2.44 | 5,233 → 815 | 611 → 168 | 0 / 0 |

The adaptive policy was faster in 15 of 16 pairs on macOS 15 and 11 of 16 on macOS 26. All 64 outputs matched a new full decode after trimming. Among the six longest recordings, the new policy won 11 of 12 pairs. At 23 seconds on macOS 26, reusing one window still left 1,165 ms of waiting, up from 828 ms. Both hosts took longer on the 5.86-second reading immediately after the 55-second take. A fast or slow host can affect both the schedule and the final call. These runs do not establish an OS-specific effect.

The [CSV](mac-0.6.2-paced.csv) contains 604 attempts in total. The last 80 are these 64 comparisons and the 16 first-take tests. They all returned text. The seven earlier failures are included.
