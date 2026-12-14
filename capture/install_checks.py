"""Link each clean-install result to the exact bytes exercised on the runners."""

import hashlib
import io
import json
import math
import os
from pathlib import Path
import re
import subprocess
from statistics import median
import sys
import zipfile

MAC_RECEIPTS = ("Install-macOS-15.json", "Install-macOS-26.json")
WIN_RECEIPT = "Install-Windows.json"
RECEIPTS = [*MAC_RECEIPTS, WIN_RECEIPT]
REOPEN = re.compile(
    r"^PASS +Local reopen (\w+) input ms (\d+) first live ms (-?\d+) stop to final ms (\d+) "
    r"input before ready (true|false) exact (true|false) refusal (true|false)$", re.M
)


def require(ok, message):
    if not ok:
        raise ValueError(message)


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def reopening(log):
    rows = {}
    for name, start, first, stop, early, exact, refused in REOPEN.findall(log):
        require(name not in rows, "Duplicate reopen result")
        rows[name] = dict(startMs=int(start), firstLiveMs=int(first), stopMs=int(stop),
                          beforeReady=early == "true", exact=exact == "true", refused=refused == "true")
    return check_reopening(rows)


def check_reopening(rows):
    expected = {"restart", "warm", "queuedStop", "overflow", "duringWarmup"}
    require(set(rows) == expected, "Missing cold, warm, early Stop, overflow or launch-race check")
    for name, row in rows.items():
        require(row["refused"] == (name == "overflow") and row["exact"] == (name != "overflow"),
                "Wrong local transcript or refusal")
        if name in ("restart", "queuedStop"):
            require(row["beforeReady"], "No early input")
        if name in ("warm", "duringWarmup"):
            require(row["firstLiveMs"] >= 0, "Missing warm live words")
    require(rows["duringWarmup"]["startMs"] < 500, "Input waited behind the five-second warmup control")
    return rows


def record_mac():
    root = Path("dist")
    revision = os.environ["GITHUB_SHA"]
    require((root / "build-commit.txt").read_text().strip() == revision, "Other build under test")
    log = (root / "verify.log").read_text()
    version = subprocess.check_output(["sw_vers", "-productVersion"], text=True).strip()
    filename = "Install-macOS-" + version.split(".")[0] + ".json"
    require(filename in MAC_RECEIPTS, "Unexpected Mac host")
    checks = ["Mounted read-only disk image", "Real install, TIS registration and listing",
              "IMK adapter and NSTextView inserted once", "Synthetic stream direct insertion",
              "Synthetic stream selection fallback"]
    if list(root.glob("paired-*.log")):
        checks.append("Installed copy identical to mounted payload")
    passed = [line for line in log.splitlines() if line.startswith("PASS ")]
    require(all(any(phrase in line for line in passed) for phrase in checks), "Incomplete installation coverage")
    result = dict(commit=revision, workflow=os.environ["GITHUB_RUN_ID"], os=version, checks=checks,
                  sha256=sha(root / "Prose-Bar.dmg"), localReopen=reopening(log),
                  scope="User install and launch. Audio from fixtures. Controlled native fields. No live microphone.",
                  limitations=[line for line in log.splitlines() if line.startswith("UNSUPPORTED ")])
    if list(root.glob("paired-*.log")):
        result["comparison"] = paired(root)
        result["conversations"] = compare_turns(root,version)
        passages = root/("Passages-macOS-"+version.split(".")[0]+".json")
        result["passagesSha256"] = sha(passages)
    (root / filename).write_text(json.dumps(result, indent=2) + "\n")
    print(json.dumps(result))


