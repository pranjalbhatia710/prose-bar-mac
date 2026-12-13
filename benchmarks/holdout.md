# EdAcc conversation holdout

Does the final pass still reduce word errors on people and calls outside the original 16-clip sample? The primary comparison uses **24 new turns, 12 speakers, 8 conversations and 247 reference words**. The source durations sum to 90.16 seconds per pass. The 24 WAVs total 2,886,176 bytes.

This set was designed after seeing aggregate development results. We inspected the available metadata to find a feasible sample size. We fixed the rule and the ordered file hashes before decoding the new audio. No predictions, model scores or quality flags enter selection. This is a holdout for this Prose comparison. We cannot establish whether the upstream models encountered these recordings during training.

## Selection

1. Use the [pinned 360-turn index](https://huggingface.co/datasets/abdsha12345/english-asr-testsets/blob/ccdbc4e8a8b09450eb5fa07e02b9004853fcebd5/edacc_by_accent_15/edacc_by_accent_15.jsonl). Exclude **both sides** of every development conversation. Exclude normalized development references after lowercasing and splitting on whitespace.
2. Keep clips of 1.2–8 seconds with 5–25 plain English word tokens and 80–270 reference words per minute. Internal apostrophes are allowed. These choices exclude annotation tags, many interruptions and very short replies. Pace includes pauses.
3. For each speaker, consider every two different references at least 20 WPM apart. Minimize absolute word-count difference. Break ties by wider pace gap, then lexicographic clip IDs. Take all 12 eligible speakers. No accent or geography filter applies.
4. Order by source speaker code and alternate whether the slower or faster clip comes first. The slower half contains 136 words, the faster half 111. Pace is relative to the other turn by that speaker. One person's slower clip can be faster than another person's faster clip.
5. Check all selected IDs against the ordered lock in [holdout.py](holdout.py) and verify each WAV's pinned SHA-256. Never substitute a clip. The staging script uses the [shared downloader](fetch_accents.py) and its 90-second budget on a disposable runner.

| Pair | Self-description in the [primary EdAcc data](https://huggingface.co/datasets/edinburghcstr/edacc) | Slower WPM | Faster WPM |
| --- | --- | ---: | ---: |
| 1 | [International](https://huggingface.co/datasets/edinburghcstr/edacc/viewer/default/test?p=3) | 169 | 222 |
| 2 | [Romanian](https://huggingface.co/datasets/edinburghcstr/edacc/viewer/default/test?p=12) | 88 | 133 |
| 3 | [Standard Indian English](https://huggingface.co/datasets/edinburghcstr/edacc/viewer/default/test?p=12) | 196 | 231 |
| 4 | [Asian](https://huggingface.co/datasets/edinburghcstr/edacc/viewer/default/test?p=2) | 94 | 158 |
| 5 | [NA](https://huggingface.co/datasets/edinburghcstr/edacc/viewer/default/test?p=2) | 125 | 179 |
| 6 | [Latin](https://huggingface.co/datasets/edinburghcstr/edacc/viewer/default/test?p=15) | 159 | 221 |
| 7 | [Latín American](https://huggingface.co/datasets/edinburghcstr/edacc/viewer/default/test?p=15) | 133 | 163 |
| 8 | [French](https://huggingface.co/datasets/edinburghcstr/edacc/viewer/default/test?p=27) | 144 | 263 |
| 9 | [European](https://huggingface.co/datasets/edinburghcstr/edacc/viewer/default/test?p=62) | 171 | 201 |
| 10 | [Afrian](https://huggingface.co/datasets/edinburghcstr/edacc/viewer/default/test?p=17) | 141 | 257 |
| 11 | [Nigerian](https://huggingface.co/datasets/edinburghcstr/edacc/viewer/default/test?p=17) | 209 | 229 |
| 12 | [Fluent](https://huggingface.co/datasets/edinburghcstr/edacc/viewer/default/test?p=72) | 109 | 210 |

Descriptions preserve the public `raw_accent` field with surrounding whitespace removed. “NA” indicates a missing description. “Afrian” and “Fluent” are the supplied strings. Avoid inferring origins or counting these as twelve distinct accents. WPM above is rounded for display.

## Hosted Mac reproduction

After building the app on a disposable hosted Mac, use a bounded CI step. Run the checker before deleting its temporary inputs. Only reports should leave the runner.

```bash
set -euo pipefail
mkdir -p dist
export PROSE_ACCENT_DIR="$RUNNER_TEMP/prose-holdout" PROSE_HOLDOUT=1
python3 -B benchmarks/holdout.py "$PROSE_ACCENT_DIR"
trap 'rm -rf "$PROSE_ACCENT_DIR"' EXIT
rc=0
for variant in 0 1
do
  export PROSE_PRECISION="$variant" PROSE_ACCENT_REPORT="$PWD/dist/holdout-$variant.json"
  "mac/build/Prose Bar.app/Contents/MacOS/ProseBar" --accent-check || rc=1
done
python3 -B benchmarks/holdout_check.py "$PROSE_ACCENT_DIR" \
  dist/holdout-0.json dist/holdout-1.json | tee dist/Holdout-Results.json
exit "$rc"
```

## What could overturn the result?

* **Primary comparison.** Use all 247 words. Word error rate is total word edits divided by reference words. Positive `editsSaved` means fewer edits after the local second pass. Zero or a negative value defeats that claim on this sample. Show worse and tied pairs alongside improvements. The audit measures edits against the reference, without observing people editing.
* **Failures and alignment.** A failed final costs every reference word as a deletion, including against the alternate reference in the swapped control. Both modes must score better on the correct references than when each speaker's two transcripts are swapped. The checker emits the audit and exits nonzero for failed finals or a failed alignment control. Structural mismatches abort without a valid audit. A successful check does not imply the second pass won.
* **Reference quality.** The subset maintainer's [flags](https://huggingface.co/datasets/abdsha12345/english-asr-testsets/blob/ccdbc4e8a8b09450eb5fa07e02b9004853fcebd5/label_flags/edacc_by_accent_15.txt) reflect disagreement among other recognizers. One selected clip, `edacc_01_00648`, is flagged. The 239-word sensitivity result omits just that clip. A reversal means the result depends on a disputed reference.
* **Shared calls.** Four calls contribute both speakers. The eight `omitEachConversation` results remove a complete call at a time. A reversal after removing one call shows that the direction depends on that call. These checks cannot establish an effect across dialects, disentangle pace from wording or supply a population confidence interval.
* **Timing.** Compare the observed first live partial and Stop-to-final timings with their missing counts and maximum packet lag. The [streaming protocol](README.md) replays the same paced audio twice. These timings omit preparation, hardware capture, editing and insertion.

## Release checks

The model choice and failure accounting were fixed before this split was run. On the 16 development clips, the 320 ms live recognizer returned no words twice. The local Parakeet option now requires the TDT v3 pass for every final transcript. The streaming-only run is an experimental baseline. Both reports retain every failed final as deletions. A failed baseline keeps `checksPassed` false. The release requires `requiredFinalsPassed`, which checks complete final delivery and correct reference alignment in both comparisons. A decoder crash, incomplete report, broken pairing or swapped-reference failure fails the job. Scores are reported even when a comparison goes against the expected direction.

## Credits

Ramon Sanabria, Nina Markl, Andrea Carmantini, Ondrej Klejch, Peter Bell and Nikolay Bogoychev, [The Edinburgh International Accents of English Corpus](https://doi.org/10.7488/ds/7914), University of Edinburgh. The [test subset by abdsha12345](https://huggingface.co/datasets/abdsha12345/english-asr-testsets/tree/ccdbc4e8a8b09450eb5fa07e02b9004853fcebd5) provides the human reference texts and 16 kHz mono WAVs. EdAcc materials including the selected accent descriptions are credited under [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/). This protocol selects, pairs and orders existing recordings and trims whitespace from the descriptions. No audio or conversation transcripts are distributed with these scripts.
