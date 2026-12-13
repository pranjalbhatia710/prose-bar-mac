"""Check paired reports independently and produce a compact, text-free evidence record."""
from collections import Counter
from datetime import datetime, timezone
import hashlib
import json
import math
import os
from pathlib import Path
import sys


def check(condition, issue):
    if not condition:
        raise ValueError(issue)


def dist(rows, key):
    observed = sorted(r[key] for r in rows if key in r)
    check(all(math.isfinite(x) and x >= 0 for x in observed), "Invalid timing")
    return dict(n=len(observed), missing=len(rows) - len(observed),
                **{f"p{p}Ms": round(observed[math.ceil(len(observed)*p/100)-1], 2)
                   if observed else None for p in (50, 95)})


def summary(rows):
    words = sum(r["referenceWords"] for r in rows)
    errors = sum(r["errors"] for r in rows)
    return dict(clips=len(rows), words=words, errors=errors, wer=round(errors/words, 5),
                exact=sum(r["errors"] == 0 for r in rows),
                firstPartial=dist(rows, "firstLivePartialMs"),
                afterStop=dist(rows, "stopToFinalMs"), packetLag=dist(rows, "maxFeedLagMs"),
                failed=sum("failure" in r for r in rows))


def audit(quick, precise, speeds):
    check(quick["revision"] == precise["revision"], "Fixture revision changed")
    results = {}
    for index,(data,label) in enumerate(((quick,"stream"),(precise,"secondPass"))):
        check(data["precision"] == bool(index), "Model condition does not match file")
        rows = data["rows"]
        check(len(rows) == len({r["id"] for r in rows}) == 16, "Duplicates or missing clips")
        check(set(Counter((r["pair"],r["pace"]) for r in rows).values()) == {1}, "Repeated pair/pace")
        check(Counter(r["pair"] for r in rows) == {i:2 for i in range(1,9)}, "Missing speaker")
        full = summary(rows)
        check(data["split"] == "development", "Expected the development recordings")
        check(data["overall"]["failed"] == full["failed"] and
              data["status"] == ("failedFinals" if full["failed"] else "complete"), "Missing failure evidence")
        if index == 1:
            check(full["failed"] == 0, "The required local model did not return all finals")
        check(full["words"] == 167 and full["errors"] == data["overall"]["errors"], "Invalid denominator")
        check(abs(full["wer"] - data["overall"]["wordErrorRate"]) < 1e-5, "WER discrepancy")
        check(all(r["errors"] >= 0 and ("failure" not in r or r["errors"] == r["referenceWords"])
                  for r in rows), "Missing final dropped")
        shuffle = sum(r["swappedReferenceErrors"] for r in rows)/167
        check(abs(data["swappedReferenceWordErrorRate"] - shuffle) < 1e-6, "Broken control")
        check(shuffle > full["wer"], "Reference alignment control failed")
        report = speeds[index]
        check(report["secondPass"] == bool(index) and report["status"] == "complete", "Incomplete speed check")
        test = report["warmRuns"]
        check(len(test) == report["requestedWarmRuns"] and len(test) >= 20 and all(
            r.get("failure") is None and "wordErrorRate" in r for r in test), "Missing speed samples")
        results[label] = dict(overall=full, status=data["status"], required=index == 1, incorrectReferencesWER=round(shuffle,5),
                              slower=summary([r for r in rows if r["pace"]=="slower"]),
                              faster=summary([r for r in rows if r["pace"]=="faster"]),
                              synthetic=dict(n=len(test), exact=sum(r["wordErrorRate"]==0 for r in test),
                                             initialPrepareMs=round(report["coldModelLoadMs"],1),
                                             firstPartial=dist(test,"firstLivePartialMs"),
                                             afterStop=dist(test,"stopToFinalMs"),
                                             packetLag=dist(test,"maxFeedLagMs")))
    for l,r in zip(quick["rows"],precise["rows"]):
        check(all(l[k] == r[k] for k in ("pair","accent","id","pace","audioMs","referenceWords")),
              "Different clips, ordering or timing")
    pairs = []
    for i in range(1,9):
        q = [r for r in quick["rows"] if r["pair"] == i]
        p = [r for r in precise["rows"] if r["pair"] == i]
        check(len({r["accent"] for r in q+p}) == 1, "Speaker labels do not match")
        pairs.append(dict(description=q[0]["accent"], words=summary(q)["words"],
                          stream=summary(q)["errors"], secondPass=summary(p)["errors"]))
    results["editCountsBySpeaker"] = pairs
    results["comparison"] = dict(improved=sum(r["stream"] > r["secondPass"] for r in pairs),
                                 tied=sum(r["stream"] == r["secondPass"] for r in pairs),
                                 worse=sum(r["stream"] < r["secondPass"] for r in pairs))
    return results


def run(folder):
    paths = [folder/name for name in ("edacc-0.json","edacc-1.json","speed.json","precision.json")]
    q,p,s1,s2 = [json.loads(path.read_text()) for path in paths]
    record = dict(commit=os.environ["GITHUB_SHA"], run=os.environ["GITHUB_RUN_ID"],
                  when=datetime.now(timezone.utc).isoformat(),
                  sha256={f.name:hashlib.sha256(f.read_bytes()).hexdigest() for f in paths},
                  data=q["source"], limits=q["scope"],
                  methods="Paced input. Timing in milliseconds excludes setup, microphone, editing and insertion. "
                          "Synthetic samples repeat two fixtures. The negative control swaps each speaker's reference. "
                          "Missing finals are scored as empty. Case and outer punctuation are ignored. "
                          "Numbers spelled as words differ from digits.")
    record.update(audit(q,p,[s1,s2]))
    (folder/"Speech-Results.json").write_text(json.dumps(record,indent=2)+"\n")
    print(json.dumps(record,indent=2))


if __name__ == "__main__":
    run(Path(sys.argv[1]))
