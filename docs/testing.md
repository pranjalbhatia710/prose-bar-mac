# What the checks cover

Prose Bar has three different boundaries where mistakes matter. A transcript can be wrong, the editor can change its meaning, or a correct edit can go to the wrong field. A pass in one group says nothing about the others.

## Speech

A fresh public Apple silicon runner builds the app from an explicit file list and the [pinned FluidAudio source](https://github.com/FluidInference/FluidAudio/tree/a4a2679591e9c9c2fa73c417f60c5cdc1930bdfb). The speech weights download on the runner. No API key, private text, microphone or speaker is required. FluidAudio’s Apache 2.0 license accompanies the app in its Resources folder.

- `--speed-check` times the first model preparation, first take and 20 more takes alternating two synthesis rates. Repeating two recordings measures timing variability. It cannot establish real speech accuracy. No artificial wait for the first partial or the last consonant is added to the input. Decoder lookahead after Stop counts against final latency.
- `--stream-check` feeds a different synthesized phrase and requires words before Stop, an exact normalized transcript, a correct insertion, and a copy to a private pasteboard with no write after a selection change.
- `--accent-check` uses the [conversational protocol](../benchmarks/README.md). Two different clips from each of eight speakers run through both modes. A deliberately wrong reference swaps the two turns from the same person. `benchmarks/compare.py` verifies the denominators, pairs and control, then recomputes latency distributions. Speakers’ own descriptions are recorded in the public benchmark. The app never infers or selects an accent.
- Run with `PROSE_PRECISION=1` to add Parakeet TDT v3 on the complete take. The same small streaming recognizer produces provisional words in both modes. Microphone noise, user reaction time, launching the app, manual approval and network editing are outside these timings.

## Destination

`bash mac/build.sh` exercises the local rules, mocked connector replies and failures, keyboard handling, insertion and undo. `--pad-check` makes the same draft take two routes in a real native editor. Approval before the edit is visible, an old approval, a changed style, a changed deadline or one differing byte after Undo fails the check.

The [separate-process fixture](../mac/tests/outside/README.md) creates two real AppKit windows and a second process. It uses a controlled input transport. The last control deliberately sends the write to the wrong window **inside** the receiving app. A readback can detect that violation only after the write. Prose must withhold a success report and never retry or copy automatically. Host software that ignores the supplied range or reuses field IDs is unsuitable for direct insertion.

This exercise does not verify the system input method in individual releases of Messages, Mail, Slack or browsers. A selected keyboard, a real microphone and a destination that implements the required document access need their own manual checks.

## Packaging

The launcher builds a compressed disk image on a standard GitHub macOS runner. The verifier mounts it read-only, compares its embedded app with the tested build, checks both signatures and exercises updates on isolated paths. Failed registration and failed launch are forced separately. Both must restore the original copy.

The separate hosted first-install check refuses an existing copy. It verifies the target path, actual registration, Launch Services startup, presence of the setup window and availability of the input server. It leaves the selected keyboard alone. Tests that introduce prompts must never disable platform security or grant themselves permissions.

## Try it privately

1. Use a blank Prose Pad. Speak a short sentence containing “might” and a time. Stop, check both words, then undo. Change the selection before stopping a second take. The selection must survive.
2. Use **Try an example**. Review in Messages style, apply and undo. Switch to Email, apply and undo. The original text and Tuesday deadline must return exactly.
3. For another app, use only an unsent scratch document. Switch to a second field while speaking. If Prose cannot verify the original field, expect Copy or a review message. If a write is uncertain, look at the field before pasting.
4. Test with a missing keyboard, denied microphone, disconnected headset, a quiet room, background speech and rapid final words. Record counts and timings only. Check names, dates, prices, negations and attribution, including cases where the model sounds confident.
5. Use Reduce Motion and a narrow screen. The edit must stay reviewable without animation and all controls must remain reachable.

The [Windows lab](../windows/README.md) uses native Windows Forms controls it owns. Its result is independent of macOS input method and Apple speech timing.