def paired(root):
    order = ("old","new","new","old","old","new")
    names = [f"paired-{i}-{app}.log" for i, app in enumerate(order,1)]
    require(sorted(p.name for p in root.glob("paired-*.log")) == names, "Missing or duplicate attempt")
    runs = []
    for file, app in zip(names, order):
        log = (root/file).read_text()
        require("Local reopen 39119 samples per complete take" in log and "FAIL " not in log,
                "Failed or incomplete comparison")
        trials = reopening(log)
        if app == "new":
            phases = re.findall(r"^PHASE (\w+) (\d+) (\d+) feed (\d+) drain (\d+) setup (\d+) decode (\d+)$",
                                log,re.M)
            require(len(phases) == 4 and {p[0] for p in phases} == set(trials)-{"overflow"},
                    "Missing per-take measurements")
            for step, count, frames, feed, drain, setup, decode in phases:
                require(count == "39119" and frames == "64", "Incomplete take or unexpected shape")
                trials[step].update(samples=int(count), encoderFrames=int(frames), feedLagMs=int(feed),
                                    drainMs=int(drain), setupMs=int(setup), decodeMs=int(decode))
                require(-1 <= trials[step]["stopMs"]-int(drain)-int(setup)-int(decode) <= 400,
                        "Incomplete or inconsistent timing")
        runs.append(dict(build=app, trials=trials))
    report = dict(baseline="0.6.2", baselineSha256="a382e1bcb6906218aeb7dbff4ad5e8fcb38545bbf82f2c0516e0c22af63817e3",
                  voice="LibriSpeech 1272-135031-0018", samples=39119,
                  scope="One host. Identical public audio. Stop to final callback. No microphone or UI.",
                  runs=runs)
    for stage in ("restart", "warm", "duringWarmup"):
        samples = {name:[r["trials"][stage]["stopMs"] for r in runs if r["build"] == name]
                   for name in ("old","new")}
        summary = {name:median(times) for name,times in samples.items()}
        report[stage] = dict(stopMs=samples,medianMs=summary,
                             fasterPairs=sum(a>b for a,b in zip(samples["old"],samples["new"])))
        print("PAIRED",stage,"Stop ms",samples,"median",summary)
    return report


def compare_turns(root, version):
    def report(name):
        doc = json.loads((root / name).read_bytes())
        require(doc["precision"] and doc["status"] == "complete" and
                doc["revision"] == "ccdbc4e8a8b09450eb5fa07e02b9004853fcebd5", "Wrong fixed test set")
        return doc["rows"]
    previous = report("turns-old.json")
    current = report("turns-new.json")
    secondary = report("development-replay.json")
    for group, count, words, errors in [(previous,24,247,48),(current,24,247,48),(secondary,16,167,31)]:
        require(len(group) == len({r["id"] for r in group}) == count and
                sum(r["referenceWords"] for r in group) == words and
                sum(r["errors"] for r in group) <= errors and all(r["stopToFinalMs"] > 0 for r in group),
                "Missing or worse speech results")
    require(all(b["matchesFullWindow"] for b in current+secondary), "Final transcript changed")
    points = []
    for left, right in zip(previous,current):
        require(all(left[k] == right[k] for k in ("id","pair","pace","audioMs","referenceWords")) and
                right["errors"] <= left["errors"], "Unmatched or regressed speech turn")
        def extract(row):
            return {key:row.get(key) for key in ("firstLivePartialMs","stopToFinalMs","errors","reviewFlag",
                                                 "maxFeedLagMs","timing","matchesFullWindow","exceededOriginalDeadline")}
        points.append(dict(id=left["id"], audioMs=left["audioMs"], old=extract(left), new=extract(right)))
    def summary(group):
        ordered = sorted(row["stopToFinalMs"] for row in group)
        rank = lambda p:round(ordered[math.ceil(p*len(ordered))-1],2)
        return dict(p50Ms=rank(.50),p95Ms=rank(.95),slowestMs=rank(1),
                    noPreview=sum("firstLivePartialMs" not in row for row in group))
    result = dict(method="Nearest rank, 24 paired clips, each version runs its own block. No microphone.",
                  order=["old","new"] if version.startswith("15.") else ["new","old"],
                  old=summary(previous), new=summary(current), identicalToFull=40,
                  faster=sum(b["stopToFinalMs"]<a["stopToFinalMs"] for a,b in zip(previous,current)))
    print("CONVERSATIONS",json.dumps(result))
    result["turns"] = points
    result["development"] = [dict(id=t["id"],errors=t["errors"],exactParity=t["matchesFullWindow"],
                                  exceededOriginalDeadline=t["exceededOriginalDeadline"],
                                  timing=t["timing"]) for t in secondary]
    return result


