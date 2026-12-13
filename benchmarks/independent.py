#!/usr/bin/env python3
"""Decoder parity on 64 additional public EdAcc recordings.

Use the same pinned CC BY-SA 4.0 recordings credited in holdout.md.
Exclude clips and repeated references from both earlier sets. Different
turns may come from familiar speakers. Only aggregate results and opaque
clip IDs may leave the disposable worker.
"""
import hashlib
import json
import os
from pathlib import Path
import re
import signal
import sys
import time
from urllib.request import urlopen
import wave

import fetch_accents as source
import holdout


def check(ok, message):
    if not ok:
        raise ValueError(message)


def plan(rows):
    seen = {"edacc_" + s for s in set(source.WAV) | set(holdout.WAV)}
    check(len(rows) == 360 and len(seen) == 40 and seen.issubset(rows), "Invalid public split")
    previous = {tuple(holdout.tokens(rows[i])) for i in seen}
    eligible = []
    for name, row in sorted(rows.items()):
        words = tuple(holdout.tokens(row))
        if (name in seen or words in previous or not 4 <= len(words) <= 25
                or not 1.2 <= row["duration"] <= 4.88
                or not all(re.fullmatch("[a-z]+(?:'[a-z]+)*", w) for w in words)):
            continue
        check(re.fullmatch(r"edacc_[0-9]{2}_[0-9]{5}", name)
              and row["source"] == "edinburghcstr/edacc (test)"
              and row["audio_filepath"] == "audio/" + name + ".wav", "Unexpected identity")
        previous.add(words)
        eligible.append(name)
    check(len(eligible) >= 64, "Too few distinct eligible recordings")
    # Stress the cutoff with 16 long clips. Hash ordering fixes the rest
    # without using model scores, reference flags or observed performance.
    edge = sorted(eligible, key=lambda i: (-rows[i]["duration"], i))[:16]
    others = sorted(set(eligible) - set(edge), key=lambda i: hashlib.sha256(i.encode()).digest())
    return edge + others[:48]


def further(rows, earlier):
    # Deterministic, different recordings in the duration range newly
    # routed to the 112-frame encoder. Do not select based on outcomes.
    seen = {"edacc_" + s for s in set(source.WAV) | set(holdout.WAV)} | set(earlier)
    previous = {tuple(holdout.tokens(rows[i])) for i in seen}
    eligible = []
    for name in sorted(rows, key=lambda s:hashlib.sha256(s.encode()).digest()):
        row = rows[name]
        words = tuple(holdout.tokens(row))
        if (name in seen or words in previous or not 4 <= len(words) <= 42
                or not 4.88 < row["duration"] <= 8.72
                or not all(re.fullmatch("[a-z]+(?:'[a-z]+)*", w) for w in words)):
            continue
        check(re.fullmatch(r"edacc_[0-9]{2}_[0-9]{5}", name)
              and row["source"] == "edinburghcstr/edacc (test)"
              and row["audio_filepath"] == "audio/" + name + ".wav", "Unexpected identity")
        previous.add(words)
        eligible.append(name)
    check(eligible, "No eligible longer recordings")
    return eligible[:32]


