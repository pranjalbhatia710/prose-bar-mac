# What the checks cover

See the [Mac 0.6.2 results](mac-0.6.2.md) for the installed app, recordings up to 55 seconds and the focus-switch test. The [timing experiments](mac-0.6.2-experiments.md) include the slower cases and timeouts. The [Mac 0.6.1 report](mac-0.6.1.md) covers the earlier release and two recordings that returned no text in either decoder.

Prose Bar has three different boundaries where mistakes matter. A transcript can be wrong, the editor can change its meaning, or a correct edit can go to the wrong field. A pass in one group says nothing about the others.

## Speech

A fresh public Apple silicon runner builds the app from an explicit file list and the [pinned FluidAudio source](https://github.com/FluidInference/FluidAudio/tree/a4a2679591e9c9c2fa73c417f60c5cdc1930bdfb). The speech weights download on the runner. No API key, private text, microphone or speaker is required. FluidAudio’s Apache 2.0 license accompanies the app in its Resources folder.

- `--speed-check` times the first model preparation, first take and 20 more takes alternating two synthesis rates. Repeating two recordings measures timing variability. It cannot establish real speech accuracy. No artificial wait for the first partial or the last consonant is added to the input. Decoder lookahead after Stop counts against final latency.
- `--stream-check` feeds a different synthesized phrase and requires words before Stop, an exact normalized transcript, a correct insertion, and a copy to a private pasteboard with no write after a selection change.
- [`--passage-check`](../mac/tests/PassageCheck.swift) feeds timed packets from public readings. It checks the audio sample count, text bytes after trimming, word errors and the last word on longer recordings. A second pass decodes the complete recording without the cache. The [release check](../capture/mac_release.py) requires at least one reused window on every recording of 18.29 seconds or longer on each clean Mac.
- `--accent-check` uses the [conversational protocol](../benchmarks/README.md). Two different clips from each of eight speakers run through both modes. A deliberately wrong reference swaps the two turns from the same person. `benchmarks/compare.py` verifies the denominators, pairs and control, then recomputes latency distributions. Speakers’ own descriptions are recorded in the public benchmark. The app never infers or selects an accent.
- Run with `PROSE_PRECISION=1` to add Parakeet TDT v3 on the complete take. The same small streaming recognizer produces provisional words in both modes. Microphone noise, user reaction time, launching the app, manual approval and network editing are outside these timings.

## What changed during validation

The [first held-out comparison](https://github.com/pranjalbhatia710/prose-bar-mac/actions/runs/49074715818) used 24 conversational turns from 12 speakers across eight calls. Streaming alone made 78 word edits against 247 reference words. The second pass made 48. Six final turns matched exactly after text normalization. Swapping the two references per speaker raised the second-pass error count to 278. The drop was smaller for the faster turns. See the [fixed protocol](../benchmarks/holdout.md) for selection and the disputed reference. Later runs on these same clips check for regressions. They are not independent new evidence.

- The [alternative encoder](https://github.com/pranjalbhatia710/prose-bar-mac/actions/runs/49076488241) increased errors from 31 to 32 across the 167 development words. It got three full turns right instead of two, but took a median 329 ms after Stop compared with 233 ms. The original encoding stays in the app.
- [Windows endpoint padding](https://github.com/pranjalbhatia710/prose-bar-mac/actions/runs/49075995445) improved some clips and damaged others. It did not improve the number of exact matches. No padding was added to the shipped decoder.
- A [clean Mac installation](https://github.com/pranjalbhatia710/prose-bar-mac/actions/runs/49077232561) timed out after “blue sky over” on the second take. The app refused to deliver an incomplete phrase. After Stop, the final decoder now receives all queued audio without computing more intermediate predictions. Its watchdog allows eight seconds. Normal completion returns immediately.
- A [second installation](https://github.com/pranjalbhatia710/prose-bar-mac/actions/runs/49078431419) returned the full phrase but missed a preview before Stop on a 1.4-second take. The streaming engine now runs its first prediction on silence in setup and resets before accepting real input. Cold setup timings include that work. The test still requires a live partial on both attempts.
- If the recognizers disagree about quantities, timing, a negative or a commitment, the Mac can hold the result for review. A missing preview or an error both models agree on can still go unnoticed. These checks never silently replace a word or train on the draft.

## Destination

`bash mac/build.sh` exercises the local rules, mocked connector replies and failures, keyboard handling, insertion and undo. `--pad-check` makes the same draft take two routes in a real native editor. Approval before the edit is visible, an old approval, a changed style, a changed deadline or one differing byte after Undo fails the check.

The [focus test](../mac/tests/PadCheck.swift) queues ⌘Return while Insert is visible, makes another AppKit window key and returns to the Pad. It dispatches the old key and an old Insert callback after Copy appears. The draft and the private pasteboard's change count must stay untouched. Only a new approval can copy that final transcript. The test also lets a shortened insertion deadline expire with Insert still visible. The first shortcut must present Copy without writing anything. The [selection test](../mac/tests/SelectionCheck.swift) checks a decline during the last validation and a separate Copy action. A separate check rejects approval on the live side of a comparison.

The [separate-process fixture](../mac/tests/outside/README.md) creates two real AppKit windows and a second process. It uses a controlled input transport. The last control deliberately sends the write to the wrong window **inside** the receiving app. A readback can detect that violation only after the write. Prose must withhold a success report and never retry or copy automatically. Host software that ignores the supplied range or reuses field IDs is unsuitable for direct insertion.

This exercise does not verify the system input method in individual releases of Messages, Mail, Slack or browsers. A selected keyboard, a real microphone and a destination that implements the required document access need their own manual checks.

## Film and review checks

On one [cold native capture](https://github.com/pranjalbhatia710/prose-bar-mac/actions/runs/49144367593), the first Messages suggestion took 569 ms to paint. A 476 ms sweep could finish before it became visible. The mark now starts on the first draw. The button and keyboard approval use that same signal. Both styles must retain one stable row of text through the entire animation.

One [short macOS 15 trial](https://github.com/pranjalbhatia710/prose-bar-mac/actions/runs/49145766512) returned the correct final sentence without previewing it before Stop. Prose now reuses the full-take recognizer’s 16 kHz samples for the streaming preview. The packet check covers the first 4,960 new samples after left context, a 5,120-sample hop, a larger callback and a short tail. A very short take can still finish before the first preview.

The [fast spoken example](../benchmarks/fast_voice.py) uses the same 73,561 samples on both platforms. Its 18 words take 4.60 seconds. The local preview can disagree with the final pass. The Mac check waits for review in that case, validates the actual transcript and target, then exercises explicit approval. Each edit must keep “by noon on Tuesday”. Undo must bring every original byte back, including punctuation.

The [overlapping preview control](https://github.com/pranjalbhatia710/prose-bar-mac/actions/runs/49077665551) flagged 16 of 95 Messages frames and 17 of 98 Email frames where the word region differed materially from the settled version. This counts changing pixels, not the number of frames with a grammatical error.

The Mac review now has one text layout and a separate signature underneath. The fixed fixture requires a single image hash for the complete sentence and at least three states of the mark. The signature strip cannot contain dark text. Windows updates one native Review field and animates only the header mark. Both apps assert exact local outputs for the full prefaced draft, the same Tuesday deadline and byte-for-byte or ordinal restoration.

[The encoder](../capture/encode.py) uses native view captures and the monotonic clock. The 60 fps output repeats frames during pauses and when a hosted window draws more slowly. The [decoded check](../capture/audit_frames.py) compares dark pixels within each fixed sentence area against the settled capture, allowing compression noise and caret blinking. The [tour](../capture/tour.py) repeats the check on the actual chapters after encoding, verifies frame counts and checks the public audio in both reading scenes. It adds captions and a surround. This is a scripted exercise in the app's own views. It cannot establish physical screen refresh, hardware microphone latency or third-party compatibility.

On Windows, the [separate receiver](../windows/QuickPaste.cs) runs in a second process. It checks focus return and uses the real Windows clipboard on a disposable host. Only the receiver initiates Paste and Undo. That is the user action outside Prose. The test skips occupied clipboards. The tour requires a successful run, including cleanup.

## Packaging

The launcher builds a compressed disk image on a standard GitHub macOS runner. The verifier mounts it read-only, compares its embedded app with the tested build, checks both signatures and exercises updates on isolated paths. Failed registration and failed launch are forced separately. Both must restore the original copy.

The separate hosted first-install check refuses an existing copy. It verifies the target path, actual registration, Launch Services startup, presence of the setup window and availability of the input server. It leaves the selected keyboard alone. Tests that introduce prompts must never disable platform security or grant themselves permissions.

## Try it privately

1. Use a blank Prose Pad. Speak a short sentence containing “might” and a time. Stop, check both words, then undo. Change the selection before stopping a second take. The selection must survive.
2. Use **Try an example**. Review in Messages style, apply and undo. Switch to Email, apply and undo. The original text and Tuesday deadline must return exactly.
3. For another app, use only an unsent scratch document. Switch to a second field while speaking. If Prose cannot verify the original field, expect Copy or a review message. If a write is uncertain, look at the field before pasting.
4. Test with a missing keyboard, denied microphone, disconnected headset, a quiet room, background speech and rapid final words. Record counts and timings only. Check names, dates, prices, negations and attribution, including cases where the model sounds confident.
5. Use Reduce Motion and a narrow screen. The edit must stay reviewable without animation and all controls must remain reachable.

The [Windows companion](../windows/README.md) uses native Windows Forms controls it owns. Its result is independent of macOS input method and Apple speech timing.
