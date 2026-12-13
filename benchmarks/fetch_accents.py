#!/usr/bin/env python3
"""Stage the same fixed EdAcc clips on disposable hosted Mac and Windows runners."""

import hashlib
import json
import os
from pathlib import Path
import re
import signal
import sys
import tempfile
import time
from urllib.request import urlopen

# EdAcc, Sanabria et al., University of Edinburgh, CC BY-SA 4.0.
# See README.md for the primary source, subset, license and selection limits.
REVISION = "ccdbc4e8a8b09450eb5fa07e02b9004853fcebd5"
BASE = "https://huggingface.co/datasets/abdsha12345/english-asr-testsets/resolve/" + REVISION
SET = "edacc_by_accent_15"
INDEX = "5d5c8052c905234bbf38bc51fac685370647b80e147ca96d638a2fe381bd9cf3"
FLAGS = "4da638cb5b2b1feca725622b18252620c87ad093951561be2489e53ca34a0b5b"

# EdAcc test speaker, speaker's raw_accent (whitespace trimmed), slower, faster.
# The mirror's 'accent' is a different field. Never infer an accent from audio.
PAIRS = [
    ("C08-B", "English with Scottish inflections", "00_00045", "00_00167"),
    ("C20-A", "Catalan", "00_00610", "00_00604"),
    ("C38-B", "Lithuanian (eastern European)", "03_00805", "03_00293"),
    ("C35-A", "African accent", "04_00683", "04_00219"),
    ("C36-A", "Indian", "05_00861", "05_00853"),
    ("C41-B", "British", "06_00718", "06_00720"),
    ("C57-B", "Israeli", "08_00110", "08_00417"),
    ("C64-B", "Indonesian", "09_00594", "09_00558"),
]

# SHA-256 from the pinned repository's LFS pointers. Verify before parsing.
WAV = {
    "00_00045": "feac6d09705563f6f272b66f6e9cad5480e2b6b6d3453acc5da209fdbc2d2632",
    "00_00167": "2e225c4ec7e9fb6f49626d313adc54dcf0eac04ae7e5a4c3f684e81edc44d8f6",
    "00_00610": "2d7fe05cad67073076fe4dd44a814a598a4205e4fc8f86f2de82a30e0be41501",
    "00_00604": "0b345d4fb8627b0c5701e7fe9339db3998960cd93509ed3d1e176cef1012ea5c",
    "03_00805": "f6c4c415c1b26cc8d4328da0f725e1f37dead908787132a6e4dabbf942e6c394",
    "03_00293": "c4d89ca7d4f23bba689ee42f89a8ff97489296674d78c656f3c2be4a44d4d5ea",
    "04_00683": "e4c7939431d36b3ec9b077016fbf6bd6aa3a98816fadb666a37d355a9f188b9d",
    "04_00219": "9859e1a77e0230194131447032882fd9ec34e7cdb4c7fa710605ac6d20a69fa1",
    "05_00861": "cc55974ed48c3eb32f009056308f430c7121398ff59730f77ddb6d0caa9dd444",
    "05_00853": "9992608a541139ba098247c661a5b3aca895571f9bab6289c6ac36e57df6e1f2",
    "06_00718": "0f6282c62c16e14da1d51a0298f6faceb61bc16512ea29304579e7889e67d619",
    "06_00720": "5dde52337ae9261850c73c154105698ddde579245c224bed81e6ea0f35c37c9c",
    "08_00110": "de60117efc08a30b5bc21a4e15cf91cbb5647dd98258d306bb1e724de0285232",
    "08_00417": "055c8ac74823d24378fcc1b10dcbedbfcb95fd97c2d8383bf01876164da68b17",
    "09_00594": "c3d711eb6b4a6045934d576c012c6dd03a7c6adc5ce960a0b83c8661af92ce0d",
    "09_00558": "427152ec89874d3fda12169a622f81f6485f327ecbd3a6d1138198e8e5d0e7ea",
}


DEADLINE = time.monotonic() + 90


