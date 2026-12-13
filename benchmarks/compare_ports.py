#!/usr/bin/env python3
"""Compare two final decoders on the frozen EdAcc holdout without audio or text.

python3 compare_ports.py Windows-Checks.zip holdout-1.json [Holdout-Results.json]
An extracted heldout-windows.json works in place of the zip. The optional Mac
audit must match the exact bytes of holdout-1.json. Results go to stdout.
"""

import hashlib
import json
from pathlib import Path
import sys
import zipfile


# Frozen in holdout.py. Each line is one speaker, with an anonymous call index
# and the slower/faster public clip suffixes and word counts. The Windows report
# lacks pair numbers and a corpus revision. Never infer pairs from file order.
REVISION = "ccdbc4e8a8b09450eb5fa07e02b9004853fcebd5"
FLAGGED = "edacc_01_00648"
PLAN = (
    (1, "00_00346", 12, "00_00405", 13),
    (2, "01_00292", 11, "01_00234", 6),
    (2, "01_00275", 15, "01_00363", 5),
    (3, "00_00211", 6, "00_00269", 5),
    (3, "00_00262", 9, "00_00272", 8),
    (4, "01_00520", 6, "01_00602", 5),
    (4, "01_00521", 8, "01_00524", 11),
    (5, "02_00925", 6, "02_00870", 7),
    (6, "06_00686", 22, "06_00678", 25),
    (7, "01_00770", 17, "01_00648", 8),
    (7, "01_00809", 16, "02_00081", 10),
    (8, "07_00661", 8, "07_00897", 8),
)


def check(ok, message):
    if not ok:
        raise ValueError(message)


def read_windows(path):
    if path.suffix.lower() != ".zip":
        return path.read_bytes()
    with zipfile.ZipFile(path) as archive:
        matches = [entry for entry in archive.infolist()
                   if entry.filename.replace("\\", "/").split("/")[-1] == "heldout-windows.json"]
        check(len(matches) == 1 and matches[0].file_size <= 1_000_000,
              "Expected exactly one small heldout-windows.json in Windows-Checks.zip")
        return archive.read(matches[0])


def match(windows, mac):
    check("rows" in mac, "Mac summary alone cannot identify misses. Supply holdout-1.json.")
    check(windows["split"] == mac["split"] == "holdout" and mac["revision"] == REVISION,
          "Wrong split or Mac corpus revision")
    check(windows["engine"] == "Parakeet TDT v3 INT8" and mac["precision"] is True,
          "Use the Windows packaged decoder and Mac second pass (holdout-1.json)")
    wrows = {row["id"]: row for row in windows["rows"]}
    mrows = {row["id"]: row for row in mac["rows"]}
    check(len(windows["rows"]) == len(mac["rows"]) == len(wrows) == len(mrows) == 24
          and wrows.keys() == mrows.keys(), "Duplicate, missing or unmatched clip IDs")
    matched = []
    for pair, (call, slow, ns, fast, nf) in enumerate(PLAN, 1):
        for pace, suffix, n, other in (("slower", slow, ns, nf), ("faster", fast, nf, ns)):
            clip = "edacc_" + suffix
            check(clip in wrows, "Unrecognized holdout membership")
            w, m = wrows[clip], mrows[clip]
            check(w["words"] == m["referenceWords"] == n and m["pair"] == pair
                  and w["pace"] == m["pace"] == pace, "Clip metadata mismatch for " + clip)
            check(all(type(v) is int and v >= 0 for v in
                      (w["errors"], m["errors"], w["swapped"], m["swappedReferenceErrors"]))
                  and abs(m["wordErrorRate"] - m["errors"] / n) < 1e-8,
                  "Invalid edit counts for " + clip)
            failed = m.get("failure") is not None
            check(type(w["missing"]) is bool, "Missing Windows final status")
            for lost, errors, swapped in ((w["missing"], w["errors"], w["swapped"]),
                                          (failed, m["errors"], m["swappedReferenceErrors"])):
                check(not lost or (errors == n and swapped == other),
                      "Missing final was not charged as empty for " + clip)
            matched.append(dict(id=clip, pair=pair, call=call, pace=pace, words=n,
                                windows=w["errors"], mac=m["errors"],
                                windowsFailed=w["missing"], macFailed=failed))
    return matched


def summary(rows):
    words = sum(r["words"] for r in rows)

    def scores(key):
        edits = sum(r[key] for r in rows)
        return dict(errors=edits, wer=round(edits / words, 6), exact=sum(r[key] == 0 for r in rows),
                    failed=sum(r[key + "Failed"] for r in rows))

    shared = [r for r in rows if r["windows"] > 0 and r["mac"] > 0]
    return dict(clips=len(rows), words=words, windows=scores("windows"), mac=scores("mac"),
                bothExact=sum(r["windows"] == r["mac"] == 0 for r in rows),
                bothMiss=len(shared),
                windowsOnlyMiss=sum(r["windows"] > 0 and r["mac"] == 0 for r in rows),
                macOnlyMiss=sum(r["mac"] > 0 and r["windows"] == 0 for r in rows),
                bothMissSameCount=sum(r["windows"] == r["mac"] for r in shared),
                bothMissDifferentCounts=sum(r["windows"] != r["mac"] for r in shared))


