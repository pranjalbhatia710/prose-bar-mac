#!/usr/bin/env python3
"""Stage the independently selected EdAcc holdout on a disposable CI runner."""

import json
import os
from pathlib import Path
import re
import signal
import sys
import tempfile

import fetch_accents as source


# EdAcc, Sanabria et al., University of Edinburgh, CC BY-SA 4.0.
# Original raw_accent labels, trimmed only. "NA" is missing, not an accent.
# See holdout.md for direct source links, selection rules and limitations.
RAW = {
    "C02-A": "International",
    "C05-A": "Romanian",
    "C05-B": "Standard Indian English",
    "C10-A": "Asian",
    "C10-B": "NA",
    "C26-A": "Latin",
    "C26-B": "Latín American",
    "C27-A": "French",
    "C28-A": "European",
    "C29-A": "Afrian",
    "C29-B": "Nigerian",
    "C52-A": "Fluent",
}

# In slow/fast order for each speaker sorted by public code. Compare the
# selection computed from all metadata to this ordered lock before any audio.
WAV = {
    "00_00346": "a121f4629fae7047d61ffa20e2d6f3b7d442458041e8ac38d4a2c4cfc721b5d4",
    "00_00405": "35253a5bfcb46a999c927d1178d5d191dd9c881ef94ceea2cad97bd1c99045d8",
    "01_00292": "73cedb5b15be28689fbe843711bdaf3ac630ec259b555785ffdea7f9e6b83076",
    "01_00234": "ffaa21ae12ecf206669e7ecc90ff26f660e6e45110aee9fbe71fdc1949763298",
    "01_00275": "ca22a0a0b850e6155687c658e33258b1e984b7fdeec4ce258fb7d39f3f7f6e41",
    "01_00363": "144a7bc9468ef9ba80a18de802c8226e384abe154e58d8f69d0ca35e10333cfe",
    "00_00211": "fcb8c233ea3f91b634a59ca3ce21431a5747cc10dfdcca463e75ad54c90e9570",
    "00_00269": "007b79ae02355269446f4374313de23b61038b213113ccb8870aa997bff0e9db",
    "00_00262": "9e04bd6dfa621ea36bfcaf3923042fba408ab9c3956191f9d2a2b6fdfac1f2e7",
    "00_00272": "762ec302b532ebdfae8f885bc5212b4dc599a7de62ac1026033c338d2d1a2eac",
    "01_00520": "26b5290f4ec56de2a6a2bacf02115b89fdfb694fdc9ddcc594784bfda339db63",
    "01_00602": "6760420205cbcd962decbeb7afe0f6d98702b03a740693c1ce329292dea7fadd",
    "01_00521": "f8ad4365ed4491edb0bedfa3010c13cdc6b07f737ff97f876adea3444cd75b5a",
    "01_00524": "616f8ee2664503a7e9e724616c5e68a4dd165ffc0d7947203222cfca44147915",
    "02_00925": "63fc8ea2ff02a595552be3e92486d72bdd2e8d22ad1e7bd8768e08a4215e065d",
    "02_00870": "93aea4541af54b047e1ed0e675b9e675cddf265bfc36bbb1e1fa54e23352e4c0",
    "06_00686": "1f9037cb61f668975aef5a1a7df99d30dc81eb4de65e53f626f32ed7b3c87507",
    "06_00678": "66989064c4c2c54ac3a3a5f77db2ffd173ce5e8953c3ff983e94ce737e7a6d7f",
    "01_00770": "24c39df2fc62afb88cf0b59d5c749ea26ce0d370a1a1ab8e040daf36fbb17c9b",
    "01_00648": "d3fece1c031a5ce531435415cb7f42fad219512ca0948237cbf77ec8b17b48a2",
    "01_00809": "e4640a06b4e9cd2874278bde0e8b209ff545c48350122cbd69036ec1b3e0b023",
    "02_00081": "bd885db93a700f2f87a0759ff42b197fc7ccca081dad8acd8e8ebbc8653bf69f",
    "07_00661": "90ff5cc996a971a9f19457dba3b5a6a0563bb00e07b7c33b211f84f9dcc7dcf4",
    "07_00897": "f76e4e95bb5450b52aaaac2336d4a88c6ba2829d4057bbc91dcecda34f761969",
}


def tokens(row):
    return row["text"].lower().split()