def fetch(relative_path, digest, ceiling):
    if time.monotonic() >= DEADLINE:
        raise TimeoutError("The fixture staging time limit was reached")
    with urlopen(BASE + "/" + relative_path, timeout=12) as response:
        if not response.geturl().startswith("https://") or response.status != 200:
            raise ValueError("Unexpected response")
        data = response.read(ceiling + 1)
    if len(data) > ceiling or hashlib.sha256(data).hexdigest() != digest:
        raise ValueError("Unexpected content at " + relative_path)
    return data


def prepare(destination):
    metadata = fetch(f"{SET}/{SET}.jsonl", INDEX, 125_000)
    rows = {row["id"]: row for row in map(json.loads, metadata.splitlines())}
    flagged = set(fetch(f"label_flags/{SET}.txt", FLAGS, 1_000).decode().splitlines())
    if len(rows) != 360 or len(flagged) != 47 or len(WAV) != 16:
        raise ValueError("Unexpected source inventory")

    clips = []
    for pair, (speaker, label, slow, fast) in enumerate(PAIRS, 1):
        both = []
        for pace, suffix in (("slower", slow), ("faster", fast)):
            clip = "edacc_" + suffix
            row = rows[clip]
            words = row["text"].split()
            path = f"audio/{clip}.wav"
            rate = 60 * len(words) / row["duration"]
            if (clip in flagged or row["source"] != "edinburghcstr/edacc (test)"
                    or row["speaker"] != "EDACC-" + speaker or row["audio_filepath"] != path
                    or not all(re.fullmatch("[A-Za-z]+(?:'[A-Za-z]+)*", w) for w in words)
                    or not 6 <= len(words) <= 16 or not 1.5 <= row["duration"] <= 5.1
                    or not ((100 <= rate <= 160) if pace == "slower" else (180 <= rate <= 245))):
                raise ValueError("Invalid paired fixture " + clip)
            data = fetch(f"{SET}/{path}", WAV[suffix], 200_000)
            if data[:4] != b"RIFF" or data[8:12] != b"WAVE":
                raise ValueError("Invalid container " + clip)
            (destination / (clip + ".wav")).write_bytes(data)
            both.append(dict(id=clip, pair=pair, accent=label, pace=pace,
                             seconds=row["duration"], reference=row["text"],
                             referenceWords=len(words)))
        # Balance which pace is seen first. Keep this identical across models.
        clips.extend(both if pair % 2 else reversed(both))
    if (len({c["reference"].lower() for c in clips}) != 16
            or len({c["id"] for c in clips}) != 16 or len({p[0] for p in PAIRS}) != 8
            or sum(c["referenceWords"] for c in clips) != 167):
        raise ValueError("Fixture overlap or denominator changed")
    (destination / "manifest.json").write_text(
        json.dumps({"revision": REVISION, "clips": clips}), encoding="utf-8")


def main():
    env = os.environ
    if (len(sys.argv) != 2 or env.get("GITHUB_ACTIONS") != "true"
            or env.get("RUNNER_ENVIRONMENT") != "github-hosted"
            or env.get("RUNNER_OS") not in ("macOS", "Windows") or not env.get("RUNNER_TEMP")):
        sys.exit("Use a disposable hosted Mac or Windows runner and a new directory under RUNNER_TEMP.")
    dest = Path(sys.argv[1])
    root = Path(env["RUNNER_TEMP"]).resolve()
    if not dest.is_absolute() or dest.parent.resolve() != root or dest.exists() or dest.is_symlink():
        sys.exit("Expected a fresh directory immediately inside RUNNER_TEMP.")
    if hasattr(signal, "alarm"):
        signal.alarm(90)
    with tempfile.TemporaryDirectory(dir=root) as tmp:
        stage = Path(tmp) / "edacc"
        stage.mkdir(mode=0o700)
        prepare(stage)
        stage.rename(dest)
    if hasattr(signal, "alarm"):
        signal.alarm(0)
    print("EdAcc test subset ready. 16 public clips, 8 pairs, 167 reference words.")


if __name__ == "__main__":
    main()
