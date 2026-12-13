#!/usr/bin/env python3
"""Validate paired Mac reports on the runner and print a text-free holdout audit."""

import hashlib
import json
import math
from pathlib import Path
import sys

from holdout import RAW, WAV, source


def check(condition, message):
    if not condition:
        raise ValueError(message)


def validate_manifest(manifest):
    clips = manifest["clips"]
    check(manifest["split"] == "holdout" and manifest["revision"] == source.REVISION
          and len(clips) == len(WAV) == 24, "Unexpected holdout split, revision or size")
    calls = []
    for index, speaker in enumerate(sorted(RAW)):
        pair = index + 1
        calls.append(speaker.split("-")[0])
        first, second = clips[index * 2:index * 2 + 2]
        slow, fast = (first, second) if pair % 2 else (second, first)
        for k, (clip, pace) in enumerate(((slow, "slower"), (fast, "faster"))):
            suffix = list(WAV)[index * 2 + k]
            check(clip["id"] == "edacc_" + suffix and clip["sha256"] == WAV[suffix]
                  and clip["pair"] == pair and clip["pace"] == pace
                  and clip["accent"] == RAW[speaker], "Holdout pairing or order changed")
            check(clip["flaggedReference"] is (suffix == "01_00648"),
                  "Incorrect suspect-reference marker")
            check(len(clip["reference"].split()) == clip["referenceWords"]
                  and 5 <= clip["referenceWords"] <= 25 and 1.2 <= clip["seconds"] <= 8,
                  "Invalid holdout reference length or duration")
        gap = 60 * (fast["referenceWords"] / fast["seconds"] - slow["referenceWords"] / slow["seconds"])
        check(gap >= 20, "Insufficient within-speaker pace contrast")
    check(len(set(calls)) == 8 and not set(calls).intersection(
        s.split("-")[0] for s, *_ in source.PAIRS), "Conversations overlap with development")
    check(len({" ".join(c["reference"].lower().split()) for c in clips}) == 24,
          "Duplicate holdout reference")
    for pace, count in (("slower", 136), ("faster", 111)):
        check(sum(c["referenceWords"] for c in clips if c["pace"] == pace) == count,
              "Holdout word denominator changed")
    return calls


def valid_time(value):
    return type(value) in (int, float) and math.isfinite(value) and value >= 0


def validate_report(clips, report, precision):
    rows = report["rows"]
    check(report["split"] == "holdout" and report["revision"] == source.REVISION
          and report["precision"] is precision and len(rows) == 24,
          "Missing clips, wrong revision or wrong model condition")
    for index, (row, clip) in enumerate(zip(rows, clips)):
        check(all(row[k] == clip[k] for k in ("id", "pair", "pace", "accent", "referenceWords")),
              "Different clips, order, labels or reference length")
        check(abs(row["audioMs"] - 1000 * clip["seconds"]) < 2
              and abs(row["wpm"] - 60_000 * clip["referenceWords"] / row["audioMs"]) < 1e-5,
              "Wrong duration or speaking rate")
        check(all(type(row[k]) is int and row[k] >= 0 for k in ("errors", "swappedReferenceErrors"))
              and abs(row["wordErrorRate"] - row["errors"] / row["referenceWords"]) < 1e-8,
              "Invalid per-clip edit counts")
        check(valid_time(row["maxFeedLagMs"]) and
              (row.get("firstLivePartialMs") is None or valid_time(row["firstLivePartialMs"])),
              "Invalid packet or partial timing")
        if row.get("failure") is not None:
            # Adjacent rows are the two turns of the same verified pair.
            check(row["errors"] == clip["referenceWords"]
                  and row["swappedReferenceErrors"] == clips[index ^ 1]["referenceWords"]
                  and row.get("stopToFinalMs") is None, "Failed final was not counted as empty")
        else:
            check(valid_time(row.get("stopToFinalMs")), "Successful final lacks a timing")
    for label in ("overall", "slower", "faster"):
        group = [r for r in rows if label == "overall" or r["pace"] == label]
        total = report[label]
        words = sum(r["referenceWords"] for r in group)
        errors = sum(r["errors"] for r in group)
        check(total["clips"] == len(group) and total["referenceWords"] == words
              and total["errors"] == errors and abs(total["wordErrorRate"] - errors / words) < 1e-8
              and total["exact"] == sum(r["errors"] == 0 for r in group)
              and total["failed"] == sum(r.get("failure") is not None for r in group)
              and total["missingLivePartial"] == sum(r.get("firstLivePartialMs") is None for r in group),
              "Incorrect aggregate for " + label)
    check(report["status"] == ("failedFinals" if report["overall"]["failed"] else "complete"),
          "Status does not agree with failed finals")
    shuffled = sum(r["swappedReferenceErrors"] for r in rows)
    check(abs(report["swappedReferenceWordErrorRate"] - shuffled / 247) < 1e-8,
          "Incorrect swapped-reference denominator")
    return shuffled


