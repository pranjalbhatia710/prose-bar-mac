# Prose Bar 0.6.2 on Mac

[Download](https://github.com/pranjalbhatia710/prose-bar-mac/releases/download/v0.6.2/Prose-Bar.dmg) · [Watch the tour](https://github.com/pranjalbhatia710/prose-bar-mac/releases/download/v0.6.2/Prose-tour.mp4) · [Download the evidence](https://github.com/pranjalbhatia710/prose-bar-mac/releases/download/v0.6.2/Prose-Checks.zip) · [Earlier timing experiments](mac-0.6.2-experiments.md)

[Build fe8d925](https://github.com/pranjalbhatia710/prose-bar-mac/commit/fe8d92517eff4d2edadaa7dae9d66e1ad09dd393) prepares both encoder sizes for short and long inputs and reuses recognizer results for completed sections of long recordings. After Stop, the app still processes the ending with the full context, then assembles the transcript. The first take no longer starts an extra silent prediction just before a short recording ends. [How the scheduler works and where it failed](mac-0.6.2-experiments.md).

## Timing the installed app

Two clean GitHub-hosted Apple silicon Macs mounted the same disk image with developer tools hidden for installation, registered and launched the app, checked setup, then decoded recorded speech. The [verification job](https://github.com/pranjalbhatia710/prose-bar-mac/actions/runs/49223465500) checks the build ID, DMG digest, sample and word counts, per-recording errors, reuse and footage.

| Time after Stop | [macOS 15.8.3](https://github.com/pranjalbhatia710/prose-bar-mac/actions/runs/49220324628) | [macOS 26.7.3](https://github.com/pranjalbhatia710/prose-bar-mac/actions/runs/49220329995) |
| --- | ---: | ---: |
| One 2.44 s reply, warm median of 3, 0.6.1 → 0.6.2 | 676 → 641 ms | 252 → 541 ms |
| 24 conversations, p50, 0.6.1 → 0.6.2 | 684 → 626 ms | 1,025 → 1,098 ms |
| Same conversations, p95 | 1,833 → 2,224 ms | 6,473 → 6,940 ms |
| Faster on 0.6.2 | 10 of 24 | 12 of 24 |

The warm test alternates two builds over six runs. The conversation test uses one block per build, with the order reversed on the other host. Percentiles use nearest rank. These are final transcript times. Time to first words, manual review and insertion are different measurements. The 129 ms Windows comparison was a warm median on one short recording with a different decoder and endpoint.

On macOS 26 the slowest conversational clip lasted 7.45 seconds. The new build took 7,697 ms after Stop, of which 7,687 ms was the final decode. The next 1.87-second reply waited 5,185 ms on preparation before a 637 ms decode. This can happen when a silent prediction for the short encoder is still in progress. Both versions had slow calls on this machine. The timing data cannot identify the cause inside Core ML. Short replies and conversations did not get consistently faster.

### Longer readings

The table shows elapsed milliseconds on 0.6.2. Values after the slash count windows reused. The 18.29-second reading is uninterrupted. Longer cases concatenate readings by the same speaker. The last two reach the configured recording limit or come within one second of it.

| Audio | macOS 15, ms / windows | macOS 26, ms / windows |
| --- | ---: | ---: |
| 14.90 s | 1,996 / 0 | 545 / 0 |
| 15.10 s | 1,741 / 0 | 1,022 / 0 |
| 18.29 s | 1,430 / 1 | 405 / 1 |
| 23 s | 1,506 / 1 | 357 / 1 |
| 30 s | 1,476 / 2 | 1,234 / 2 |
| 43 s | 1,559 / 3 | 426 / 3 |
| 54 s | 1,924 / 3 | 604 / 3 |
| 55 s | 1,603 / 4 | 425 / 4 |

A separate [paired experiment](mac-0.6.2-experiments.md#the-adaptive-policy-in-reverse-order) compared the old and new policies on the same hosts within that experiment. It found shorter waits in 11 of 12 pairs at 18.29 seconds or longer. Reuse did not guarantee a win. The 23-second case on one host regressed from 828 ms to 1,165 ms. Different jobs have different hardware contention. Avoid comparing an old time from one job to a new one from another.

### Accuracy

Each installation matched a fresh full replay on 40 conversational turns and 16 reading trials, including the 55-second ending. Checks compare trimmed text bytes on readings and per-turn parity in the [speech test](../mac/tests/AccentCheck.swift). The two hosts replayed the same material. Matching a full run still permits transcription errors. The build job counted 31 word errors over 167 development words and 48 over 247 held-out words, the same totals as 0.6.1. It timed the same 24 held-out recordings at a p50 of 141 ms on its own runner. That gap from both clean installs illustrates the variability. One of those 24 takes lacked a live preview in both versions. See the [recording protocol](../benchmarks/holdout.md).

## What was on screen

The [macOS 26 release run](https://github.com/pranjalbhatia710/prose-bar-mac/actions/runs/49219569505) captured native views at their original timestamps. The videos are encoded at 60 fps. Held frames are repeated when the hosted Mac drew more slowly. These are scripted recordings with public or synthetic input. They include the actual waiting time, with no live microphone or paid rewriting.

- [Longer dictation and Undo](https://github.com/pranjalbhatia710/prose-bar-mac/releases/download/v0.6.2/Prose-passage.mp4) uses one 18.29-second human reading. It took 917 ms after Stop to finish transcription and 920 ms to insert into Prose Pad. The transcript matches the full replay. It has three word errors against the 43-word reference.
- [One recording, two styles](https://github.com/pranjalbhatia710/prose-bar-mac/releases/download/v0.6.2/Prose-pace.mp4) plays a 235 wpm synthetic voice. Review was ready in 921 ms after Stop. Messages and Email are style settings in the same native editor. Both retained “by noon on Tuesday.” Apply and Undo restored the original bytes. The three strokes moved under a stable suggestion. All 29 Messages captures and 31 Email captures showed one text version per style.
- [Compact review](https://github.com/pranjalbhatia710/prose-bar-mac/releases/download/v0.6.2/Prose-compare.mp4) supplies a scripted change from “can” to “can’t” to make the risk easy to see. The provisional version is read-only. Returning to the final wording requires a new approval.
- [First run](https://github.com/pranjalbhatia710/prose-bar-mac/releases/download/v0.6.2/Prose-setup.mp4) shows the native setup screens. [Short dictation](https://github.com/pranjalbhatia710/prose-bar-mac/releases/download/v0.6.2/Prose-reading.mp4) shows a second public reading and Undo.

The [Mac 15 window test](https://github.com/pranjalbhatia710/prose-bar-mac/actions/runs/49219575644) and release checks exercise a real change of key window, a shorter test version of the 100-second insertion lease and a changed selection. A queued Insert in Prose Pad must never become approval to copy. The test checks the private pasteboard change count, including cases where copying the same words would be invisible. A fresh approval can copy after the action changes.

Two AppKit windows and a controlled second process test direct writing and refusal paths. They cannot establish compatibility with every field in Mail, Messages or a browser. The runs do not select a personal keyboard, grant permission, exercise a physical microphone or test Gatekeeper on a browser download. The installer targets Apple silicon on macOS 14 or later. This release was tested on 15 and 26. It is ad hoc signed and unnotarized.

The readings are LibriSpeech 1272-128104-0009 and 1272-135031-0018, Panayotov et al., [OpenSLR 12, CC BY 4.0](https://www.openslr.org/12/), converted to AAC for video. The fast sample uses [Piper](../benchmarks/fast_voice.py). The separate conversational tests use [EdAcc](../benchmarks/holdout.md#credits).

The 52.1-second tour contains 3,126 frames at 60 fps. The measured audio envelope correlation across the three chapters ranged from 0.9995 to 1.0000 at the intended alignment and from −0.0264 to 0.2127 with an artificial 250 ms delay. The [tour report](https://github.com/pranjalbhatia710/prose-bar-mac/releases/download/v0.6.2/Prose-Checks.zip) includes those controls alongside the decoded frame checks. The installer SHA-256 is `a382e1bcb6906218aeb7dbff4ad5e8fcb38545bbf82f2c0516e0c22af63817e3`.
