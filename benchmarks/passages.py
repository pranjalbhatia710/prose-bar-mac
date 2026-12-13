"""Deterministic, public LibriSpeech material for the Mac duration tests.

Dev-clean, V. Panayotov et al., OpenSLR 12, CC BY 4.0. Source and SHA
in reading.py. Test passages join complete clips from the same reader
and put any requested extra silence BEFORE speech. No stretching,
truncation, generation, recognition or scoring in the selection.
"""
import hashlib
import io
import json
import os
from pathlib import Path
import subprocess
from urllib.request import urlopen
import wave

import reading


def prepare(dest):
    if os.environ.get("RUNNER_ENVIRONMENT") != "github-hosted":
        raise SystemExit("Disposable runners only")
    with urlopen(reading.URL, timeout=45) as response:
        data = response.read(9192060)
    if len(data) != 9192059 or hashlib.sha256(data).hexdigest() != reading.EXPECTED:
        raise ValueError("Unexpected fixture revision")
    table = reading.pq.read_table(reading.pa.BufferReader(data), columns=["audio", "text", "id"])
    words, audio = {}, {}
    ffmpeg = reading.imageio_ffmpeg.get_ffmpeg_exe()
    for row in sorted(table.to_pylist(), key=lambda r: r["id"]):
        key = row["id"]
        source = row["audio"]["bytes"]
        if not source or not source.startswith((b"fLaC", b"RIFF")) or key in audio:
            raise ValueError("Invalid public source")
        pcm = subprocess.run([ffmpeg, "-nostdin", "-v", "error", "-protocol_whitelist", "pipe",
                              "-i", "pipe:0", "-map", "0:a:0", "-ac", "1", "-ar", "16000",
                              "-f", "s16le", "pipe:1"], input=source,
                             check=True, capture_output=True, timeout=10).stdout
        if not (0 < len(pcm) <= 16000*2*55 and len(pcm) % 2 == 0):
            raise ValueError("Unexpected audio length")
        audio[key] = pcm
        words[key] = row["text"].strip()
    last = reading.CLIP
    if len(audio[last]) != 39119*2 or words[last] != "OH NO I'M QUITE SURE HE DIDN'T":
        raise ValueError("Missing negative ending")
    dest.mkdir(mode=0o700)
    cases = []

    def save(name, ids, samples=0):
        body = b"".join(audio[i] for i in ids)
        silence = samples - len(body)//2 if samples else 0
        if not 0 <= silence <= 32000:
            raise ValueError("Missing appropriate fixture for " + name)
        out = io.BytesIO()
        with wave.open(out, "wb") as wav:
            wav.setparams((1, 2, 16000, 0, "NONE", "not compressed"))
            wav.writeframes(bytes(2*silence) + body)
        payload = out.getvalue()
        digest = hashlib.sha256(payload).hexdigest()
        (dest/(name+".wav")).write_bytes(payload)
        cases.append(dict(id=name, sources=ids, samples=len(body)//2+silence, leading=silence,
                          sha256=digest, reference=" ".join(words[i] for i in ids)))
        print("FIXTURE", name, cases[-1]["samples"], silence, "+".join(ids), digest, flush=True)

    save("reply", [last])
    middle = [k for k in audio if 78080 < len(audio[k])//2 <= 139520]
    if len(middle) < 4:
        raise ValueError("Too few mid-length uncut readings")
    for i, key in enumerate(middle):
        save(f"mid{i}", [key])
        # These are published book readings, for selecting a legible film excerpt.
        print("SOURCE", i, key, words[key], flush=True)
    long = [k for k in audio if 16*16000 <= len(audio[k])//2 <= 28*16000]
    for i, key in enumerate(long):
        save(f"book{i}", [key])
        print("CHAPTER", i, key, words[key], flush=True)
    # A one-sample difference is the entire routing change at each cutoff.
    for n in (78080, 78081, 139520, 139521):
        eligible = [k for k in audio if len(audio[k])//2 <= n-1]
        save("edge"+str(n), [max(eligible, key=lambda k: len(audio[k]))], n)
    pool = [k for k in audio if k.split("-")[0] == last.split("-")[0] and k != last]
    options = []
    for i in range(len(pool)):
        total = len(audio[last])//2
        for j in range(i, len(pool)):
            total += len(audio[pool[j]])//2
            if total > 55*16000:
                break
            options.append((total, pool[i:j+1]+[last]))
    for name, seconds in (("before",14.9), ("after",15.1), ("one",23), ("two",30),
                          ("three",43), ("limit",54), ("cap",55), ("near",28.1), ("past",33)):
        n = int(seconds*16000)
        # Use the same complete utterances at the 15-second boundary.
        ids = max((item for item in options if item[0] <= (238400 if name == "after" else n)))[1]
        save(name, ids, n)
    (dest/"manifest.json").write_text(json.dumps(cases))


if __name__ == "__main__":
    prepare(Path(os.environ["RUNNER_TEMP"])/"passages")