def check_startup(doc):
    require(doc["passed"] and doc["canceled"] and doc["settingsPreservedLoad"], "Windows startup")
    require(set(doc["conflictsPrevented"]) == {"draft", "edit-back", "subject", "caret-back"},
            "Late speech not isolated")
    takes = doc["takes"]
    require(len(takes) == 9 and all(t["exact"] and t["inserted"] and t["restored"] for t in takes),
            "Windows apply or restore failed")
    for mode in ("serial", "overlap", "warm"):
        group = [t for t in takes if t["mode"] == mode]
        require(len(group) == 3 and all(2400 <= t["pcmMs"] <= 3400 for t in group), "Unbalanced replay")
        if mode != "warm":
            require(all(t["queuedDuringTake"] == (mode == "overlap") for t in group), "Wrong timing path")


def check_payload(data, proof, revision):
    require(proof["commit"] == revision and proof["extractedTests"] is True and
            hashlib.sha256(data).hexdigest() == proof["sha256"], "Untested archive bytes")
    with zipfile.ZipFile(io.BytesIO(data)) as archive:
        files = archive.namelist()
        require(archive.testzip() is None and len(set(files)) == len(files), "Bad ZIP or duplicate files")
        for name in ("ProseWindows.exe", "decoder/ProseDecoder.exe", "decoder/onnxruntime.dll",
                     "decoder/sherpa-onnx.dll", "decoder/sherpa-onnx-c-api.dll"):
            require(archive.getinfo(name).file_size > 1024 and archive.read(name)[:2] == b"MZ",
                    "Missing or empty Windows program")


def verify(root, revision):
    dmg = sha(root / "Prose-Bar.dmg")
    package = (root / "Prose-Windows-Lab.zip").read_bytes()
    with zipfile.ZipFile(root / "Windows-Checks.zip") as evidence:
        proof = json.loads(evidence.read("archive.json"))
        check_payload(package, proof, revision)
        check_startup(json.loads(evidence.read("startup.json")))
    # Replacing the tested ZIP with two correctly named empty programs used
    # to satisfy the file-name and CRC checks. Test both independent barriers.
    empty = io.BytesIO()
    with zipfile.ZipFile(empty, "w") as forged:
        forged.writestr("ProseWindows.exe", b"")
        forged.writestr("decoder/ProseDecoder.exe", b"")
    bad = empty.getvalue()
    for expected, error in ((proof, "Untested archive bytes"),
                            (dict(proof, sha256=hashlib.sha256(bad).hexdigest()), "Missing or empty Windows program")):
        try:
            check_payload(bad, expected, revision)
        except ValueError as failure:
            require(str(failure) == error, "Wrong rejection mechanism")
        else:
            raise ValueError("Empty ZIP accepted")
    print("PASS  Tested payload matched. Swapped archive and empty programs refused.")
    reopening((root / "resume.txt").read_text())
    runs = set()
    for name in RECEIPTS:
        receipt = json.loads((root / name).read_bytes())
        require(receipt["commit"] == revision and receipt["workflow"].isdigit(), "Mismatched clean host")
        runs.add(receipt["workflow"])
        if name in MAC_RECEIPTS:
            require(receipt["sha256"] == dmg and name == "Install-macOS-" + receipt["os"].split(".")[0] + ".json",
                    "DMG or macOS version mismatch")
            check_reopening(receipt["localReopen"])
        else:
            require(receipt["sha256"] == proof["sha256"] and receipt["completeClips"] == 16 and
                    receipt["editorChecks"] > 0 and receipt["launched"], "Untested Windows package")
            check_startup(receipt["startup"])
    require(len(runs) == 3, "Clean installs must use separate jobs")
    print("PASS  Release digests match two fresh macOS installations and a separate Windows extraction.")


if __name__ == "__main__":
    require(sys.argv[1:] == ["record-mac"] and os.environ.get("RUNNER_ENVIRONMENT") == "github-hosted",
            "Only record on an isolated runner")
    record_mac()