def prepare(dest, medium=False):
    source.DEADLINE = time.monotonic() + 240
    data = source.fetch(f"{source.SET}/{source.SET}.jsonl", source.INDEX, 125_000)
    rows = {row["id"]:row for row in map(json.loads, data.splitlines())}
    chosen = plan(rows)
    lock = hashlib.sha256("\n".join(chosen).encode()).hexdigest()
    check(lock == "1eb5fab9640f3f2459267dea4680b4028a51337f9c946430370b3a00eebc6b88", "Selection changed")
    earlier = set(chosen)
    if medium:
        chosen = further(rows, earlier)
        lock = hashlib.sha256("\n".join(chosen).encode()).hexdigest()
        check(len(chosen) == 19 and lock == "65617da9fdc45196ccf6d9338c57c1af7445e5bc152994f87a6a6407e8772e44",
              "Longer selection changed")
    print("Locked selection", len(chosen), lock, flush=True)
    # Resolve the SHA-256 pointers at the exact commit used for the index.
    url = source.BASE.replace("co/datasets/", "co/api/datasets/").replace("/resolve/", "/tree/")
    with urlopen(f"{url}/{source.SET}/audio?limit=1000", timeout=20) as response:
        check(response.geturl().startswith("https://") and response.status == 200, "Untrusted inventory")
        files = json.loads(response.read(500_000))
    pointers = {row["path"]:row["lfs"]["oid"] for row in files if row.get("lfs")}
    check(len(pointers) == 360 and all(pointers[f"{source.SET}/audio/edacc_{s}.wav"] == digest
                                       for s,digest in {**source.WAV, **holdout.WAV}.items()),
          "LFS inventory mismatch")
    files_by_digest = {pointers[f"{source.SET}/audio/{i}.wav"] for i in chosen}
    prior = set(source.WAV.values()) | set(holdout.WAV.values())
    if medium:
        prior.update(pointers[f"{source.SET}/audio/{i}.wav"] for i in earlier)
    check(len(chosen) == len(files_by_digest) and (medium or len(chosen) == 64) and files_by_digest.isdisjoint(prior),
          "Repeated WAV or overlap with the earlier 40 files")
    dest.mkdir(mode=0o700)
    clips = []
    for name in chosen:
        row = rows[name]
        key = source.SET + "/" + row["audio_filepath"]
        audio = source.fetch(key, pointers[key], 300_000 if medium else 200_000)
        path = dest / (name + ".wav")
        path.write_bytes(audio)
        with wave.open(str(path), "rb") as data:
            n = data.getnframes()
            check(data.getnchannels() == 1 and data.getframerate() == 16000
                  and (78080 < n <= 139520 if medium else 19200 <= n <= 78080)
                  and abs(data.getnframes() / 16000 - row["duration"]) < 0.002, "PCM mismatch")
        clips.append({"id":name,"reference":row["text"],"samples":n})
    (dest/"manifest.json").write_text(json.dumps(clips if medium else {"clips":clips}))


def score(dest, output):
    planned = json.loads((dest/"manifest.json").read_bytes())["clips"]
    trials = json.loads(output.read_bytes())
    check(len(planned) == 64 and len(trials) == 74, "Incomplete independent run")
    check(all(r["identical"] for r in trials[:10]), "Prior control changed")
    rows = trials[10:]  # First ten decode the two older controls.
    check([r["name"] for r in rows] == [c["id"] for c in planned], "Missing or reordered trials")
    check(all(r["frames"] == 64 and r["candidateFirst"] == bool(i % 2)
              for i,r in enumerate(rows)), "Unpaired or full-size routing")
    exact = sum(r["identical"] for r in rows)
    rank = (len(rows) - 1) // 2
    values = dict(clips=len(rows), identical=exact, words=sum(r["referenceWords"] for r in rows),
                  fullErrors=sum(r["baselineErrors"] for r in rows),
                  shortErrors=sum(r["candidateErrors"] for r in rows),
                  routedErrors=sum(r["routedErrors"] for r in rows),
                  fullEmpty=sum(r["fullEmpty"] for r in rows),
                  shortEmpty=sum(r["shortEmpty"] for r in rows),
                  routedEmpty=sum(r["routedEmpty"] for r in rows),
                  sameTrimmed=sum(r["sameTrimmedText"] for r in rows),
                  sameWords=sum(r["sameWords"] for r in rows),
                  routedIdentical=sum(r["routedIdentical"] for r in rows),
                  worse=sum(r["routedErrors"] > r["baselineErrors"] for r in rows),
                  improved=sum(r["routedErrors"] < r["baselineErrors"] for r in rows),
                  fullP50Ms=round(sorted(r["baselineMs"] for r in rows)[rank]),
                  shortP50Ms=round(sorted(r["candidateMs"] for r in rows)[rank]),
                  maxSamples=max(r["samples"] for r in rows),
                  atLeastFourSeconds=sum(r["samples"] >= 64000 for r in rows))
    print("ADDITIONAL", json.dumps(values, sort_keys=True))
    check(exact == len(rows) and values["fullErrors"] == values["shortErrors"]
          and not values["fullEmpty"] and not values["shortEmpty"], "Changed or missing transcript")


if __name__ == "__main__":
    env = os.environ
    check(env["RUNNER_ENVIRONMENT"] == "github-hosted" and env["RUNNER_OS"] == "macOS"
          and env["GITHUB_REPOSITORY"] == "pranjalbhatia710/prose-bar-mac", "Hosted test only")
    target = Path(env["PROSE_ACCENT_DIR"])
    check(target.parent == Path(env["RUNNER_TEMP"]) and target.name == "accents", "Wrong staging area")
    signal.alarm(250)
    if sys.argv[1:] == ["stage"]:
        prepare(target)
    elif sys.argv[1:] == ["medium"]:
        prepare(target,medium=True)
    elif sys.argv[1:] == ["score"]:
        score(target, Path(env["PROSE_WINDOW_REPORT"]))
    else:
        raise ValueError("Expected stage, medium or score")
