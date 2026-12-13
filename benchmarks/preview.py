#!/usr/bin/env python3
"""Compare fixed EdAcc turns without dropping missing previews or failed finals."""

from pathlib import Path
import json
import math
import statistics
import sys


def at(values, fraction):
    return round(sorted(values)[math.ceil(fraction * len(values)) - 1]) if values else None


def report(directory):
    baseline = None
    for variant in ("control", "short", "shift", "early"):
        doc = json.loads((directory / (variant + ".json")).read_text())
        turns = doc["rows"]
        assert doc["precision"] and doc["split"] == "development"
        assert len(turns) == 16 and sum(row["referenceWords"] for row in turns) == 167
        assert not any(row.get("failure") for row in turns)
        if baseline is None:
            baseline = turns
        assert all((a["id"], a["audioMs"]) == (b["id"], b["audioMs"])
                   for a, b in zip(turns, baseline))

        def times(field):
            return [row[field] for row in turns if row.get(field) is not None]

        live = times("firstLivePartialMs")
        final = times("stopToFinalMs")
        deltas = [a["firstLivePartialMs"] - b["firstLivePartialMs"]
                  for a, b in zip(turns, baseline)
                  if a.get("firstLivePartialMs") is not None and b.get("firstLivePartialMs") is not None]
        print("PREVIEW", variant, json.dumps({
            "shown": len(live), "firstMs": [at(live, 0.5), at(live, 0.95)],
            "firstWordCorrect": sum(row["firstWordCorrect"] for row in turns),
            "previewEditsIncludingUnheardTail": sum(row["previewErrors"] for row in turns),
            "reviewFlags": sum(row["reviewFlag"] for row in turns),
            "finalEdits": sum(row["errors"] for row in turns),
            "changedFinalScore": sum(a["errors"] != b["errors"] for a, b in zip(turns, baseline)),
            "stopMs": [at(final, 0.5), at(final, 0.95)],
            "maxFeedLagMs": at(times("maxFeedLagMs"), 1),
            "paired": len(deltas), "pairedMedianDeltaMs": round(statistics.median(deltas)) if deltas else None,
            "earlier": sum(delta < 0 for delta in deltas),
        }))
        print("FIRST_BY_TURN", variant, [round(row.get("firstLivePartialMs", -1)) for row in turns])


if __name__ == "__main__":
    report(Path(sys.argv[1]))