def timings(rows, field):
    times = sorted(row[field] for row in rows if row.get(field) is not None)
    return {"observed": len(times), "missing": len(rows) - len(times),
            "p50Ms": round(times[math.ceil(len(times) * .50) - 1], 2) if times else None,
            "p95Ms": round(times[math.ceil(len(times) * .95) - 1], 2) if times else None}


def compare(paired):
    words = sum(a["referenceWords"] for a, _ in paired)
    left = sum(a["errors"] for a, _ in paired)
    right = sum(b["errors"] for _, b in paired)
    return dict(clips=len(paired), words=words, streamErrors=left, secondPassErrors=right,
                streamWER=round(left / words, 6), secondPassWER=round(right / words, 6),
                editsSaved=left - right)


def audit(manifest, stream, second):
    clips = manifest["clips"]
    calls = validate_manifest(manifest)
    controls = {}
    for label, report, precision in (("stream", stream, False), ("secondPass", second, True)):
        shuffled = validate_report(clips, report, precision)
        rows = report["rows"]
        controls[label] = dict(failed=report["overall"]["failed"], exact=report["overall"]["exact"],
                               swappedErrors=shuffled, swappedWER=round(shuffled / 247, 6),
                               alignedBetter=shuffled > report["overall"]["errors"],
                               firstPartial=timings(rows, "firstLivePartialMs"),
                               afterStop=timings(rows, "stopToFinalMs"),
                               maxPacketLagMs=round(max(r["maxFeedLagMs"] for r in rows), 2))
    paired = list(zip(stream["rows"], second["rows"]))
    check(all(a["audioMs"] == b["audioMs"] for a, b in paired), "Different audio durations")
    primary = compare(paired)
    check(primary["words"] == 247, "Wrong primary denominator")
    sensitivity = compare([(a, b) for a, b in paired if a["id"] != "edacc_01_00648"])
    check(sensitivity["words"] == 239, "Wrong sensitivity denominator")

    # Preserve the two turns per speaker and any partner from the same call.
    # Removing one conversation is a sensitivity check, not a confidence interval.
    omissions = []
    for call in sorted(set(calls)):
        excluded = [i + 1 for i, value in enumerate(calls) if value == call]
        result = compare([(a, b) for a, b in paired if a["pair"] not in excluded])
        omissions.append(dict(omittedPairs=excluded, **result))
    effects = [compare([(a, b) for a, b in paired if a["pair"] == i])["editsSaved"]
               for i in range(1, 13)]
    passed = all(c["alignedBetter"] and not c["failed"] for c in controls.values())
    required = all(c["alignedBetter"] for c in controls.values()) and not controls["secondPass"]["failed"]
    return dict(split="holdout", source="EdAcc test, Sanabria et al., https://doi.org/10.7488/ds/7914",
                revision=source.REVISION, checksPassed=passed, requiredFinalsPassed=required,
                overall=primary, controls=controls,
                slower=compare([(a, b) for a, b in paired if a["pace"] == "slower"]),
                faster=compare([(a, b) for a, b in paired if a["pace"] == "faster"]),
                withoutFlaggedReference=sensitivity, editsSavedByPair=effects,
                improvedPairs=sum(x > 0 for x in effects), worsePairs=sum(x < 0 for x in effects),
                tiedPairs=effects.count(0), omitEachConversation=omissions)


def main():
    if len(sys.argv) != 4:
        sys.exit("Usage: holdout_check.py FIXTURE_DIR STREAM.json SECOND_PASS.json")
    paths = [Path(sys.argv[1]) / "manifest.json", Path(sys.argv[2]), Path(sys.argv[3])]
    payloads = [path.read_bytes() for path in paths]
    result = audit(*(json.loads(content) for content in payloads))
    result["sha256"] = {name: hashlib.sha256(data).hexdigest()
                        for name, data in zip(("manifest", "stream", "secondPass"), payloads)}
    print(json.dumps(result, indent=2, allow_nan=False))
    if not result["requiredFinalsPassed"]:
        sys.exit("The final decoder lost a take or a swapped-reference control failed.")
    if not result["checksPassed"]:
        print("Streaming-only control failed one or more takes. All deletions count.",file=sys.stderr)


if __name__ == "__main__":
    main()
