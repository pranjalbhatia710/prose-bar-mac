#!/usr/bin/env python3
"""Counterbalance run order and first use of the full encoder.

A clean macOS runner has both exact app bundles. Use the fixed 24 EdAcc
turns twice per version. Never mix these results into the primary run.
Only timing, IDs and edit counts leave the disposable host.
"""
import json
import math
import os
from pathlib import Path
import subprocess
import sys

import holdout


def check(value, why):
    if not value:
        raise ValueError(why)


def stats(values):
    ordered = sorted(values)
    return [round(ordered[math.ceil(p*len(values))-1]) for p in (.50, .95, 1)]


def test(root):
    inputs = root / "fixed"
    inputs.mkdir(mode=0o700)
    holdout.prepare(inputs)
    manifest = inputs / "manifest.json"
    doc = json.loads(manifest.read_bytes())
    clips = doc["clips"]
    ids = {t["id"] for t in clips}
    check(len(clips) == len(ids) == 24 and doc["split"] == "holdout", "Expected 24 turns")
    ordered = sorted(clips, key=lambda t:(t["seconds"] > 4.88, t["id"]))
    check(sum(t["seconds"] <= 4.88 for t in clips) == 20, "Wrong length groups")
    reports = []
    # Use the older app first, then the reverse order on reverse inputs.
    # Each one starts once on short and once on long recordings.
    for i, name in enumerate(["old","new","new","old"]):
        doc["clips"] = ordered if i < 2 else list(reversed(ordered))
        manifest.write_text(json.dumps(doc))
        output = root / f"report-{i}.json"
        program = root / name / "Prose Bar.app/Contents/MacOS/ProseBar"
        env = dict(os.environ, PROSE_ACCENT_DIR=str(inputs), PROSE_HOLDOUT="1",
                   PROSE_PRECISION="1", PROSE_ACCENT_REPORT=str(output))
        check(env.get("PROSE_TEST_ENCODER") is None and env.get("PROSE_PARITY") is None,
              "Unexpected comparison mode")
        print("BLOCK", i+1, name, "short-first" if i < 2 else "long-first", flush=True)
        result = subprocess.run([str(program), "--accent-check"], env=env, timeout=370)
        check(output.is_file(), "No replay result")
        report = json.loads(output.read_bytes())
        rows = report["rows"]
        check(report["revision"] == doc["revision"] and report["precision"]
              and [r["id"] for r in rows] == [c["id"] for c in doc["clips"]], "Wrong block")
        for row in rows:
            print("TIMED",i+1,name,row["id"],round(row["audioMs"]),row.get("stopToFinalMs"),
                  row["errors"],row.get("failure","ok"),"live", "firstLivePartialMs" in row,
                  "lag",round(row["maxFeedLagMs"]), flush=True)
        check(result.returncode == 0 and report["status"] == "complete"
              and report["overall"]["referenceWords"] == 247, "Incomplete block")
        if name == "new":
            for row in rows:
                samples = round(row["audioMs"]*16)
                check(row["timing"]["samples"] == samples and row["timing"]["encoderFrames"] ==
                      (64 if samples <= 78080 else 188), "Unexpected routing")
        reports.append({row["id"]:row for row in rows})
        print("BLOCK_DONE",i+1,name,stats([r["stopToFinalMs"] for r in rows]),
              "errors",report["overall"]["errors"],flush=True)
    for group in ["all","short","long"]:
        before, after = [], []
        for old, new in [(reports[0],reports[1]),(reports[3],reports[2])]:
            for key in sorted(ids):
                a,b = old[key],new[key]
                check(all(a[k] == b[k] for k in ("audioMs","pair","referenceWords","errors")),
                      "Changed accuracy or input on "+key)
                if group != "all" and (group == "short") != (b["timing"]["encoderFrames"] == 64):
                    continue
                before.append(a["stopToFinalMs"])
                after.append(b["stopToFinalMs"])
        print("CROSSOVER",group,json.dumps(dict(n=len(before), old=stats(before), new=stats(after),
              faster=sum(a>b for a,b in zip(before,after)), ranks="p50 p95 max")),flush=True)


if __name__ == "__main__":
    env = os.environ
    check(env["RUNNER_ENVIRONMENT"] == "github-hosted" and env["RUNNER_OS"] == "macOS"
          and env["GITHUB_REPOSITORY"] == "pranjalbhatia710/prose-bar-mac" and len(sys.argv) == 1,
          "Disposable runner only")
    test(Path(env["RUNNER_TEMP"]) / "paired")