def select(rows):
    """Use only source metadata. No transcripts from a model or quality flags."""
    excluded_calls = set()
    excluded_text = set()
    for speaker, _, slow, fast in source.PAIRS:
        excluded_calls.add(speaker.split("-")[0])
        for suffix in (slow, fast):
            row = rows["edacc_" + suffix]
            if row["speaker"] != "EDACC-" + speaker:
                raise ValueError("Exploratory speaker assignment changed")
            excluded_text.add(tuple(tokens(row)))

    groups = {}
    for clip, row in rows.items():
        if (row["source"] != "edinburghcstr/edacc (test)"
                or not re.fullmatch(r"edacc_[0-9]{2}_[0-9]{5}", clip)
                or row["audio_filepath"] != "audio/" + clip + ".wav"
                or not re.fullmatch(r"EDACC-C[0-9]{2}-[AB]", row["speaker"])):
            raise ValueError("Unexpected EdAcc identity or path")
        speaker = row["speaker"][6:]
        if speaker.split("-")[0] in excluded_calls:
            continue
        words = tokens(row)
        duration = row["duration"]
        if (tuple(words) in excluded_text or not 5 <= len(words) <= 25
                or not 1.2 <= duration <= 8
                or not all(re.fullmatch("[a-z]+(?:'[a-z]+)*", word) for word in words)):
            continue
        wpm = 60 * len(words) / duration
        if 80 <= wpm <= 270:
            groups.setdefault(speaker, []).append((clip, len(words), wpm))

    pairs = []
    for speaker, group in sorted(groups.items()):
        candidates = []
        for slow, n_slow, low in group:
            for fast, n_fast, high in group:
                if high - low >= 20 and tokens(rows[slow]) != tokens(rows[fast]):
                    # Match word counts first, then maximize the pace contrast.
                    candidates.append((abs(n_slow - n_fast), low - high, slow, fast))
        if candidates:
            _, _, slow, fast = min(candidates)
            pairs.append((speaker, slow, fast))
    if ([s for s, _, _ in pairs] != sorted(RAW)
            or [i[6:] for _, a, b in pairs for i in (a, b)] != list(WAV)):
        raise ValueError("Holdout membership changed. Do not substitute clips.")
    return pairs


def prepare(destination):
    data = source.fetch(f"{source.SET}/{source.SET}.jsonl", source.INDEX, 125_000)
    rows = {row["id"]: row for row in map(json.loads, data.splitlines())}
    if len(rows) != 360:
        raise ValueError("EdAcc metadata changed")
    pairs = select(rows)
    # Only now look up the mirror's model-derived quality flags. Report them,
    # keeping every selected clip, even a possible reference mismatch.
    flags = source.fetch(f"label_flags/{source.SET}.txt", source.FLAGS, 1_000)
    flagged = set(flags.decode().splitlines())
    clips = []
    for pair, (speaker, slow, fast) in enumerate(pairs, 1):
        both = []
        for pace, clip in (("slower", slow), ("faster", fast)):
            row = rows[clip]
            digest = WAV[clip[6:]]
            content = source.fetch(f"{source.SET}/" + row["audio_filepath"], digest, 260_000)
            if content[:4] != b"RIFF" or content[8:12] != b"WAVE":
                raise ValueError("Invalid WAV container " + clip)
            (destination / (clip + ".wav")).write_bytes(content)
            both.append(dict(id=clip, pair=pair, accent=RAW[speaker], pace=pace,
                             seconds=row["duration"], reference=row["text"],
                             referenceWords=len(tokens(row)), sha256=digest,
                             flaggedReference=clip in flagged))
        clips.extend(both if pair % 2 else reversed(both))

    if (len(clips) != 24 or len({c["sha256"] for c in clips}) != 24
            or len({tuple(tokens(rows[c["id"]])) for c in clips}) != 24
            or set(WAV.values()).intersection(source.WAV.values())
            or sum(c["referenceWords"] for c in clips) != 247
            or [c["id"] for c in clips if c["flaggedReference"]] != ["edacc_01_00648"]):
        raise ValueError("Invalid holdout inventory")
    manifest = {"revision": source.REVISION, "split": "holdout", "clips": clips}
    (destination / "manifest.json").write_text(json.dumps(manifest), encoding="utf-8")


def main():
    env = os.environ
    if (len(sys.argv) != 2 or env.get("GITHUB_ACTIONS") != "true"
            or env.get("RUNNER_ENVIRONMENT") != "github-hosted"
            or env.get("RUNNER_OS") not in ("macOS", "Windows") or not env.get("RUNNER_TEMP")):
        sys.exit("Use a disposable hosted Mac or Windows runner with a new directory in RUNNER_TEMP.")
    dest = Path(sys.argv[1])
    root = Path(env["RUNNER_TEMP"]).resolve()
    if not dest.is_absolute() or dest.parent.resolve() != root or dest.exists() or dest.is_symlink():
        sys.exit("Expected a fresh directory immediately inside RUNNER_TEMP.")
    if hasattr(signal, "alarm"):
        signal.alarm(90)
    with tempfile.TemporaryDirectory(dir=root) as tmp:
        stage = Path(tmp) / "edacc-holdout"
        stage.mkdir(mode=0o700)
        prepare(stage)
        stage.rename(dest)
    if hasattr(signal, "alarm"):
        signal.alarm(0)
    print("EdAcc holdout ready. 24 clips, 12 speakers, 8 conversations, 247 reference words.")


if __name__ == "__main__":
    main()
