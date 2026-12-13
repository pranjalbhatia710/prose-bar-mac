"""Check one Mac release, its paired runs, speech parity and native video."""
import json
import os
from statistics import median
import zipfile

from install_checks import MAC_RECEIPTS, check_reopening, reopening
from tour import ROOT, SHA, SOURCES, digest, inspect, make, read, require

PRIOR = "922b0f02a181cfedaf7197841626b804697ed8aa8e532feddff89d8221f0d185"
def shape(count):
    return 64 if count <= 78080 else 188


def checks():
    dmg = digest(ROOT / "Prose-Bar.dmg")
    require((ROOT / "build-commit.txt").read_text().strip() == SHA and
            (ROOT / "Prose-Bar.dmg.sha256").read_text().split()[0] == dmg, "Draft payload mismatch")
    proof = dict(commit=SHA, auditCommit=os.environ["GITHUB_SHA"], dmg=dmg, measurements={}, accuracy={})
    runs = set()
    for name in MAC_RECEIPTS:
        r = read(name)
        require(r["commit"] == SHA and r["sha256"] == dmg and r["workflow"].isdigit()
                and name == f'Install-macOS-{r["os"].split(".")[0]}.json', "Wrong installed image or OS")
        check_reopening(r["localReopen"])
        runs.add(r["workflow"])
        comparison = r["comparison"]
        require([t["build"] for t in comparison["runs"]] == ["old","new","new","old","old","new"],
                "Unbalanced sample")
        for row in comparison["runs"]:
            check_reopening(row["trials"])
            if row["build"] == "new":
                require(all(t["encoderFrames"] == 64 and t["samples"] == 39119
                            for k,t in row["trials"].items() if k != "overflow"), "Wrong window")
        warm = {v:[t["trials"]["warm"]["stopMs"] for t in comparison["runs"] if t["build"] == v]
                for v in ("old","new")}
        require(warm == comparison["warm"]["stopMs"] and
                {k:median(v) for k,v in warm.items()} == comparison["warm"]["medianMs"], "Warm timing mismatch")
        replay = r["conversations"]
        require(replay["identicalToFull"] == 40 and len(replay["turns"]) == 24 and
                len(replay["development"]) == 16, "Incomplete per-host comparison")
        proof["measurements"][r["os"]] = dict(reading=comparison["warm"],
            conversations={k:v for k,v in replay.items() if k not in ("turns","development")})
        # Ensure both versions route the longer turns through the same model.
        longer = [p for p in replay["turns"] if p["audioMs"] > 4880]
        require(len(longer) == 4 and all(p["old"]["timing"]["encoderFrames"] == 188 and
                p["new"]["timing"]["encoderFrames"] == 188 for p in longer), "Different speech model")
        proof["measurements"][r["os"]]["longer"] = {
            v: [p[v]["stopToFinalMs"] for p in longer] for v in ("old","new")}
        path = 'Passages-macOS-' + r["os"].split(".")[0] + '.json'
        require(r["passagesSha256"] == digest(ROOT/path), "Mismatched passage receipt")
        rows = read(path)
        require([p["id"] for p in rows] == ["reply","mid0","mid1","mid2","mid3","reply",
                "before","after","book0","one","two","three","limit","cap","mid0","reply"], "Missing passage")
        for p in rows:
            t = p["timing"]
            require(t["samples"] == p["samples"] and t["encoderFrames"] == shape(p["samples"]) and
                    p["equalWords"] and p["equalUTF8"] and not p["failed"] and
                    p["errors"] == p["originalErrors"] >= 0 and 0 < p["stopToFinalMs"] < 8000 and
                    (p["samples"] < 238400 or p["endIntact"]), "Invalid passage " + p["id"])
        require(all(p["timing"]["reusedWindows"] > 0 for p in rows if p["samples"] >= 292640),
                "No completed-window reuse in a long take")
        proof["measurements"][r["os"]]["passages"] = [
            dict(id=p["id"], samples=p["samples"], ms=p["stopToFinalMs"],
                 hits=p["timing"]["reusedWindows"]) for p in rows]
    require(len(runs) == 2, "Two separate installs required")
    resume = (ROOT / "resume.txt").read_text()
    reopening(resume)
    for count in (78080,78081,139520,139521):
        require(f"BOUNDARY {count} frames {shape(count)} exact true" in resume, "Missing routing test")
    require(resume.count("Forced compact decoder failure recovered identical") == 1 and
            "Quiet recording starts no worker" in resume, "Missing recovery tests")
    report = read("Speech-Results.json")
    require(report["commit"] == SHA and all(digest(ROOT/name) == report["sha256"][name]
            for name in ("edacc-0.json","edacc-1.json","speed.json","precision.json")), "Speech report mismatch")
    data = read("precision.json")
    takes = [data["firstTake"]] + data["warmRuns"]
    require(data["status"] == "complete" and data["secondPass"] and len(takes) == 21 and
            all(t.get("wordErrorRate") == 0 and t.get("stopToFinalMs") is not None for t in takes),
            "Synthetic speech control")
    holdout = read("Holdout-Results.json")
    require(holdout["checksPassed"] and holdout["requiredFinalsPassed"] and
            holdout["sha256"]["stream"] == digest(ROOT/"holdout-0.json") and
            holdout["sha256"]["secondPass"] == digest(ROOT/"holdout-1.json"), "Held-out control")
    baseline = ROOT/"baseline"/"Prose-Checks.zip"
    require(digest(baseline) == PRIOR, "Unverified comparison archive")
    with zipfile.ZipFile(baseline) as prior:
        for name, count, words, errors in (("edacc-1.json",16,167,31),("holdout-1.json",24,247,48)):
            before = json.loads(prior.read(name))
            after = read(name)
            require(before["revision"] == after["revision"] and before["precision"] and after["precision"]
                    and after["status"] == "complete", "Different input")
            rows = after["rows"]
            require(len(rows) == len(before["rows"]) == count and sum(r["referenceWords"] for r in rows) == words
                    and sum(r["errors"] for r in rows) <= errors, "Word error regression")
            for a,b in zip(before["rows"],rows):
                require(all(a[k] == b[k] for k in ("id","pair","pace","referenceWords","audioMs"))
                        and b["errors"] <= a["errors"] and "failure" not in b and b["matchesFullWindow"],
                        "Per-recording regression " + b["id"])
                stage = b["timing"]
                require(stage["samples"] == round(b["audioMs"]*16) and
                        stage["encoderFrames"] == shape(stage["samples"]),
                        "Wrong shape or sample loss")
            brief = dict(clips=count, words=words, errors=sum(r["errors"] for r in rows),
                         identical=sum(r["matchesFullWindow"] for r in rows),
                         reduced=sum(r["timing"]["encoderFrames"] < 188 for r in rows),
                         previousMissingLive=before["overall"]["missingLivePartial"],
                         missingLive=after["overall"]["missingLivePartial"],
                         p50NearestRankMs=round(sorted(r["stopToFinalMs"] for r in rows)[(count-1)//2],2))
            proof["accuracy"][after["split"]] = brief
    print(json.dumps(proof),flush=True)
    (ROOT/"Mac-Results.json").write_text(json.dumps(proof,indent=2)+"\n")


def film():
    SOURCES["passage"] = ("LibriSpeech-1272-128104-0009.wav",292640,
                          "f91fae94e75d6e831eede05bff930beab5300cfc484a806ea196df2d6f219e19")
    clips = {}
    for name in ("reading","pace","setup","styles","speech","passage","compare"):
        stem = "Prose-" + name
        item = read(stem+".json")
        require(item["fps"] == 60 and item["distinct"] >= 3 and item["outputFrames"] > 60 and
                item["commit"] == SHA and digest(ROOT/(stem+".mp4")) == item["sha256"], "Stale clip " + name)
        clips[name] = item
    for key, (file, count, sha) in SOURCES.items():
        item = clips[key]
        require(item["sourceWavSha256"] == sha == digest(ROOT/file) and item["voiceSamples"] == count and
                item["latency"]["finalMs"] <= item["latency"]["readyMs"], "Different audio or time basis")
        frame = item["scenes"].get("checked", item["scenes"]["inserted"])
        observed = item["latency"].get("insertionMs",item["latency"]["readyMs"])
        require(frame == item["firstResultFrame"] and -3 <= frame*1000/60 - item["voiceStopMs"] - observed < 450,
                "Result timestamp does not match the native view")
    for scene in ("pace","styles"):
        for style in ("messages","email"):
            item = clips[scene]["wholeSentences"][style]
            require(item["textVariants"] == 1 and item["signatureVariants"] >= 3, "Unstable review text")
    pace = clips["pace"]["scenes"]
    if "compare-live" in pace:
        require(0 < pace["checked"] < pace["compare-live"] < pace["compare-final"] < pace["inserted"],
                "Comparison must precede approval")
    book = clips["passage"]
    require(book["matchesFullReplay"] and book["referenceWords"] == 43 and book["verifiedLastWord"]
            and book["decoder"]["samples"] == 292640 and book["decoder"]["reusedWindows"] >= 1 and
            "undo" in book["scenes"] and book["scenes"]["undo"] > book["scenes"]["inserted"],
            "Missing uninterrupted take or Undo")
    frames = {c:inspect(ROOT,"Prose-"+c) for c in ("styles","pace","reading","passage")}
    make(clips,frames,mac_only=True)


def package():
    files = ["build-commit.txt","resume.txt","Prose-Bar.dmg.sha256","Mac-Results.json","Speech-Results.json",
             "speed.json","precision.json","edacc-0.json","edacc-1.json","holdout-0.json","holdout-1.json",
             "Holdout-Results.json",*MAC_RECEIPTS,"Passages-macOS-15.json","Passages-macOS-26.json"]
    files.extend(f"Prose-{name}.json" for name in ("reading","pace","styles","speech","setup","tour","passage","compare"))
    with zipfile.ZipFile(ROOT/"Prose-Checks.zip","w",compression=zipfile.ZIP_DEFLATED) as archive:
        for name in files:
            archive.write(ROOT/name,name)
    with zipfile.ZipFile(ROOT/"Prose-Checks.zip") as archive:
        require(archive.testzip() is None and set(archive.namelist()) == set(files), "Evidence archive")
    public = ["Prose-Bar.dmg","Prose-Checks.zip","LibriSpeech-1272-128104-0009.wav"]
    public.extend(f"Prose-{name}.mp4" for name in ("reading","pace","styles","speech","setup","tour","passage","compare"))
    (ROOT/"SHA256SUMS").write_text("".join(digest(ROOT/name)+"  "+name+"\n" for name in public))


if __name__ == "__main__":
    require(os.environ.get("RUNNER_ENVIRONMENT") == "github-hosted","Hosted run only")
    checks()
    film()
    package()