def compare(windows, mac, audit=None):
    rows = match(windows, mac)
    groups = dict(overall=summary(rows), withoutFlaggedReference=summary([r for r in rows if r["id"] != FLAGGED]))
    for pace in ("slower", "faster"):
        groups[pace] = summary([r for r in rows if r["pace"] == pace])
    for name, denominator in (("overall", 247), ("slower", 136), ("faster", 111),
                              ("withoutFlaggedReference", 239)):
        result = groups[name]
        w = windows["totals" if name == "overall" else name]
        check(result["words"] == w["words"] == denominator and result["windows"]["errors"] == w["errors"]
              and result["windows"]["failed"] == w["missing"], "Windows totals disagree for " + name)
        if name != "withoutFlaggedReference":
            m = mac[name]
            check(m["referenceWords"] == denominator and m["clips"] == result["clips"]
                  and abs(m["wordErrorRate"] - m["errors"] / denominator) < 1e-8
                  and all(m[k] == result["mac"][k] for k in ("errors", "failed", "exact")),
                  "Mac totals disagree for " + name)
        if audit is not None:
            check(audit[name]["words"] == denominator
                  and audit[name]["secondPassErrors"] == result["mac"]["errors"],
                  "Mac audit disagrees for " + name)
    full = groups["overall"]
    check(windows["exact"] == full["windows"]["exact"] and
          mac["status"] == ("failedFinals" if full["mac"]["failed"] else "complete"),
          "Final status or exact count disagrees")
    swapped = dict(windows=sum(r["swapped"] for r in windows["rows"]),
                   mac=sum(r["swappedReferenceErrors"] for r in mac["rows"]))
    check(windows["totals"]["swapped"] == swapped["windows"]
          and abs(mac["swappedReferenceWordErrorRate"] - swapped["mac"] / 247) < 1e-8,
          "Swapped-reference totals disagree")
    if audit is not None:
        control = audit["controls"]["secondPass"]
        check(control["swappedErrors"] == swapped["mac"]
              and all(control[k] == full["mac"][k] for k in ("failed", "exact")),
              "Mac audit controls disagree")
    passed = all(full[k]["errors"] < swapped[k] and full[k]["failed"] == 0 for k in swapped)

    # The two clips per speaker are adjacent only after the verified ID join.
    speakers = [rows[i:i+2] for i in range(0, 24, 2)]
    coverage = {}
    for key in ("windows", "mac"):
        counts = [sum(r[key] == 0 for r in pair) for pair in speakers]
        rates = [sum(r[key] for r in pair) / sum(r["words"] for r in pair) for pair in speakers]
        coverage[key] = dict(neitherExact=counts.count(0), oneExact=counts.count(1),
                             bothExact=counts.count(2), equalSpeakerWER=round(sum(rates) / 12, 6))
    coverage["bothPortsMissBothTurns"] = sum(
        all(r["windows"] and r["mac"] for r in pair) for pair in speakers)
    coverage["sharedMissCountAfterSwappingMacTurnsWithinSpeaker"] = sum(
        r["windows"] > 0 and rows[i ^ 1]["mac"] > 0 for i, r in enumerate(rows))
    omit = []
    for call in range(1, 9):
        subset = summary([r for r in rows if r["call"] != call])
        omit.append(dict(omittedCall=call, clips=subset["clips"], words=subset["words"],
                         windowsErrors=subset["windows"]["errors"],
                         macErrors=subset["mac"]["errors"], bothMiss=subset["bothMiss"]))
    return dict(checksPassed=passed, source="EdAcc test, Sanabria et al., https://doi.org/10.7488/ds/7914, CC BY-SA 4.0",
                scope="Twelve speakers contribute two different turns each across eight calls. A shared "
                      "miss means both systems had an error on the clip. The words may differ. This "
                      "sample cannot separate accent from speaker, wording, pace or recording conditions.",
                swappedReferenceErrors=swapped, **groups, speakers=coverage,
                omitEachConversation=omit, pairedCounts=rows)


def main():
    if len(sys.argv) not in (3, 4):
        sys.exit(__doc__)
    files = dict(windows=read_windows(Path(sys.argv[1])), mac=Path(sys.argv[2]).read_bytes())
    audit = None
    if len(sys.argv) == 4:
        files["macAudit"] = Path(sys.argv[3]).read_bytes()
        audit = json.loads(files["macAudit"])
        check(audit["split"] == "holdout" and audit["revision"] == REVISION and
              audit["sha256"]["secondPass"] == hashlib.sha256(files["mac"]).hexdigest(),
              "Mac audit does not verify the supplied second-pass report")
    result = compare(json.loads(files["windows"]), json.loads(files["mac"]), audit)
    result["reportSha256"] = {k: hashlib.sha256(v).hexdigest() for k, v in files.items()}
    print(json.dumps(result, indent=2, allow_nan=False))
    if not result["checksPassed"]:
        sys.exit("A final was missing or a swapped-reference control failed. All losses are included.")


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError, KeyError, TypeError, zipfile.BadZipFile) as exc:
        sys.exit(f"Cannot compare reports. {exc}")
