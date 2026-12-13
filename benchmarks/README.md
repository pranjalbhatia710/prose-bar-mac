# Conversational speech check

Can the second decoding pass reduce word errors on the **same audio**? The fixed sample has 16 different turns from the EdAcc English test split. Eight people each contribute a slower and a faster turn. The published durations total 60.79 seconds. There are 167 reference words, 72 slower and 95 faster.

## Reproduce on a disposable hosted Mac

After building Prose Bar from the repository root, run these commands in the same GitHub-hosted macOS job. Give the step a bounded timeout that includes model preparation. The first use of each model may download its weights.

```bash
set -eu
app="mac/build/Prose Bar.app/Contents/MacOS/ProseBar"
export PROSE_ACCENT_DIR="$RUNNER_TEMP/prose-accents"
python3 benchmarks/fetch_accents.py "$PROSE_ACCENT_DIR"
status=0
for pass in 0 1
do
  export PROSE_PRECISION="$pass"
  export PROSE_ACCENT_REPORT="$RUNNER_TEMP/accent-$pass.json"
  "$app" --accent-check || status=1
  if test -s "$PROSE_ACCENT_REPORT"
  then
    cat "$PROSE_ACCENT_REPORT"
  fi
done
exit "$status"
```

The fetcher requires a fresh directory immediately inside `RUNNER_TEMP`. It loads only the pinned index, flag list and 16 WAVs. Each file has a byte cap and a SHA-256 check. The whole fetch has a 90-second limit. No credentials or packages are required. Keep audio and the reference manifest on the disposable runner. Only the numeric reports with public clip IDs and accent descriptions should leave it.

## Read the reports

* Compare matching `rows[].id` and check that the reports have the same revision, reference counts and audio durations, with opposite `precision` values. One pass is the streaming decoder alone. The other adds a local final pass. Both get the full original clip from the pinned subset at its natural speed. The reference never enters the recognizer.
* The harness feeds 16 kHz mono PCM in 20 ms packets on a frame clock. It calls Stop immediately after the last packet. First live partial time starts at the stream request and requires an event before Stop. Final latency starts at Stop. Both exclude model preparation, microphone capture, editing and insertion. Check missing events and `maxFeedLagMs` before comparing latencies.
* Word error rate is total word edits divided by total reference words. The app's scorer folds case and punctuation, keeps internal apostrophes and counts filler words. Missing or unusable finals cost one deletion per reference word. A failed final produces a report and a nonzero exit. Model or fixture setup failures produce no accuracy result.
* The negative control `swappedReferenceWordErrorRate` scores each unchanged output against the other turn from that speaker. Both totals use the same 167 reference words. If the true references score as badly as the swapped ones, check the clip alignment and recognition failures before interpreting model differences.
* The paired pace bands use reference words per minute of **whole clip**, including pauses. These are natural conversations with different words, possible overlap and different lengths. The design can reveal a specific failure on a fixed clip. It cannot identify a causal effect of speed or represent a population. Each accent description here belongs to one person.

| Pair | Speaker's description in EdAcc | Slower WPM | Faster WPM |
| --- | --- | ---: | ---: |
| 1 | [English with Scottish inflections](https://huggingface.co/datasets/edinburghcstr/edacc/viewer/default/test?p=0) | 120 | 217 |
| 2 | [Catalan](https://huggingface.co/datasets/edinburghcstr/edacc/viewer/default/test?p=6) | 134 | 229 |
| 3 | [Lithuanian (eastern European)](https://huggingface.co/datasets/edinburghcstr/edacc/viewer/default/test?p=35) | 127 | 194 |
| 4 | [African accent](https://huggingface.co/datasets/edinburghcstr/edacc/viewer/default/test?p=43) | 118 | 181 |
| 5 | [Indian](https://huggingface.co/datasets/edinburghcstr/edacc/viewer/default/test?p=54) | 158 | 205 |
| 6 | [British](https://huggingface.co/datasets/edinburghcstr/edacc/viewer/default/test?p=63) | 112 | 184 |
| 7 | [Israeli](https://huggingface.co/datasets/edinburghcstr/edacc/viewer/default/test?p=75) | 155 | 221 |
| 8 | [Indonesian](https://huggingface.co/datasets/edinburghcstr/edacc/viewer/default/test?p=89) | 131 | 238 |

## Scope and checks

The clip IDs were fixed before decoding. Each pair uses the same public speaker code. The first pace alternates across pairs. We selected short test turns with plain word references, no annotation tags, no duplicate sentences and no IDs on the subset maintainer's suspect-reference list. The list uses disagreement from other speech systems, so excluding those IDs may favor easier audio. Do not compare this subset to a full EdAcc leaderboard score. Treat these examples as evaluation only. Exposure during the original models' pretraining is unknown.

| Check | What would invalidate the comparison |
| --- | --- |
| Integrity | A changed checksum, unexpected speaker or rate, or invalid WAV must abort setup. |
| Missing words | A missing final must count all reference words as errors and fail the run. |
| Matched control | A different input ID, order, duration, model condition or word denominator than planned invalidates pairing. |
| Proposed improvement | Equal or higher pooled word errors with the second pass refute an aggregate reduction here. Report clip regressions, failures and added Stop latency even if the total improves. |

## Credits

Ramon Sanabria, Nina Markl, Andrea Carmantini, Ondrej Klejch, Peter Bell and Nikolay Bogoychev, [The Edinburgh International Accents of English Corpus](https://doi.org/10.7488/ds/7914), University of Edinburgh. [Original data card](https://huggingface.co/datasets/edinburghcstr/edacc) documents the human transcripts and free-form `raw_accent` field. Speaker descriptions above use that field with whitespace trimmed. The standardized `accent` field differs for several speakers.

The [pinned audio subset](https://huggingface.co/datasets/abdsha12345/english-asr-testsets/tree/ccdbc4e8a8b09450eb5fa07e02b9004853fcebd5) by abdsha12345 supplies test clips in 16 kHz mono WAV, their reference text and the [quality flags](https://huggingface.co/datasets/abdsha12345/english-asr-testsets/blob/ccdbc4e8a8b09450eb5fa07e02b9004853fcebd5/label_flags/edacc_by_accent_15.txt). EdAcc materials, including the selected descriptions, are credited under [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/). This check selects, pairs and orders the clips. It redistributes no audio or conversation transcripts.
