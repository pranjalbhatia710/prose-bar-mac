"""Decide whether a different weight encoding warrants a fresh holdout.

Set before observing the alternate result. Require at least three fewer word
errors, one more fully correct turn, no pace-group regression, no new missing
final and at most 1 s median stop latency. Passing warrants another test on
new material. The current 24-turn set was already evaluated on the baseline.
"""
import json
from pathlib import Path
from statistics import median
import sys


def read(name):
    data = json.loads(Path(name).read_text())
    rows = data["rows"]
    if (data["split"] != "development" or not data["precision"]
            or len(rows) != len({r["id"] for r in rows}) or len(rows) != 16
            or sum(r["referenceWords"] for r in rows) != 167
            or sum(r["errors"] for r in rows) >= sum(r["swappedReferenceErrors"] for r in rows)):
        raise ValueError("Unverified or unaligned development scores")
    return data


def metrics(data):
    rows = data["rows"]
    return dict(errors=sum(r["errors"] for r in rows),
                missing=sum("failure" in r for r in rows),
                exact=sum(r["errors"] == 0 for r in rows),
                faster=sum(r["errors"] for r in rows if r["pace"] == "faster"),
                slower=sum(r["errors"] for r in rows if r["pace"] == "slower"),
                p50=round(median(r["stopToFinalMs"] for r in rows if "stopToFinalMs" in r), 2))


before, after = map(read, sys.argv[1:])
if (before["revision"] != after["revision"] or
        any(a[k] != b[k] for a,b in zip(before["rows"],after["rows"])
            for k in ("id","pair","pace","referenceWords","audioMs"))):
    raise ValueError("Matched input required")
a, b = metrics(before), metrics(after)
better = (a["errors"]-b["errors"] >= 3 and b["exact"] > a["exact"] and
          b["missing"] == a["missing"] == 0 and b["slower"] <= a["slower"]
          and b["faster"] <= a["faster"] and b["p50"] <= 1000)
print("Alternate encoder",json.dumps(dict(baseline=a, int8V2=b, warrantsNewHoldout=better)))
