# Mac 0.6.1 timing and transcript checks

After Stop, Prose checks the whole recording. Even a two-second reply used to go through an encoder sized for about 15 seconds. For speech up to 4.88 seconds (78,080 samples at 16 kHz), the [shorter graph](../benchmarks/short_encoder.py) works on 64 time positions instead of 188. It keeps every audio sample and uses the same [Parakeet weights](../mac/Parakeet-NOTICE.txt). The [app](../mac/ShortEncoder.swift) uses the original graph for anything longer, for an unrecognized weight file, or if the short inference fails or returns no text. Setup warms the shorter path when available. An upgrade can use the original graph while the smaller one compiles.

The [release build](https://github.com/pranjalbhatia710/prose-bar-mac/actions/runs/49159813746) checked that the final “didn’t” survived on either side of the cutoff. The test added silence at the beginning of the same public clip to reach 78,080 and 78,081 samples. It also simulated a short decoder failure and checked the fallback text byte for byte. The 21 timed synthetic takes were exact after normalization.

## Two clean installations

Each GitHub-hosted Apple silicon runner tested one extracted copy of 0.6.0 and one installed copy of 0.6.1. Each recording played at its original speed and the test called Stop with the last packet. Times below end at the final transcript callback, before editing and insertion. The 2.45-second reading used the median of three warm runs per app in the order old, new, new, old, old, new. Each app also decoded the same 24 conversational turns once. The two versions ran in opposite block orders on the two systems. The conversation table uses nearest-rank percentiles. All times are milliseconds.

| Hosted system | Warm median, old → new | Conversation p50, old → new | Conversation p95, old → new | Faster turns |
| --- | ---: | ---: | ---: | ---: |
| [macOS 15.8.3](https://github.com/pranjalbhatia710/prose-bar-mac/actions/runs/49160508312) | 1,906 → 782 | 2,117 → 1,390 | 3,505 → 3,020 | 22/24 |
| [macOS 26.7.3](https://github.com/pranjalbhatia710/prose-bar-mac/actions/runs/49160513757) | 338 → 206 | 346 → 750 | 1,102 → 1,085 | 9/24 |

Final decoding accounted for 774 of 782 ms on the median warm take on macOS 15 and 205 of 206 ms on 26. Draining the input queue took at most 7 ms across the six new warm trials. These counters are truncated to whole milliseconds.

On both clean hosts the final UTF-8 transcripts matched a full-window replay on all 40 fixed EdAcc turns. The shorter path handled 32. Word error counts stayed at 31/167 on the development clips and 48/247 on the earlier held-out set. Reusing the same voices tests regressions. It cannot guarantee a result on another accent, microphone or Mac. The app retains an eight-second watchdog after Stop. The test separately logs playback, time after Stop and any take longer than the previous combined 13-second test deadline.

### Reversing the order

The first macOS 26 conversation test got slower. We repeated it on new runners with the same two disk images. [The second test](../benchmarks/crossover.py) ran old, new, new, old. The first two blocks played all 20 short recordings before the four longer ones. The last two blocks played the same files in reverse order. This time both apps ran from verified copies in a temporary directory. Each row summarizes 48 paired timings from 24 clips played twice, with nearest-rank p50 in milliseconds. [Download the per-take timings](mac-0.6.1-order.csv).

| Hosted system | All, old → new | Up to 4.88 s, old → new | Faster short | Longer, old → new | Faster long |
| --- | ---: | ---: | ---: | ---: | ---: |
| [macOS 15.8.3](https://github.com/pranjalbhatia710/prose-bar-mac/actions/runs/49161772131) | 1,865 → 993 | 1,841 → 814 | 39/40 | 2,236 → 2,563 | 1/8 |
| [macOS 26.7.3](https://github.com/pranjalbhatia710/prose-bar-mac/actions/runs/49161763731) | 500 → 495 | 374 → 329 | 25/40 | 1,031 → 1,008 | 3/8 |

On 15 the benefit was concentrated in short speech. On 26 the overall median barely changed, and the slowest take took 3,607 ms. With the old app first, the median rose from 453 to 566 ms. With the new app first, it fell from 594 to 329 ms. These runs cannot separate scheduling, memory pressure and model warm-up. Do not infer a fixed speedup from the single reading.

All eight blocks scored 48 word errors out of 247. In the initial macOS 26 test the new build asked for review on one additional turn. Both versions missed a live preview on one of the 24 clips on each clean host. The 0.6.1 restart median was 1,326 ms on 15 and 1,507 ms on 26, compared with 3,221 and 1,065 ms on 0.6.0. Those runs included reopening the installed models.

### 64 further recordings

The separate [decoder experiment](../benchmarks/independent.py) locked 64 additional turns from the same [EdAcc source](../benchmarks/holdout.md#credits) before scoring. It excludes the previous 40 audio hashes, IDs and reference sequences. The speakers can overlap. The selection included the 16 longest eligible clips and 48 more ordered by the hash of each ID. Nine lasted at least four seconds. The longest had 76,000 samples.

The [first attempt](https://github.com/pranjalbhatia710/prose-bar-mac/actions/runs/49161768011) found a text difference, then stopped when a decoder returned no words. The [revised test](../mac/tests/WindowCheck.swift) kept every clip, scored every missing word as a deletion and retried the shipping fallback on differences. The test still requires every result to be present and byte-identical. **That strict check failed on both systems.**

| System | Original errors | Short errors | Same normalized words | Same UTF-8 | Blank on both | Decoder p50, old → new |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| [macOS 15](https://github.com/pranjalbhatia710/prose-bar-mac/actions/runs/49162785584) | 149/527 | 149/527 | 64/64 | 63/64 | 2 | 2,178 → 963 ms |
| [macOS 26](https://github.com/pranjalbhatia710/prose-bar-mac/actions/runs/49162723777) | 150/527 | 150/527 | 64/64 | 63/64 | 2 | 265 → 156 ms |

No recording gained or lost a word error when switching encoders on the same host. The two hosts differed by one error on `edacc_09_00195`. The two blanks (`edacc_06_00584` and `edacc_04_00341`) are included in both equality columns. Replaying those two clips through the original encoder also produced no words. On `edacc_05_00713` the text differed after trimming but the [normalized words](../mac/DictationMetrics.swift) matched. Both encoders had two word errors on that recording.

These timings isolate the final decoder in a test executable. They exclude live preview, device setup, fallback retries, review and insertion. The order of the two decoders alternated by recording. [Per-recording measurements](mac-0.6.1-decoders.csv) are truncated to whole milliseconds in the job log. The table uses nearest-rank medians calculated on the original durations, rounded once. No transcript text or audio is included.

### What the earlier 129 ms measured

[Windows](https://github.com/pranjalbhatia710/prose-bar-mac/actions/runs/49147514813) started the ONNX worker during the 2.45-second recording. Worker startup itself took 1,399–1,502 ms. From the second F8 press to Review, the three runs took 128, 144 and 129 ms. The previous warm Mac measurements were single readings from Stop to the transcript on [macOS 15](https://github.com/pranjalbhatia710/prose-bar-mac/actions/runs/49147497833) and [macOS 26](https://github.com/pranjalbhatia710/prose-bar-mac/actions/runs/49147504423). Those took 2,193 and 1,362 ms. That comparison mixes systems, runtimes and endpoints. On the same 247 reference words, the [earlier results](https://github.com/pranjalbhatia710/prose-bar-mac/releases/download/v0.6.0/Prose-Checks.zip) show 69 word errors on Windows and 48 on Mac.

The macOS app runs a preview while you speak and a separate local recognition pass after Stop. A [smaller final model](https://github.com/pranjalbhatia710/prose-bar-mac/actions/runs/49083648722) brought the development median down to 112 ms but raised word errors from 31 to 52. The new path keeps the original final model weights and removes unused padding. The clean-install reports separate time draining input, preparing the decoder and recognizing speech. The film measures insertion and review separately.

### Other controls

A [discarded variant](https://github.com/pranjalbhatia710/prose-bar-mac/actions/runs/49157267965) opened a different model partway through longer takes. A fresh Mac missed one of 24 final transcripts even though the builder had passed. An earlier [macOS 15 comparison](https://github.com/pranjalbhatia710/prose-bar-mac/actions/runs/49157263160) also stopped on a timeout in the old binary. Warming both final paths on another build coincided with missed previews on [15](https://github.com/pranjalbhatia710/prose-bar-mac/actions/runs/49158905527) and [26](https://github.com/pranjalbhatia710/prose-bar-mac/actions/runs/49158911414). Both final transcripts were correct. The release keeps the original preview model and warms one final decoder. The [encoder-only controls](https://github.com/pranjalbhatia710/prose-bar-mac/actions/runs/49155624960) reported a virtual M1 with no Neural Engine on the device list.

## What appears in the recording

In the [25-second film](https://github.com/pranjalbhatia710/prose-bar-mac/releases/download/v0.6.1/Prose-tour.mp4) the human speech took 739 ms to recognize and 742 ms to insert. The text appeared in the captured frame 770 ms after Stop. The 235 wpm synthetic clip took 1,053 ms to reach review. The first visible review frame landed at 1,085 ms. Neither take was sped up.

The [assembly check](https://github.com/pranjalbhatia710/prose-bar-mac/actions/runs/49161720438) copied video packets and verified all 1,481 source frames against the final tour after decoding. It also checked the sound against a control shifted by 250 ms. [Download the raw timing receipts, per-turn counts and frame checks](https://github.com/pranjalbhatia710/prose-bar-mac/releases/download/v0.6.1/Prose-Checks.zip). The demo uses paced recordings and scripted actions in the app. Physical microphone capture and global keyboard input into third-party apps are outside this test.
